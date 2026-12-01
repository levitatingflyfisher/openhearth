import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:uuid/uuid.dart';

import '../models/memory_reel.dart';
import '../models/photo_asset.dart';
import 'library_storage.dart';

/// Magic header for Lucida Locked Folder AEAD blobs (`LCL1`).
const List<int> _kLockedBlobMagic = [0x4B, 0x53, 0x4C, 0x31];
const int _kNonceLength = 12;
const int _kMacLength = 16;

/// Thrown when an operation requires an unlocked Lucida Locked Folder.
class LockedFolderLockedException implements Exception {
  const LockedFolderLockedException([
    this.message = 'Locked Folder is locked. Unlock with your PIN or passphrase first.',
  ]);

  final String message;

  @override
  String toString() => 'LockedFolderLockedException: $message';
}

/// Thrown when a Locked Folder AEAD blob fails integrity, magic, or AAD checks.
class LockedFolderIntegrityException implements Exception {
  const LockedFolderIntegrityException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'LockedFolderIntegrityException: $message';
}

/// Metadata summary of a photo stored inside the encrypted Locked Folder.
/// Only exists in memory while the Locked Folder is unlocked.
@immutable
class LockedFolderEntry {
  const LockedFolderEntry({
    required this.asset,
    required this.lockedAt,
    required this.hasEncryptedBytes,
    required this.openBytesRemoved,
  });

  final PhotoAsset asset;
  final DateTime lockedAt;
  final bool hasEncryptedBytes;
  final bool openBytesRemoved;

  Map<String, dynamic> toJson() => {
        'asset': asset.toJson(),
        'lockedAt': lockedAt.toUtc().toIso8601String(),
        'hasEncryptedBytes': hasEncryptedBytes,
        'openBytesRemoved': openBytesRemoved,
      };

  factory LockedFolderEntry.fromJson(Map<String, dynamic> json) {
    return LockedFolderEntry(
      asset: PhotoAsset.fromJson(
        Map<String, dynamic>.from(json['asset'] as Map),
      ),
      lockedAt: DateTime.parse(json['lockedAt'] as String).toUtc(),
      hasEncryptedBytes: (json['hasEncryptedBytes'] as bool?) ?? false,
      openBytesRemoved: (json['openBytesRemoved'] as bool?) ?? false,
    );
  }
}

/// Clean local handoff payload packaging a decrypted Locked Folder photo (for
/// example a passport scan, insurance card, or medical record) for OpenHearth
/// Folio with zero package coupling.
@immutable
class FolioVitalHandoff {
  const FolioVitalHandoff({
    required this.schema,
    required this.sourceApp,
    required this.targetApp,
    required this.exportedAt,
    required this.lucidaAssetId,
    required this.suggestedTitle,
    required this.suggestedCategory,
    required this.fileName,
    required this.mimeType,
    required this.sha256Hex,
    required this.byteLength,
    required this.capturedDayKey,
    this.notes = '',
    this.tags = const [],
    this.contentBytes,
  });

  static const String handoffSchema = 'openhearth.lucida.folio_handoff.v1';

  final String schema;
  final String sourceApp;
  final String targetApp;
  final DateTime exportedAt;
  final String lucidaAssetId;
  final String suggestedTitle;
  final String suggestedCategory;
  final String fileName;
  final String mimeType;
  final String sha256Hex;
  final int byteLength;
  final String capturedDayKey;
  final String notes;
  final List<String> tags;
  final Uint8List? contentBytes;

  Map<String, dynamic> toJson({bool includeBase64Bytes = false}) => {
        'schema': schema,
        'sourceApp': sourceApp,
        'targetApp': targetApp,
        'exportedAt': exportedAt.toUtc().toIso8601String(),
        'lucidaAssetId': lucidaAssetId,
        'suggestedTitle': suggestedTitle,
        'suggestedCategory': suggestedCategory,
        'fileName': fileName,
        'mimeType': mimeType,
        'sha256Hex': sha256Hex,
        'byteLength': byteLength,
        'capturedDayKey': capturedDayKey,
        'notes': notes,
        'tags': tags,
        if (includeBase64Bytes && contentBytes != null)
          'contentBytesB64': base64Encode(contentBytes!),
      };

  String toPrettyJson({bool includeBase64Bytes = false}) =>
      const JsonEncoder.withIndent('  ')
          .convert(toJson(includeBase64Bytes: includeBase64Bytes));
}

/// AEAD-encrypted Locked Folder for sensitive photos (passports, ID scans,
/// medical records, surprise gifts, private images).
///
/// Mirrors OpenHearth Folio's `sanctuary_auth_core` cryptographic design:
/// - Passphrase/PIN verification via salted PBKDF2-HMAC-SHA512 + HKDF verifier
///   (plaintext PIN/passphrase is never stored on disk).
/// - Domain-separated HKDF-SHA256 subkeys under `lucida_locked`.
/// - ChaCha20-Poly1305 AEAD (`EnvelopeCipher`) with per-asset AAD
///   `lucida:locked:<assetId>` so ciphertext cannot be swapped or tampered
///   with silently.
/// - Zero plaintext titles, captions, tags, people, or EXIF on disk.
class LockedFolderService {
  LockedFolderService({
    required LucidaStorageBackend storage,
    EnvelopeCipher? cipher,
    Clock? lockedClock,
    int pbkdf2Iterations = defaultPbkdf2Iterations,
  })  : _storage = storage,
        _cipher = cipher ?? EnvelopeCipher(),
        _clock = lockedClock ?? const Clock(),
        _pbkdf2Iterations = pbkdf2Iterations;

  static const String appDomain = 'lucida_locked';
  static const int minPassphraseLength = 4;
  static const int defaultPbkdf2Iterations = 4096;

  static const String metaBlobKey = 'locked/meta.json';
  static const String indexBlobKey = 'locked/index.lclock';
  static const String _indexAad = 'lucida:locked:__index__';

  static const String _blobKeyDomain =
      'openhearth.lucida_locked.blob-key.v1';
  static const String _indexKeyDomain =
      'openhearth.lucida_locked.index-key.v1';
  static const String _verifierDomain =
      'openhearth.lucida_locked.verifier.v1';

  final LucidaStorageBackend _storage;
  final EnvelopeCipher _cipher;
  final Clock _clock;
  final int _pbkdf2Iterations;
  final Uuid _uuid = const Uuid();

  bool _isConfigured = false;
  int _lockedItemCount = 0;
  Uint8List? _blobKey;
  Uint8List? _indexKey;
  final Map<String, LockedFolderEntry> _entries = <String, LockedFolderEntry>{};
  final Map<String, Uint8List> _decryptedBytesCache = <String, Uint8List>{};
  final List<MemoryReel> _customLockedReels = <MemoryReel>[];
  final Set<String> _dismissedLockedReelIds = <String>{};

  bool get isConfigured => _isConfigured;
  bool get isUnlocked => _blobKey != null && _indexKey != null;
  int get lockedItemCount => isUnlocked ? _entries.length : _lockedItemCount;

  /// Decrypted locked entries sorted newest-locked first. Empty when locked.
  List<LockedFolderEntry> get lockedEntries {
    if (!isUnlocked) return const [];
    final list = _entries.values.toList()
      ..sort((a, b) => b.lockedAt.compareTo(a.lockedAt));
    return List.unmodifiable(list);
  }

  /// Finds a decrypted locked entry by [assetId]. Returns null when locked.
  LockedFolderEntry? getLockedEntry(String assetId) {
    if (!isUnlocked) return null;
    return _entries[assetId];
  }

  /// Synchronously peeks cached decrypted bytes for [assetId] while unlocked.
  /// Always returns null when locked.
  Uint8List? peekDecryptedBytes(String assetId) {
    if (!isUnlocked) return null;
    return _decryptedBytesCache[assetId];
  }

  /// Unmodifiable snapshot of decrypted bytes while unlocked. Empty when locked.
  Map<String, Uint8List> get decryptedBytesSnapshot {
    if (!isUnlocked) return const {};
    return Map<String, Uint8List>.unmodifiable(_decryptedBytesCache);
  }

  /// User-created reels stored strictly inside the encrypted Locked Folder.
  /// Always empty when locked.
  List<MemoryReel> get customLockedReels {
    if (!isUnlocked) return const [];
    return List<MemoryReel>.unmodifiable(_customLockedReels);
  }

  /// Auto-generated locked memory IDs explicitly dismissed by the user.
  /// Always empty when locked.
  Set<String> get dismissedLockedReelIds {
    if (!isUnlocked) return const {};
    return Set<String>.unmodifiable(_dismissedLockedReelIds);
  }

  /// All playable Locked Memories (custom locked reels + auto-generated reels
  /// from locked photos). Strictly empty when locked; never leaks to open UI.
  List<MemoryReel> get lockedReels {
    if (!isUnlocked) return const [];
    final validIds = _entries.keys.toSet();
    final sanitizedCustom = <MemoryReel>[
      for (final reel in _customLockedReels)
        if (reel.assetIds.any(validIds.contains))
          reel.copyWith(
            isLocked: true,
            assetIds: List<String>.unmodifiable(
              reel.assetIds.where(validIds.contains),
            ),
          ),
    ];
    final autoReels = MemoryReel.buildAutoReels(
      [for (final e in lockedEntries) e.asset],
      now: _clock.now().toUtc(),
      isLocked: true,
    ).where((r) => !_dismissedLockedReelIds.contains(r.id)).toList();
    return List<MemoryReel>.unmodifiable([...sanitizedCustom, ...autoReels]);
  }

  static String blobStorageKey(String assetId) => 'locked/$assetId.lclock';
  static String blobAad(String assetId) => 'lucida:locked:$assetId';

  /// Reads non-sensitive status (configured flag and encrypted blob count)
  /// without unlocking or exposing any metadata.
  Future<void> loadStatus() async {
    final rawMeta = await _storage.readLockedBlob(metaBlobKey);
    _isConfigured = rawMeta != null && rawMeta.isNotEmpty;
    final keys = await _storage.listLockedBlobKeys();
    _lockedItemCount = keys
        .where((k) => k.endsWith('.lclock') && k != indexBlobKey)
        .length;
  }

  /// First-time setup: validates non-empty passphrase/PIN (minimum 4 chars),
  /// generates a 16-byte secure random salt, derives PBKDF2-HMAC-SHA512 + HKDF
  /// verifier and AEAD vault subkeys, persists ONLY salt + verifier hash (never
  /// plaintext PIN/passphrase), and leaves the folder unlocked.
  Future<void> setupPassphrase(String passphrase) async {
    final cleaned = passphrase.trim();
    if (cleaned.length < minPassphraseLength) {
      throw ArgumentError(
        'Passphrase or PIN must be at least $minPassphraseLength characters.',
      );
    }

    final salt = _randomBytes(16);
    final rootSecret = _pbkdf2HmacSha512(
      password: utf8.encode(cleaned),
      salt: salt,
      iterations: _pbkdf2Iterations,
      keyLength: 32,
    );

    try {
      final verifier = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _verifierDomain,
      );
      final blobKey = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _blobKeyDomain,
      );
      final indexKey = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _indexKeyDomain,
      );

      final metaMap = <String, Object?>{
        'version': 1,
        'appDomain': appDomain,
        'kdf': 'pbkdf2-hmac-sha512',
        'iterations': _pbkdf2Iterations,
        'saltB64': base64Encode(salt),
        'verifierB64': base64Encode(verifier),
        'createdAt': _clock.now().toUtc().toIso8601String(),
      };
      await _storage.writeLockedBlob(
        metaBlobKey,
        Uint8List.fromList(utf8.encode(jsonEncode(metaMap))),
      );

      _zeroize(_blobKey);
      _zeroize(_indexKey);
      _clearDecryptedBytesCache();
      _blobKey = blobKey;
      _indexKey = indexKey;
      _entries.clear();
      _customLockedReels.clear();
      _dismissedLockedReelIds.clear();
      _isConfigured = true;
      _lockedItemCount = 0;

      await _persistEncryptedIndex();
    } finally {
      _zeroize(rootSecret);
    }
  }

  /// Verifies [passphrase] against the stored salted PBKDF2-HMAC-SHA512
  /// verifier. Returns `false` cleanly on wrong PIN without leaking key
  /// material or changing lock state.
  Future<bool> unlock(String passphrase) async {
    final rawMeta = await _storage.readLockedBlob(metaBlobKey);
    if (rawMeta == null || rawMeta.isEmpty) {
      _isConfigured = false;
      return false;
    }

    final decoded = jsonDecode(utf8.decode(rawMeta));
    if (decoded is! Map<String, dynamic>) {
      throw const LockedFolderIntegrityException(
        'Locked Folder metadata header is malformed.',
      );
    }

    final salt = Uint8List.fromList(
      base64Decode(decoded['saltB64'] as String),
    );
    final storedVerifier = Uint8List.fromList(
      base64Decode(decoded['verifierB64'] as String),
    );
    final iterations =
        (decoded['iterations'] as num?)?.toInt() ?? _pbkdf2Iterations;

    final rootSecret = _pbkdf2HmacSha512(
      password: utf8.encode(passphrase.trim()),
      salt: salt,
      iterations: iterations,
      keyLength: 32,
    );

    try {
      final candidateVerifier = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _verifierDomain,
      );
      final matches = _constantTimeEquals(candidateVerifier, storedVerifier);
      _zeroize(candidateVerifier);
      if (!matches) {
        return false;
      }

      final blobKey = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _blobKeyDomain,
      );
      final indexKey = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _indexKeyDomain,
      );

      final loaded = <String, LockedFolderEntry>{};
      final loadedReels = <MemoryReel>[];
      final loadedDismissedReels = <String>{};
      final rawIndex = await _storage.readLockedBlob(indexBlobKey);
      if (rawIndex != null) {
        final plain = await _decryptBlob(
          rawIndex,
          key: indexKey,
          aad: _indexAad,
        );
        final idxMap = jsonDecode(utf8.decode(plain));
        if (idxMap is! Map<String, dynamic>) {
          throw const LockedFolderIntegrityException(
            'Locked Folder index payload is not a JSON object.',
          );
        }
        final rawEntries = (idxMap['entries'] as List?) ?? const [];
        for (final item in rawEntries) {
          if (item is Map) {
            final entry = LockedFolderEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            loaded[entry.asset.id] = entry;
          }
        }
        final rawReels = (idxMap['reels'] as List?) ?? const [];
        for (final item in rawReels) {
          if (item is Map) {
            loadedReels.add(
              MemoryReel.fromJson(
                Map<String, dynamic>.from(item),
                forceLocked: true,
              ),
            );
          }
        }
        final rawDismissedReels =
            (idxMap['dismissedReelIds'] as List?)?.cast<String>() ?? const [];
        loadedDismissedReels.addAll(rawDismissedReels);
      }

      _zeroize(_blobKey);
      _zeroize(_indexKey);
      _clearDecryptedBytesCache();
      _blobKey = blobKey;
      _indexKey = indexKey;
      _entries
        ..clear()
        ..addAll(loaded);
      _customLockedReels
        ..clear()
        ..addAll(loadedReels);
      _dismissedLockedReelIds
        ..clear()
        ..addAll(loadedDismissedReels);
      _isConfigured = true;
      _lockedItemCount = _entries.length;
      await _preloadDecryptedBytes();
      return true;
    } finally {
      _zeroize(rootSecret);
    }
  }

  /// Immediately zeros all in-memory cryptographic keys and clears decrypted
  /// Locked Folder metadata, decrypted photo bytes, and locked reels.
  void lock() {
    _zeroize(_blobKey);
    _zeroize(_indexKey);
    _clearDecryptedBytesCache();
    _blobKey = null;
    _indexKey = null;
    _lockedItemCount = _entries.isNotEmpty ? _entries.length : _lockedItemCount;
    _entries.clear();
    _customLockedReels.clear();
    _dismissedLockedReelIds.clear();
  }

  void _clearDecryptedBytesCache() {
    for (final buf in _decryptedBytesCache.values) {
      _zeroize(buf);
    }
    _decryptedBytesCache.clear();
  }

  Future<void> _preloadDecryptedBytes() async {
    if (!isUnlocked) return;
    for (final entry in _entries.values) {
      if (!entry.hasEncryptedBytes) continue;
      try {
        final decrypted = await decryptLockedAsset(entry.asset.id);
        if (decrypted.bytes != null && isUnlocked) {
          _decryptedBytesCache[entry.asset.id] = decrypted.bytes!;
        }
      } on Object {
        // Leave individual corrupted blob uncached; surfaced if opened directly.
      }
    }
  }

  /// Loads and caches decrypted image bytes for [assetId] while unlocked.
  Future<Uint8List?> getDecryptedBytes(String assetId) async {
    _requireUnlocked();
    final cached = _decryptedBytesCache[assetId];
    if (cached != null) return cached;
    final decrypted = await decryptLockedAsset(assetId);
    final bytes = decrypted.bytes;
    if (bytes != null && isUnlocked) {
      _decryptedBytesCache[assetId] = bytes;
    }
    return bytes;
  }

  /// Encrypts [asset]'s full sensitive metadata and raw image bytes (when
  /// available) into `locked/<assetId>.lclock` with ChaCha20-Poly1305 AEAD and
  /// AAD `lucida:locked:<assetId>`. Optionally shreds open source bytes.
  Future<LockedFolderEntry> lockAsset(
    PhotoAsset asset, {
    Uint8List? fileBytes,
    bool removeOpenBytes = true,
  }) async {
    _requireUnlocked();

    final sourceBytes =
        fileBytes ?? await _storage.readSourceFileBytes(asset.sourcePath);
    final now = _clock.now().toUtc();

    // Store the full un-scrubbed asset inside the AEAD payload so restoring
    // returns every title, caption, person, tag, rating, EXIF, and recipe intact.
    final preservedAsset = asset.copyWith(
      isLocked: false,
      isArchived: false,
      clearArchivedAt: true,
      clearDeletedAt: true,
    );

    final payloadMap = <String, Object?>{
      'version': 1,
      'lockedAt': now.toIso8601String(),
      'asset': preservedAsset.toJson(),
      'hasEncryptedBytes': sourceBytes != null,
      'openBytesRemoved': removeOpenBytes && sourceBytes != null,
      if (sourceBytes != null) 'contentBytesB64': base64Encode(sourceBytes),
    };

    final plaintext = Uint8List.fromList(utf8.encode(jsonEncode(payloadMap)));
    final sealed = await _encryptBlob(
      plaintext,
      key: _blobKey!,
      aad: blobAad(asset.id),
    );
    await _storage.writeLockedBlob(blobStorageKey(asset.id), sealed);

    if (removeOpenBytes && sourceBytes != null) {
      await _storage.deleteSourceFileBytes(asset.sourcePath);
    }

    final entry = LockedFolderEntry(
      asset: preservedAsset,
      lockedAt: now,
      hasEncryptedBytes: sourceBytes != null,
      openBytesRemoved: removeOpenBytes && sourceBytes != null,
    );
    _entries[asset.id] = entry;
    if (sourceBytes != null) {
      _decryptedBytesCache[asset.id] = Uint8List.fromList(sourceBytes);
    }
    _lockedItemCount = _entries.length;
    await _persistEncryptedIndex();
    return entry;
  }

  /// Decrypts and verifies the AEAD blob for [assetId] without removing it from
  /// the Locked Folder. Rejects any 1-bit tamper or AAD mismatch.
  Future<({PhotoAsset asset, Uint8List? bytes, LockedFolderEntry entry})>
      decryptLockedAsset(String assetId) async {
    _requireUnlocked();
    final sealed = await _storage.readLockedBlob(blobStorageKey(assetId));
    if (sealed == null) {
      throw LockedFolderIntegrityException(
        'Encrypted Locked Folder blob is missing for "$assetId".',
      );
    }
    final plaintext = await _decryptBlob(
      sealed,
      key: _blobKey!,
      aad: blobAad(assetId),
    );
    final decoded = jsonDecode(utf8.decode(plaintext));
    if (decoded is! Map<String, dynamic>) {
      throw const LockedFolderIntegrityException(
        'Decrypted Locked Folder payload is malformed.',
      );
    }
    final asset = PhotoAsset.fromJson(
      Map<String, dynamic>.from(decoded['asset'] as Map),
    ).copyWith(isLocked: false);
    final rawB64 = decoded['contentBytesB64'] as String?;
    final bytes = rawB64 == null ? null : Uint8List.fromList(base64Decode(rawB64));
    final lockedAt = DateTime.parse(decoded['lockedAt'] as String).toUtc();
    final entry = LockedFolderEntry(
      asset: asset,
      lockedAt: lockedAt,
      hasEncryptedBytes: bytes != null,
      openBytesRemoved: (decoded['openBytesRemoved'] as bool?) ?? false,
    );
    return (asset: asset, bytes: bytes, entry: entry);
  }

  /// Decrypts `locked/<assetId>.lclock` (verifying Poly1305 AEAD tag and AAD),
  /// restores original bytes to storage if present, shreds the `.lclock` blob,
  /// and returns the restored [PhotoAsset] for re-insertion into the open
  /// Library.
  Future<({PhotoAsset asset, Uint8List? bytes})> unlockAndRestoreAsset(
    String assetId, {
    bool restoreOpenBytes = true,
  }) async {
    _requireUnlocked();
    final decrypted = await decryptLockedAsset(assetId);
    if (restoreOpenBytes && decrypted.bytes != null) {
      await _storage.writeSourceFileBytes(
        decrypted.asset.sourcePath,
        decrypted.bytes!,
      );
    }
    await _storage.deleteLockedBlob(blobStorageKey(assetId));
    _entries.remove(assetId);
    _zeroize(_decryptedBytesCache.remove(assetId));
    _removeAssetFromLockedReels(assetId);
    _lockedItemCount = _entries.length;
    await _persistEncryptedIndex();
    return (asset: decrypted.asset, bytes: decrypted.bytes);
  }

  /// Updates metadata, tags, favorites, ratings, or non-destructive edits on a
  /// locked photo while unlocked, appending a revision entry and re-sealing the
  /// AEAD `.lclock` blob without touching the original encrypted image bytes.
  Future<LockedFolderEntry> updateLockedAsset(
    PhotoAsset updated, {
    String? customRevisionSummary,
  }) async {
    _requireUnlocked();
    final currentEntry = _entries[updated.id];
    if (currentEntry == null) {
      throw StateError('Locked photo not found: ${updated.id}');
    }
    final bytes =
        _decryptedBytesCache[updated.id] ?? (await decryptLockedAsset(updated.id)).bytes;
    final nextAsset = _recordLockedRevision(
      currentEntry.asset,
      updated.copyWith(isLocked: false),
      customSummary: customRevisionSummary,
    );

    final payloadMap = <String, Object?>{
      'version': 1,
      'lockedAt': currentEntry.lockedAt.toUtc().toIso8601String(),
      'asset': nextAsset.toJson(),
      'hasEncryptedBytes': bytes != null,
      'openBytesRemoved': currentEntry.openBytesRemoved,
      if (bytes != null) 'contentBytesB64': base64Encode(bytes),
    };
    final plaintext = Uint8List.fromList(utf8.encode(jsonEncode(payloadMap)));
    final sealed = await _encryptBlob(
      plaintext,
      key: _blobKey!,
      aad: blobAad(nextAsset.id),
    );
    await _storage.writeLockedBlob(blobStorageKey(nextAsset.id), sealed);

    final updatedEntry = LockedFolderEntry(
      asset: nextAsset,
      lockedAt: currentEntry.lockedAt,
      hasEncryptedBytes: bytes != null,
      openBytesRemoved: currentEntry.openBytesRemoved,
    );
    _entries[nextAsset.id] = updatedEntry;
    if (bytes != null) {
      _decryptedBytesCache[nextAsset.id] = Uint8List.fromList(bytes);
    }
    await _persistEncryptedIndex();
    return updatedEntry;
  }

  /// Reverts a locked photo's metadata and edits to [revisionNumber] while
  /// keeping its append-only revision history and original SHA-256 intact.
  Future<LockedFolderEntry> revertLockedAssetToRevision(
    String assetId,
    int revisionNumber,
  ) async {
    _requireUnlocked();
    final currentEntry = _entries[assetId];
    if (currentEntry == null) {
      throw StateError('Locked photo not found: $assetId');
    }
    final target = currentEntry.asset.revisionManifest
        ?.revisionByNumber(revisionNumber);
    if (target == null) {
      throw RangeError(
        'Revision $revisionNumber not found for locked asset $assetId',
      );
    }
    final reverted = currentEntry.asset.copyWith(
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
    return updateLockedAsset(
      reverted,
      customRevisionSummary: 'Reverted to revision $revisionNumber',
    );
  }

  /// Removes a locked photo from the encrypted Locked Folder and returns its
  /// entry and decrypted bytes so the unlocked UI can offer instant Undo.
  Future<({LockedFolderEntry entry, Uint8List? bytes})?> deleteLockedAsset(
    String assetId,
  ) async {
    _requireUnlocked();
    final current = _entries[assetId];
    if (current == null) return null;
    Uint8List? bytes = _decryptedBytesCache[assetId];
    if (bytes == null && current.hasEncryptedBytes) {
      bytes = (await decryptLockedAsset(assetId)).bytes;
    }
    final bytesCopy = bytes == null ? null : Uint8List.fromList(bytes);
    await _storage.deleteLockedBlob(blobStorageKey(assetId));
    _entries.remove(assetId);
    _zeroize(_decryptedBytesCache.remove(assetId));
    _removeAssetFromLockedReels(assetId);
    _lockedItemCount = _entries.length;
    await _persistEncryptedIndex();
    return (entry: current, bytes: bytesCopy);
  }

  /// Re-seals a just-deleted locked photo when the user taps Undo while
  /// unlocked.
  Future<LockedFolderEntry> restoreDeletedLockedAsset(
    PhotoAsset asset,
    Uint8List? bytes,
  ) async {
    return lockAsset(
      asset,
      fileBytes: bytes,
      removeOpenBytes: false,
    );
  }

  /// Creates and encrypts a custom Locked Memory Reel strictly inside
  /// `locked/index.lclock`.
  Future<MemoryReel> addLockedReel({
    required String title,
    required List<String> assetIds,
  }) async {
    _requireUnlocked();
    final validIds = assetIds.where(_entries.containsKey).toList();
    if (validIds.isEmpty) {
      throw ArgumentError('Select at least one locked photo for a reel.');
    }
    final cleanTitle =
        title.trim().isEmpty ? 'Private Reel' : title.trim();
    final reel = MemoryReel(
      id: 'locked_reel_${_uuid.v4()}',
      title: cleanTitle,
      subtitle: '${validIds.length} ${validIds.length == 1 ? 'photo' : 'photos'}',
      assetIds: List<String>.unmodifiable(validIds),
      createdAt: _clock.now().toUtc(),
      isLocked: true,
      isAutoGenerated: false,
    );
    _customLockedReels.insert(0, reel);
    await _persistEncryptedIndex();
    return reel;
  }

  /// Deletes a custom Locked Memory Reel or dismisses an auto-generated locked
  /// reel while unlocked.
  Future<void> deleteLockedReel(String reelId) async {
    _requireUnlocked();
    final before = _customLockedReels.length;
    _customLockedReels.removeWhere((r) => r.id == reelId);
    if (_customLockedReels.length == before) {
      _dismissedLockedReelIds.add(reelId);
    }
    await _persistEncryptedIndex();
  }

  /// Restores any previously dismissed auto-generated locked memory reels.
  Future<void> restoreDismissedLockedReels() async {
    _requireUnlocked();
    if (_dismissedLockedReelIds.isEmpty) return;
    _dismissedLockedReelIds.clear();
    await _persistEncryptedIndex();
  }

  void _removeAssetFromLockedReels(String assetId) {
    for (var i = _customLockedReels.length - 1; i >= 0; i--) {
      final reel = _customLockedReels[i];
      if (!reel.assetIds.contains(assetId)) continue;
      final remaining = reel.assetIds.where((id) => id != assetId).toList();
      if (remaining.isEmpty) {
        _customLockedReels.removeAt(i);
      } else {
        _customLockedReels[i] = reel.copyWith(
          assetIds: List<String>.unmodifiable(remaining),
          subtitle:
              '${remaining.length} ${remaining.length == 1 ? 'photo' : 'photos'}',
        );
      }
    }
  }

  PhotoAsset _recordLockedRevision(
    PhotoAsset previous,
    PhotoAsset next, {
    String? customSummary,
  }) {
    final now = _clock.now().toUtc();
    final existing = next.revisionManifest ?? previous.revisionManifest;
    final pinnedHash = existing?.originalSha256Hex.isNotEmpty == true
        ? existing!.originalSha256Hex
        : previous.sha256Hex;
    final manifest = existing ??
        PhotoRevisionManifest(
          originalSha256Hex: pinnedHash,
          originalSourcePath: previous.sourcePath,
          managedVaultPath: previous.storageMode == LibraryStorageMode.managedVersioned
              ? previous.sourcePath
              : null,
          createdAt: previous.importedAt,
          revisions: List<PhotoRevisionEntry>.unmodifiable([
            PhotoRevisionEntry.fromAsset(
              previous,
              revisionNumber: 1,
              recordedAt: previous.importedAt,
              summary: 'Original recorded',
              pinnedOriginalSha256: pinnedHash,
            ),
          ]),
        );

    final changes = <String>[];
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
    if (jsonEncode(previous.editRecipe.toJson()) !=
        jsonEncode(next.editRecipe.toJson())) {
      changes.add('edits');
    }
    if (customSummary == null && changes.isEmpty) {
      return next.copyWith(revisionManifest: manifest);
    }
    final entry = PhotoRevisionEntry.fromAsset(
      next,
      revisionNumber: manifest.currentRevisionNumber + 1,
      recordedAt: now,
      summary: customSummary ?? 'Updated ${changes.join(', ')}',
      pinnedOriginalSha256: pinnedHash,
    );
    return next.copyWith(revisionManifest: manifest.appendRevision(entry));
  }

  /// Packages a decrypted Locked Folder photo (e.g. a passport scan, insurance
  /// card, or medical record) into a clean local handoff payload for OpenHearth
  /// Folio with suggested title, category, and SHA-256 checksum.
  Future<FolioVitalHandoff> buildFolioVitalExport(String assetId) async {
    _requireUnlocked();
    final decrypted = await decryptLockedAsset(assetId);
    final asset = decrypted.asset;
    final bytes = decrypted.bytes;
    final digest = bytes != null && bytes.isNotEmpty
        ? sha256.convert(bytes).toString()
        : asset.sha256Hex;
    final ext = asset.fileName.toLowerCase();
    final mimeType = ext.endsWith('.png')
        ? 'image/png'
        : (ext.endsWith('.pdf') ? 'application/pdf' : 'image/jpeg');

    return FolioVitalHandoff(
      schema: FolioVitalHandoff.handoffSchema,
      sourceApp: 'lucida',
      targetApp: 'folio',
      exportedAt: _clock.now().toUtc(),
      lucidaAssetId: asset.id,
      suggestedTitle: asset.displayTitle,
      suggestedCategory: _inferFolioCategory(asset),
      fileName: asset.fileName,
      mimeType: mimeType,
      sha256Hex: digest,
      byteLength: bytes?.length ?? asset.byteSize,
      capturedDayKey: asset.dayKey,
      notes: asset.caption,
      tags: asset.tags,
      contentBytes: bytes,
    );
  }

  /// Exports all raw encrypted Locked Folder blobs (including `locked/meta.json`
  /// and every `.lclock` ciphertext blob) as base64 strings for inclusion in
  /// `.ohbk` backups. Works safely even while the Locked Folder is locked.
  Future<Map<String, String>> exportEncryptedBackupBlobs() async {
    final keys = await _storage.listLockedBlobKeys();
    final out = <String, String>{};
    for (final key in keys) {
      final raw = await _storage.readLockedBlob(key);
      if (raw != null) {
        out[key] = base64Encode(raw);
      }
    }
    return out;
  }

  /// Restores raw encrypted Locked Folder blobs from a decrypted `.ohbk`
  /// backup, replacing local locked blobs and locking in-memory state.
  Future<void> restoreEncryptedBackupBlobs(Map<String, String> blobs) async {
    lock();
    final existing = await _storage.listLockedBlobKeys();
    for (final key in existing) {
      await _storage.deleteLockedBlob(key);
    }
    for (final entry in blobs.entries) {
      final bytes = Uint8List.fromList(base64Decode(entry.value));
      await _storage.writeLockedBlob(entry.key, bytes);
    }
    await loadStatus();
  }

  Future<void> _persistEncryptedIndex() async {
    final map = <String, Object?>{
      'version': 2,
      'entries': [for (final e in _entries.values) e.toJson()],
      'reels': [for (final r in _customLockedReels) r.toJson()],
      'dismissedReelIds': _dismissedLockedReelIds.toList()..sort(),
    };
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));
    final sealed = await _encryptBlob(
      bytes,
      key: _indexKey!,
      aad: _indexAad,
    );
    await _storage.writeLockedBlob(indexBlobKey, sealed);
  }

  Future<Uint8List> _encryptBlob(
    Uint8List plaintext, {
    required Uint8List key,
    required String aad,
  }) async {
    final envelope = await _cipher.encrypt(
      plaintext,
      key,
      additionalData: Uint8List.fromList(utf8.encode(aad)),
    );
    final builder = BytesBuilder(copy: false)
      ..add(_kLockedBlobMagic)
      ..add(envelope.nonce)
      ..add(envelope.mac)
      ..add(envelope.ciphertext);
    return builder.takeBytes();
  }

  Future<Uint8List> _decryptBlob(
    Uint8List raw, {
    required Uint8List key,
    required String aad,
  }) async {
    final minLength = _kLockedBlobMagic.length + _kNonceLength + _kMacLength;
    if (raw.length < minLength) {
      throw const LockedFolderIntegrityException(
        'Encrypted Locked Folder blob is truncated.',
      );
    }
    for (var i = 0; i < _kLockedBlobMagic.length; i++) {
      if (raw[i] != _kLockedBlobMagic[i]) {
        throw const LockedFolderIntegrityException(
          'Invalid Lucida Locked Folder blob magic header.',
        );
      }
    }
    final nonceStart = _kLockedBlobMagic.length;
    final macStart = nonceStart + _kNonceLength;
    final cipherStart = macStart + _kMacLength;

    final envelope = CipherEnvelope(
      nonce: Uint8List.sublistView(raw, nonceStart, macStart),
      mac: Uint8List.sublistView(raw, macStart, cipherStart),
      ciphertext: Uint8List.sublistView(raw, cipherStart),
    );
    try {
      return await _cipher.decrypt(
        envelope,
        key,
        additionalData: Uint8List.fromList(utf8.encode(aad)),
      );
    } on CryptoException catch (e) {
      throw LockedFolderIntegrityException(
        'AEAD authentication failed: wrong key, AAD mismatch, or tampered blob.',
        cause: e,
      );
    }
  }

  void _requireUnlocked() {
    if (!isUnlocked) {
      throw const LockedFolderLockedException();
    }
  }

  static String _inferFolioCategory(PhotoAsset asset) {
    final hay = [
      asset.title,
      asset.caption,
      asset.fileName,
      asset.ocrText,
      ...asset.tags,
    ].join(' ').toLowerCase();

    if (hay.contains('passport') ||
        hay.contains('license') ||
        hay.contains('birth certificate') ||
        hay.contains('id card') ||
        hay.contains('identity')) {
      return 'identity';
    }
    if (hay.contains('insurance') || hay.contains('policy')) {
      return 'insurance';
    }
    if (hay.contains('medical') ||
        hay.contains('immunization') ||
        hay.contains('vaccine') ||
        hay.contains('pediatric') ||
        hay.contains('prescription') ||
        hay.contains('doctor')) {
      return 'medical';
    }
    if (hay.contains('tax') ||
        hay.contains('receipt') ||
        hay.contains('warranty') ||
        hay.contains('bank')) {
      return 'financial';
    }
    return 'personal';
  }

  static Uint8List _randomBytes(int length) {
    final rng = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => rng.nextInt(256)),
    );
  }

  /// Standard RFC 2898 PBKDF2-HMAC-SHA512 using pinned `package:crypto`.
  static Uint8List _pbkdf2HmacSha512({
    required List<int> password,
    required Uint8List salt,
    required int iterations,
    required int keyLength,
  }) {
    final hmac = Hmac(sha512, password);
    const hashLen = 64; // SHA-512 digest length in bytes
    final blocks = (keyLength + hashLen - 1) ~/ hashLen;
    final out = Uint8List(blocks * hashLen);

    for (var blockIndex = 1; blockIndex <= blocks; blockIndex++) {
      final saltWithIndex = Uint8List(salt.length + 4)
        ..setRange(0, salt.length, salt);
      saltWithIndex[salt.length] = (blockIndex >> 24) & 0xff;
      saltWithIndex[salt.length + 1] = (blockIndex >> 16) & 0xff;
      saltWithIndex[salt.length + 2] = (blockIndex >> 8) & 0xff;
      saltWithIndex[salt.length + 3] = blockIndex & 0xff;

      var u = Uint8List.fromList(hmac.convert(saltWithIndex).bytes);
      final t = Uint8List.fromList(u);

      for (var i = 1; i < iterations; i++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < hashLen; j++) {
          t[j] ^= u[j];
        }
      }
      out.setRange((blockIndex - 1) * hashLen, blockIndex * hashLen, t);
    }

    return Uint8List.fromList(out.sublist(0, keyLength));
  }

  static bool _constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static void _zeroize(Uint8List? buffer) {
    if (buffer == null) return;
    for (var i = 0; i < buffer.length; i++) {
      buffer[i] = 0;
    }
  }
}
