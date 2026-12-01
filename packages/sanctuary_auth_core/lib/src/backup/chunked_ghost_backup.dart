import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:sanctuary_auth_core/src/backup/ghost_backup.dart';
import 'package:sanctuary_auth_core/src/crypto/envelope_cipher.dart';
import 'package:sanctuary_auth_core/src/exceptions.dart';

/// Magic bytes identifying an OpenHearth Backup stream: ASCII "OHBK".
const _magic = <int>[0x4F, 0x48, 0x42, 0x4B];

/// Wire-format version for chunked streaming OHBK containers.
const _versionChunked = 0x03;

/// Cipher suite identifier: ChaCha20-Poly1305 IETF.
const _suiteChaCha20Poly1305 = 0x01;

/// Fixed file header length: 4 magic + 1 version + 1 suite + 4 chunkSize + 4 flags.
const _headerLength = 14;

/// Per-chunk frame overhead: 4 plaintextLen + 1 isFinal + 12 nonce + 16 MAC.
const _chunkPrefixLength = 5;
const _nonceLength = 12;
const _macLength = 16;

/// Default chunk size (1 MiB) for streaming media and document vault archives.
const int defaultOhbkChunkSize = 1024 * 1024;

/// Minimum allowed chunk size (4 KiB).
const int minOhbkChunkSize = 4 * 1024;

/// Maximum allowed chunk size (8 MiB) to keep peak RAM bounded per chunk.
const int maxOhbkChunkSize = 8 * 1024 * 1024;

/// Streaming, chunked AEAD backup container (`OHBK` v3) for binary media and
/// document vaults without the 10 MiB ceiling of single-shot [GhostBackup].
///
/// Wire format (v3):
/// ```
/// File header (14 bytes):
///   [4B magic: "OHBK"]
///   [1B version: 0x03]
///   [1B cipher suite: 0x01 = ChaCha20-Poly1305 IETF]
///   [4B chunkSize (uint32 BE)]
///   [4B flags (uint32 BE, reserved = 0)]
///
/// Repeated 1..N chunk frames (final frame MUST have isFinal == 1):
///   [4B plaintextLength (uint32 BE, <= chunkSize)]
///   [1B isFinal (0x00 or 0x01)]
///   [12B nonce]
///   [16B Poly1305 MAC]
///   [plaintextLength bytes ciphertext]
/// ```
///
/// Every chunk binds AAD:
/// `header (14B) || utf8(context) || uint64_be(chunkIndex) || uint8(isFinal) || uint32_be(plaintextLength)`.
/// This prevents chunk reordering, dropping, duplication, truncation, and
/// cross-context substitution.
abstract final class ChunkedGhostBackup {
  /// Returns `true` when [bytes] starts with the `OHBK` v3 chunked header.
  static bool isChunkedOhbk(Uint8List bytes) {
    if (bytes.length < 6) return false;
    return bytes[0] == _magic[0] &&
        bytes[1] == _magic[1] &&
        bytes[2] == _magic[2] &&
        bytes[3] == _magic[3] &&
        bytes[4] == _versionChunked;
  }

  /// Encrypts [plaintextStream] into a chunked `OHBK` v3 byte stream.
  static Stream<Uint8List> exportStream(
    Stream<List<int>> plaintextStream,
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultGhostBackupContext,
    int chunkSize = defaultOhbkChunkSize,
  }) async* {
    if (chunkSize < minOhbkChunkSize || chunkSize > maxOhbkChunkSize) {
      throw RangeError.range(
        chunkSize,
        minOhbkChunkSize,
        maxOhbkChunkSize,
        'chunkSize',
      );
    }

    final header = _buildHeader(chunkSize);
    yield header;

    final pending = BytesBuilder(copy: false);
    var chunkIndex = 0;

    await for (final piece in plaintextStream) {
      if (piece.isEmpty) continue;
      pending.add(piece);

      // Keep at least one byte buffered if possible so we know accurately
      // whether a full chunk is final or followed by more bytes.
      while (pending.length > chunkSize) {
        final all = pending.takeBytes();
        final slice = Uint8List.sublistView(all, 0, chunkSize);
        final rest = Uint8List.sublistView(all, chunkSize);
        pending.add(rest);

        yield await _encryptChunk(
          plaintext: slice,
          header: header,
          context: context,
          chunkIndex: chunkIndex,
          isFinal: false,
          key: key,
          cipher: cipher,
        );
        chunkIndex++;
      }
    }

    // Emit final chunk (may be 0 bytes for an empty stream).
    final lastBytes = pending.takeBytes();
    yield await _encryptChunk(
      plaintext: lastBytes,
      header: header,
      context: context,
      chunkIndex: chunkIndex,
      isFinal: true,
      key: key,
      cipher: cipher,
    );
  }

  /// Decrypts a chunked `OHBK` v3 stream into plaintext byte chunks.
  ///
  /// Throws [BackupFormatException] on invalid headers, invalid chunk lengths,
  /// missing final chunk (truncation), or trailing bytes after the final chunk.
  /// Throws [CryptoException] on wrong key, wrong context, tampered ciphertext,
  /// or reordered/dropped chunks.
  static Stream<Uint8List> importStream(
    Stream<List<int>> encryptedStream,
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultGhostBackupContext,
  }) async* {
    final reader = _ChunkStreamReader(encryptedStream);
    try {
      final header = await reader.readExact(_headerLength);
      if (header == null) {
        throw BackupFormatException(
          'Chunked OHBK stream too short: expected $_headerLength-byte header',
        );
      }

      if (!listEquals(header.sublist(0, 4), _magic)) {
        throw BackupFormatException('Invalid magic bytes');
      }
      if (header[4] != _versionChunked) {
        throw BackupFormatException(
          'Unsupported chunked OHBK version: '
          '0x${header[4].toRadixString(16).padLeft(2, '0')}',
        );
      }
      if (header[5] != _suiteChaCha20Poly1305) {
        throw BackupFormatException(
          'Unsupported cipher suite: '
          '0x${header[5].toRadixString(16).padLeft(2, '0')}',
        );
      }

      final headerView = ByteData.sublistView(header);
      final chunkSize = headerView.getUint32(6, Endian.big);
      final flags = headerView.getUint32(10, Endian.big);
      if (chunkSize < minOhbkChunkSize || chunkSize > maxOhbkChunkSize) {
        throw BackupFormatException('Invalid chunkSize in header: $chunkSize');
      }
      if (flags != 0) {
        throw BackupFormatException('Unsupported OHBK v3 flags: $flags');
      }

      var chunkIndex = 0;
      var sawFinal = false;

      while (!sawFinal) {
        final prefix = await reader.readExact(_chunkPrefixLength);
        if (prefix == null) {
          throw BackupFormatException(
            'Unexpected end of chunked OHBK stream before final chunk',
          );
        }
        final prefixView = ByteData.sublistView(prefix);
        final plainLen = prefixView.getUint32(0, Endian.big);
        final isFinalByte = prefix[4];
        if (isFinalByte != 0 && isFinalByte != 1) {
          throw BackupFormatException(
            'Invalid chunk final flag: $isFinalByte',
          );
        }
        if (plainLen > chunkSize) {
          throw BackupFormatException(
            'Chunk $chunkIndex length $plainLen exceeds chunkSize $chunkSize',
          );
        }

        final isFinal = isFinalByte == 1;
        final bodyLen = _nonceLength + _macLength + plainLen;
        final body = await reader.readExact(bodyLen);
        if (body == null) {
          throw BackupFormatException(
            'Truncated chunk $chunkIndex: expected $bodyLen bytes',
          );
        }

        final nonce = Uint8List.sublistView(body, 0, _nonceLength);
        final mac = Uint8List.sublistView(
          body,
          _nonceLength,
          _nonceLength + _macLength,
        );
        final ciphertext = Uint8List.sublistView(
          body,
          _nonceLength + _macLength,
        );

        final aad = _buildChunkAad(
          header: header,
          context: context,
          chunkIndex: chunkIndex,
          isFinal: isFinal,
          plaintextLength: plainLen,
        );
        final plain = await cipher.decrypt(
          CipherEnvelope(nonce: nonce, ciphertext: ciphertext, mac: mac),
          key,
          additionalData: aad,
        );
        if (plain.isNotEmpty) {
          yield plain;
        }
        chunkIndex++;
        sawFinal = isFinal;
      }

      // Reject trailing unauthenticated bytes after the final chunk.
      if (await reader.hasMoreBytes()) {
        throw BackupFormatException(
          'Unexpected trailing bytes after final OHBK v3 chunk',
        );
      }
    } finally {
      await reader.cancel();
    }
  }

  /// Convenience in-memory helper for encrypting a buffer without the 10 MiB cap.
  static Future<Uint8List> exportBytes(
    Uint8List plaintext,
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultGhostBackupContext,
    int chunkSize = defaultOhbkChunkSize,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in exportStream(
      Stream<List<int>>.value(plaintext),
      key,
      cipher,
      context: context,
      chunkSize: chunkSize,
    )) {
      builder.add(chunk);
    }
    return builder.toBytes();
  }

  /// Convenience in-memory helper for decrypting a chunked `OHBK` v3 buffer.
  static Future<Uint8List> importBytes(
    Uint8List encrypted,
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultGhostBackupContext,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in importStream(
      Stream<List<int>>.value(encrypted),
      key,
      cipher,
      context: context,
    )) {
      builder.add(chunk);
    }
    return builder.toBytes();
  }

  static Uint8List _buildHeader(int chunkSize) {
    final header = Uint8List(_headerLength);
    header.setRange(0, 4, _magic);
    header[4] = _versionChunked;
    header[5] = _suiteChaCha20Poly1305;
    final bd = ByteData.sublistView(header);
    bd.setUint32(6, chunkSize, Endian.big);
    bd.setUint32(10, 0, Endian.big);
    return header;
  }

  static Uint8List _buildChunkAad({
    required Uint8List header,
    required String context,
    required int chunkIndex,
    required bool isFinal,
    required int plaintextLength,
  }) {
    final ctxBytes = utf8.encode(context);
    final out = Uint8List(header.length + ctxBytes.length + 13);
    out.setRange(0, header.length, header);
    out.setRange(header.length, header.length + ctxBytes.length, ctxBytes);
    final metaOffset = header.length + ctxBytes.length;
    final bd = ByteData.sublistView(out, metaOffset);
    // Write 64-bit unsigned chunkIndex as two 32-bit BE words (web-safe).
    bd.setUint32(0, (chunkIndex ~/ 0x100000000) & 0xffffffff, Endian.big);
    bd.setUint32(4, chunkIndex & 0xffffffff, Endian.big);
    out[metaOffset + 8] = isFinal ? 1 : 0;
    bd.setUint32(9, plaintextLength, Endian.big);
    return out;
  }

  static Future<Uint8List> _encryptChunk({
    required Uint8List plaintext,
    required Uint8List header,
    required String context,
    required int chunkIndex,
    required bool isFinal,
    required Uint8List key,
    required EnvelopeCipher cipher,
  }) async {
    final aad = _buildChunkAad(
      header: header,
      context: context,
      chunkIndex: chunkIndex,
      isFinal: isFinal,
      plaintextLength: plaintext.length,
    );
    final env = await cipher.encrypt(plaintext, key, additionalData: aad);

    final prefix = Uint8List(_chunkPrefixLength);
    ByteData.sublistView(prefix).setUint32(0, plaintext.length, Endian.big);
    prefix[4] = isFinal ? 1 : 0;

    final out = BytesBuilder(copy: false)
      ..add(prefix)
      ..add(env.nonce)
      ..add(env.mac)
      ..add(env.ciphertext);
    return out.toBytes();
  }
}

class _ChunkStreamReader {
  _ChunkStreamReader(Stream<List<int>> stream)
      : _iterator = StreamIterator<List<int>>(stream);

  final StreamIterator<List<int>> _iterator;
  Uint8List _buffer = Uint8List(0);
  int _offset = 0;
  bool _eof = false;

  int get _available => _buffer.length - _offset;

  Future<bool> _fillTo(int needed) async {
    if (_available >= needed) return true;
    if (_eof) return false;

    final builder = BytesBuilder(copy: false);
    if (_available > 0) {
      builder.add(Uint8List.sublistView(_buffer, _offset));
    }
    _buffer = Uint8List(0);
    _offset = 0;

    while (builder.length < needed) {
      final moved = await _iterator.moveNext();
      if (!moved) {
        _eof = true;
        break;
      }
      final next = _iterator.current;
      if (next.isNotEmpty) {
        builder.add(next);
      }
    }

    _buffer = builder.toBytes();
    _offset = 0;
    return _available >= needed;
  }

  Future<Uint8List?> readExact(int count) async {
    if (count == 0) return Uint8List(0);
    final ok = await _fillTo(count);
    if (!ok) return null;
    final out = Uint8List.fromList(
      Uint8List.sublistView(_buffer, _offset, _offset + count),
    );
    _offset += count;
    if (_offset == _buffer.length) {
      _buffer = Uint8List(0);
      _offset = 0;
    }
    return out;
  }

  Future<bool> hasMoreBytes() async {
    if (_available > 0) return true;
    return _fillTo(1);
  }

  Future<void> cancel() => _iterator.cancel();
}
