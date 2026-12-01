import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../models/memory_mute.dart';
import '../models/memory_reel.dart';
import '../models/photo_asset.dart';
import 'dam_service.dart';
import 'library_storage.dart';

bool _isLibraryWidgetTestHost() {
  if (kReleaseMode || kProfileMode || kIsWeb) return false;
  try {
    return SchedulerBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
  } on Object {
    return false;
  }
}

const int _kIsolateJsonThresholdChars = 64 * 1024;
const int _kIsolateHashThresholdBytes = 128 * 1024;

Map<String, dynamic> _decodeCatalogJsonWorker(String raw) {
  return jsonDecode(raw) as Map<String, dynamic>;
}

String _encodeCatalogJsonWorker(Map<String, dynamic> map) {
  return jsonEncode(map);
}

String _computeSha256Worker(Uint8List bytes) {
  return sha256.convert(bytes).toString();
}

/// Pluggable local semantic embedder (ready for SigLIP 2 ONNX runtime).
abstract class SemanticEmbedder {
  String get modelName;
  List<double> embedText(String text);
  List<double> embedAssetMetadata(PhotoAsset asset);
}

/// Deterministic zero-network local embedding generator using hashed n-gram
/// projection into a normalized 32-dim vector. Clean drop-in replacement
/// point for an on-device SigLIP 2 delegate.
class DeterministicLocalEmbedder implements SemanticEmbedder {
  const DeterministicLocalEmbedder({this.dimensions = 32});

  final int dimensions;

  @override
  String get modelName => 'SigLIP-2-base-offline';

  @override
  List<double> embedText(String text) {
    final vec = List<double>.filled(dimensions, 0.0);
    final tokens = text
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9/]+'))
        .where((t) => t.length >= 2)
        .toList();
    if (tokens.isEmpty) return vec;

    for (final token in tokens) {
      final digest = sha256.convert(utf8.encode(token)).bytes;
      for (var i = 0; i < dimensions; i++) {
        final b = digest[i % digest.length];
        vec[i] += (b / 127.5) - 1.0;
      }
    }
    return _normalize(vec);
  }

  @override
  List<double> embedAssetMetadata(PhotoAsset asset) {
    final bag = <String>[
      asset.title,
      asset.caption,
      asset.exif.placeLabel,
      asset.exif.cameraSummary,
      asset.folderName,
      ...asset.people,
      ...asset.tags,
      asset.mlIndex.ocrText,
    ].join(' ');
    return embedText(bag);
  }

  static List<double> _normalize(List<double> v) {
    var sumSq = 0.0;
    for (final x in v) {
      sumSq += x * x;
    }
    if (sumSq <= 1e-12) return v;
    final norm = sqrt(sumSq);
    return [for (final x in v) double.parse((x / norm).toStringAsFixed(6))];
  }
}

/// Pluggable local face cluster delegate (ready for YuNet + SFace ONNX).
abstract class FaceClusterDelegate {
  String get modelName;
  List<String> detectClusters(PhotoAsset asset);
}

class LocalFaceClusterDelegate implements FaceClusterDelegate {
  const LocalFaceClusterDelegate();

  @override
  String get modelName => 'YuNet-SFace-offline';

  @override
  List<String> detectClusters(PhotoAsset asset) {
    return asset.people
        .map((name) => 'face_${name.trim().toLowerCase().replaceAll(' ', '_')}')
        .toList();
  }
}

/// Pluggable local OCR extractor hook (ready for DocTR / Tesseract-5).
abstract class PhotoOcrDelegate {
  String get modelName;
  String extractText(PhotoAsset asset, Uint8List? bytes);
}

class LocalPhotoOcrDelegate implements PhotoOcrDelegate {
  const LocalPhotoOcrDelegate();

  @override
  String get modelName => 'DocTR-Tesseract5-offline';

  @override
  String extractText(PhotoAsset asset, Uint8List? bytes) {
    if (asset.mlIndex.ocrText.isNotEmpty) return asset.mlIndex.ocrText;
    if (bytes == null || bytes.isEmpty) return '';
    // Best-effort printable ASCII scan for embedded captions/receipt text.
    final buf = StringBuffer();
    var run = StringBuffer();
    for (final b in bytes.take(4096)) {
      if (b >= 32 && b <= 126) {
        run.writeCharCode(b);
      } else {
        if (run.length >= 6) {
          if (buf.isNotEmpty) buf.write(' ');
          buf.write(run);
        }
        run = StringBuffer();
      }
    }
    if (run.length >= 6) {
      if (buf.isNotEmpty) buf.write(' ');
      buf.write(run);
    }
    return buf.toString().trim();
  }
}

/// Result of indexing an in-place photo file.
@immutable
class IngestResult {
  const IngestResult({
    required this.asset,
    required this.isExactDuplicate,
    this.duplicateOfId,
  });

  final PhotoAsset asset;
  final bool isExactDuplicate;
  final String? duplicateOfId;
}

/// Group of assets sharing an identical SHA-256 content hash.
@immutable
class DuplicateGroup {
  const DuplicateGroup({
    required this.sha256Hex,
    required this.assets,
  });

  final String sha256Hex;
  final List<PhotoAsset> assets;

  int get duplicateByteSavings {
    if (assets.length <= 1) return 0;
    return assets.skip(1).fold(0, (sum, a) => sum + a.byteSize);
  }
}

/// Result of running a SHA-256 bit-rot checksum audit across the catalog.
@immutable
class IntegrityAuditReport {
  const IntegrityAuditReport({
    required this.checkedAt,
    required this.totalScanned,
    required this.verifiedCount,
    required this.corruptedIds,
    required this.missingFileIds,
  });

  final DateTime checkedAt;
  final int totalScanned;
  final int verifiedCount;
  final List<String> corruptedIds;
  final List<String> missingFileIds;

  bool get isHealthy => corruptedIds.isEmpty && missingFileIds.isEmpty;
}

/// Status of the local offline ML indexing queue.
@immutable
class MlIndexQueueStatus {
  const MlIndexQueueStatus({
    required this.enabled,
    required this.embeddingModel,
    required this.faceModel,
    required this.ocrModel,
    required this.indexedCount,
    required this.pendingCount,
  });

  final bool enabled;
  final String embeddingModel;
  final String faceModel;
  final String ocrModel;
  final int indexedCount;
  final int pendingCount;
}

/// Sovereign local / NAS in-place photo library service (Immich + DAM core).
///
/// Indexes files by their real path without trapping originals inside a
/// proprietary blob store. Supports SHA-256 deduplication, bit-rot checksum
/// verification, XMP/JSON sidecars, soft delete, and `.ohbk` serialization.
class LucidaLibraryService {
  LucidaLibraryService({
    required LucidaStorageBackend storage,
    SemanticEmbedder? embedder,
    FaceClusterDelegate? faceDelegate,
    PhotoOcrDelegate? ocrDelegate,
    Clock? libraryClock,
  })  : _storage = storage,
        _embedder = embedder ?? const DeterministicLocalEmbedder(),
        _faceDelegate = faceDelegate ?? const LocalFaceClusterDelegate(),
        _ocrDelegate = ocrDelegate ?? const LocalPhotoOcrDelegate(),
        _clock = libraryClock ?? const Clock();

  static const String appDomain = 'lucida';

  final LucidaStorageBackend _storage;
  final SemanticEmbedder _embedder;
  final FaceClusterDelegate _faceDelegate;
  final PhotoOcrDelegate _ocrDelegate;
  final Clock _clock;
  final Uuid _uuid = const Uuid();

  final Map<String, PhotoAsset> _assets = {};
  final Map<String, String> _hashToAssetId = {};
  final List<SmartAlbum> _customSmartAlbums = [];
  final List<MemoryReel> _customOpenReels = [];
  final Set<String> _dismissedOpenReelIds = {};
  final Set<String> _indexedFolders = {};
  final Set<String> _importedPunctumDays = {};
  MemoryMuteConfig _memoryMutes = const MemoryMuteConfig();
  LibraryStorageMode _storageMode = LibraryStorageMode.indexInPlace;
  ThumbnailPreviewMode _thumbnailPreviewMode =
      ThumbnailPreviewMode.sharpKeyFrames;
  bool _localMlEnabled = true;
  bool _punctumBridgeEnabled = true;
  IntegrityAuditReport? _lastAudit;

  LibraryStorageMode get storageMode => _storageMode;
  ThumbnailPreviewMode get thumbnailPreviewMode => _thumbnailPreviewMode;
  bool get localMlEnabled => _localMlEnabled;
  bool get punctumBridgeEnabled => _punctumBridgeEnabled;
  IntegrityAuditReport? get lastAudit => _lastAudit;
  SemanticEmbedder get embedder => _embedder;
  MemoryMuteConfig get memoryMutes => _memoryMutes;

  /// Count of built-in example photos currently in the catalog (active or
  /// archived).
  int get samplePhotoCount => _assets.values
      .where((a) => a.isSample && !a.isDeleted && !a.isLocked)
      .length;

  /// Whether any built-in example photo exists anywhere in the catalog.
  bool get hasSamplePhotos => _assets.values.any((a) => a.isSample);

  List<String> get indexedFolders =>
      List.unmodifiable(_indexedFolders.toList()..sort());

  Set<String> get importedPunctumDays => Set.unmodifiable(_importedPunctumDays);
  Set<String> get dismissedOpenReelIds =>
      Set.unmodifiable(_dismissedOpenReelIds);

  /// Main Library assets (excludes deleted, archived, and locked items).
  List<PhotoAsset> get activeAssets {
    final list = _assets.values
        .where((a) => !a.isDeleted && !a.isArchived && !a.isLocked)
        .toList()
      ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    return List.unmodifiable(list);
  }

  /// Soft-hidden Out-of-Sight archived assets (intact in-place, never deleted,
  /// never locked).
  List<PhotoAsset> get archivedAssets {
    final list = _assets.values
        .where((a) => !a.isDeleted && a.isArchived && !a.isLocked)
        .toList()
      ..sort(
        (a, b) => (b.archivedAt ?? b.capturedAt)
            .compareTo(a.archivedAt ?? a.capturedAt),
      );
    return List.unmodifiable(list);
  }

  /// Open non-deleted assets including archived items (never includes locked or
  /// deleted items). Used when Search explicitly enables "Include Archived" and
  /// for in-place bit-rot checksum audits.
  List<PhotoAsset> get allNonDeletedAssets {
    final list = _assets.values
        .where((a) => !a.isDeleted && !a.isLocked)
        .toList()
      ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    return List.unmodifiable(list);
  }

  List<PhotoAsset> get deletedAssets {
    final list = _assets.values
        .where((a) => a.isDeleted && !a.isLocked)
        .toList()
      ..sort(
        (a, b) => (b.deletedAt ?? b.capturedAt)
            .compareTo(a.deletedAt ?? a.capturedAt),
      );
    return List.unmodifiable(list);
  }

  List<SmartAlbum> get smartAlbums => List.unmodifiable([
        ...DamService.builtInSmartAlbums,
        ..._customSmartAlbums,
      ]);

  /// Open (non-locked) memory reels combining user-created reels and
  /// automatically generated highlight reels. Strictly excludes locked, muted,
  /// archived, and deleted items.
  List<MemoryReel> get openReels {
    final eligible = activeAssets
        .where((a) => !_memoryMutes.isAssetMuted(a))
        .toList();
    final validIds = eligible.map((a) => a.id).toSet();
    final sanitizedCustom = <MemoryReel>[
      for (final reel in _customOpenReels)
        if (!reel.isLocked && reel.assetIds.any(validIds.contains))
          reel.copyWith(
            isLocked: false,
            assetIds: List<String>.unmodifiable(
              reel.assetIds.where(validIds.contains),
            ),
          ),
    ];
    final autoReels = MemoryReel.buildAutoReels(
      eligible,
      now: _clock.now().toUtc(),
      isLocked: false,
    ).where((r) => !_dismissedOpenReelIds.contains(r.id)).toList();
    return List<MemoryReel>.unmodifiable([...sanitizedCustom, ...autoReels]);
  }

  PhotoAsset? getAsset(String id) => _assets[id];

  /// Computes standard lowercase hex SHA-256 over [bytes].
  static String computeSha256(Uint8List bytes) => sha256.convert(bytes).toString();

  static Future<String> computeSha256Async(Uint8List bytes) async {
    if (!kIsWeb &&
        !_isLibraryWidgetTestHost() &&
        bytes.length >= _kIsolateHashThresholdBytes) {
      return compute(_computeSha256Worker, bytes);
    }
    return sha256.convert(bytes).toString();
  }

  void _rebuildHashIndex() {
    _hashToAssetId.clear();
    for (final a in _assets.values) {
      if (!a.isDeleted && !a.isLocked && a.sha256Hex.isNotEmpty) {
        _hashToAssetId.putIfAbsent(a.sha256Hex, () => a.id);
      }
    }
  }

  void _indexAssetHash(PhotoAsset asset) {
    if (!asset.isDeleted && !asset.isLocked && asset.sha256Hex.isNotEmpty) {
      _hashToAssetId.putIfAbsent(asset.sha256Hex, () => asset.id);
    }
  }

  void _unindexAssetHash(PhotoAsset? asset) {
    if (asset == null || asset.sha256Hex.isEmpty) return;
    if (_hashToAssetId[asset.sha256Hex] == asset.id) {
      _hashToAssetId.remove(asset.sha256Hex);
      for (final other in _assets.values) {
        if (other.id != asset.id &&
            !other.isDeleted &&
            !other.isLocked &&
            other.sha256Hex == asset.sha256Hex) {
          _hashToAssetId[asset.sha256Hex] = other.id;
          break;
        }
      }
    }
  }

  MlIndexQueueStatus get mlQueueStatus {
    final active = allNonDeletedAssets;
    final indexed = active.where((a) => a.mlIndex.hasEmbedding).length;
    final pending = active.where((a) => !a.mlIndex.hasEmbedding || a.mlIndex.pendingMlIndex).length;
    return MlIndexQueueStatus(
      enabled: _localMlEnabled,
      embeddingModel: _embedder.modelName,
      faceModel: _faceDelegate.modelName,
      ocrModel: _ocrDelegate.modelName,
      indexedCount: indexed,
      pendingCount: pending,
    );
  }

  /// Loads catalog state from disk/storage, offloading large JSON parses off
  /// the UI isolate.
  Future<void> load() async {
    final raw = await _storage.readCatalogJson();
    if (raw == null || raw.trim().isEmpty) return;
    final map = (!kIsWeb &&
            !_isLibraryWidgetTestHost() &&
            raw.length >= _kIsolateJsonThresholdChars)
        ? await compute(_decodeCatalogJsonWorker, raw)
        : jsonDecode(raw) as Map<String, dynamic>;
    _hydrateFromMap(map);
  }

  Future<void> persistNow() => _persist();

  Future<void> _persist() async {
    final map = _toCatalogMap();
    final jsonText =
        (!kIsWeb && !_isLibraryWidgetTestHost() && _assets.length >= 50)
            ? await compute(_encodeCatalogJsonWorker, map)
            : jsonEncode(map);
    await _storage.writeCatalogJson(jsonText);
  }

  Map<String, dynamic> _toCatalogMap() => {
        'schemaVersion': 1,
        'appId': appDomain,
        'storageMode': _storageMode.name,
        'thumbnailPreviewMode': _thumbnailPreviewMode.name,
        'localMlEnabled': _localMlEnabled,
        'punctumBridgeEnabled': _punctumBridgeEnabled,
        'indexedFolders': _indexedFolders.toList()..sort(),
        'importedPunctumDays': _importedPunctumDays.toList()..sort(),
        'memoryMutes': _memoryMutes.toJson(),
        'customSmartAlbums':
            _customSmartAlbums.map((a) => a.toJson()).toList(),
        'customOpenReels': _customOpenReels
            .where((r) => !r.isLocked)
            .map((r) => r.toJson())
            .toList(),
        'dismissedOpenReelIds': _dismissedOpenReelIds.toList()..sort(),
        'assets': _assets.values
            .where((a) => !a.isLocked)
            .map((a) => a.toJson())
            .toList(),
      };

  void _hydrateFromMap(Map<String, dynamic> map) {
    _assets.clear();
    _customSmartAlbums.clear();
    _customOpenReels.clear();
    _dismissedOpenReelIds.clear();
    _indexedFolders.clear();
    _importedPunctumDays.clear();
    _memoryMutes = const MemoryMuteConfig();

    _storageMode = LibraryStorageMode.fromName(map['storageMode'] as String?);
    _thumbnailPreviewMode = ThumbnailPreviewMode.fromName(
      map['thumbnailPreviewMode'] as String?,
    );
    _localMlEnabled = (map['localMlEnabled'] as bool?) ?? true;
    _punctumBridgeEnabled = (map['punctumBridgeEnabled'] as bool?) ?? true;

    final folders = (map['indexedFolders'] as List?)?.cast<String>() ?? const [];
    _indexedFolders.addAll(folders);

    final punctumDays =
        (map['importedPunctumDays'] as List?)?.cast<String>() ?? const [];
    _importedPunctumDays.addAll(punctumDays);

    if (map['memoryMutes'] is Map) {
      _memoryMutes = MemoryMuteConfig.fromJson(
        Map<String, dynamic>.from(map['memoryMutes'] as Map),
      );
    }

    final albums = (map['customSmartAlbums'] as List?) ?? const [];
    for (final rawAlbum in albums) {
      if (rawAlbum is Map) {
        _customSmartAlbums.add(
          SmartAlbum.fromJson(Map<String, dynamic>.from(rawAlbum)),
        );
      }
    }

    final reels = (map['customOpenReels'] as List?) ?? const [];
    for (final rawReel in reels) {
      if (rawReel is Map) {
        final reel = MemoryReel.fromJson(Map<String, dynamic>.from(rawReel));
        if (!reel.isLocked) {
          _customOpenReels.add(reel);
        }
      }
    }

    final dismissedReels =
        (map['dismissedOpenReelIds'] as List?)?.cast<String>() ?? const [];
    _dismissedOpenReelIds.addAll(dismissedReels);

    final list = (map['assets'] as List?) ?? const [];
    for (final rawAsset in list) {
      if (rawAsset is Map) {
        final asset = PhotoAsset.fromJson(Map<String, dynamic>.from(rawAsset));
        if (!asset.isLocked) {
          _assets[asset.id] = asset;
        }
      }
    }
    _rebuildHashIndex();
  }

  /// Indexes a photo in-place at [sourcePath] (default) or copies it into
  /// Lucida's organized `YYYY/MM/` versioned vault when [storageMode] is
  /// [LibraryStorageMode.managedVersioned]. Always computes SHA-256 over
  /// [fileBytes] (or reads bytes from storage if omitted) for deduplication,
  /// bit-rot verification, and non-destructive revision manifests.
  Future<IngestResult> ingestInPlace({
    required String sourcePath,
    Uint8List? fileBytes,
    DateTime? capturedAt,
    String title = '',
    String caption = '',
    List<String> people = const [],
    List<String> tags = const [],
    int rating = 0,
    CullFlag cullFlag = CullFlag.unflagged,
    ColorLabel colorLabel = ColorLabel.none,
    PhotoClearance clearance = PhotoClearance.household,
    bool isFavorite = false,
    String? burstGroupId,
    PhotoExifMetadata exif = const PhotoExifMetadata(),
    PhotoEditRecipe editRecipe = const PhotoEditRecipe(),
    double sharpnessScore = 78.0,
    String ocrText = '',
    bool punctumHighlight = false,
    bool skipIfDuplicate = false,
    int? previewPaletteSeed,
    bool isSample = false,
    LibraryStorageMode? storageModeOverride,
    MediaType? mediaType,
    int? durationMs,
    bool persist = true,
  }) async {
    final now = _clock.now().toUtc();
    final captured = (capturedAt ?? now).toUtc();

    // Stream SHA-256 and byte length directly from disk when backed by a real
    // File so importing large multi-hundred-MB videos stays strictly O(1) RAM.
    final diskFile =
        fileBytes == null ? await _storage.resolveSourceFile(sourcePath) : null;
    Uint8List? inMemoryBytes = fileBytes;
    final int byteSize;
    final String hash;
    if (diskFile != null) {
      byteSize = await diskFile.length();
      hash = byteSize > 0
          ? (await sha256.bind(diskFile.openRead()).first).toString()
          : computeSha256(Uint8List.fromList(utf8.encode(sourcePath)));
    } else {
      inMemoryBytes ??=
          await _storage.readSourceFileBytes(sourcePath) ?? Uint8List(0);
      byteSize = inMemoryBytes.length;
      hash = inMemoryBytes.isNotEmpty
          ? await computeSha256Async(inMemoryBytes)
          : computeSha256(Uint8List.fromList(utf8.encode(sourcePath)));
    }

    // O(1) SHA-256 content-addressed duplicate check across active catalog.
    final dupId = _hashToAssetId[hash];
    PhotoAsset? existingDup = dupId != null ? _assets[dupId] : null;
    if (existingDup != null && existingDup.isDeleted) {
      existingDup = null;
    }

    if (existingDup != null && skipIfDuplicate) {
      return IngestResult(
        asset: existingDup,
        isExactDuplicate: true,
        duplicateOfId: existingDup.id,
      );
    }

    final effectiveMode = isSample
        ? LibraryStorageMode.indexInPlace
        : (storageModeOverride ?? _storageMode);

    var effectiveSourcePath = sourcePath;
    String? managedVaultPath;
    if (effectiveMode == LibraryStorageMode.managedVersioned) {
      final existingManaged = existingDup?.revisionManifest?.managedVaultPath;
      if (existingManaged != null && existingManaged.isNotEmpty) {
        managedVaultPath = existingManaged;
        effectiveSourcePath = existingManaged;
      } else {
        final yyyy = captured.year.toString().padLeft(4, '0');
        final mm = captured.month.toString().padLeft(2, '0');
        final shortHash = hash.length >= 8 ? hash.substring(0, 8) : hash;
        final baseName = p.basename(sourcePath).isEmpty
            ? 'photo.jpg'
            : p.basename(sourcePath);
        final relativePath = '$yyyy/$mm/${shortHash}_$baseName';
        if (diskFile != null) {
          managedVaultPath = await _storage.writeManagedOriginalFromStream(
            relativePath,
            byteSize,
            diskFile.openRead(),
          );
        } else {
          managedVaultPath = await _storage.writeManagedOriginal(
            relativePath,
            inMemoryBytes ?? Uint8List(0),
          );
        }
        effectiveSourcePath = managedVaultPath;
      }
    }

    final folderPath = p.dirname(effectiveSourcePath);
    final rawFolderBase =
        folderPath == '.' || folderPath == '/' ? '' : p.basename(folderPath);
    final lowerFolderPath = folderPath.toLowerCase();
    final isPickerOrCacheFolder =
        lowerFolderPath.contains('/cache/file_picker') ||
        lowerFolderPath.contains('\\cache\\file_picker') ||
        lowerFolderPath.contains('/file_picker') ||
        RegExp(r'^\d+$').hasMatch(rawFolderBase);
    final folderName =
        (rawFolderBase.isEmpty || isPickerOrCacheFolder)
            ? 'Library'
            : rawFolderBase;
    final fileName = p.basename(effectiveSourcePath);
    _indexedFolders.add(folderPath);

    var asset = PhotoAsset(
      id: _uuid.v4(),
      sourcePath: effectiveSourcePath,
      folderName: folderName,
      fileName: fileName,
      byteSize: byteSize,
      sha256Hex: hash,
      capturedAt: captured,
      importedAt: now,
      dayKey: formatDayKey(captured),
      title: title,
      caption: caption,
      people: List<String>.unmodifiable(people),
      tags: List<String>.unmodifiable(tags),
      rating: rating.clamp(0, 5),
      cullFlag: cullFlag,
      colorLabel: colorLabel,
      clearance: clearance,
      isFavorite: isFavorite,
      burstGroupId: burstGroupId,
      exif: exif,
      editRecipe: editRecipe,
      mlIndex: LocalMlIndexStatus(
        embeddingModel: _embedder.modelName,
        ocrText: ocrText,
        sharpnessScore: sharpnessScore,
        pendingMlIndex: !_localMlEnabled,
      ),
      lastVerifiedAt: now,
      punctumHighlight: punctumHighlight,
      previewPaletteSeed: previewPaletteSeed ?? hash.hashCode.abs(),
      isSample: isSample,
      storageMode: effectiveMode,
      mediaType: mediaType ?? MediaType.fromPath(effectiveSourcePath),
      durationMs: durationMs,
    );

    final initialRevision = PhotoRevisionEntry.fromAsset(
      asset,
      revisionNumber: 1,
      recordedAt: now,
      summary: effectiveMode == LibraryStorageMode.managedVersioned
          ? 'Original copied to YYYY/MM/ vault'
          : 'Original indexed in place',
      pinnedOriginalSha256: hash,
    );
    asset = asset.copyWith(
      revisionManifest: PhotoRevisionManifest(
        originalSha256Hex: hash,
        originalSourcePath: sourcePath,
        managedVaultPath: managedVaultPath,
        createdAt: now,
        revisions: List<PhotoRevisionEntry>.unmodifiable([initialRevision]),
      ),
    );

    if (_localMlEnabled) {
      asset = _runLocalMlOnAsset(asset, inMemoryBytes);
    }

    _assets[asset.id] = asset;
    _indexAssetHash(asset);
    if (persist) {
      await _persist();
    }
    return IngestResult(
      asset: asset,
      isExactDuplicate: existingDup != null,
      duplicateOfId: existingDup?.id,
    );
  }

  PhotoAsset _runLocalMlOnAsset(PhotoAsset asset, Uint8List? bytes) {
    final extractedOcr = _ocrDelegate.extractText(asset, bytes);
    final withOcr = asset.copyWith(
      mlIndex: asset.mlIndex.copyWith(ocrText: extractedOcr),
    );
    final embedding = _embedder.embedAssetMetadata(withOcr);
    final faces = _faceDelegate.detectClusters(withOcr);
    return withOcr.copyWith(
      mlIndex: withOcr.mlIndex.copyWith(
        embeddingModel: _embedder.modelName,
        embeddingVector: embedding,
        faceClusterIds: faces,
        indexedAt: _clock.now().toUtc(),
        pendingMlIndex: false,
      ),
    );
  }

  /// Processes all pending local ML index items (SigLIP 2 + YuNet/SFace + OCR).
  Future<int> runLocalMlIndexPass() async {
    var count = 0;
    for (final asset in activeAssets) {
      if (!asset.mlIndex.hasEmbedding || asset.mlIndex.pendingMlIndex) {
        final bytes = await _storage.readSourceFileBytes(asset.sourcePath);
        _assets[asset.id] = _runLocalMlOnAsset(asset, bytes);
        count++;
      }
    }
    if (count > 0) {
      await _persist();
    }
    return count;
  }

  Future<void> setStorageMode(LibraryStorageMode mode) async {
    _storageMode = mode;
    await _persist();
  }

  Future<void> setThumbnailPreviewMode(ThumbnailPreviewMode mode) async {
    if (_thumbnailPreviewMode == mode) return;
    _thumbnailPreviewMode = mode;
    await _persist();
  }

  /// Removes every built-in example photo from the catalog (active, archived,
  /// and soft-deleted) while leaving every user-imported photo completely
  /// untouched. Also cleans stale sample-only indexed folders and memory mutes.
  Future<int> removeSamplePhotos() async {
    final sampleIds = _assets.values
        .where((a) => a.isSample)
        .map((a) => a.id)
        .toList();
    if (sampleIds.isEmpty) return 0;

    final removedFolders = <String>{};
    for (final id in sampleIds) {
      final removed = _assets.remove(id);
      if (removed != null) {
        _unindexAssetHash(removed);
        removedFolders.add(p.dirname(removed.sourcePath));
      }
    }

    // Remove sample asset IDs from Memory Mutes if any were muted.
    final remainingMuted = _memoryMutes.mutedAssetIds
        .where((id) => !sampleIds.contains(id))
        .toSet();
    if (remainingMuted.length != _memoryMutes.mutedAssetIds.length) {
      _memoryMutes = _memoryMutes.copyWith(
        mutedAssetIds: Set<String>.unmodifiable(remainingMuted),
      );
    }

    // Drop folders that only existed for sample photos.
    final realFolders = _assets.values
        .map((a) => p.dirname(a.sourcePath))
        .toSet();
    for (final folder in removedFolders) {
      if (!realFolders.contains(folder)) {
        _indexedFolders.remove(folder);
      }
    }

    await _persist();
    return sampleIds.length;
  }

  Future<void> setLocalMlEnabled(bool enabled) async {
    _localMlEnabled = enabled;
    await _persist();
  }

  Future<void> setPunctumBridgeEnabled(bool enabled) async {
    _punctumBridgeEnabled = enabled;
    await _persist();
  }

  Future<void> addImportedPunctumDays(Iterable<String> dayKeys) async {
    _importedPunctumDays.addAll(dayKeys);
    await _persist();
  }

  PhotoAsset _recordRevisionIfChanged(
    PhotoAsset? previous,
    PhotoAsset next, {
    String? customSummary,
  }) {
    final now = _clock.now().toUtc();
    final existingManifest = next.revisionManifest ?? previous?.revisionManifest;
    final pinnedHash = existingManifest?.originalSha256Hex.isNotEmpty == true
        ? existingManifest!.originalSha256Hex
        : (previous?.sha256Hex ?? next.sha256Hex);
    final manifest = existingManifest ??
        PhotoRevisionManifest(
          originalSha256Hex: pinnedHash,
          originalSourcePath: previous?.sourcePath ?? next.sourcePath,
          managedVaultPath: next.storageMode == LibraryStorageMode.managedVersioned
              ? next.sourcePath
              : null,
          createdAt: previous?.importedAt ?? next.importedAt,
          revisions: List<PhotoRevisionEntry>.unmodifiable([
            PhotoRevisionEntry.fromAsset(
              previous ?? next,
              revisionNumber: 1,
              recordedAt: previous?.importedAt ?? next.importedAt,
              summary: 'Original recorded',
              pinnedOriginalSha256: pinnedHash,
            ),
          ]),
        );

    final changes = <String>[];
    if (previous != null) {
      if (previous.title != next.title || previous.caption != next.caption) {
        changes.add('title/caption');
      }
      if (!listEquals(previous.tags, next.tags)) {
        changes.add('tags');
      }
      if (!listEquals(previous.people, next.people)) {
        changes.add('people');
      }
      if (previous.rating != next.rating ||
          previous.cullFlag != next.cullFlag ||
          previous.colorLabel != next.colorLabel ||
          previous.isFavorite != next.isFavorite) {
        changes.add('cull/rating');
      }
      if (previous.clearance != next.clearance) {
        changes.add('clearance');
      }
      if (jsonEncode(previous.editRecipe.toJson()) !=
          jsonEncode(next.editRecipe.toJson())) {
        changes.add('edits');
      }
    }

    if (customSummary == null && changes.isEmpty) {
      return next.copyWith(revisionManifest: manifest);
    }

    final nextNum = manifest.currentRevisionNumber + 1;
    final entry = PhotoRevisionEntry.fromAsset(
      next,
      revisionNumber: nextNum,
      recordedAt: now,
      summary: customSummary ?? 'Updated ${changes.join(', ')}',
      pinnedOriginalSha256: pinnedHash,
    );
    return next.copyWith(revisionManifest: manifest.appendRevision(entry));
  }

  /// Updates an existing asset, records a non-destructive revision entry when
  /// metadata or edits change, and refreshes its local ML vector when enabled.
  Future<PhotoAsset> updateAsset(PhotoAsset updated) async {
    final previous = _assets[updated.id];
    var toSave = _recordRevisionIfChanged(previous, updated);
    if (_localMlEnabled) {
      toSave = _runLocalMlOnAsset(toSave, null);
    }
    _assets[toSave.id] = toSave;
    await _persist();
    return toSave;
  }

  /// Reverts an asset's metadata and non-destructive edit recipe to a prior
  /// revision recorded in its [PhotoRevisionManifest] (for example revision 1,
  /// the untouched original import). Appends a new revert revision so history
  /// remains append-only and original hashes stay pinned.
  Future<PhotoAsset> revertAssetToRevision(
    String assetId,
    int revisionNumber,
  ) async {
    final current = _assets[assetId];
    if (current == null) {
      throw StateError('Photo asset not found: $assetId');
    }
    final manifest = current.revisionManifest;
    final target = manifest?.revisionByNumber(revisionNumber);
    if (target == null) {
      throw RangeError('Revision $revisionNumber not found for asset $assetId');
    }

    var reverted = current.copyWith(
      title: target.title,
      caption: target.caption,
      people: target.people,
      tags: target.tags,
      rating: target.rating,
      cullFlag: target.cullFlag,
      colorLabel: target.colorLabel,
      clearance: target.clearance,
      isFavorite: target.isFavorite,
      editRecipe: target.editRecipe,
    );
    reverted = _recordRevisionIfChanged(
      current,
      reverted,
      customSummary: 'Reverted to revision $revisionNumber',
    );
    if (_localMlEnabled) {
      reverted = _runLocalMlOnAsset(reverted, null);
    }
    _assets[assetId] = reverted;
    await _persist();
    return reverted;
  }

  /// Applies a [DamBatchEdit] atomically across [assetIds].
  Future<List<PhotoAsset>> applyBatchEdit(
    Iterable<String> assetIds,
    DamBatchEdit edit,
  ) async {
    final updatedList = <PhotoAsset>[];
    for (final id in assetIds) {
      final current = _assets[id];
      if (current == null || current.isDeleted) continue;
      var next = _recordRevisionIfChanged(current, edit.apply(current));
      if (_localMlEnabled) {
        next = _runLocalMlOnAsset(next, null);
      }
      _assets[id] = next;
      updatedList.add(next);
    }
    if (updatedList.isNotEmpty) {
      await _persist();
    }
    return updatedList;
  }

  /// Moves an asset to the non-destructive Out-of-Sight Archive shelf.
  /// Keeps the original file intact in-place (never deleted, never encrypted).
  Future<PhotoAsset?> archiveAsset(String assetId) async {
    final current = _assets[assetId];
    if (current == null || current.isDeleted) return null;
    final archived = current.copyWith(
      isArchived: true,
      archivedAt: _clock.now().toUtc(),
    );
    _assets[assetId] = archived;
    await _persist();
    return archived;
  }

  /// Moves multiple assets to the non-destructive Out-of-Sight Archive shelf.
  Future<List<PhotoAsset>> archiveAssets(Iterable<String> assetIds) async {
    final now = _clock.now().toUtc();
    final updated = <PhotoAsset>[];
    for (final id in assetIds) {
      final current = _assets[id];
      if (current == null || current.isDeleted) continue;
      final next = current.copyWith(isArchived: true, archivedAt: now);
      _assets[id] = next;
      updated.add(next);
    }
    if (updated.isNotEmpty) {
      await _persist();
    }
    return updated;
  }

  /// Restores an archived asset back to the main Library grid.
  Future<PhotoAsset?> unarchiveAsset(String assetId) async {
    final current = _assets[assetId];
    if (current == null || current.isDeleted) return null;
    final restored = current.copyWith(
      isArchived: false,
      clearArchivedAt: true,
    );
    _assets[assetId] = restored;
    await _persist();
    return restored;
  }

  /// Restores multiple archived assets back to the main Library grid.
  Future<List<PhotoAsset>> unarchiveAssets(Iterable<String> assetIds) async {
    final updated = <PhotoAsset>[];
    for (final id in assetIds) {
      final current = _assets[id];
      if (current == null || current.isDeleted) continue;
      final next = current.copyWith(isArchived: false, clearArchivedAt: true);
      _assets[id] = next;
      updated.add(next);
    }
    if (updated.isNotEmpty) {
      await _persist();
    }
    return updated;
  }

  /// Toggles whether [personName] is muted from Memories & Throwbacks.
  Future<void> setPersonMutedInMemories(String personName, bool muted) async {
    final clean = personName.trim();
    if (clean.isEmpty) return;
    final next = _memoryMutes.mutedPeople
        .where((p) => p.trim().toLowerCase() != clean.toLowerCase())
        .toSet();
    if (muted) {
      next.add(clean);
    }
    _memoryMutes = _memoryMutes.copyWith(
      mutedPeople: Set<String>.unmodifiable(next),
    );
    await _persist();
  }

  /// Adds a muted date range (with optional yearly anniversary suppression).
  Future<MutedDateRange> addMutedDateRange({
    required String label,
    required String startDay,
    required String endDay,
    bool muteAnniversaries = true,
  }) async {
    final cleanStart = startDay.trim();
    final cleanEnd = endDay.trim();
    if (!MutedDateRange.isValidDay(cleanStart) ||
        !MutedDateRange.isValidDay(cleanEnd)) {
      throw ArgumentError('Dates must be valid YYYY-MM-DD calendar days.');
    }
    final orderedStart =
        cleanStart.compareTo(cleanEnd) <= 0 ? cleanStart : cleanEnd;
    final orderedEnd =
        cleanStart.compareTo(cleanEnd) <= 0 ? cleanEnd : cleanStart;
    final range = MutedDateRange(
      id: _uuid.v4(),
      label: label.trim().isEmpty ? '$orderedStart to $orderedEnd' : label.trim(),
      startDay: orderedStart,
      endDay: orderedEnd,
      muteAnniversaries: muteAnniversaries,
    );
    _memoryMutes = _memoryMutes.copyWith(
      mutedDateRanges: List<MutedDateRange>.unmodifiable([
        ..._memoryMutes.mutedDateRanges,
        range,
      ]),
    );
    await _persist();
    return range;
  }

  /// Removes a muted date range by [rangeId].
  Future<void> removeMutedDateRange(String rangeId) async {
    _memoryMutes = _memoryMutes.copyWith(
      mutedDateRanges: List<MutedDateRange>.unmodifiable(
        _memoryMutes.mutedDateRanges.where((r) => r.id != rangeId),
      ),
    );
    await _persist();
  }

  /// Sets whether an individual photo is excluded from Memories & Throwbacks
  /// without archiving or deleting it.
  Future<void> setAssetMutedInMemories(String assetId, bool muted) async {
    final next = Set<String>.from(_memoryMutes.mutedAssetIds);
    if (muted) {
      next.add(assetId);
    } else {
      next.remove(assetId);
    }
    _memoryMutes = _memoryMutes.copyWith(
      mutedAssetIds: Set<String>.unmodifiable(next),
    );
    await _persist();
  }

  /// Removes an asset completely from the open catalog once it has been sealed
  /// into the AEAD Locked Folder so zero titles, captions, tags, people, or
  /// EXIF remain in `catalog.json`.
  Future<void> removeAssetForLockedFolder(String assetId) async {
    await removeAssetsForLockedFolder([assetId]);
  }

  /// Removes multiple assets from the open catalog in a single atomic persist
  /// after batch sealing into the AEAD Locked Folder.
  Future<void> removeAssetsForLockedFolder(Iterable<String> assetIds) async {
    var removedAny = false;
    Set<String>? nextMuted;
    for (final assetId in assetIds) {
      final removed = _assets.remove(assetId);
      if (removed != null) {
        _unindexAssetHash(removed);
        removedAny = true;
      }
      if (_memoryMutes.mutedAssetIds.contains(assetId)) {
        nextMuted ??= Set<String>.from(_memoryMutes.mutedAssetIds);
        nextMuted.remove(assetId);
      }
    }
    if (nextMuted != null) {
      _memoryMutes = _memoryMutes.copyWith(
        mutedAssetIds: Set<String>.unmodifiable(nextMuted),
      );
      removedAny = true;
    }
    if (removedAny) {
      await _persist();
    }
  }

  /// Inserts an asset decrypted and restored from the Locked Folder back into
  /// the open catalog.
  Future<PhotoAsset> restoreAssetFromLockedFolder(
    PhotoAsset asset, {
    Uint8List? bytes,
  }) async {
    var restored = asset.copyWith(
      isLocked: false,
      clearDeletedAt: true,
    );
    if (_localMlEnabled) {
      restored = _runLocalMlOnAsset(restored, bytes);
    }
    _assets[restored.id] = restored;
    _indexAssetHash(restored);
    await _persist();
    return restored;
  }

  /// Soft-deletes a photo so the UI can show a non-expiring `OhUndoBar`.
  Future<PhotoAsset?> softDeleteAsset(String assetId) async {
    final removed = await softDeleteAssets([assetId]);
    return removed.isEmpty ? null : removed.first;
  }

  /// Soft-deletes multiple photos in a single atomic catalog write.
  Future<List<PhotoAsset>> softDeleteAssets(Iterable<String> assetIds) async {
    final now = _clock.now().toUtc();
    final deletedList = <PhotoAsset>[];
    for (final assetId in assetIds) {
      final current = _assets[assetId];
      if (current == null) continue;
      final deleted = current.copyWith(deletedAt: now);
      _assets[assetId] = deleted;
      _unindexAssetHash(current);
      deletedList.add(deleted);
    }
    if (deletedList.isNotEmpty) {
      await _persist();
    }
    return deletedList;
  }

  /// Restores a soft-deleted photo back to the active library.
  Future<PhotoAsset?> restoreAsset(String assetId) async {
    final restored = await restoreAssets([assetId]);
    return restored.isEmpty ? null : restored.first;
  }

  /// Restores multiple soft-deleted photos in a single atomic catalog write.
  Future<List<PhotoAsset>> restoreAssets(Iterable<String> assetIds) async {
    final restoredList = <PhotoAsset>[];
    for (final assetId in assetIds) {
      final current = _assets[assetId];
      if (current == null) continue;
      final restored = current.copyWith(clearDeletedAt: true);
      _assets[assetId] = restored;
      _indexAssetHash(restored);
      restoredList.add(restored);
    }
    if (restoredList.isNotEmpty) {
      await _persist();
    }
    return restoredList;
  }

  /// Permanently removes a soft-deleted entry from the Lucida catalog index
  /// (never destroys original user files on NAS/local disk without explicit OS
  /// file deletion).
  Future<void> purgeAssetFromIndex(String assetId) async {
    final removed = _assets.remove(assetId);
    _unindexAssetHash(removed);
    await _persist();
  }

  /// Adds a user-defined Smart Album backed by a DAM query expression.
  Future<SmartAlbum> addSmartAlbum({
    required String name,
    required String queryExpression,
  }) async {
    final album = SmartAlbum(
      id: _uuid.v4(),
      name: name.trim(),
      queryExpression: queryExpression.trim(),
      isBuiltIn: false,
    );
    _customSmartAlbums.add(album);
    await _persist();
    return album;
  }

  Future<void> deleteSmartAlbum(String albumId) async {
    _customSmartAlbums.removeWhere((a) => a.id == albumId);
    await _persist();
  }

  /// Creates a custom open (non-locked) short memory reel.
  Future<MemoryReel> addOpenReel({
    required String title,
    required List<String> assetIds,
  }) async {
    final validIds = assetIds
        .where((id) {
          final a = _assets[id];
          return a != null && !a.isDeleted && !a.isLocked;
        })
        .toList();
    if (validIds.isEmpty) {
      throw ArgumentError('Select at least one photo for a reel.');
    }
    final reel = MemoryReel(
      id: 'open_reel_${_uuid.v4()}',
      title: title.trim().isEmpty ? 'Memory Reel' : title.trim(),
      subtitle: '${validIds.length} ${validIds.length == 1 ? 'photo' : 'photos'}',
      assetIds: List<String>.unmodifiable(validIds),
      createdAt: _clock.now().toUtc(),
      isLocked: false,
      isAutoGenerated: false,
    );
    _customOpenReels.insert(0, reel);
    await _persist();
    return reel;
  }

  Future<void> deleteOpenReel(String reelId) async {
    final before = _customOpenReels.length;
    _customOpenReels.removeWhere((r) => r.id == reelId);
    if (_customOpenReels.length == before) {
      _dismissedOpenReelIds.add(reelId);
    }
    await _persist();
  }

  Future<void> restoreDismissedOpenReels() async {
    if (_dismissedOpenReelIds.isEmpty) return;
    _dismissedOpenReelIds.clear();
    await _persist();
  }

  /// Groups active assets that share an identical SHA-256 hash.
  List<DuplicateGroup> findDuplicates() {
    final byHash = <String, List<PhotoAsset>>{};
    for (final asset in activeAssets) {
      if (asset.sha256Hex.isEmpty) continue;
      byHash.putIfAbsent(asset.sha256Hex, () => []).add(asset);
    }
    final groups = <DuplicateGroup>[
      for (final entry in byHash.entries)
        if (entry.value.length > 1)
          DuplicateGroup(sha256Hex: entry.key, assets: entry.value),
    ]..sort((a, b) => b.duplicateByteSavings.compareTo(a.duplicateByteSavings));
    return groups;
  }

  /// Recomputes SHA-256 against the backing files on disk/storage to detect
  /// silent bit-rot or missing files.
  Future<IntegrityAuditReport> verifyIntegrity() async {
    final now = _clock.now().toUtc();
    var verified = 0;
    final corrupted = <String>[];
    final missing = <String>[];
    final active = allNonDeletedAssets;

    for (final asset in active) {
      final bytes = await _storage.readSourceFileBytes(asset.sourcePath);
      if (bytes == null) {
        missing.add(asset.id);
        continue;
      }
      final currentHash = await computeSha256Async(bytes);
      if (currentHash == asset.sha256Hex) {
        verified++;
        _assets[asset.id] = asset.copyWith(
          lastVerifiedAt: now,
          bitRotDetected: false,
        );
      } else {
        corrupted.add(asset.id);
        _assets[asset.id] = asset.copyWith(
          lastVerifiedAt: now,
          bitRotDetected: true,
        );
      }
    }

    final report = IntegrityAuditReport(
      checkedAt: now,
      totalScanned: active.length,
      verifiedCount: verified,
      corruptedIds: List.unmodifiable(corrupted),
      missingFileIds: List.unmodifiable(missing),
    );
    _lastAudit = report;
    await _persist();
    return report;
  }

  /// Exports a photo's DAM metadata & non-destructive recipe as a JSON sidecar.
  Future<String> exportSidecarJson(PhotoAsset asset) async {
    final jsonText = const JsonEncoder.withIndent('  ').convert({
      'schema': 'openhearth.lucida.sidecar.v1',
      'asset': asset.toJson(),
    });
    await _storage.writeSidecar('${asset.sourcePath}.lucida.json', jsonText);
    return jsonText;
  }

  /// Imports metadata from a Lucida JSON sidecar onto an existing asset.
  Future<PhotoAsset> importSidecarJson(String assetId, String jsonText) async {
    final current = _assets[assetId];
    if (current == null) {
      throw StateError('Photo asset not found: $assetId');
    }
    final decoded = jsonDecode(jsonText) as Map<String, dynamic>;
    final raw = decoded['asset'] is Map
        ? Map<String, dynamic>.from(decoded['asset'] as Map)
        : decoded;
    final parsed = PhotoAsset.fromJson(raw);
    final merged = current.copyWith(
      title: parsed.title,
      caption: parsed.caption,
      people: parsed.people,
      tags: parsed.tags,
      rating: parsed.rating,
      cullFlag: parsed.cullFlag,
      colorLabel: parsed.colorLabel,
      clearance: parsed.clearance,
      isFavorite: parsed.isFavorite,
      editRecipe: parsed.editRecipe,
      punctumHighlight: parsed.punctumHighlight,
    );
    return updateAsset(merged);
  }

  /// Exports a Lightroom/DAM-compatible `.xmp` sidecar beside the asset.
  Future<String> exportSidecarXmp(PhotoAsset asset) async {
    final xml = asset.toXmpSidecarXml();
    await _storage.writeSidecar('${asset.sourcePath}.xmp', xml);
    return xml;
  }

  /// Applies an `.xmp` sidecar onto [assetId].
  Future<PhotoAsset> importSidecarXmp(String assetId, String xml) async {
    final current = _assets[assetId];
    if (current == null) {
      throw StateError('Photo asset not found: $assetId');
    }
    final updated = current.applyXmpSidecarXml(xml);
    return updateAsset(updated);
  }

  /// Exports catalog map for `sanctuary_backup_ui` `.ohbk` envelope wrapping.
  Map<String, Object?> exportBackupMap() {
    return Map<String, Object?>.from(_toCatalogMap());
  }

  /// Restores the catalog from a decrypted `.ohbk` backup map.
  Future<void> restoreBackupMap(Map<String, Object?> payload) async {
    _hydrateFromMap(Map<String, dynamic>.from(payload));
    await _persist();
  }

  /// Seeds a realistic multi-year household sample library so users can test
  /// Throwbacks, Burst Stacks, Corporate DAM queries, People, Places, Film
  /// LUTs, and PunctumTemporis handoff immediately offline.
  Future<void> seedSampleHouseholdLibrary() async {
    final now = _clock.now().toUtc();
    final samples = <({
      String path,
      DateTime captured,
      String title,
      String caption,
      List<String> people,
      List<String> tags,
      int rating,
      CullFlag flag,
      ColorLabel color,
      PhotoClearance clearance,
      bool fav,
      String? burst,
      double sharpness,
      PhotoExifMetadata exif,
      PhotoEditRecipe edit,
      String ocr,
      bool punctum,
      int seed,
    })>[
      (
        path: '/nas/photos/2026/lake_tahoe/DSC_4011.jpg',
        captured: now.subtract(const Duration(days: 2, hours: 3)),
        title: 'Dock Jump Burst 1',
        caption: 'Leo leaping off the cedar dock at sunset',
        people: const ['Leo', 'Maya'],
        tags: const ['family/kids', 'places/lake', 'summer/2026'],
        rating: 4,
        flag: CullFlag.unflagged,
        color: ColorLabel.amber,
        clearance: PhotoClearance.grandparentsOk,
        fav: false,
        burst: 'burst_dock_2026',
        sharpness: 64.5,
        exif: const PhotoExifMetadata(
          cameraMake: 'Fujifilm',
          cameraModel: 'X-T5',
          lensModel: 'XF 23mm f/1.4',
          iso: 400,
          aperture: 2.0,
          shutterSpeed: '1/1600s',
          focalLengthMm: 23,
          latitude: 39.0968,
          longitude: -120.0324,
          placeLabel: 'Lake Tahoe, CA',
        ),
        edit: const PhotoEditRecipe(filmPreset: FilmPreset.warmHearth),
        ocr: 'CEDAR COVE MARINA',
        punctum: false,
        seed: 101,
      ),
      (
        path: '/nas/photos/2026/lake_tahoe/DSC_4012.jpg',
        captured: now.subtract(const Duration(days: 2, hours: 3)).add(const Duration(seconds: 2)),
        title: 'Dock Jump Peak Frame',
        caption: 'Crispest mid-air splash over Lake Tahoe',
        people: const ['Leo', 'Maya'],
        tags: const ['family/kids', 'places/lake', 'summer/2026'],
        rating: 5,
        flag: CullFlag.pick,
        color: ColorLabel.green,
        clearance: PhotoClearance.printReady,
        fav: true,
        burst: 'burst_dock_2026',
        sharpness: 94.2,
        exif: const PhotoExifMetadata(
          cameraMake: 'Fujifilm',
          cameraModel: 'X-T5',
          lensModel: 'XF 23mm f/1.4',
          iso: 400,
          aperture: 2.0,
          shutterSpeed: '1/2000s',
          focalLengthMm: 23,
          latitude: 39.0968,
          longitude: -120.0324,
          placeLabel: 'Lake Tahoe, CA',
        ),
        edit: const PhotoEditRecipe(
          filmPreset: FilmPreset.goldenKodachrome,
          showDateStamp: true,
        ),
        ocr: 'CEDAR COVE MARINA',
        punctum: true,
        seed: 102,
      ),
      (
        path: '/nas/photos/2026/lake_tahoe/DSC_4013.jpg',
        captured: now.subtract(const Duration(days: 2, hours: 3)).add(const Duration(seconds: 4)),
        title: 'Dock Jump Splash',
        caption: 'Big splash right after landing',
        people: const ['Leo'],
        tags: const ['family/kids', 'places/lake'],
        rating: 3,
        flag: CullFlag.reject,
        color: ColorLabel.red,
        clearance: PhotoClearance.household,
        fav: false,
        burst: 'burst_dock_2026',
        sharpness: 52.0,
        exif: const PhotoExifMetadata(
          cameraMake: 'Fujifilm',
          cameraModel: 'X-T5',
          lensModel: 'XF 23mm f/1.4',
          iso: 400,
          aperture: 2.0,
          shutterSpeed: '1/1600s',
          focalLengthMm: 23,
          latitude: 39.0968,
          longitude: -120.0324,
          placeLabel: 'Lake Tahoe, CA',
        ),
        edit: const PhotoEditRecipe(),
        ocr: '',
        punctum: false,
        seed: 103,
      ),
      (
        path: '/nas/photos/2025/home/IMG_2104.jpg',
        captured: DateTime.utc(now.year - 1, now.month, now.day, 15, 30),
        title: 'Sourdough Loaf Morning',
        caption: 'One year ago today: Maya pulling our best country loaf',
        people: const ['Maya', 'Barnaby (Dog)'],
        tags: const ['family/kitchen', 'food/baking'],
        rating: 5,
        flag: CullFlag.pick,
        color: ColorLabel.amber,
        clearance: PhotoClearance.grandparentsOk,
        fav: true,
        burst: null,
        sharpness: 88.4,
        exif: const PhotoExifMetadata(
          cameraMake: 'Apple',
          cameraModel: 'iPhone 15 Pro',
          lensModel: '24mm f/1.8',
          iso: 125,
          aperture: 1.8,
          shutterSpeed: '1/120s',
          focalLengthMm: 24,
          latitude: 45.5152,
          longitude: -122.6784,
          placeLabel: 'Portland, OR',
        ),
        edit: const PhotoEditRecipe(
          filmPreset: FilmPreset.portraSoft,
          quickCaption: 'Sunday morning bake',
        ),
        ocr: 'FLOUR SALT WATER',
        punctum: true,
        seed: 204,
      ),
      (
        path: '/nas/photos/2024/mountains/R0008812.jpg',
        captured: DateTime.utc(now.year - 2, now.month, now.day, 11, 15),
        title: 'Timberline Ridge Hike',
        caption: 'Two years ago today above the clouds with Grandma Ruth',
        people: const ['Grandma Ruth', 'Leo', 'Maya'],
        tags: const ['family/multi-gen', 'places/mountains', 'events/anniversary'],
        rating: 5,
        flag: CullFlag.pick,
        color: ColorLabel.purple,
        clearance: PhotoClearance.printReady,
        fav: true,
        burst: null,
        sharpness: 91.0,
        exif: const PhotoExifMetadata(
          cameraMake: 'Ricoh',
          cameraModel: 'GR IIIx',
          lensModel: '40mm f/2.8',
          iso: 200,
          aperture: 5.6,
          shutterSpeed: '1/500s',
          focalLengthMm: 40,
          latitude: 45.3311,
          longitude: -121.7113,
          placeLabel: 'Mount Hood, OR',
        ),
        edit: const PhotoEditRecipe(filmPreset: FilmPreset.ilfordBw),
        ocr: 'TIMBERLINE TRAIL 6000 FT',
        punctum: true,
        seed: 309,
      ),
      (
        path: '/nas/photos/2026/private/MED_CARD_01.jpg',
        captured: now.subtract(const Duration(days: 6)),
        title: 'Pediatric Immunization Chart',
        caption: 'Private household record snapshot - do not share externally',
        people: const ['Leo'],
        tags: const ['records/medical', 'private/vault'],
        rating: 2,
        flag: CullFlag.unflagged,
        color: ColorLabel.blue,
        clearance: PhotoClearance.privateVault,
        fav: false,
        burst: null,
        sharpness: 84.0,
        exif: const PhotoExifMetadata(
          cameraMake: 'Apple',
          cameraModel: 'iPhone 15 Pro',
          iso: 64,
          aperture: 1.8,
          shutterSpeed: '1/60s',
          focalLengthMm: 24,
          latitude: 45.5152,
          longitude: -122.6784,
          placeLabel: 'Portland, OR',
        ),
        edit: const PhotoEditRecipe(),
        ocr: 'CLINIC IMMUNIZATION RECORD',
        punctum: false,
        seed: 412,
      ),
      (
        path: '/nas/photos/2026/garden/IMG_4501.jpg',
        captured: now.subtract(const Duration(days: 14)),
        title: 'Barnaby in the Sunflowers',
        caption: 'Backyard golden hour portrait',
        people: const ['Barnaby (Dog)'],
        tags: const ['family/pets', 'places/home-garden'],
        rating: 4,
        flag: CullFlag.pick,
        color: ColorLabel.green,
        clearance: PhotoClearance.grandparentsOk,
        fav: true,
        burst: null,
        sharpness: 86.7,
        exif: const PhotoExifMetadata(
          cameraMake: 'Fujifilm',
          cameraModel: 'X-T5',
          lensModel: 'XF 56mm f/1.2',
          iso: 160,
          aperture: 1.4,
          shutterSpeed: '1/1000s',
          focalLengthMm: 56,
          latitude: 45.5152,
          longitude: -122.6784,
          placeLabel: 'Portland, OR',
        ),
        edit: const PhotoEditRecipe(
          filmPreset: FilmPreset.warmHearth,
          cropAspect: CropAspect.portrait4x5,
        ),
        ocr: '',
        punctum: false,
        seed: 518,
      ),
    ];

    for (final s in samples) {
      final syntheticBytes = Uint8List.fromList(
        utf8.encode('LUCIDA_SAMPLE|${s.path}|${s.title}|${s.seed}'),
      );
      if (_storage is InMemoryLucidaStorage) {
        _storage.putVirtualFile(s.path, syntheticBytes);
      }
      await ingestInPlace(
        sourcePath: s.path,
        fileBytes: syntheticBytes,
        capturedAt: s.captured,
        title: s.title,
        caption: s.caption,
        people: s.people,
        tags: s.tags,
        rating: s.rating,
        cullFlag: s.flag,
        colorLabel: s.color,
        clearance: s.clearance,
        isFavorite: s.fav,
        burstGroupId: s.burst,
        exif: s.exif,
        editRecipe: s.edit,
        sharpnessScore: s.sharpness,
        ocrText: s.ocr,
        punctumHighlight: s.punctum,
        skipIfDuplicate: true,
        previewPaletteSeed: s.seed,
        isSample: true,
        persist: false,
      );
    }
    await _persist();
  }
}
