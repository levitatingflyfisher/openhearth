import 'package:flutter/foundation.dart';

/// Rights and household clearance level for a photo asset (Corporate DAM).
enum PhotoClearance {
  privateVault(
    'Private',
    'Local household vault only. Requires explicit override before sharing.',
  ),
  household(
    'Household',
    'Safe for immediate family members and local household devices.',
  ),
  grandparentsOk(
    'Grandparents OK',
    'Cleared for extended family sharing and family albums.',
  ),
  printReady(
    'Print Ready',
    'Curated, color-checked, and cleared for physical prints or yearbooks.',
  );

  const PhotoClearance(this.label, this.description);

  final String label;
  final String description;

  bool get requiresShareConfirmation => this == PhotoClearance.privateVault;

  static PhotoClearance fromName(String? raw) {
    return PhotoClearance.values.firstWhere(
      (c) => c.name == raw,
      orElse: () => PhotoClearance.household,
    );
  }
}

/// Lightroom / Corporate DAM culling flag.
enum CullFlag {
  unflagged('Unflagged'),
  pick('Pick'),
  reject('Reject');

  const CullFlag(this.label);

  final String label;

  static CullFlag fromName(String? raw) {
    return CullFlag.values.firstWhere(
      (f) => f.name == raw,
      orElse: () => CullFlag.unflagged,
    );
  }
}

/// Corporate DAM color label for grouping shoots, milestones, or review states.
enum ColorLabel {
  none('None'),
  red('Red'),
  amber('Amber'),
  green('Green'),
  blue('Blue'),
  purple('Purple');

  const ColorLabel(this.label);

  final String label;

  static ColorLabel fromName(String? raw) {
    return ColorLabel.values.firstWhere(
      (c) => c.name == raw,
      orElse: () => ColorLabel.none,
    );
  }
}

/// Non-destructive film-grade color LUT presets (Apple Photos + Instagram).
enum FilmPreset {
  natural('Natural', 'Unaltered camera color profile.'),
  warmHearth('Warm Hearth', 'Soft amber highlights and rich shadow warmth.'),
  portraSoft('Portra Soft', 'Gentle skin tones with lifted shadows.'),
  ilfordBw('Ilford B&W', 'Crisp monochrome silver-halide contrast.'),
  goldenKodachrome('Golden Kodachrome', 'Punchy golden mids and deep blues.');

  const FilmPreset(this.label, this.summary);

  final String label;
  final String summary;

  /// Base 4x5 color filter matrix for live non-destructive preview.
  List<double> get baseMatrix {
    switch (this) {
      case FilmPreset.natural:
        return const [
          1.0, 0.0, 0.0, 0.0, 0.0,
          0.0, 1.0, 0.0, 0.0, 0.0,
          0.0, 0.0, 1.0, 0.0, 0.0,
          0.0, 0.0, 0.0, 1.0, 0.0,
        ];
      case FilmPreset.warmHearth:
        return const [
          1.12, 0.04, 0.0, 0.0, 8.0,
          0.02, 1.03, 0.0, 0.0, 4.0,
          0.0, 0.0, 0.90, 0.0, -4.0,
          0.0, 0.0, 0.0, 1.0, 0.0,
        ];
      case FilmPreset.portraSoft:
        return const [
          1.06, 0.03, 0.01, 0.0, 10.0,
          0.02, 1.04, 0.02, 0.0, 8.0,
          0.01, 0.02, 0.96, 0.0, 6.0,
          0.0, 0.0, 0.0, 1.0, 0.0,
        ];
      case FilmPreset.ilfordBw:
        return const [
          0.34, 0.58, 0.14, 0.0, -8.0,
          0.34, 0.58, 0.14, 0.0, -8.0,
          0.34, 0.58, 0.14, 0.0, -8.0,
          0.0, 0.0, 0.0, 1.0, 0.0,
        ];
      case FilmPreset.goldenKodachrome:
        return const [
          1.18, 0.05, -0.03, 0.0, 6.0,
          0.03, 1.07, -0.02, 0.0, 2.0,
          -0.04, 0.02, 1.08, 0.0, -6.0,
          0.0, 0.0, 0.0, 1.0, 0.0,
        ];
    }
  }

  static FilmPreset fromName(String? raw) {
    return FilmPreset.values.firstWhere(
      (p) => p.name == raw,
      orElse: () => FilmPreset.natural,
    );
  }
}

/// Non-destructive crop aspect ratios (Apple Photos + Instagram).
enum CropAspect {
  original('Original', null),
  square1x1('1:1', 1.0),
  portrait4x5('4:5', 0.8),
  landscape16x9('16:9', 16 / 9);

  const CropAspect(this.label, this.ratio);

  final String label;
  final double? ratio;

  static CropAspect fromName(String? raw) {
    return CropAspect.values.firstWhere(
      (a) => a.name == raw,
      orElse: () => CropAspect.original,
    );
  }
}

/// EXIF / IPTC / XMP camera and location metadata attached to an asset.
@immutable
class PhotoExifMetadata {
  const PhotoExifMetadata({
    this.cameraMake = '',
    this.cameraModel = '',
    this.lensModel = '',
    this.iso,
    this.aperture,
    this.shutterSpeed = '',
    this.focalLengthMm,
    this.latitude,
    this.longitude,
    this.placeLabel = '',
    this.width = 4032,
    this.height = 3024,
    this.colorProfile = 'Display P3',
  });

  final String cameraMake;
  final String cameraModel;
  final String lensModel;
  final int? iso;
  final double? aperture;
  final String shutterSpeed;
  final double? focalLengthMm;
  final double? latitude;
  final double? longitude;
  final String placeLabel;
  final int width;
  final int height;
  final String colorProfile;

  bool get hasGps => latitude != null && longitude != null;

  String get cameraSummary {
    final parts = [cameraMake, cameraModel]
        .where((s) => s.trim().isNotEmpty)
        .toList();
    return parts.isEmpty ? 'Unknown camera' : parts.join(' ');
  }

  String get exposureSummary {
    final parts = <String>[];
    if (focalLengthMm != null) {
      parts.add('${focalLengthMm!.toStringAsFixed(0)}mm');
    }
    if (aperture != null) {
      parts.add('f/${aperture!.toStringAsFixed(1)}');
    }
    if (shutterSpeed.isNotEmpty) {
      parts.add(shutterSpeed);
    }
    if (iso != null) {
      parts.add('ISO $iso');
    }
    return parts.isEmpty ? 'No exposure telemetry' : parts.join(' | ');
  }

  /// Returns a privacy-sanitized copy with GPS coordinates and camera EXIF
  /// telemetry stripped prior to sharing.
  PhotoExifMetadata strippedForShare() {
    return PhotoExifMetadata(
      width: width,
      height: height,
      colorProfile: 'sRGB',
    );
  }

  PhotoExifMetadata copyWith({
    String? cameraMake,
    String? cameraModel,
    String? lensModel,
    int? iso,
    double? aperture,
    String? shutterSpeed,
    double? focalLengthMm,
    double? latitude,
    double? longitude,
    bool clearGps = false,
    String? placeLabel,
    int? width,
    int? height,
    String? colorProfile,
  }) {
    return PhotoExifMetadata(
      cameraMake: cameraMake ?? this.cameraMake,
      cameraModel: cameraModel ?? this.cameraModel,
      lensModel: lensModel ?? this.lensModel,
      iso: iso ?? this.iso,
      aperture: aperture ?? this.aperture,
      shutterSpeed: shutterSpeed ?? this.shutterSpeed,
      focalLengthMm: focalLengthMm ?? this.focalLengthMm,
      latitude: clearGps ? null : (latitude ?? this.latitude),
      longitude: clearGps ? null : (longitude ?? this.longitude),
      placeLabel: placeLabel ?? this.placeLabel,
      width: width ?? this.width,
      height: height ?? this.height,
      colorProfile: colorProfile ?? this.colorProfile,
    );
  }

  Map<String, dynamic> toJson() => {
        'cameraMake': cameraMake,
        'cameraModel': cameraModel,
        'lensModel': lensModel,
        'iso': iso,
        'aperture': aperture,
        'shutterSpeed': shutterSpeed,
        'focalLengthMm': focalLengthMm,
        'latitude': latitude,
        'longitude': longitude,
        'placeLabel': placeLabel,
        'width': width,
        'height': height,
        'colorProfile': colorProfile,
      };

  factory PhotoExifMetadata.fromJson(Map<String, dynamic> json) {
    return PhotoExifMetadata(
      cameraMake: (json['cameraMake'] as String?) ?? '',
      cameraModel: (json['cameraModel'] as String?) ?? '',
      lensModel: (json['lensModel'] as String?) ?? '',
      iso: (json['iso'] as num?)?.toInt(),
      aperture: (json['aperture'] as num?)?.toDouble(),
      shutterSpeed: (json['shutterSpeed'] as String?) ?? '',
      focalLengthMm: (json['focalLengthMm'] as num?)?.toDouble(),
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      placeLabel: (json['placeLabel'] as String?) ?? '',
      width: (json['width'] as num?)?.toInt() ?? 4032,
      height: (json['height'] as num?)?.toInt() ?? 3024,
      colorProfile: (json['colorProfile'] as String?) ?? 'Display P3',
    );
  }
}

/// Non-destructive edit recipe stored in index and XMP sidecar. Originals on
/// disk are never overwritten.
@immutable
class PhotoEditRecipe {
  const PhotoEditRecipe({
    this.filmPreset = FilmPreset.natural,
    this.cropAspect = CropAspect.original,
    this.quarterTurns = 0,
    this.exposure = 0.0,
    this.warmth = 0.0,
    this.contrast = 0.0,
    this.quickCaption = '',
    this.showDateStamp = false,
  });

  final FilmPreset filmPreset;
  final CropAspect cropAspect;
  final int quarterTurns;
  final double exposure; // -1.0 .. 1.0
  final double warmth; // -1.0 .. 1.0
  final double contrast; // -1.0 .. 1.0
  final String quickCaption;
  final bool showDateStamp;

  bool get isDefault =>
      filmPreset == FilmPreset.natural &&
      cropAspect == CropAspect.original &&
      (quarterTurns % 4) == 0 &&
      exposure.abs() < 0.001 &&
      warmth.abs() < 0.001 &&
      contrast.abs() < 0.001 &&
      quickCaption.isEmpty &&
      !showDateStamp;

  /// True only when a non-identity color matrix pass is required. Skipping
  /// [ColorFiltered] on unedited tiles avoids an offscreen saveLayer per tile.
  bool get hasColorAdjustments =>
      filmPreset != FilmPreset.natural ||
      exposure.abs() >= 0.001 ||
      warmth.abs() >= 0.001 ||
      contrast.abs() >= 0.001;

  /// Composes the selected film LUT with exposure, contrast, and warmth into a
  /// single 4x5 Flutter [ColorFilter.matrix].
  List<double> toColorMatrix() {
    final base = List<double>.from(filmPreset.baseMatrix);
    final cScale = 1.0 + (contrast.clamp(-1.0, 1.0) * 0.45);
    final cOffset = 128.0 * (1.0 - cScale);
    final expOffset = exposure.clamp(-1.0, 1.0) * 48.0;
    final warmShift = warmth.clamp(-1.0, 1.0) * 20.0;

    // Scale RGB channels by contrast and add exposure + warmth bias.
    for (var row = 0; row < 3; row++) {
      final rowStart = row * 5;
      base[rowStart] *= cScale;
      base[rowStart + 1] *= cScale;
      base[rowStart + 2] *= cScale;
      final channelWarm = row == 0
          ? warmShift
          : (row == 2 ? -warmShift : warmShift * 0.25);
      base[rowStart + 4] += cOffset + expOffset + channelWarm;
    }
    return base;
  }

  PhotoEditRecipe copyWith({
    FilmPreset? filmPreset,
    CropAspect? cropAspect,
    int? quarterTurns,
    double? exposure,
    double? warmth,
    double? contrast,
    String? quickCaption,
    bool? showDateStamp,
  }) {
    return PhotoEditRecipe(
      filmPreset: filmPreset ?? this.filmPreset,
      cropAspect: cropAspect ?? this.cropAspect,
      quarterTurns: quarterTurns ?? this.quarterTurns,
      exposure: exposure ?? this.exposure,
      warmth: warmth ?? this.warmth,
      contrast: contrast ?? this.contrast,
      quickCaption: quickCaption ?? this.quickCaption,
      showDateStamp: showDateStamp ?? this.showDateStamp,
    );
  }

  Map<String, dynamic> toJson() => {
        'filmPreset': filmPreset.name,
        'cropAspect': cropAspect.name,
        'quarterTurns': quarterTurns % 4,
        'exposure': exposure,
        'warmth': warmth,
        'contrast': contrast,
        'quickCaption': quickCaption,
        'showDateStamp': showDateStamp,
      };

  factory PhotoEditRecipe.fromJson(Map<String, dynamic> json) {
    return PhotoEditRecipe(
      filmPreset: FilmPreset.fromName(json['filmPreset'] as String?),
      cropAspect: CropAspect.fromName(json['cropAspect'] as String?),
      quarterTurns: ((json['quarterTurns'] as num?)?.toInt() ?? 0) % 4,
      exposure: (json['exposure'] as num?)?.toDouble() ?? 0.0,
      warmth: (json['warmth'] as num?)?.toDouble() ?? 0.0,
      contrast: (json['contrast'] as num?)?.toDouble() ?? 0.0,
      quickCaption: (json['quickCaption'] as String?) ?? '',
      showDateStamp: (json['showDateStamp'] as bool?) ?? false,
    );
  }
}

/// Local-only ML indexing status (pluggable SigLIP 2 + YuNet/SFace + OCR hooks).
@immutable
class LocalMlIndexStatus {
  const LocalMlIndexStatus({
    this.embeddingModel = 'SigLIP-2-base-offline',
    this.embeddingVector = const [],
    this.faceClusterIds = const [],
    this.ocrText = '',
    this.sharpnessScore = 75.0,
    this.indexedAt,
    this.pendingMlIndex = false,
  });

  final String embeddingModel;
  final List<double> embeddingVector;
  final List<String> faceClusterIds;
  final String ocrText;
  final double sharpnessScore;
  final DateTime? indexedAt;
  final bool pendingMlIndex;

  bool get hasEmbedding => embeddingVector.isNotEmpty;

  LocalMlIndexStatus copyWith({
    String? embeddingModel,
    List<double>? embeddingVector,
    List<String>? faceClusterIds,
    String? ocrText,
    double? sharpnessScore,
    DateTime? indexedAt,
    bool? pendingMlIndex,
  }) {
    return LocalMlIndexStatus(
      embeddingModel: embeddingModel ?? this.embeddingModel,
      embeddingVector: embeddingVector ?? this.embeddingVector,
      faceClusterIds: faceClusterIds ?? this.faceClusterIds,
      ocrText: ocrText ?? this.ocrText,
      sharpnessScore: sharpnessScore ?? this.sharpnessScore,
      indexedAt: indexedAt ?? this.indexedAt,
      pendingMlIndex: pendingMlIndex ?? this.pendingMlIndex,
    );
  }

  Map<String, dynamic> toJson() => {
        'embeddingModel': embeddingModel,
        'embeddingVector': embeddingVector,
        'faceClusterIds': faceClusterIds,
        'ocrText': ocrText,
        'sharpnessScore': sharpnessScore,
        'indexedAt': indexedAt?.toUtc().toIso8601String(),
        'pendingMlIndex': pendingMlIndex,
      };

  factory LocalMlIndexStatus.fromJson(Map<String, dynamic> json) {
    return LocalMlIndexStatus(
      embeddingModel:
          (json['embeddingModel'] as String?) ?? 'SigLIP-2-base-offline',
      embeddingVector: (json['embeddingVector'] as List?)
              ?.map((v) => (v as num).toDouble())
              .toList() ??
          const [],
      faceClusterIds:
          (json['faceClusterIds'] as List?)?.cast<String>() ?? const [],
      ocrText: (json['ocrText'] as String?) ?? '',
      sharpnessScore: (json['sharpnessScore'] as num?)?.toDouble() ?? 75.0,
      indexedAt: json['indexedAt'] != null
          ? DateTime.parse(json['indexedAt'] as String).toUtc()
          : null,
      pendingMlIndex: (json['pendingMlIndex'] as bool?) ?? false,
    );
  }
}

/// Media kind stored in the vault (photo or local video clip).
enum MediaType {
  photo('Photo'),
  video('Video');

  const MediaType(this.label);

  final String label;

  static const Set<String> videoExtensions = {
    '.mp4',
    '.mov',
    '.m4v',
    '.webm',
  };

  static MediaType fromName(String? raw) {
    return MediaType.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => MediaType.photo,
    );
  }

  static MediaType fromPath(String path) {
    final lower = path.toLowerCase();
    for (final ext in videoExtensions) {
      if (lower.endsWith(ext)) return MediaType.video;
    }
    return MediaType.photo;
  }
}

/// How Lucida handles original photo files during import.
enum LibraryStorageMode {
  indexInPlace(
    'Keep in place',
    'Keep in place',
    'Originals stay untouched in device folders.',
  ),
  managedVersioned(
    'Organize copies',
    'Organize copies',
    'Copies to YYYY/MM/ with dedup & versions.',
  );

  const LibraryStorageMode(this.label, this.shortBadge, this.description);

  final String label;
  final String shortBadge;
  final String description;

  static LibraryStorageMode fromName(String? raw) {
    return LibraryStorageMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => LibraryStorageMode.indexInPlace,
    );
  }
}

/// Controls how photo and video preview thumbnails render inside grids and
/// lists before an item is opened full-screen.
enum ThumbnailPreviewMode {
  sharpKeyFrames(
    'Sharp key frames',
    'Show crisp photo and video key-frame thumbnails in grids.',
  ),
  blurredPreviews(
    'Blurred previews',
    'Show soft-blurred privacy previews in grids until opened.',
  );

  const ThumbnailPreviewMode(this.label, this.description);

  final String label;
  final String description;

  static ThumbnailPreviewMode fromName(String? raw) {
    return ThumbnailPreviewMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => ThumbnailPreviewMode.sharpKeyFrames,
    );
  }
}

/// Snapshot of non-destructive metadata and edits at a single point in a
/// photo's revision history. Revision 1 always records the untouched original.
@immutable
class PhotoRevisionEntry {
  const PhotoRevisionEntry({
    required this.revisionNumber,
    required this.recordedAt,
    required this.summary,
    required this.originalSha256Hex,
    this.title = '',
    this.caption = '',
    this.people = const [],
    this.tags = const [],
    this.rating = 0,
    this.cullFlag = CullFlag.unflagged,
    this.colorLabel = ColorLabel.none,
    this.clearance = PhotoClearance.household,
    this.isFavorite = false,
    this.editRecipe = const PhotoEditRecipe(),
  });

  final int revisionNumber;
  final DateTime recordedAt;
  final String summary;
  final String originalSha256Hex;
  final String title;
  final String caption;
  final List<String> people;
  final List<String> tags;
  final int rating;
  final CullFlag cullFlag;
  final ColorLabel colorLabel;
  final PhotoClearance clearance;
  final bool isFavorite;
  final PhotoEditRecipe editRecipe;

  factory PhotoRevisionEntry.fromAsset(
    PhotoAsset asset, {
    required int revisionNumber,
    required DateTime recordedAt,
    required String summary,
    String? pinnedOriginalSha256,
  }) {
    return PhotoRevisionEntry(
      revisionNumber: revisionNumber,
      recordedAt: recordedAt.toUtc(),
      summary: summary,
      originalSha256Hex: pinnedOriginalSha256 ?? asset.sha256Hex,
      title: asset.title,
      caption: asset.caption,
      people: List<String>.unmodifiable(asset.people),
      tags: List<String>.unmodifiable(asset.tags),
      rating: asset.rating,
      cullFlag: asset.cullFlag,
      colorLabel: asset.colorLabel,
      clearance: asset.clearance,
      isFavorite: asset.isFavorite,
      editRecipe: asset.editRecipe,
    );
  }

  Map<String, dynamic> toJson() => {
        'revisionNumber': revisionNumber,
        'recordedAt': recordedAt.toUtc().toIso8601String(),
        'summary': summary,
        'originalSha256Hex': originalSha256Hex,
        'title': title,
        'caption': caption,
        'people': people,
        'tags': tags,
        'rating': rating,
        'cullFlag': cullFlag.name,
        'colorLabel': colorLabel.name,
        'clearance': clearance.name,
        'isFavorite': isFavorite,
        'editRecipe': editRecipe.toJson(),
      };

  factory PhotoRevisionEntry.fromJson(Map<String, dynamic> json) {
    return PhotoRevisionEntry(
      revisionNumber: (json['revisionNumber'] as num?)?.toInt() ?? 1,
      recordedAt: json['recordedAt'] != null
          ? DateTime.parse(json['recordedAt'] as String).toUtc()
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      summary: (json['summary'] as String?) ?? 'Revision recorded',
      originalSha256Hex: (json['originalSha256Hex'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      caption: (json['caption'] as String?) ?? '',
      people: (json['people'] as List?)?.cast<String>() ?? const [],
      tags: (json['tags'] as List?)?.cast<String>() ?? const [],
      rating: ((json['rating'] as num?)?.toInt() ?? 0).clamp(0, 5),
      cullFlag: CullFlag.fromName(json['cullFlag'] as String?),
      colorLabel: ColorLabel.fromName(json['colorLabel'] as String?),
      clearance: PhotoClearance.fromName(json['clearance'] as String?),
      isFavorite: (json['isFavorite'] as bool?) ?? false,
      editRecipe: json['editRecipe'] is Map
          ? PhotoEditRecipe.fromJson(
              Map<String, dynamic>.from(json['editRecipe'] as Map),
            )
          : const PhotoEditRecipe(),
    );
  }
}

/// Lightweight non-destructive revision manifest pinned to the untouched
/// original file hash. Revisions are append-only so the original import state
/// is always recoverable.
@immutable
class PhotoRevisionManifest {
  const PhotoRevisionManifest({
    required this.originalSha256Hex,
    required this.originalSourcePath,
    required this.createdAt,
    required this.revisions,
    this.managedVaultPath,
  });

  final String originalSha256Hex;
  final String originalSourcePath;
  final String? managedVaultPath;
  final DateTime createdAt;
  final List<PhotoRevisionEntry> revisions;

  int get currentRevisionNumber =>
      revisions.isEmpty ? 0 : revisions.last.revisionNumber;

  PhotoRevisionEntry? get originalRevision =>
      revisions.isEmpty ? null : revisions.first;

  PhotoRevisionEntry? revisionByNumber(int number) {
    for (final rev in revisions) {
      if (rev.revisionNumber == number) return rev;
    }
    return null;
  }

  PhotoRevisionManifest appendRevision(PhotoRevisionEntry entry) {
    return PhotoRevisionManifest(
      originalSha256Hex: originalSha256Hex,
      originalSourcePath: originalSourcePath,
      managedVaultPath: managedVaultPath,
      createdAt: createdAt,
      revisions: List<PhotoRevisionEntry>.unmodifiable([...revisions, entry]),
    );
  }

  Map<String, dynamic> toJson() => {
        'originalSha256Hex': originalSha256Hex,
        'originalSourcePath': originalSourcePath,
        'managedVaultPath': managedVaultPath,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'revisions': revisions.map((r) => r.toJson()).toList(),
      };

  factory PhotoRevisionManifest.fromJson(Map<String, dynamic> json) {
    final rawRevs = (json['revisions'] as List?) ?? const [];
    return PhotoRevisionManifest(
      originalSha256Hex: (json['originalSha256Hex'] as String?) ?? '',
      originalSourcePath: (json['originalSourcePath'] as String?) ?? '',
      managedVaultPath: json['managedVaultPath'] as String?,
      createdAt: json['createdAt'] != null
          ? DateTime.parse(json['createdAt'] as String).toUtc()
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      revisions: List<PhotoRevisionEntry>.unmodifiable([
        for (final r in rawRevs)
          if (r is Map)
            PhotoRevisionEntry.fromJson(Map<String, dynamic>.from(r)),
      ]),
    );
  }
}

/// Formats a [DateTime] into PunctumTemporis-compatible `YYYY-MM-DD` dayKey.
String formatDayKey(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Core household photo asset indexed in-place on local or NAS storage, or
/// organized into Lucida's versioned YYYY/MM/ library.
@immutable
class PhotoAsset {
  /// Exact source paths used by built-in example photos prior to the explicit
  /// [isSample] field, so existing installs immediately recognize and clear
  /// previously loaded examples in 1 tap.
  static const Set<String> legacySampleSourcePaths = {
    '/nas/photos/2026/lake_tahoe/DSC_4011.jpg',
    '/nas/photos/2026/lake_tahoe/DSC_4012.jpg',
    '/nas/photos/2026/lake_tahoe/DSC_4013.jpg',
    '/nas/photos/2025/home/IMG_2104.jpg',
    '/nas/photos/2024/mountains/R0008812.jpg',
    '/nas/photos/2026/private/MED_CARD_01.jpg',
    '/nas/photos/2026/garden/IMG_4501.jpg',
  };

  const PhotoAsset({
    required this.id,
    required this.sourcePath,
    required this.folderName,
    required this.fileName,
    required this.byteSize,
    required this.sha256Hex,
    required this.capturedAt,
    required this.importedAt,
    required this.dayKey,
    this.title = '',
    this.caption = '',
    this.people = const [],
    this.tags = const [],
    this.rating = 0,
    this.cullFlag = CullFlag.unflagged,
    this.colorLabel = ColorLabel.none,
    this.clearance = PhotoClearance.household,
    this.isFavorite = false,
    this.burstGroupId,
    this.isBurstBestShot = true,
    this.exif = const PhotoExifMetadata(),
    this.editRecipe = const PhotoEditRecipe(),
    this.mlIndex = const LocalMlIndexStatus(),
    this.lastVerifiedAt,
    this.bitRotDetected = false,
    this.punctumHighlight = false,
    this.punctumClipId,
    this.isArchived = false,
    this.archivedAt,
    this.isLocked = false,
    this.deletedAt,
    this.previewPaletteSeed = 0,
    this.isSample = false,
    this.storageMode = LibraryStorageMode.indexInPlace,
    this.revisionManifest,
    this.mediaType = MediaType.photo,
    this.durationMs,
  });

  final String id;

  /// Original file path on local storage or mounted NAS. Lucida indexes
  /// files in-place and never locks originals inside proprietary blobs.
  final String sourcePath;
  final String folderName;
  final String fileName;
  final int byteSize;
  final String sha256Hex;
  final DateTime capturedAt;
  final DateTime importedAt;

  /// PunctumTemporis-compatible `YYYY-MM-DD` day key.
  final String dayKey;

  final String title;
  final String caption;
  final List<String> people;

  /// Hierarchical controlled tags, e.g. `family/kids`, `places/mountains`.
  final List<String> tags;
  final int rating; // 0..5
  final CullFlag cullFlag;
  final ColorLabel colorLabel;
  final PhotoClearance clearance;
  final bool isFavorite;
  final String? burstGroupId;
  final bool isBurstBestShot;
  final PhotoExifMetadata exif;
  final PhotoEditRecipe editRecipe;
  final LocalMlIndexStatus mlIndex;
  final DateTime? lastVerifiedAt;
  final bool bitRotDetected;
  final bool punctumHighlight;
  final String? punctumClipId;
  final bool isArchived;
  final DateTime? archivedAt;
  final bool isLocked;
  final DateTime? deletedAt;
  final int previewPaletteSeed;
  final bool isSample;
  final LibraryStorageMode storageMode;
  final PhotoRevisionManifest? revisionManifest;
  final MediaType mediaType;
  final int? durationMs;

  bool get isDeleted => deletedAt != null;
  bool get isEdited => !editRecipe.isDefault;
  bool get isVideo => mediaType == MediaType.video;
  int get revisionCount => revisionManifest?.revisions.length ?? 0;

  String get formattedDuration {
    final ms = durationMs;
    if (ms == null || ms <= 0) return 'VIDEO';
    final totalSeconds = (ms / 1000).round();
    final mins = totalSeconds ~/ 60;
    final secs = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }
  String get displayTitle => title.trim().isNotEmpty ? title.trim() : fileName;

  /// Returns the effective OCR text indexed on this asset.
  String get ocrText => mlIndex.ocrText;

  PhotoAsset copyWith({
    String? id,
    String? sourcePath,
    String? folderName,
    String? fileName,
    int? byteSize,
    String? sha256Hex,
    DateTime? capturedAt,
    DateTime? importedAt,
    String? dayKey,
    String? title,
    String? caption,
    List<String>? people,
    List<String>? tags,
    int? rating,
    CullFlag? cullFlag,
    ColorLabel? colorLabel,
    PhotoClearance? clearance,
    bool? isFavorite,
    String? burstGroupId,
    bool clearBurstGroupId = false,
    bool? isBurstBestShot,
    PhotoExifMetadata? exif,
    PhotoEditRecipe? editRecipe,
    LocalMlIndexStatus? mlIndex,
    DateTime? lastVerifiedAt,
    bool? bitRotDetected,
    bool? punctumHighlight,
    String? punctumClipId,
    bool clearPunctumClipId = false,
    bool? isArchived,
    DateTime? archivedAt,
    bool clearArchivedAt = false,
    bool? isLocked,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    int? previewPaletteSeed,
    bool? isSample,
    LibraryStorageMode? storageMode,
    PhotoRevisionManifest? revisionManifest,
    MediaType? mediaType,
    int? durationMs,
  }) {
    return PhotoAsset(
      id: id ?? this.id,
      sourcePath: sourcePath ?? this.sourcePath,
      folderName: folderName ?? this.folderName,
      fileName: fileName ?? this.fileName,
      byteSize: byteSize ?? this.byteSize,
      sha256Hex: sha256Hex ?? this.sha256Hex,
      capturedAt: capturedAt ?? this.capturedAt,
      importedAt: importedAt ?? this.importedAt,
      dayKey: dayKey ?? this.dayKey,
      title: title ?? this.title,
      caption: caption ?? this.caption,
      people: people ?? this.people,
      tags: tags ?? this.tags,
      rating: (rating ?? this.rating).clamp(0, 5),
      cullFlag: cullFlag ?? this.cullFlag,
      colorLabel: colorLabel ?? this.colorLabel,
      clearance: clearance ?? this.clearance,
      isFavorite: isFavorite ?? this.isFavorite,
      burstGroupId:
          clearBurstGroupId ? null : (burstGroupId ?? this.burstGroupId),
      isBurstBestShot: isBurstBestShot ?? this.isBurstBestShot,
      exif: exif ?? this.exif,
      editRecipe: editRecipe ?? this.editRecipe,
      mlIndex: mlIndex ?? this.mlIndex,
      lastVerifiedAt: lastVerifiedAt ?? this.lastVerifiedAt,
      bitRotDetected: bitRotDetected ?? this.bitRotDetected,
      punctumHighlight: punctumHighlight ?? this.punctumHighlight,
      punctumClipId:
          clearPunctumClipId ? null : (punctumClipId ?? this.punctumClipId),
      isArchived: isArchived ?? this.isArchived,
      archivedAt: clearArchivedAt ? null : (archivedAt ?? this.archivedAt),
      isLocked: isLocked ?? this.isLocked,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      previewPaletteSeed: previewPaletteSeed ?? this.previewPaletteSeed,
      isSample: isSample ?? this.isSample,
      storageMode: storageMode ?? this.storageMode,
      revisionManifest: revisionManifest ?? this.revisionManifest,
      mediaType: mediaType ?? this.mediaType,
      durationMs: durationMs ?? this.durationMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourcePath': sourcePath,
        'folderName': folderName,
        'fileName': fileName,
        'byteSize': byteSize,
        'sha256Hex': sha256Hex,
        'capturedAt': capturedAt.toUtc().toIso8601String(),
        'importedAt': importedAt.toUtc().toIso8601String(),
        'dayKey': dayKey,
        'title': title,
        'caption': caption,
        'people': people,
        'tags': tags,
        'rating': rating,
        'cullFlag': cullFlag.name,
        'colorLabel': colorLabel.name,
        'clearance': clearance.name,
        'isFavorite': isFavorite,
        'burstGroupId': burstGroupId,
        'isBurstBestShot': isBurstBestShot,
        'exif': exif.toJson(),
        'editRecipe': editRecipe.toJson(),
        'mlIndex': mlIndex.toJson(),
        'lastVerifiedAt': lastVerifiedAt?.toUtc().toIso8601String(),
        'bitRotDetected': bitRotDetected,
        'punctumHighlight': punctumHighlight,
        'punctumClipId': punctumClipId,
        'isArchived': isArchived,
        'archivedAt': archivedAt?.toUtc().toIso8601String(),
        'isLocked': isLocked,
        'deletedAt': deletedAt?.toUtc().toIso8601String(),
        'previewPaletteSeed': previewPaletteSeed,
        'isSample': isSample,
        'storageMode': storageMode.name,
        'revisionManifest': revisionManifest?.toJson(),
        'mediaType': mediaType.name,
        'durationMs': durationMs,
      };

  factory PhotoAsset.fromJson(Map<String, dynamic> json) {
    final captured = DateTime.parse(json['capturedAt'] as String).toUtc();
    final sourcePath = json['sourcePath'] as String;
    final rawIsSample = json['isSample'] as bool?;
    final rawMediaType = json['mediaType'] as String?;
    return PhotoAsset(
      id: json['id'] as String,
      sourcePath: sourcePath,
      folderName: (json['folderName'] as String?) ?? 'Library',
      fileName: (json['fileName'] as String?) ?? 'photo.jpg',
      byteSize: (json['byteSize'] as num?)?.toInt() ?? 0,
      sha256Hex: (json['sha256Hex'] as String?) ?? '',
      capturedAt: captured,
      importedAt: json['importedAt'] != null
          ? DateTime.parse(json['importedAt'] as String).toUtc()
          : captured,
      dayKey: (json['dayKey'] as String?) ?? formatDayKey(captured),
      title: (json['title'] as String?) ?? '',
      caption: (json['caption'] as String?) ?? '',
      people: (json['people'] as List?)?.cast<String>() ?? const [],
      tags: (json['tags'] as List?)?.cast<String>() ?? const [],
      rating: ((json['rating'] as num?)?.toInt() ?? 0).clamp(0, 5),
      cullFlag: CullFlag.fromName(json['cullFlag'] as String?),
      colorLabel: ColorLabel.fromName(json['colorLabel'] as String?),
      clearance: PhotoClearance.fromName(json['clearance'] as String?),
      isFavorite: (json['isFavorite'] as bool?) ?? false,
      burstGroupId: json['burstGroupId'] as String?,
      isBurstBestShot: (json['isBurstBestShot'] as bool?) ?? true,
      exif: json['exif'] is Map
          ? PhotoExifMetadata.fromJson(
              Map<String, dynamic>.from(json['exif'] as Map),
            )
          : const PhotoExifMetadata(),
      editRecipe: json['editRecipe'] is Map
          ? PhotoEditRecipe.fromJson(
              Map<String, dynamic>.from(json['editRecipe'] as Map),
            )
          : const PhotoEditRecipe(),
      mlIndex: json['mlIndex'] is Map
          ? LocalMlIndexStatus.fromJson(
              Map<String, dynamic>.from(json['mlIndex'] as Map),
            )
          : const LocalMlIndexStatus(),
      lastVerifiedAt: json['lastVerifiedAt'] != null
          ? DateTime.parse(json['lastVerifiedAt'] as String).toUtc()
          : null,
      bitRotDetected: (json['bitRotDetected'] as bool?) ?? false,
      punctumHighlight: (json['punctumHighlight'] as bool?) ?? false,
      punctumClipId: json['punctumClipId'] as String?,
      isArchived: (json['isArchived'] as bool?) ??
          (json['archivedAt'] != null),
      archivedAt: json['archivedAt'] != null
          ? DateTime.parse(json['archivedAt'] as String).toUtc()
          : null,
      isLocked: (json['isLocked'] as bool?) ?? false,
      deletedAt: json['deletedAt'] != null
          ? DateTime.parse(json['deletedAt'] as String).toUtc()
          : null,
      previewPaletteSeed: (json['previewPaletteSeed'] as num?)?.toInt() ?? 0,
      isSample: rawIsSample ?? legacySampleSourcePaths.contains(sourcePath),
      storageMode: LibraryStorageMode.fromName(json['storageMode'] as String?),
      revisionManifest: json['revisionManifest'] is Map
          ? PhotoRevisionManifest.fromJson(
              Map<String, dynamic>.from(json['revisionManifest'] as Map),
            )
          : null,
      mediaType: rawMediaType != null
          ? MediaType.fromName(rawMediaType)
          : MediaType.fromPath(sourcePath),
      durationMs: (json['durationMs'] as num?)?.toInt(),
    );
  }

  /// Exports standard XMP sidecar XML preserving DAM rating, label, clearance,
  /// hierarchical tags, people, film preset, and SHA-256 provenance.
  String toXmpSidecarXml() {
    final escapedTitle = _xmlEscape(title);
    final escapedCaption = _xmlEscape(caption);
    final escapedPlace = _xmlEscape(exif.placeLabel);
    final tagItems = tags
        .map((t) => '          <rdf:li>${_xmlEscape(t)}</rdf:li>')
        .join('\n');
    final personItems = people
        .map((p) => '          <rdf:li>${_xmlEscape(p)}</rdf:li>')
        .join('\n');

    return '''<?xml version="1.0" encoding="UTF-8"?>
<x:xmpmeta xmlns:x="adobe:ns:meta/">
  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
           xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmlns:dc="http://purl.org/dc/elements/1.1/"
           xmlns:lr="http://ns.adobe.com/lightroom/1.0/"
           xmlns:lucida="https://openhearth.local/ns/lucida/1.0/">
    <rdf:Description
        xmp:Rating="$rating"
        xmp:Label="${colorLabel.name}"
        lucida:CullFlag="${cullFlag.name}"
        lucida:Clearance="${clearance.name}"
        lucida:Favorite="$isFavorite"
        lucida:DayKey="$dayKey"
        lucida:Sha256="$sha256Hex"
        lucida:FilmPreset="${editRecipe.filmPreset.name}"
        lucida:CropAspect="${editRecipe.cropAspect.name}"
        lucida:Exposure="${editRecipe.exposure}"
        lucida:Warmth="${editRecipe.warmth}"
        lucida:Contrast="${editRecipe.contrast}"
        lucida:QuickCaption="${_xmlEscape(editRecipe.quickCaption)}"
        lucida:DateStamp="${editRecipe.showDateStamp}"
        lucida:PlaceLabel="$escapedPlace"
        lucida:PunctumHighlight="$punctumHighlight"
        lucida:Archived="$isArchived">
      <dc:title>$escapedTitle</dc:title>
      <dc:description>$escapedCaption</dc:description>
      <lr:hierarchicalSubject>
        <rdf:Bag>
$tagItems
        </rdf:Bag>
      </lr:hierarchicalSubject>
      <lucida:People>
        <rdf:Bag>
$personItems
        </rdf:Bag>
      </lucida:People>
    </rdf:Description>
  </rdf:RDF>
</x:xmpmeta>
''';
  }

  /// Applies metadata parsed from an XMP sidecar XML document onto this asset.
  PhotoAsset applyXmpSidecarXml(String xml) {
    String? attr(String name) {
      final match = RegExp('$name="([^"]*)"').firstMatch(xml);
      return match == null ? null : _xmlUnescape(match.group(1)!);
    }

    String? tagText(String tagName) {
      final match = RegExp('<$tagName>([\\s\\S]*?)</$tagName>').firstMatch(xml);
      return match == null ? null : _xmlUnescape(match.group(1)!.trim());
    }

    List<String> bagItems(String containerTag) {
      final block = RegExp('<$containerTag>([\\s\\S]*?)</$containerTag>')
          .firstMatch(xml);
      if (block == null) return const [];
      return RegExp(r'<rdf:li>([\s\S]*?)</rdf:li>')
          .allMatches(block.group(1)!)
          .map((m) => _xmlUnescape(m.group(1)!.trim()))
          .where((s) => s.isNotEmpty)
          .toList();
    }

    final parsedRating = int.tryParse(attr('xmp:Rating') ?? '');
    final parsedLabel = attr('xmp:Label');
    final parsedFlag = attr('lucida:CullFlag');
    final parsedClearance = attr('lucida:Clearance');
    final parsedFav = attr('lucida:Favorite');
    final parsedPreset = attr('lucida:FilmPreset');
    final parsedCrop = attr('lucida:CropAspect');
    final parsedExp = double.tryParse(attr('lucida:Exposure') ?? '');
    final parsedWarmth = double.tryParse(attr('lucida:Warmth') ?? '');
    final parsedContrast = double.tryParse(attr('lucida:Contrast') ?? '');
    final parsedQuickCaption = attr('lucida:QuickCaption');
    final parsedDateStamp = attr('lucida:DateStamp');
    final parsedPlace = attr('lucida:PlaceLabel');
    final parsedPunctum = attr('lucida:PunctumHighlight');
    final parsedArchived = attr('lucida:Archived');
    final parsedTitle = tagText('dc:title');
    final parsedDesc = tagText('dc:description');
    final parsedTags = bagItems('lr:hierarchicalSubject');
    final parsedPeople = bagItems('lucida:People');

    return copyWith(
      title: parsedTitle ?? title,
      caption: parsedDesc ?? caption,
      rating: parsedRating ?? rating,
      colorLabel:
          parsedLabel != null ? ColorLabel.fromName(parsedLabel) : colorLabel,
      cullFlag: parsedFlag != null ? CullFlag.fromName(parsedFlag) : cullFlag,
      clearance: parsedClearance != null
          ? PhotoClearance.fromName(parsedClearance)
          : clearance,
      isFavorite: parsedFav != null ? parsedFav == 'true' : isFavorite,
      tags: parsedTags.isNotEmpty ? parsedTags : tags,
      people: parsedPeople.isNotEmpty ? parsedPeople : people,
      punctumHighlight:
          parsedPunctum != null ? parsedPunctum == 'true' : punctumHighlight,
      isArchived:
          parsedArchived != null ? parsedArchived == 'true' : isArchived,
      exif: parsedPlace != null
          ? exif.copyWith(placeLabel: parsedPlace)
          : exif,
      editRecipe: editRecipe.copyWith(
        filmPreset: parsedPreset != null
            ? FilmPreset.fromName(parsedPreset)
            : editRecipe.filmPreset,
        cropAspect: parsedCrop != null
            ? CropAspect.fromName(parsedCrop)
            : editRecipe.cropAspect,
        exposure: parsedExp ?? editRecipe.exposure,
        warmth: parsedWarmth ?? editRecipe.warmth,
        contrast: parsedContrast ?? editRecipe.contrast,
        quickCaption: parsedQuickCaption ?? editRecipe.quickCaption,
        showDateStamp: parsedDateStamp != null
            ? parsedDateStamp == 'true'
            : editRecipe.showDateStamp,
      ),
    );
  }

  static String _xmlEscape(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _xmlUnescape(String input) => input
      .replaceAll('&quot;', '"')
      .replaceAll('&gt;', '>')
      .replaceAll('&lt;', '<')
      .replaceAll('&amp;', '&');
}
