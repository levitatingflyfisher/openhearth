import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'library_storage.dart';

/// Magic header for seekable chunked AEAD Lucida Locked Folder blobs (`KSL3`).
const List<int> kKsl3Magic = [0x4B, 0x53, 0x4C, 0x33];

/// Format version byte for `KSL3`.
const int kKsl3Version = 1;

/// Fixed unencrypted prefix size in bytes (authenticated via header AAD).
const int kKsl3FixedPrefixLength = 36;

/// Poly1305 authentication tag length in bytes.
const int kKsl3MacLength = 16;

/// Nonce length for IETF ChaCha20-Poly1305 in bytes.
const int kKsl3NonceLength = 12;

/// Random per-file nonce prefix length stored in header bytes `[24..31]`.
const int kKsl3NoncePrefixLength = 8;

/// Default plaintext chunk size (256 KiB) balancing seek latency and RAM.
const int kKsl3DefaultChunkSize = 256 * 1024;

/// Allowed chunk size bounds (4 KiB to 4 MiB).
const int kKsl3MinChunkSize = 4 * 1024;
const int kKsl3MaxChunkSize = 4 * 1024 * 1024;

/// Maximum metadata header ciphertext length (4 MiB safety bound).
const int kKsl3MaxHeaderBoxLength = 4 * 1024 * 1024;

/// Thrown when a `KSL3` chunked AEAD blob fails structure, magic, MAC, or AAD
/// verification.
class ChunkedVaultIntegrityException implements Exception {
  const ChunkedVaultIntegrityException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'ChunkedVaultIntegrityException: $message';
}

/// Authenticated metadata header parsed from a `KSL3` chunked AEAD blob.
class ChunkedVaultHeader {
  const ChunkedVaultHeader({
    required this.chunkSize,
    required this.totalPlaintextSize,
    required this.chunkCount,
    required this.noncePrefix,
    required this.headerBoxLength,
    required this.mimeType,
    required this.meta,
  });

  final int chunkSize;
  final int totalPlaintextSize;
  final int chunkCount;
  final Uint8List noncePrefix;
  final int headerBoxLength;
  final String mimeType;
  final Map<String, dynamic> meta;

  /// Byte offset in the `.lclock` file where chunk 0 starts.
  int get chunksStartOffset => kKsl3FixedPrefixLength + headerBoxLength;

  /// Fixed disk stride (ciphertext + 16-byte MAC) for every full chunk.
  int get fullChunkDiskStride => chunkSize + kKsl3MacLength;

  /// Exact expected disk length of the entire `KSL3` blob.
  int get expectedDiskSize =>
      chunksStartOffset + (chunkCount * kKsl3MacLength) + totalPlaintextSize;

  /// Plaintext byte length of chunk [chunkIndex].
  int chunkPlaintextLength(int chunkIndex) {
    if (chunkIndex < 0 || chunkIndex >= chunkCount) {
      throw RangeError.index(chunkIndex, this, 'chunkIndex', null, chunkCount);
    }
    if (chunkIndex < chunkCount - 1) return chunkSize;
    return totalPlaintextSize - (chunkIndex * chunkSize);
  }

  /// Disk byte offset of chunk [chunkIndex] (ciphertext followed by 16-byte MAC).
  int chunkDiskOffset(int chunkIndex) {
    if (chunkIndex < 0 || chunkIndex >= chunkCount) {
      throw RangeError.index(chunkIndex, this, 'chunkIndex', null, chunkCount);
    }
    return chunksStartOffset + (chunkIndex * fullChunkDiskStride);
  }

  /// Disk byte length of chunk [chunkIndex] (`plainLen + 16`).
  int chunkDiskLength(int chunkIndex) =>
      chunkPlaintextLength(chunkIndex) + kKsl3MacLength;
}

/// Seekable chunked ChaCha20-Poly1305 AEAD cipher for large encrypted vault
/// media (especially videos).
///
/// Binary layout (`KSL3`):
/// - `[0..3]`   Magic `"KSL3"`
/// - `[4]`      Version (`1`)
/// - `[5]`      Flags (`0`)
/// - `[6..7]`   Reserved (`0x0000`)
/// - `[8..11]`  `chunkSize` (`uint32be`, default 256 KiB)
/// - `[12..19]` `totalPlaintextSize` (`uint64be`)
/// - `[20..23]` `chunkCount` (`uint32be`)
/// - `[24..31]` `noncePrefix` (8 random bytes)
/// - `[32..35]` `headerBoxLen` (`uint32be`, `headerCipherLen + 16`)
/// - `[36..36+headerBoxLen-1]` Header AEAD box `[ciphertext][mac16]`
/// - `[36+headerBoxLen..EOF]` Chunk `i` records `[ciphertext_i][mac16]`
///
/// Every chunk uses deterministic nonce `noncePrefix || uint32be(i)` and AAD
/// binding `assetId`, `chunkIndex`, `totalPlaintextSize`, `chunkSize`, and
/// `isFinal` so chunks cannot be swapped, reordered, truncated, or replayed
/// across assets while enabling O(1) random-access seeking in O(chunkSize) RAM.
abstract final class ChunkedVaultCipher {
  static final Chacha20 _aead = Chacha20.poly1305Aead();

  /// Returns true if [bytes] begins with the 4-byte `KSL3` magic header.
  static bool hasKsl3Magic(Uint8List bytes) {
    if (bytes.length < kKsl3Magic.length) return false;
    for (var i = 0; i < kKsl3Magic.length; i++) {
      if (bytes[i] != kKsl3Magic[i]) return false;
    }
    return true;
  }

  /// Infers a standard video MIME type from [fileName].
  static String inferVideoMimeType(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.mov')) return 'video/quicktime';
    if (lower.endsWith('.webm')) return 'video/webm';
    if (lower.endsWith('.mkv')) return 'video/x-matroska';
    if (lower.endsWith('.3gp') || lower.endsWith('.3gpp')) return 'video/3gpp';
    if (lower.endsWith('.avi')) return 'video/x-msvideo';
    if (lower.endsWith('.m4v') || lower.endsWith('.mp4')) return 'video/mp4';
    return 'video/mp4';
  }

  /// Computes the 12-byte deterministic nonce for the header box.
  static Uint8List headerNonce(Uint8List noncePrefix) {
    final out = Uint8List(kKsl3NonceLength)
      ..setRange(0, kKsl3NoncePrefixLength, noncePrefix);
    out[8] = 0xFF;
    out[9] = 0xFF;
    out[10] = 0xFF;
    out[11] = 0xFF;
    return out;
  }

  /// Computes the 12-byte deterministic nonce for data chunk [chunkIndex].
  static Uint8List chunkNonce(Uint8List noncePrefix, int chunkIndex) {
    final out = Uint8List(kKsl3NonceLength)
      ..setRange(0, kKsl3NoncePrefixLength, noncePrefix);
    final view = ByteData.sublistView(out);
    view.setUint32(8, chunkIndex, Endian.big);
    return out;
  }

  /// Computes the header AAD binding [assetId] and the 36-byte fixed prefix.
  static Uint8List headerAad(String assetId, Uint8List fixedPrefix) {
    final prefixLabel = utf8.encode('lucida:locked:$assetId:ksl3:header');
    final out = Uint8List(prefixLabel.length + fixedPrefix.length)
      ..setRange(0, prefixLabel.length, prefixLabel)
      ..setRange(
        prefixLabel.length,
        prefixLabel.length + fixedPrefix.length,
        fixedPrefix,
      );
    return out;
  }

  /// Computes per-chunk AAD binding [assetId], [chunkIndex],
  /// [totalPlaintextSize], [chunkSize], and [isFinal].
  static Uint8List chunkAad({
    required String assetId,
    required int chunkIndex,
    required int totalPlaintextSize,
    required int chunkSize,
    required bool isFinal,
  }) {
    final label = utf8.encode('lucida:locked:$assetId:ksl3:chunk:');
    final out = Uint8List(label.length + 17)
      ..setRange(0, label.length, label);
    final bd = ByteData.sublistView(out, label.length);
    bd.setUint32(0, chunkIndex, Endian.big);
    _writeUint64Be(bd, 4, totalPlaintextSize);
    bd.setUint32(12, chunkSize, Endian.big);
    out[label.length + 16] = isFinal ? 1 : 0;
    return out;
  }

  /// Seals in-memory [plaintextBytes] into a complete `KSL3` chunked AEAD blob.
  static Future<Uint8List> sealBytes({
    required String assetId,
    required Map<String, Object?> metaMap,
    required Uint8List plaintextBytes,
    required Uint8List key,
    required String mimeType,
    int chunkSize = kKsl3DefaultChunkSize,
    Uint8List? noncePrefixOverride,
  }) async {
    _validateSealInputs(
      key: key,
      chunkSize: chunkSize,
      totalPlaintextSize: plaintextBytes.length,
    );
    final builder = BytesBuilder(copy: false);
    final stream = sealFromByteStream(
      assetId: assetId,
      metaMap: metaMap,
      totalPlaintextSize: plaintextBytes.length,
      plaintextStream: Stream<List<int>>.value(plaintextBytes),
      key: key,
      mimeType: mimeType,
      chunkSize: chunkSize,
      noncePrefixOverride: noncePrefixOverride,
    );
    await for (final part in stream) {
      builder.add(part);
    }
    return builder.takeBytes();
  }

  /// Streams a local [sourceFile] directly into `KSL3` encrypted records with
  /// O(chunkSize) working memory.
  static Stream<Uint8List> sealFromFile({
    required String assetId,
    required Map<String, Object?> metaMap,
    required File sourceFile,
    required Uint8List key,
    required String mimeType,
    int chunkSize = kKsl3DefaultChunkSize,
    Uint8List? noncePrefixOverride,
  }) async* {
    final totalSize = await sourceFile.length();
    yield* sealFromByteStream(
      assetId: assetId,
      metaMap: metaMap,
      totalPlaintextSize: totalSize,
      plaintextStream: sourceFile.openRead(),
      key: key,
      mimeType: mimeType,
      chunkSize: chunkSize,
      noncePrefixOverride: noncePrefixOverride,
    );
  }

  /// Streams [plaintextStream] (whose exact length is [totalPlaintextSize])
  /// into `KSL3` encrypted header + fixed-stride chunk records in O(chunkSize)
  /// memory.
  static Stream<Uint8List> sealFromByteStream({
    required String assetId,
    required Map<String, Object?> metaMap,
    required int totalPlaintextSize,
    required Stream<List<int>> plaintextStream,
    required Uint8List key,
    required String mimeType,
    int chunkSize = kKsl3DefaultChunkSize,
    Uint8List? noncePrefixOverride,
  }) async* {
    _validateSealInputs(
      key: key,
      chunkSize: chunkSize,
      totalPlaintextSize: totalPlaintextSize,
    );
    final noncePrefix = noncePrefixOverride == null
        ? _randomBytes(kKsl3NoncePrefixLength)
        : Uint8List.fromList(noncePrefixOverride);
    if (noncePrefix.length != kKsl3NoncePrefixLength) {
      throw ArgumentError(
        'noncePrefix must be $kKsl3NoncePrefixLength bytes',
      );
    }

    final chunkCount = totalPlaintextSize == 0
        ? 0
        : (totalPlaintextSize + chunkSize - 1) ~/ chunkSize;

    final enrichedMeta = <String, Object?>{
      ...metaMap,
      'version': 3,
      'mimeType': mimeType,
      'chunkSize': chunkSize,
      'totalPlaintextSize': totalPlaintextSize,
    };
    final headerPlain = Uint8List.fromList(utf8.encode(jsonEncode(enrichedMeta)));
    final headerBoxLen = headerPlain.length + kKsl3MacLength;

    final fixedPrefix = Uint8List(kKsl3FixedPrefixLength);
    fixedPrefix.setRange(0, 4, kKsl3Magic);
    fixedPrefix[4] = kKsl3Version;
    fixedPrefix[5] = 0;
    fixedPrefix[6] = 0;
    fixedPrefix[7] = 0;
    final prefixData = ByteData.sublistView(fixedPrefix);
    prefixData.setUint32(8, chunkSize, Endian.big);
    _writeUint64Be(prefixData, 12, totalPlaintextSize);
    prefixData.setUint32(20, chunkCount, Endian.big);
    fixedPrefix.setRange(24, 32, noncePrefix);
    prefixData.setUint32(32, headerBoxLen, Endian.big);

    final secretKey = SecretKey(Uint8List.fromList(key));
    final headerSecretBox = await _aead.encrypt(
      headerPlain,
      secretKey: secretKey,
      nonce: headerNonce(noncePrefix),
      aad: headerAad(assetId, fixedPrefix),
    );
    _zeroize(headerPlain);

    final headerRecord = Uint8List(kKsl3FixedPrefixLength + headerBoxLen)
      ..setRange(0, kKsl3FixedPrefixLength, fixedPrefix)
      ..setRange(
        kKsl3FixedPrefixLength,
        kKsl3FixedPrefixLength + headerSecretBox.cipherText.length,
        headerSecretBox.cipherText,
      )
      ..setRange(
        kKsl3FixedPrefixLength + headerSecretBox.cipherText.length,
        kKsl3FixedPrefixLength + headerBoxLen,
        headerSecretBox.mac.bytes,
      );
    yield headerRecord;

    if (totalPlaintextSize == 0) {
      return;
    }

    final staging = Uint8List(chunkSize);
    var filled = 0;
    var chunkIndex = 0;
    var processedBytes = 0;

    try {
      await for (final incoming in plaintextStream) {
        var offset = 0;
        while (offset < incoming.length) {
          final space = chunkSize - filled;
          final toCopy =
              (incoming.length - offset) < space ? (incoming.length - offset) : space;
          staging.setRange(filled, filled + toCopy, incoming, offset);
          filled += toCopy;
          offset += toCopy;

          if (filled == chunkSize) {
            processedBytes += filled;
            final isFinal = chunkIndex == chunkCount - 1;
            yield await _encryptSingleChunk(
              secretKey: secretKey,
              plaintext: staging,
              assetId: assetId,
              noncePrefix: noncePrefix,
              chunkIndex: chunkIndex,
              totalPlaintextSize: totalPlaintextSize,
              chunkSize: chunkSize,
              isFinal: isFinal,
            );
            chunkIndex++;
            filled = 0;
          }
        }
      }

      if (filled > 0) {
        processedBytes += filled;
        final isFinal = chunkIndex == chunkCount - 1;
        yield await _encryptSingleChunk(
          secretKey: secretKey,
          plaintext: Uint8List.sublistView(staging, 0, filled),
          assetId: assetId,
          noncePrefix: noncePrefix,
          chunkIndex: chunkIndex,
          totalPlaintextSize: totalPlaintextSize,
          chunkSize: chunkSize,
          isFinal: isFinal,
        );
        chunkIndex++;
      }

      if (processedBytes != totalPlaintextSize || chunkIndex != chunkCount) {
        throw ChunkedVaultIntegrityException(
          'Source stream length mismatch while sealing KSL3 blob '
          '(expected $totalPlaintextSize bytes, got $processedBytes).',
        );
      }
    } finally {
      _zeroize(staging);
    }
  }

  static Future<Uint8List> _encryptSingleChunk({
    required SecretKey secretKey,
    required Uint8List plaintext,
    required String assetId,
    required Uint8List noncePrefix,
    required int chunkIndex,
    required int totalPlaintextSize,
    required int chunkSize,
    required bool isFinal,
  }) async {
    final box = await _aead.encrypt(
      plaintext,
      secretKey: secretKey,
      nonce: chunkNonce(noncePrefix, chunkIndex),
      aad: chunkAad(
        assetId: assetId,
        chunkIndex: chunkIndex,
        totalPlaintextSize: totalPlaintextSize,
        chunkSize: chunkSize,
        isFinal: isFinal,
      ),
    );
    final record = Uint8List(box.cipherText.length + kKsl3MacLength)
      ..setRange(0, box.cipherText.length, box.cipherText)
      ..setRange(
        box.cipherText.length,
        box.cipherText.length + kKsl3MacLength,
        box.mac.bytes,
      );
    return record;
  }

  /// Parses and authenticates the `KSL3` header using range reads.
  static Future<ChunkedVaultHeader> parseAndAuthenticateHeader({
    required String assetId,
    required Uint8List key,
    required int totalDiskSize,
    required Future<Uint8List?> Function(int offset, int length) readRange,
  }) async {
    if (key.length != 32) {
      throw ArgumentError('Key must be 32 bytes; got ${key.length}');
    }
    if (totalDiskSize < kKsl3FixedPrefixLength + kKsl3MacLength) {
      throw const ChunkedVaultIntegrityException(
        'KSL3 encrypted blob is truncated.',
      );
    }
    final prefix = await readRange(0, kKsl3FixedPrefixLength);
    if (prefix == null || prefix.length < kKsl3FixedPrefixLength) {
      throw const ChunkedVaultIntegrityException(
        'Failed to read KSL3 fixed prefix.',
      );
    }
    if (!hasKsl3Magic(prefix)) {
      throw const ChunkedVaultIntegrityException(
        'Invalid KSL3 magic header.',
      );
    }
    final version = prefix[4];
    if (version != kKsl3Version) {
      throw ChunkedVaultIntegrityException(
        'Unsupported KSL3 version: $version.',
      );
    }
    final bd = ByteData.sublistView(prefix);
    final chunkSize = bd.getUint32(8, Endian.big);
    final totalPlaintextSize = _readUint64Be(bd, 12);
    final chunkCount = bd.getUint32(20, Endian.big);
    final noncePrefix = Uint8List.fromList(Uint8List.sublistView(prefix, 24, 32));
    final headerBoxLen = bd.getUint32(32, Endian.big);

    if (chunkSize < kKsl3MinChunkSize || chunkSize > kKsl3MaxChunkSize) {
      throw ChunkedVaultIntegrityException(
        'Invalid KSL3 chunkSize: $chunkSize.',
      );
    }
    if (headerBoxLen < kKsl3MacLength || headerBoxLen > kKsl3MaxHeaderBoxLength) {
      throw ChunkedVaultIntegrityException(
        'Invalid KSL3 header box length: $headerBoxLen.',
      );
    }
    final expectedChunkCount = totalPlaintextSize == 0
        ? 0
        : (totalPlaintextSize + chunkSize - 1) ~/ chunkSize;
    if (chunkCount != expectedChunkCount) {
      throw const ChunkedVaultIntegrityException(
        'KSL3 chunkCount does not match totalPlaintextSize and chunkSize.',
      );
    }
    final expectedDisk = kKsl3FixedPrefixLength +
        headerBoxLen +
        (chunkCount * kKsl3MacLength) +
        totalPlaintextSize;
    if (totalDiskSize != expectedDisk) {
      throw ChunkedVaultIntegrityException(
        'KSL3 blob size mismatch (expected $expectedDisk, got $totalDiskSize).',
      );
    }

    final headerBox = await readRange(kKsl3FixedPrefixLength, headerBoxLen);
    if (headerBox == null || headerBox.length != headerBoxLen) {
      throw const ChunkedVaultIntegrityException(
        'KSL3 header box is truncated.',
      );
    }

    final cipherLen = headerBoxLen - kKsl3MacLength;
    final secretBox = SecretBox(
      Uint8List.sublistView(headerBox, 0, cipherLen),
      nonce: headerNonce(noncePrefix),
      mac: Mac(Uint8List.sublistView(headerBox, cipherLen, headerBoxLen)),
    );
    final List<int> headerPlain;
    try {
      headerPlain = await _aead.decrypt(
        secretBox,
        secretKey: SecretKey(Uint8List.fromList(key)),
        aad: headerAad(assetId, prefix),
      );
    } on SecretBoxAuthenticationError catch (e) {
      throw ChunkedVaultIntegrityException(
        'KSL3 header authentication failed: wrong key, AAD mismatch, or tampered header.',
        cause: e,
      );
    }

    final decoded = jsonDecode(utf8.decode(headerPlain));
    if (decoded is! Map<String, dynamic>) {
      throw const ChunkedVaultIntegrityException(
        'KSL3 header JSON is malformed.',
      );
    }
    final mimeType = (decoded['mimeType'] as String?) ?? 'video/mp4';
    return ChunkedVaultHeader(
      chunkSize: chunkSize,
      totalPlaintextSize: totalPlaintextSize,
      chunkCount: chunkCount,
      noncePrefix: noncePrefix,
      headerBoxLength: headerBoxLen,
      mimeType: mimeType,
      meta: decoded,
    );
  }

  /// Decrypts and authenticates a single chunk record `[ciphertext][mac16]`.
  static Future<Uint8List> decryptChunkRecord({
    required String assetId,
    required ChunkedVaultHeader header,
    required int chunkIndex,
    required Uint8List recordBytes,
    required SecretKey secretKey,
  }) async {
    final expectedDiskLen = header.chunkDiskLength(chunkIndex);
    if (recordBytes.length != expectedDiskLen) {
      throw ChunkedVaultIntegrityException(
        'KSL3 chunk $chunkIndex length mismatch '
        '(expected $expectedDiskLen, got ${recordBytes.length}).',
      );
    }
    final cipherLen = recordBytes.length - kKsl3MacLength;
    final isFinal = chunkIndex == header.chunkCount - 1;
    final secretBox = SecretBox(
      Uint8List.sublistView(recordBytes, 0, cipherLen),
      nonce: chunkNonce(header.noncePrefix, chunkIndex),
      mac: Mac(Uint8List.sublistView(recordBytes, cipherLen)),
    );
    try {
      final plain = await _aead.decrypt(
        secretBox,
        secretKey: secretKey,
        aad: chunkAad(
          assetId: assetId,
          chunkIndex: chunkIndex,
          totalPlaintextSize: header.totalPlaintextSize,
          chunkSize: header.chunkSize,
          isFinal: isFinal,
        ),
      );
      return Uint8List.fromList(plain);
    } on SecretBoxAuthenticationError catch (e) {
      throw ChunkedVaultIntegrityException(
        'KSL3 chunk $chunkIndex authentication failed: tampered ciphertext or wrong key.',
        cause: e,
      );
    }
  }

  static void _validateSealInputs({
    required Uint8List key,
    required int chunkSize,
    required int totalPlaintextSize,
  }) {
    if (key.length != 32) {
      throw ArgumentError('Key must be 32 bytes; got ${key.length}');
    }
    if (chunkSize < kKsl3MinChunkSize || chunkSize > kKsl3MaxChunkSize) {
      throw ArgumentError(
        'chunkSize must be between $kKsl3MinChunkSize and $kKsl3MaxChunkSize; '
        'got $chunkSize',
      );
    }
    if (totalPlaintextSize < 0) {
      throw ArgumentError('totalPlaintextSize must be non-negative');
    }
  }

  static void _writeUint64Be(ByteData bd, int byteOffset, int value) {
    final high = value ~/ 0x100000000;
    final low = value & 0xFFFFFFFF;
    bd.setUint32(byteOffset, high, Endian.big);
    bd.setUint32(byteOffset + 4, low, Endian.big);
  }

  static int _readUint64Be(ByteData bd, int byteOffset) {
    final high = bd.getUint32(byteOffset, Endian.big);
    final low = bd.getUint32(byteOffset + 4, Endian.big);
    return (high * 0x100000000) + low;
  }

  static Uint8List _randomBytes(int length) {
    final rng = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => rng.nextInt(256)),
    );
  }

  static void _zeroize(Uint8List buf) {
    for (var i = 0; i < buf.length; i++) {
      buf[i] = 0;
    }
  }
}

/// Random-access reader for an encrypted `KSL3` blob backed by
/// [LucidaStorageBackend] (using an open [RandomAccessFile] when on disk).
///
/// Maintains at most [maxCachedChunks] decrypted chunks in an LRU cache
/// (default 2 chunks = 512 KiB) and zeroizes all cached plaintext buffers and
/// key material immediately on [close].
class ChunkedVaultBlobReader {
  ChunkedVaultBlobReader._({
    required this.assetId,
    required this.blobKey,
    required this.header,
    required LucidaStorageBackend storage,
    required Uint8List keyCopy,
    RandomAccessFile? fileHandle,
    int maxCachedChunks = 2,
  })  : _storage = storage,
        _keyCopy = keyCopy,
        _secretKey = SecretKey(keyCopy),
        _fileHandle = fileHandle,
        _maxCachedChunks = maxCachedChunks < 1 ? 1 : maxCachedChunks;

  final String assetId;
  final String blobKey;
  final ChunkedVaultHeader header;

  final LucidaStorageBackend _storage;
  final Uint8List _keyCopy;
  final SecretKey _secretKey;
  RandomAccessFile? _fileHandle;
  final int _maxCachedChunks;
  final LinkedHashMap<int, Uint8List> _chunkCache =
      LinkedHashMap<int, Uint8List>();
  final Map<int, Future<Uint8List>> _inFlightChunks =
      <int, Future<Uint8List>>{};
  Future<void> _ioChain = Future<void>.value();
  bool _closed = false;

  int get totalSize => header.totalPlaintextSize;
  String get mimeType => header.mimeType;
  int get chunkSize => header.chunkSize;
  bool get isClosed => _closed;

  Future<T> _serializedIo<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _ioChain = _ioChain.then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Opens and authenticates the header of a `KSL3` blob without loading data
  /// chunks into memory.
  static Future<ChunkedVaultBlobReader> open({
    required LucidaStorageBackend storage,
    required String blobKey,
    required String assetId,
    required Uint8List key,
    int maxCachedChunks = 2,
  }) async {
    final keyCopy = Uint8List.fromList(key);
    RandomAccessFile? raf;
    try {
      final backingFile = await storage.resolveLockedBlobFile(blobKey);
      final int totalDiskSize;
      if (backingFile != null) {
        raf = await backingFile.open(mode: FileMode.read);
        totalDiskSize = await raf.length();
      } else {
        final len = await storage.lockedBlobLength(blobKey);
        if (len == null) {
          throw ChunkedVaultIntegrityException(
            'Encrypted KSL3 blob is missing for "$assetId".',
          );
        }
        totalDiskSize = len;
      }

      Future<Uint8List?> readRange(int offset, int length) async {
        final handle = raf;
        if (handle != null) {
          await handle.setPosition(offset);
          return handle.read(length);
        }
        return storage.readLockedBlobRange(blobKey, offset, length);
      }

      final header = await ChunkedVaultCipher.parseAndAuthenticateHeader(
        assetId: assetId,
        key: keyCopy,
        totalDiskSize: totalDiskSize,
        readRange: readRange,
      );

      return ChunkedVaultBlobReader._(
        assetId: assetId,
        blobKey: blobKey,
        header: header,
        storage: storage,
        keyCopy: keyCopy,
        fileHandle: raf,
        maxCachedChunks: maxCachedChunks,
      );
    } catch (_) {
      await raf?.close();
      ChunkedVaultCipher._zeroize(keyCopy);
      rethrow;
    }
  }

  /// Reads and decrypts a single chunk [chunkIndex], serializing file I/O,
  /// deduplicating concurrent requests for the same chunk, and caching up to
  /// [_maxCachedChunks] chunks in bounded O(1) memory.
  Future<Uint8List> readChunk(int chunkIndex) async {
    if (_closed) {
      throw StateError('ChunkedVaultBlobReader is closed.');
    }
    final cached = _chunkCache.remove(chunkIndex);
    if (cached != null) {
      _chunkCache[chunkIndex] = cached;
      return cached;
    }

    final existing = _inFlightChunks[chunkIndex];
    if (existing != null) {
      return existing;
    }

    final future = _readAndDecryptChunk(chunkIndex);
    _inFlightChunks[chunkIndex] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightChunks[chunkIndex], future)) {
        _inFlightChunks.remove(chunkIndex);
      }
    }
  }

  Future<Uint8List> _readAndDecryptChunk(int chunkIndex) async {
    final diskOffset = header.chunkDiskOffset(chunkIndex);
    final diskLen = header.chunkDiskLength(chunkIndex);
    final Uint8List? recordBytes = await _serializedIo<Uint8List?>(() async {
      if (_closed) return null;
      final handle = _fileHandle;
      if (handle != null) {
        await handle.setPosition(diskOffset);
        return handle.read(diskLen);
      }
      return _storage.readLockedBlobRange(
        blobKey,
        diskOffset,
        diskLen,
      );
    });
    if (_closed) {
      throw StateError('ChunkedVaultBlobReader is closed.');
    }
    if (recordBytes == null || recordBytes.length != diskLen) {
      throw ChunkedVaultIntegrityException(
        'KSL3 chunk $chunkIndex could not be read from storage.',
      );
    }

    final plain = await ChunkedVaultCipher.decryptChunkRecord(
      assetId: assetId,
      header: header,
      chunkIndex: chunkIndex,
      recordBytes: recordBytes,
      secretKey: _secretKey,
    );

    if (_closed) {
      ChunkedVaultCipher._zeroize(plain);
      throw StateError('ChunkedVaultBlobReader closed during decrypt.');
    }

    while (_chunkCache.length >= _maxCachedChunks && _chunkCache.isNotEmpty) {
      final oldestKey = _chunkCache.keys.first;
      final evicted = _chunkCache.remove(oldestKey);
      if (evicted != null) {
        ChunkedVaultCipher._zeroize(evicted);
      }
    }
    _chunkCache[chunkIndex] = plain;
    return plain;
  }

  /// Reads an arbitrary plaintext byte range `[start, endInclusive]` cleanly
  /// across any number of chunk boundaries.
  Future<Uint8List> readRange(int start, int endInclusive) async {
    if (_closed) {
      throw StateError('ChunkedVaultBlobReader is closed.');
    }
    if (totalSize == 0 || start > endInclusive) {
      return Uint8List(0);
    }
    if (start < 0 || endInclusive >= totalSize) {
      throw RangeError(
        'Range [$start..$endInclusive] out of bounds for size $totalSize',
      );
    }
    final totalToRead = endInclusive - start + 1;
    final out = Uint8List(totalToRead);
    var writeOffset = 0;
    await for (final slice in streamRange(start, endInclusive)) {
      out.setRange(writeOffset, writeOffset + slice.length, slice);
      writeOffset += slice.length;
    }
    return out;
  }

  /// Streams plaintext bytes covering `[start, endInclusive]` chunk-by-chunk
  /// with O(chunkSize) working memory.
  Stream<Uint8List> streamRange(int start, int endInclusive) async* {
    if (_closed) return;
    if (totalSize == 0 || start > endInclusive) return;
    if (start < 0 || endInclusive >= totalSize) {
      throw RangeError(
        'Range [$start..$endInclusive] out of bounds for size $totalSize',
      );
    }

    final firstChunk = start ~/ header.chunkSize;
    final lastChunk = endInclusive ~/ header.chunkSize;

    for (var chunkIdx = firstChunk; chunkIdx <= lastChunk; chunkIdx++) {
      if (_closed) return;
      final chunkPlain = await readChunk(chunkIdx);
      if (_closed) return;
      final chunkStartByte = chunkIdx * header.chunkSize;
      final sliceStart =
          start > chunkStartByte ? start - chunkStartByte : 0;
      final sliceEndExclusive = (endInclusive + 1) - chunkStartByte;
      final clampedEnd = sliceEndExclusive > chunkPlain.length
          ? chunkPlain.length
          : sliceEndExclusive;
      if (clampedEnd > sliceStart) {
        yield Uint8List.fromList(
          Uint8List.sublistView(chunkPlain, sliceStart, clampedEnd),
        );
      }
    }
  }

  /// Streams the entire decrypted file sequentially in O(chunkSize) memory.
  Stream<Uint8List> streamAll() {
    if (totalSize == 0) return const Stream<Uint8List>.empty();
    return streamRange(0, totalSize - 1);
  }

  /// Decrypts and returns all bytes (for restore/export of small/medium blobs).
  Future<Uint8List> readAllBytes() {
    if (totalSize == 0) return Future<Uint8List>.value(Uint8List(0));
    return readRange(0, totalSize - 1);
  }

  /// Closes the underlying file handle safely after any pending serialized
  /// read completes, and immediately zeroizes cached chunk buffers and key
  /// material.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final buf in _chunkCache.values) {
      ChunkedVaultCipher._zeroize(buf);
    }
    _chunkCache.clear();
    try {
      await _serializedIo<void>(() async {
        final handle = _fileHandle;
        _fileHandle = null;
        await handle?.close();
      });
    } finally {
      ChunkedVaultCipher._zeroize(_keyCopy);
    }
  }
}
