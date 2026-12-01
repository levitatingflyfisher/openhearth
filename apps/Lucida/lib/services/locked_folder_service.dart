import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:uuid/uuid.dart';

import '../models/memory_reel.dart';
import '../models/photo_asset.dart';
import 'library_storage.dart';
import 'video_thumbnail_cache.dart';

/// Magic header for legacy Lucida Locked Folder AEAD blobs (`KSL1`, JSON + base64).
const List<int> _kLockedBlobMagicV1 = [0x4B, 0x53, 0x4C, 0x31];

/// Magic header for binary-framed Lucida Locked Folder AEAD blobs (`KSL2`).
/// Plaintext layout: `[uint32be metaJsonLen][metaJsonUtf8][rawAssetBytes]`.
/// Eliminates the +33% base64 size bloat and multi-megabyte JSON string encoding
/// while remaining 100% readable alongside legacy `KSL1` blobs.
const List<int> _kLockedBlobMagicV2 = [0x4B, 0x53, 0x4C, 0x32];

const int _kNonceLength = 12;
const int _kMacLength = 16;

const String _kBlobKeyDomain = 'openhearth.lucida_locked.blob-key.v1';
const String _kIndexKeyDomain = 'openhearth.lucida_locked.index-key.v1';
const String _kVerifierDomain = 'openhearth.lucida_locked.verifier.v1';
const String _kIndexAad = 'lucida:locked:__index__';

/// Thrown when an operation requires an unlocked Lucida Locked Folder.
class LockedFolderLockedException implements Exception {
  const LockedFolderLockedException([
    this.message =
        'Locked Folder is locked. Unlock with your PIN or passphrase first.',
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
    this.folderName,
  });

  final PhotoAsset asset;
  final DateTime lockedAt;
  final bool hasEncryptedBytes;
  final bool openBytesRemoved;
  final String? folderName;

  /// Clean short folder name (never a raw filesystem path).
  String get effectiveFolderName =>
      LockedFolderService.normalizeFolderName(folderName ?? asset.folderName);

  LockedFolderEntry copyWith({
    PhotoAsset? asset,
    DateTime? lockedAt,
    bool? hasEncryptedBytes,
    bool? openBytesRemoved,
    String? folderName,
  }) {
    return LockedFolderEntry(
      asset: asset ?? this.asset,
      lockedAt: lockedAt ?? this.lockedAt,
      hasEncryptedBytes: hasEncryptedBytes ?? this.hasEncryptedBytes,
      openBytesRemoved: openBytesRemoved ?? this.openBytesRemoved,
      folderName: folderName ?? this.folderName,
    );
  }

  Map<String, dynamic> toJson() => {
        'asset': asset.toJson(),
        'lockedAt': lockedAt.toUtc().toIso8601String(),
        'hasEncryptedBytes': hasEncryptedBytes,
        'openBytesRemoved': openBytesRemoved,
        if (folderName != null && folderName!.trim().isNotEmpty)
          'folderName': LockedFolderService.normalizeFolderName(folderName),
      };

  factory LockedFolderEntry.fromJson(Map<String, dynamic> json) {
    final rawFolder = json['folderName'] as String?;
    return LockedFolderEntry(
      asset: PhotoAsset.fromJson(
        Map<String, dynamic>.from(json['asset'] as Map),
      ),
      lockedAt: DateTime.parse(json['lockedAt'] as String).toUtc(),
      hasEncryptedBytes: (json['hasEncryptedBytes'] as bool?) ?? false,
      openBytesRemoved: (json['openBytesRemoved'] as bool?) ?? false,
      folderName: rawFolder == null
          ? null
          : LockedFolderService.normalizeFolderName(rawFolder),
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

// -----------------------------------------------------------------------------
// Top-level isolate crypto workers (run off the UI isolate via `compute`)
// -----------------------------------------------------------------------------

Uint8List _pbkdf2HmacSha512Worker({
  required List<int> password,
  required Uint8List salt,
  required int iterations,
  required int keyLength,
}) {
  final hmac = Hmac(sha512, password);
  const hashLen = 64;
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

bool _constantTimeEqualsBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

void _zeroizeBytes(Uint8List? buffer) {
  if (buffer == null) return;
  for (var i = 0; i < buffer.length; i++) {
    buffer[i] = 0;
  }
}

Future<Uint8List> _encryptBlobWithCipher(
  EnvelopeCipher cipher,
  Uint8List plaintext, {
  required Uint8List key,
  required String aad,
  required List<int> magic,
}) async {
  final envelope = await cipher.encrypt(
    plaintext,
    key,
    additionalData: Uint8List.fromList(utf8.encode(aad)),
  );
  final builder = BytesBuilder(copy: false)
    ..add(magic)
    ..add(envelope.nonce)
    ..add(envelope.mac)
    ..add(envelope.ciphertext);
  return builder.takeBytes();
}

Future<({int formatVersion, Uint8List plaintext})> _decryptBlobWithCipher(
  EnvelopeCipher cipher,
  Uint8List raw, {
  required Uint8List key,
  required String aad,
}) async {
  final minLength = _kLockedBlobMagicV1.length + _kNonceLength + _kMacLength;
  if (raw.length < minLength) {
    throw const LockedFolderIntegrityException(
      'Encrypted Locked Folder blob is truncated.',
    );
  }

  var isV1 = true;
  var isV2 = true;
  for (var i = 0; i < _kLockedBlobMagicV1.length; i++) {
    if (raw[i] != _kLockedBlobMagicV1[i]) isV1 = false;
    if (raw[i] != _kLockedBlobMagicV2[i]) isV2 = false;
  }
  if (!isV1 && !isV2) {
    throw const LockedFolderIntegrityException(
      'Invalid Lucida Locked Folder blob magic header.',
    );
  }

  final nonceStart = _kLockedBlobMagicV1.length;
  final macStart = nonceStart + _kNonceLength;
  final cipherStart = macStart + _kMacLength;

  final envelope = CipherEnvelope(
    nonce: Uint8List.sublistView(raw, nonceStart, macStart),
    mac: Uint8List.sublistView(raw, macStart, cipherStart),
    ciphertext: Uint8List.sublistView(raw, cipherStart),
  );
  try {
    final plaintext = await cipher.decrypt(
      envelope,
      key,
      additionalData: Uint8List.fromList(utf8.encode(aad)),
    );
    return (formatVersion: isV2 ? 2 : 1, plaintext: plaintext);
  } on CryptoException {
    throw const LockedFolderIntegrityException(
      'AEAD authentication failed: wrong key, AAD mismatch, or tampered blob.',
    );
  }
}

Uint8List _encodeAssetV2Frame({
  required Map<String, Object?> metaMap,
  required Uint8List? sourceBytes,
}) {
  final metaBytes = Uint8List.fromList(utf8.encode(jsonEncode(metaMap)));
  final lenHeader = Uint8List(4);
  ByteData.sublistView(lenHeader).setUint32(0, metaBytes.length, Endian.big);
  final builder = BytesBuilder(copy: false)
    ..add(lenHeader)
    ..add(metaBytes);
  if (sourceBytes != null && sourceBytes.isNotEmpty) {
    builder.add(sourceBytes);
  }
  return builder.takeBytes();
}

({Map<String, dynamic> meta, Uint8List? bytes}) _decodeAssetFrame(
  int formatVersion,
  Uint8List plaintext,
) {
  if (formatVersion == 2) {
    if (plaintext.length < 4) {
      throw const LockedFolderIntegrityException(
        'Decrypted Locked Folder V2 payload header is truncated.',
      );
    }
    final metaLen = ByteData.sublistView(plaintext, 0, 4).getUint32(0, Endian.big);
    if (4 + metaLen > plaintext.length) {
      throw const LockedFolderIntegrityException(
        'Decrypted Locked Folder V2 payload length is malformed.',
      );
    }
    final decoded = jsonDecode(
      utf8.decode(Uint8List.sublistView(plaintext, 4, 4 + metaLen)),
    );
    if (decoded is! Map<String, dynamic>) {
      throw const LockedFolderIntegrityException(
        'Decrypted Locked Folder payload is malformed.',
      );
    }
    final hasBytes = (decoded['hasEncryptedBytes'] as bool?) ?? false;
    final payloadOffset = 4 + metaLen;
    final bytes = (hasBytes || payloadOffset < plaintext.length)
        ? Uint8List.fromList(Uint8List.sublistView(plaintext, payloadOffset))
        : null;
    return (meta: decoded, bytes: bytes);
  }

  // Legacy V1 (JSON + base64 contentBytesB64) for 100% backward compatibility.
  final decoded = jsonDecode(utf8.decode(plaintext));
  if (decoded is! Map<String, dynamic>) {
    throw const LockedFolderIntegrityException(
      'Decrypted Locked Folder payload is malformed.',
    );
  }
  final rawB64 = decoded['contentBytesB64'] as String?;
  final bytes = rawB64 == null ? null : Uint8List.fromList(base64Decode(rawB64));
  return (meta: decoded, bytes: bytes);
}

class _SetupKeysRequest {
  const _SetupKeysRequest({
    required this.passphrase,
    required this.salt,
    required this.iterations,
  });

  final String passphrase;
  final Uint8List salt;
  final int iterations;
}

class _SetupKeysResult {
  const _SetupKeysResult({
    required this.verifier,
    required this.blobKey,
    required this.indexKey,
  });

  final Uint8List verifier;
  final Uint8List blobKey;
  final Uint8List indexKey;
}

Future<_SetupKeysResult> _setupKeysWorker(_SetupKeysRequest req) async {
  final rootSecret = _pbkdf2HmacSha512Worker(
    password: utf8.encode(req.passphrase),
    salt: req.salt,
    iterations: req.iterations,
    keyLength: 32,
  );
  try {
    final verifier = await KeyDerivation.deriveKey(
      rootSecret,
      domain: _kVerifierDomain,
    );
    final blobKey = await KeyDerivation.deriveKey(
      rootSecret,
      domain: _kBlobKeyDomain,
    );
    final indexKey = await KeyDerivation.deriveKey(
      rootSecret,
      domain: _kIndexKeyDomain,
    );
    return _SetupKeysResult(
      verifier: verifier,
      blobKey: blobKey,
      indexKey: indexKey,
    );
  } finally {
    _zeroizeBytes(rootSecret);
  }
}

class _UnlockRequest {
  const _UnlockRequest({
    required this.passphrase,
    required this.salt,
    required this.storedVerifier,
    required this.iterations,
    required this.rawIndex,
  });

  final String passphrase;
  final Uint8List salt;
  final Uint8List storedVerifier;
  final int iterations;
  final Uint8List? rawIndex;
}

class _UnlockResult {
  const _UnlockResult({
    required this.matched,
    this.blobKey,
    this.indexKey,
    this.indexMap,
  });

  final bool matched;
  final Uint8List? blobKey;
  final Uint8List? indexKey;
  final Map<String, dynamic>? indexMap;
}

Future<_UnlockResult> _unlockWorker(_UnlockRequest req) async {
  final rootSecret = _pbkdf2HmacSha512Worker(
    password: utf8.encode(req.passphrase),
    salt: req.salt,
    iterations: req.iterations,
    keyLength: 32,
  );
  try {
    final candidateVerifier = await KeyDerivation.deriveKey(
      rootSecret,
      domain: _kVerifierDomain,
    );
    final matches = _constantTimeEqualsBytes(
      candidateVerifier,
      req.storedVerifier,
    );
    _zeroizeBytes(candidateVerifier);
    if (!matches) {
      return const _UnlockResult(matched: false);
    }

    final blobKey = await KeyDerivation.deriveKey(
      rootSecret,
      domain: _kBlobKeyDomain,
    );
    final indexKey = await KeyDerivation.deriveKey(
      rootSecret,
      domain: _kIndexKeyDomain,
    );

    Map<String, dynamic>? indexMap;
    final rawIndex = req.rawIndex;
    if (rawIndex != null) {
      final cipher = EnvelopeCipher();
      final decrypted = await _decryptBlobWithCipher(
        cipher,
        rawIndex,
        key: indexKey,
        aad: _kIndexAad,
      );
      final decoded = jsonDecode(utf8.decode(decrypted.plaintext));
      if (decoded is! Map<String, dynamic>) {
        throw const LockedFolderIntegrityException(
          'Locked Folder index payload is not a JSON object.',
        );
      }
      indexMap = decoded;
    }

    return _UnlockResult(
      matched: true,
      blobKey: blobKey,
      indexKey: indexKey,
      indexMap: indexMap,
    );
  } finally {
    _zeroizeBytes(rootSecret);
  }
}

class _EncryptIndexRequest {
  const _EncryptIndexRequest({
    required this.indexMap,
    required this.indexKey,
  });

  final Map<String, Object?> indexMap;
  final Uint8List indexKey;
}

Future<Uint8List> _encryptIndexWorker(_EncryptIndexRequest req) async {
  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(req.indexMap)));
  return _encryptBlobWithCipher(
    EnvelopeCipher(),
    bytes,
    key: req.indexKey,
    aad: _kIndexAad,
    magic: _kLockedBlobMagicV1,
  );
}

class _SealAssetRequest {
  const _SealAssetRequest({
    required this.metaMap,
    required this.sourceBytes,
    required this.blobKey,
    required this.aad,
  });

  final Map<String, Object?> metaMap;
  final Uint8List? sourceBytes;
  final Uint8List blobKey;
  final String aad;
}

Future<Uint8List> _sealAssetWorker(_SealAssetRequest req) async {
  final frame = _encodeAssetV2Frame(
    metaMap: req.metaMap,
    sourceBytes: req.sourceBytes,
  );
  return _encryptBlobWithCipher(
    EnvelopeCipher(),
    frame,
    key: req.blobKey,
    aad: req.aad,
    magic: _kLockedBlobMagicV2,
  );
}

class _DecryptAssetRequest {
  const _DecryptAssetRequest({
    required this.rawBlob,
    required this.blobKey,
    required this.aad,
  });

  final Uint8List rawBlob;
  final Uint8List blobKey;
  final String aad;
}

class _DecryptAssetResult {
  const _DecryptAssetResult({
    required this.meta,
    required this.bytes,
  });

  final Map<String, dynamic> meta;
  final Uint8List? bytes;
}

Future<_DecryptAssetResult> _decryptAssetWorker(_DecryptAssetRequest req) async {
  final decrypted = await _decryptBlobWithCipher(
    EnvelopeCipher(),
    req.rawBlob,
    key: req.blobKey,
    aad: req.aad,
  );
  final parsed = _decodeAssetFrame(decrypted.formatVersion, decrypted.plaintext);
  return _DecryptAssetResult(meta: parsed.meta, bytes: parsed.bytes);
}

String _encodeBase64Worker(Uint8List raw) => base64Encode(raw);

/// Cancellable handle returned by [LockedFolderService.requestDecryptedBytes].
///
/// Calling [cancel] when a grid tile scrolls off-screen drops any queued
/// decryption before touching disk or crypto workers.
class LockedDecryptTask {
  LockedDecryptTask({
    required this.future,
    required VoidCallback onCancel,
  }) : _onCancel = onCancel;

  final Future<Uint8List?> future;
  final VoidCallback _onCancel;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel();
  }
}

class _DecryptJob {
  _DecryptJob({
    required this.assetId,
    required this.epoch,
  });

  final String assetId;
  final int epoch;
  final Completer<Uint8List?> completer = Completer<Uint8List?>();
  int activeWaiters = 0;
  bool started = false;
  bool completed = false;

  void completeSafe(Uint8List? value) {
    if (completed) return;
    completed = true;
    if (!completer.isCompleted) {
      completer.complete(value);
    }
  }
}

void _clearFlutterImageCacheSafely() {
  try {
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
  } on Object {
    // Pure Dart unit tests without WidgetsBinding skip PaintingBinding cleanup.
  }
}

bool _isFlutterWidgetTestHost() {
  if (kReleaseMode || kProfileMode || kIsWeb) return false;
  try {
    return SchedulerBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
  } on Object {
    return false;
  }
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
/// - O(1) unlock and O(1) lock: unlock verifies PIN and loads the encrypted
///   metadata index off the UI isolate without decrypting all N media blobs;
///   individual photos decrypt lazily on demand into a bounded LRU cache that
///   is zeroized immediately on lock.
/// - Zero plaintext titles, captions, tags, people, or EXIF on disk.
class LockedFolderService {
  LockedFolderService({
    required LucidaStorageBackend storage,
    EnvelopeCipher? cipher,
    Clock? lockedClock,
    int pbkdf2Iterations = defaultPbkdf2Iterations,
    int maxCachedEntries = defaultMaxCachedEntries,
    int maxCachedBytes = defaultMaxCachedBytes,
    int maxConcurrentDecrypts = defaultMaxConcurrentDecrypts,
    bool? useBackgroundIsolates,
  })  : _storage = storage,
        _cipher = cipher ?? EnvelopeCipher(),
        _useIsolateCrypto = cipher == null &&
            !kIsWeb &&
            (useBackgroundIsolates ?? !_isFlutterWidgetTestHost()),
        _clock = lockedClock ?? const Clock(),
        _pbkdf2Iterations = pbkdf2Iterations,
        _maxCachedEntries = maxCachedEntries,
        _maxCachedBytes = maxCachedBytes,
        _maxConcurrentDecrypts = maxConcurrentDecrypts < 1
            ? 1
            : maxConcurrentDecrypts;

  static const String appDomain = 'lucida_locked';
  static const String defaultFolderName = 'General';
  static const int minPassphraseLength = 4;
  static const int defaultPbkdf2Iterations = 4096;
  static const int defaultMaxCachedEntries = 32;
  static const int defaultMaxCachedBytes = 32 * 1024 * 1024; // 32 MiB
  static const int defaultMaxConcurrentDecrypts = 2;

  /// Normalizes any user folder label or source folder into a clean, short
  /// display name and never exposes raw filesystem paths.
  static String normalizeFolderName(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return defaultFolderName;
    final segments = trimmed
        .split(RegExp(r'[/\\]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (segments.isEmpty) return defaultFolderName;
    final candidate = segments.last;
    if (candidate.isEmpty ||
        candidate.toLowerCase() == 'library' ||
        candidate.toLowerCase() == 'picked' ||
        candidate == '0') {
      return defaultFolderName;
    }
    return candidate;
  }

  static const String metaBlobKey = 'locked/meta.json';
  static const String indexBlobKey = 'locked/index.lclock';

  final LucidaStorageBackend _storage;
  final EnvelopeCipher _cipher;
  final bool _useIsolateCrypto;
  final Clock _clock;
  final int _pbkdf2Iterations;
  final int _maxCachedEntries;
  final int _maxCachedBytes;
  final int _maxConcurrentDecrypts;
  final Uuid _uuid = const Uuid();

  bool _isConfigured = false;
  int _lockedItemCount = 0;
  int _sessionEpoch = 0;
  Uint8List? _blobKey;
  Uint8List? _indexKey;
  final Map<String, LockedFolderEntry> _entries = <String, LockedFolderEntry>{};
  final LinkedHashMap<String, Uint8List> _decryptedBytesCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, _DecryptJob> _inFlightDecryptJobs = <String, _DecryptJob>{};
  final List<_DecryptJob> _pendingDecryptQueue = <_DecryptJob>[];
  int _activeDecryptCount = 0;
  int _peakConcurrentDecrypts = 0;
  int _cancelledDecryptCount = 0;
  bool _pumpScheduled = false;
  int _cachedBytesTotal = 0;
  final List<String> _customLockedFolders = <String>[];
  final List<MemoryReel> _customLockedReels = <MemoryReel>[];
  final Set<String> _dismissedLockedReelIds = <String>{};

  bool get isConfigured => _isConfigured;
  bool get isUnlocked => _blobKey != null && _indexKey != null;
  int get lockedItemCount => isUnlocked ? _entries.length : _lockedItemCount;
  int get cachedDecryptedEntryCount => _decryptedBytesCache.length;
  int get cachedDecryptedBytesTotal => _cachedBytesTotal;
  int get maxConcurrentDecrypts => _maxConcurrentDecrypts;
  int get activeDecryptCount => _activeDecryptCount;
  int get pendingDecryptCount => _pendingDecryptQueue.length;
  int get peakConcurrentDecrypts => _peakConcurrentDecrypts;
  int get cancelledDecryptCount => _cancelledDecryptCount;

  @visibleForTesting
  void resetDecryptMetrics() {
    _peakConcurrentDecrypts = _activeDecryptCount;
    _cancelledDecryptCount = 0;
  }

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

  /// Synchronously peeks cached decrypted bytes for [assetId] while unlocked
  /// and promotes it in the LRU cache. Always returns null when locked.
  Uint8List? peekDecryptedBytes(String assetId) {
    if (!isUnlocked) return null;
    final cached = _decryptedBytesCache.remove(assetId);
    if (cached != null) {
      _decryptedBytesCache[assetId] = cached;
    }
    return cached;
  }

  /// Unmodifiable snapshot of currently cached LRU decrypted bytes while
  /// unlocked. Empty when locked.
  Map<String, Uint8List> get decryptedBytesSnapshot {
    if (!isUnlocked) return const {};
    return Map<String, Uint8List>.unmodifiable(_decryptedBytesCache);
  }

  /// Sorted unique Private Vault folder names (combining custom folders and
  /// clean short folder names of locked entries). Strictly empty when locked.
  List<String> get lockedFolders {
    if (!isUnlocked) return const [];
    final byLower = <String, String>{};
    for (final folder in _customLockedFolders) {
      final clean = normalizeFolderName(folder);
      byLower.putIfAbsent(clean.toLowerCase(), () => clean);
    }
    for (final entry in _entries.values) {
      final clean = entry.effectiveFolderName;
      byLower.putIfAbsent(clean.toLowerCase(), () => clean);
    }
    final list = byLower.values.toList()
      ..sort((a, b) {
        if (a == defaultFolderName && b != defaultFolderName) return -1;
        if (b == defaultFolderName && a != defaultFolderName) return 1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });
    return List<String>.unmodifiable(list);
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
  /// verifier and AEAD vault subkeys off the UI isolate, persists ONLY salt +
  /// verifier hash (never plaintext PIN/passphrase), and leaves the folder
  /// unlocked.
  Future<void> setupPassphrase(String passphrase) async {
    final cleaned = passphrase.trim();
    if (cleaned.length < minPassphraseLength) {
      throw ArgumentError(
        'Passphrase or PIN must be at least $minPassphraseLength characters.',
      );
    }

    final salt = _randomBytes(16);
    final req = _SetupKeysRequest(
      passphrase: cleaned,
      salt: salt,
      iterations: _pbkdf2Iterations,
    );
    final keys = _useIsolateCrypto
        ? await compute(_setupKeysWorker, req)
        : await _setupKeysWorker(req);

    final metaMap = <String, Object?>{
      'version': 1,
      'appDomain': appDomain,
      'kdf': 'pbkdf2-hmac-sha512',
      'iterations': _pbkdf2Iterations,
      'saltB64': base64Encode(salt),
      'verifierB64': base64Encode(keys.verifier),
      'createdAt': _clock.now().toUtc().toIso8601String(),
    };
    await _storage.writeLockedBlob(
      metaBlobKey,
      Uint8List.fromList(utf8.encode(jsonEncode(metaMap))),
    );

    _sessionEpoch++;
    _cancelAllDecryptJobs();
    _zeroizeBytes(_blobKey);
    _zeroizeBytes(_indexKey);
    _clearDecryptedBytesCache();
    _blobKey = keys.blobKey;
    _indexKey = keys.indexKey;
    _entries.clear();
    _customLockedFolders.clear();
    _customLockedReels.clear();
    _dismissedLockedReelIds.clear();
    _isConfigured = true;
    _lockedItemCount = 0;

    await _persistEncryptedIndex();
  }

  /// Verifies [passphrase] against the stored salted PBKDF2-HMAC-SHA512
  /// verifier and loads ONLY the encrypted metadata index in O(1) disk reads
  /// (never decrypting all N photo blobs upfront). Returns `false` cleanly on
  /// wrong PIN without leaking key material or changing lock state.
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
    final rawIndex = await _storage.readLockedBlob(indexBlobKey);

    final _UnlockResult unlockResult;
    if (_useIsolateCrypto) {
      unlockResult = await compute(
        _unlockWorker,
        _UnlockRequest(
          passphrase: passphrase.trim(),
          salt: salt,
          storedVerifier: storedVerifier,
          iterations: iterations,
          rawIndex: rawIndex,
        ),
      );
    } else {
      unlockResult = await _unlockWithCustomCipher(
        passphrase: passphrase.trim(),
        salt: salt,
        storedVerifier: storedVerifier,
        iterations: iterations,
        rawIndex: rawIndex,
      );
    }

    if (!unlockResult.matched) {
      return false;
    }

    final loaded = <String, LockedFolderEntry>{};
    final loadedFolders = <String>[];
    final loadedReels = <MemoryReel>[];
    final loadedDismissedReels = <String>{};
    final idxMap = unlockResult.indexMap;
    if (idxMap != null) {
      final rawEntries = (idxMap['entries'] as List?) ?? const [];
      for (final item in rawEntries) {
        if (item is Map) {
          final entry = LockedFolderEntry.fromJson(
            Map<String, dynamic>.from(item),
          );
          loaded[entry.asset.id] = entry;
        }
      }
      final rawFolders =
          (idxMap['folders'] as List?)?.whereType<String>() ?? const [];
      for (final rawName in rawFolders) {
        final clean = normalizeFolderName(rawName);
        if (!loadedFolders.any(
          (f) => f.toLowerCase() == clean.toLowerCase(),
        )) {
          loadedFolders.add(clean);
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

    _sessionEpoch++;
    _cancelAllDecryptJobs();
    _zeroizeBytes(_blobKey);
    _zeroizeBytes(_indexKey);
    _clearDecryptedBytesCache();
    _blobKey = unlockResult.blobKey;
    _indexKey = unlockResult.indexKey;
    _entries
      ..clear()
      ..addAll(loaded);
    _customLockedFolders
      ..clear()
      ..addAll(loadedFolders);
    _customLockedReels
      ..clear()
      ..addAll(loadedReels);
    _dismissedLockedReelIds
      ..clear()
      ..addAll(loadedDismissedReels);
    _isConfigured = true;
    _lockedItemCount = _entries.length;
    return true;
  }

  Future<_UnlockResult> _unlockWithCustomCipher({
    required String passphrase,
    required Uint8List salt,
    required Uint8List storedVerifier,
    required int iterations,
    required Uint8List? rawIndex,
  }) async {
    final rootSecret = _pbkdf2HmacSha512Worker(
      password: utf8.encode(passphrase),
      salt: salt,
      iterations: iterations,
      keyLength: 32,
    );
    try {
      final candidateVerifier = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _kVerifierDomain,
      );
      final matches = _constantTimeEqualsBytes(
        candidateVerifier,
        storedVerifier,
      );
      _zeroizeBytes(candidateVerifier);
      if (!matches) {
        return const _UnlockResult(matched: false);
      }

      final blobKey = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _kBlobKeyDomain,
      );
      final indexKey = await KeyDerivation.deriveKey(
        rootSecret,
        domain: _kIndexKeyDomain,
      );

      Map<String, dynamic>? indexMap;
      if (rawIndex != null) {
        final decrypted = await _decryptBlobWithCipher(
          _cipher,
          rawIndex,
          key: indexKey,
          aad: _kIndexAad,
        );
        final decoded = jsonDecode(utf8.decode(decrypted.plaintext));
        if (decoded is! Map<String, dynamic>) {
          throw const LockedFolderIntegrityException(
            'Locked Folder index payload is not a JSON object.',
          );
        }
        indexMap = decoded;
      }
      return _UnlockResult(
        matched: true,
        blobKey: blobKey,
        indexKey: indexKey,
        indexMap: indexMap,
      );
    } finally {
      _zeroizeBytes(rootSecret);
    }
  }

  /// Immediately zeros all in-memory cryptographic keys, cancels all queued
  /// decryptions, and clears the bounded LRU decrypted byte cache, locked
  /// video key-frame cache, Flutter image cache, metadata entries, and locked
  /// reels in O(1) constant time with zero disk I/O.
  void lock() {
    final hadSensitiveState =
        isUnlocked ||
        _decryptedBytesCache.isNotEmpty ||
        _inFlightDecryptJobs.isNotEmpty ||
        _pendingDecryptQueue.isNotEmpty;
    _sessionEpoch++;
    _cancelAllDecryptJobs();
    _zeroizeBytes(_blobKey);
    _zeroizeBytes(_indexKey);
    _clearDecryptedBytesCache();
    VideoThumbnailCache.instance.evictLockedEntries();
    if (hadSensitiveState) {
      _clearFlutterImageCacheSafely();
    }
    _blobKey = null;
    _indexKey = null;
    _lockedItemCount = _entries.isNotEmpty ? _entries.length : _lockedItemCount;
    _entries.clear();
    _customLockedFolders.clear();
    _customLockedReels.clear();
    _dismissedLockedReelIds.clear();
  }

  /// Drops all queued decryption work cleanly (for example when backgrounding
  /// the app) without leaving any awaiting Future hanging.
  void cancelPendingDecrypts() {
    _cancelAllDecryptJobs();
  }

  void _cancelAllDecryptJobs() {
    final queued = List<_DecryptJob>.from(_pendingDecryptQueue);
    _pendingDecryptQueue.clear();
    for (final job in queued) {
      _cancelledDecryptCount++;
      job.activeWaiters = 0;
      job.completeSafe(null);
    }
    final inFlight = List<_DecryptJob>.from(_inFlightDecryptJobs.values);
    _inFlightDecryptJobs.clear();
    for (final job in inFlight) {
      job.activeWaiters = 0;
      job.completeSafe(null);
    }
  }

  void _clearDecryptedBytesCache() {
    for (final buf in _decryptedBytesCache.values) {
      _zeroizeBytes(buf);
    }
    _decryptedBytesCache.clear();
    _cachedBytesTotal = 0;
  }

  void _putDecryptedCache(String assetId, Uint8List bytes) {
    if (!isUnlocked) {
      _zeroizeBytes(bytes);
      return;
    }
    final existing = _decryptedBytesCache.remove(assetId);
    if (existing != null) {
      _cachedBytesTotal -= existing.length;
      if (!identical(existing, bytes)) {
        _zeroizeBytes(existing);
      }
    }
    if (bytes.length > _maxCachedBytes || _maxCachedEntries <= 0) {
      return;
    }
    while (_decryptedBytesCache.isNotEmpty &&
        (_decryptedBytesCache.length >= _maxCachedEntries ||
            _cachedBytesTotal + bytes.length > _maxCachedBytes)) {
      final oldestKey = _decryptedBytesCache.keys.first;
      final evicted = _decryptedBytesCache.remove(oldestKey);
      if (evicted != null) {
        _cachedBytesTotal -= evicted.length;
        _zeroizeBytes(evicted);
      }
    }
    _decryptedBytesCache[assetId] = bytes;
    _cachedBytesTotal += bytes.length;
  }

  void _removeDecryptedCache(String assetId) {
    final removed = _decryptedBytesCache.remove(assetId);
    if (removed != null) {
      _cachedBytesTotal -= removed.length;
      _zeroizeBytes(removed);
    }
  }

  /// Requests lazy bounded-concurrency decryption for [assetId] with LIFO
  /// viewport priority and cancellation support.
  ///
  /// When a grid tile scrolls off-screen, calling [LockedDecryptTask.cancel]
  /// removes queued work before touching disk or crypto workers.
  LockedDecryptTask requestDecryptedBytes(String assetId) {
    if (!isUnlocked) {
      return LockedDecryptTask(
        future: Future<Uint8List?>.value(null),
        onCancel: () {},
      );
    }
    final cached = peekDecryptedBytes(assetId);
    if (cached != null) {
      return LockedDecryptTask(
        future: Future<Uint8List?>.value(cached),
        onCancel: () {},
      );
    }

    var job = _inFlightDecryptJobs[assetId];
    if (job != null && !job.completed && job.epoch == _sessionEpoch) {
      job.activeWaiters++;
      if (!job.started) {
        // Promote to top of LIFO stack so newly visible tiles decrypt first.
        _pendingDecryptQueue.remove(job);
        _pendingDecryptQueue.add(job);
      }
    } else {
      job = _DecryptJob(assetId: assetId, epoch: _sessionEpoch)
        ..activeWaiters = 1;
      _inFlightDecryptJobs[assetId] = job;
      _pendingDecryptQueue.add(job);
      _scheduleDecryptPump();
    }

    final capturedJob = job;
    return LockedDecryptTask(
      future: capturedJob.completer.future,
      onCancel: () {
        if (capturedJob.completed) return;
        if (capturedJob.activeWaiters > 0) {
          capturedJob.activeWaiters--;
        }
        if (capturedJob.activeWaiters == 0 && !capturedJob.started) {
          _pendingDecryptQueue.remove(capturedJob);
          if (identical(_inFlightDecryptJobs[assetId], capturedJob)) {
            _inFlightDecryptJobs.remove(assetId);
          }
          _cancelledDecryptCount++;
          capturedJob.completeSafe(null);
        }
      },
    );
  }

  /// Lazily decrypts and caches image/video bytes for [assetId] in a background
  /// isolate while unlocked using bounded concurrency and LIFO viewport order.
  Future<Uint8List?> getDecryptedBytes(String assetId) {
    _requireUnlocked();
    return requestDecryptedBytes(assetId).future;
  }

  void _scheduleDecryptPump() {
    if (_pumpScheduled) return;
    _pumpScheduled = true;
    scheduleMicrotask(() {
      _pumpScheduled = false;
      _pumpDecryptQueue();
    });
  }

  void _pumpDecryptQueue() {
    while (_activeDecryptCount < _maxConcurrentDecrypts &&
        _pendingDecryptQueue.isNotEmpty) {
      // Pop from the end (LIFO) so tiles currently in the viewport win.
      final job = _pendingDecryptQueue.removeLast();
      if (job.completed) continue;
      if (job.activeWaiters <= 0 || !isUnlocked || job.epoch != _sessionEpoch) {
        if (identical(_inFlightDecryptJobs[job.assetId], job)) {
          _inFlightDecryptJobs.remove(job.assetId);
        }
        if (job.activeWaiters <= 0) {
          _cancelledDecryptCount++;
        }
        job.completeSafe(null);
        continue;
      }

      job.started = true;
      _activeDecryptCount++;
      if (_activeDecryptCount > _peakConcurrentDecrypts) {
        _peakConcurrentDecrypts = _activeDecryptCount;
      }
      unawaited(_runDecryptJob(job));
    }
  }

  Future<void> _runDecryptJob(_DecryptJob job) async {
    try {
      final bytes = await _decryptBytesForCache(job.assetId, job.epoch);
      if (job.activeWaiters <= 0 || !isUnlocked || job.epoch != _sessionEpoch) {
        job.completeSafe(null);
      } else {
        job.completeSafe(bytes);
      }
    } on Object {
      job.completeSafe(null);
    } finally {
      if (identical(_inFlightDecryptJobs[job.assetId], job)) {
        _inFlightDecryptJobs.remove(job.assetId);
      }
      _activeDecryptCount--;
      _pumpDecryptQueue();
    }
  }

  Future<Uint8List?> _decryptBytesForCache(String assetId, int epoch) async {
    if (!isUnlocked || _sessionEpoch != epoch) return null;
    final decrypted = await decryptLockedAsset(assetId);
    final bytes = decrypted.bytes;
    if (bytes == null) return null;
    if (!isUnlocked || _sessionEpoch != epoch) {
      _zeroizeBytes(bytes);
      return null;
    }
    _putDecryptedCache(assetId, bytes);
    return bytes;
  }

  /// Encrypts [asset]'s full sensitive metadata and raw image bytes (when
  /// available) into `locked/<assetId>.lclock` using binary-framed `KSL2`
  /// ChaCha20-Poly1305 AEAD and AAD `lucida:locked:<assetId>` off the UI
  /// isolate. Optionally shreds open source bytes.
  Future<LockedFolderEntry> lockAsset(
    PhotoAsset asset, {
    Uint8List? fileBytes,
    bool removeOpenBytes = true,
    bool persistIndex = true,
    String? folderName,
  }) async {
    _requireUnlocked();

    final sourceBytes =
        fileBytes ?? await _storage.readSourceFileBytes(asset.sourcePath);
    final now = _clock.now().toUtc();
    final resolvedFolder = normalizeFolderName(folderName ?? asset.folderName);

    final preservedAsset = asset.copyWith(
      isLocked: false,
      isArchived: false,
      clearArchivedAt: true,
      clearDeletedAt: true,
    );

    final metaMap = <String, Object?>{
      'version': 2,
      'lockedAt': now.toIso8601String(),
      'asset': preservedAsset.toJson(),
      'hasEncryptedBytes': sourceBytes != null,
      'openBytesRemoved': removeOpenBytes && sourceBytes != null,
      'folderName': resolvedFolder,
    };

    final sealed = await _sealAssetBlob(
      metaMap: metaMap,
      sourceBytes: sourceBytes,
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
      folderName: resolvedFolder,
    );
    _entries[asset.id] = entry;
    if (sourceBytes != null) {
      _putDecryptedCache(asset.id, Uint8List.fromList(sourceBytes));
    }
    _lockedItemCount = _entries.length;
    if (persistIndex) {
      await _persistEncryptedIndex();
    }
    return entry;
  }

  /// Encrypts multiple [assets] into the Locked Folder and persists the
  /// encrypted metadata index ONCE at the end instead of K times.
  Future<List<LockedFolderEntry>> lockAssets(
    List<PhotoAsset> assets, {
    bool removeOpenBytes = true,
  }) async {
    _requireUnlocked();
    final entries = <LockedFolderEntry>[];
    for (final asset in assets) {
      final entry = await lockAsset(
        asset,
        removeOpenBytes: removeOpenBytes,
        persistIndex: false,
      );
      entries.add(entry);
    }
    if (entries.isNotEmpty) {
      await _persistEncryptedIndex();
    }
    return entries;
  }

  /// Decrypts and verifies the AEAD blob for [assetId] without removing it from
  /// the Locked Folder. Transparently supports both legacy `KSL1` (JSON+base64)
  /// and binary-framed `KSL2` blobs, rejecting any 1-bit tamper or AAD
  /// mismatch.
  Future<({PhotoAsset asset, Uint8List? bytes, LockedFolderEntry entry})>
      decryptLockedAsset(String assetId) async {
    _requireUnlocked();
    final keySnapshot = Uint8List.fromList(_blobKey!);
    final sealed = await _storage.readLockedBlob(blobStorageKey(assetId));
    if (sealed == null) {
      _zeroizeBytes(keySnapshot);
      throw LockedFolderIntegrityException(
        'Encrypted Locked Folder blob is missing for "$assetId".',
      );
    }

    try {
      final _DecryptAssetResult parsed;
      if (_useIsolateCrypto) {
        parsed = await compute(
          _decryptAssetWorker,
          _DecryptAssetRequest(
            rawBlob: sealed,
            blobKey: keySnapshot,
            aad: blobAad(assetId),
          ),
        );
      } else {
        final decrypted = await _decryptBlobWithCipher(
          _cipher,
          sealed,
          key: keySnapshot,
          aad: blobAad(assetId),
        );
        final frame = _decodeAssetFrame(
          decrypted.formatVersion,
          decrypted.plaintext,
        );
        parsed = _DecryptAssetResult(meta: frame.meta, bytes: frame.bytes);
      }

      final blobAsset = PhotoAsset.fromJson(
        Map<String, dynamic>.from(parsed.meta['asset'] as Map),
      ).copyWith(isLocked: false);
      // Prefer authoritative in-index metadata when present so metadata-only
      // updates (favorite, rating, tags, edits, revisions) are always current
      // without re-encrypting multi-megabyte media blobs on every tap.
      final indexed = _entries[assetId];
      final effectiveAsset = indexed?.asset ?? blobAsset;
      final lockedAt = indexed?.lockedAt ??
          DateTime.parse(parsed.meta['lockedAt'] as String).toUtc();
      final bytes = parsed.bytes;
      final entry = LockedFolderEntry(
        asset: effectiveAsset,
        lockedAt: lockedAt,
        hasEncryptedBytes: bytes != null,
        openBytesRemoved:
            indexed?.openBytesRemoved ??
            ((parsed.meta['openBytesRemoved'] as bool?) ?? false),
        folderName: indexed?.folderName ??
            (parsed.meta['folderName'] as String?),
      );
      return (asset: effectiveAsset, bytes: bytes, entry: entry);
    } finally {
      _zeroizeBytes(keySnapshot);
    }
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
    _removeDecryptedCache(assetId);
    _removeAssetFromLockedReels(assetId);
    _lockedItemCount = _entries.length;
    await _persistEncryptedIndex();
    return (asset: decrypted.asset, bytes: decrypted.bytes);
  }

  /// Updates metadata, tags, favorites, ratings, or non-destructive edits on a
  /// locked photo while unlocked, appending a revision entry and persisting
  /// ONLY the encrypted `locked/index.lclock` metadata index without re-reading
  /// or re-encrypting multi-megabyte photo/video bytes.
  Future<LockedFolderEntry> updateLockedAsset(
    PhotoAsset updated, {
    String? customRevisionSummary,
  }) async {
    _requireUnlocked();
    final currentEntry = _entries[updated.id];
    if (currentEntry == null) {
      throw StateError('Locked photo not found: ${updated.id}');
    }
    final nextAsset = _recordLockedRevision(
      currentEntry.asset,
      updated.copyWith(isLocked: false),
      customSummary: customRevisionSummary,
    );

    final updatedEntry = LockedFolderEntry(
      asset: nextAsset,
      lockedAt: currentEntry.lockedAt,
      hasEncryptedBytes: currentEntry.hasEncryptedBytes,
      openBytesRemoved: currentEntry.openBytesRemoved,
      folderName: currentEntry.folderName,
    );
    _entries[nextAsset.id] = updatedEntry;
    await _persistEncryptedIndex();
    return updatedEntry;
  }

  /// Creates a named private folder stored strictly inside the encrypted
  /// `locked/index.lclock`.
  Future<String> createLockedFolder(String rawName) async {
    _requireUnlocked();
    final clean = normalizeFolderName(rawName);
    final existing = _customLockedFolders.firstWhere(
      (f) => f.toLowerCase() == clean.toLowerCase(),
      orElse: () => '',
    );
    if (existing.isNotEmpty) return existing;
    _customLockedFolders.add(clean);
    await _persistEncryptedIndex();
    return clean;
  }

  /// Moves a locked photo into [folderName] by updating only the encrypted
  /// `locked/index.lclock` in O(1) without touching encrypted media blobs.
  Future<LockedFolderEntry> moveLockedAssetToFolder(
    String assetId,
    String folderName,
  ) async {
    _requireUnlocked();
    final currentEntry = _entries[assetId];
    if (currentEntry == null) {
      throw StateError('Locked photo not found: $assetId');
    }
    final clean = normalizeFolderName(folderName);
    if (!_customLockedFolders.any(
      (f) => f.toLowerCase() == clean.toLowerCase(),
    )) {
      _customLockedFolders.add(clean);
    }
    final updatedEntry = currentEntry.copyWith(folderName: clean);
    _entries[assetId] = updatedEntry;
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
    Uint8List? bytes = peekDecryptedBytes(assetId);
    if (bytes == null && current.hasEncryptedBytes) {
      bytes = (await decryptLockedAsset(assetId)).bytes;
    }
    final bytesCopy = bytes == null ? null : Uint8List.fromList(bytes);
    await _storage.deleteLockedBlob(blobStorageKey(assetId));
    _entries.remove(assetId);
    _removeDecryptedCache(assetId);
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
          managedVaultPath:
              previous.storageMode == LibraryStorageMode.managedVersioned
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
        out[key] = (_useIsolateCrypto && raw.length >= 64 * 1024)
            ? await compute(_encodeBase64Worker, raw)
            : base64Encode(raw);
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
      'folders': _customLockedFolders,
      'reels': [for (final r in _customLockedReels) r.toJson()],
      'dismissedReelIds': _dismissedLockedReelIds.toList()..sort(),
    };
    final indexKeyCopy = Uint8List.fromList(_indexKey!);
    try {
      final Uint8List sealed;
      if (_useIsolateCrypto) {
        sealed = await compute(
          _encryptIndexWorker,
          _EncryptIndexRequest(indexMap: map, indexKey: indexKeyCopy),
        );
      } else {
        final bytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));
        sealed = await _encryptBlobWithCipher(
          _cipher,
          bytes,
          key: indexKeyCopy,
          aad: _kIndexAad,
          magic: _kLockedBlobMagicV1,
        );
      }
      await _storage.writeLockedBlob(indexBlobKey, sealed);
    } finally {
      _zeroizeBytes(indexKeyCopy);
    }
  }

  Future<Uint8List> _sealAssetBlob({
    required Map<String, Object?> metaMap,
    required Uint8List? sourceBytes,
    required Uint8List key,
    required String aad,
  }) async {
    final keyCopy = Uint8List.fromList(key);
    try {
      if (_useIsolateCrypto) {
        return await compute(
          _sealAssetWorker,
          _SealAssetRequest(
            metaMap: metaMap,
            sourceBytes: sourceBytes,
            blobKey: keyCopy,
            aad: aad,
          ),
        );
      }
      final frame = _encodeAssetV2Frame(
        metaMap: metaMap,
        sourceBytes: sourceBytes,
      );
      return await _encryptBlobWithCipher(
        _cipher,
        frame,
        key: keyCopy,
        aad: aad,
        magic: _kLockedBlobMagicV2,
      );
    } finally {
      _zeroizeBytes(keyCopy);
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
}
