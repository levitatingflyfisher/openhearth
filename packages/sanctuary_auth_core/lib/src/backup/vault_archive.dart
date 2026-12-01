import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:sanctuary_auth_core/src/exceptions.dart';

/// Magic bytes for a framed OpenHearth Vault Archive: ASCII "OHVA".
const _archiveMagic = <int>[0x4F, 0x48, 0x56, 0x41];
const _archiveVersion = 0x01;
const _maxManifestBytes = 16 * 1024 * 1024;
const _maxEntryNameBytes = 4096;

/// One named raw binary blob entry inside a [VaultArchiveCodec] stream.
class VaultArchiveEntry {
  VaultArchiveEntry({
    required this.name,
    required this.byteLength,
    required this.openRead,
  }) {
    if (name.isEmpty) {
      throw ArgumentError.value(name, 'name', 'must not be empty');
    }
    if (byteLength < 0) {
      throw ArgumentError.value(byteLength, 'byteLength', 'must be >= 0');
    }
  }

  /// Convenience constructor for an in-memory binary blob.
  factory VaultArchiveEntry.fromBytes({
    required String name,
    required Uint8List bytes,
  }) =>
      VaultArchiveEntry(
        name: name,
        byteLength: bytes.length,
        openRead: () => Stream<Uint8List>.value(bytes),
      );

  final String name;
  final int byteLength;
  final Stream<List<int>> Function() openRead;
}

/// Callback invoked for each streamed binary entry during archive decode.
typedef VaultArchiveEntryHandler = Future<void> Function(
  String name,
  int byteLength,
  Stream<Uint8List> data,
);

/// Pure-binary streaming manifest + raw blob container (`OHVA` v1) designed to
/// feed directly into [ChunkedGhostBackup.exportStream] and out of
/// [ChunkedGhostBackup.importStream] with zero base64 inflation.
///
/// Wire format:
/// ```
/// [4B magic "OHVA"]
/// [1B version 0x01]
/// [4B manifestLength (uint32 BE)]
/// [manifestLength bytes UTF-8 JSON object]
/// [4B entryCount (uint32 BE)]
/// For each entry:
///   [4B nameLength (uint32 BE)]
///   [nameLength bytes UTF-8 entry name]
///   [8B byteLength (uint64 BE)]
///   [byteLength raw binary bytes]
/// ```
abstract final class VaultArchiveCodec {
  /// Encodes [manifest] and raw binary [entries] into a framed byte stream.
  static Stream<Uint8List> encodeStream({
    required Map<String, Object?> manifest,
    required List<VaultArchiveEntry> entries,
  }) async* {
    final manifestBytes = Uint8List.fromList(utf8.encode(jsonEncode(manifest)));
    if (manifestBytes.length > _maxManifestBytes) {
      throw BackupFormatException(
        'Archive manifest exceeds maximum $_maxManifestBytes bytes',
      );
    }

    final header = Uint8List(9);
    header.setRange(0, 4, _archiveMagic);
    header[4] = _archiveVersion;
    ByteData.sublistView(header).setUint32(5, manifestBytes.length, Endian.big);
    yield header;
    yield manifestBytes;

    final countBuf = Uint8List(4);
    ByteData.sublistView(countBuf).setUint32(0, entries.length, Endian.big);
    yield countBuf;

    for (final entry in entries) {
      final nameBytes = Uint8List.fromList(utf8.encode(entry.name));
      if (nameBytes.isEmpty || nameBytes.length > _maxEntryNameBytes) {
        throw BackupFormatException(
          'Invalid archive entry name length: ${nameBytes.length}',
        );
      }

      final entryHeader = Uint8List(4 + nameBytes.length + 8);
      final bd = ByteData.sublistView(entryHeader);
      bd.setUint32(0, nameBytes.length, Endian.big);
      entryHeader.setRange(4, 4 + nameBytes.length, nameBytes);
      final lenOffset = 4 + nameBytes.length;
      bd.setUint32(
        lenOffset,
        (entry.byteLength ~/ 0x100000000) & 0xffffffff,
        Endian.big,
      );
      bd.setUint32(lenOffset + 4, entry.byteLength & 0xffffffff, Endian.big);
      yield entryHeader;

      var written = 0;
      await for (final chunk in entry.openRead()) {
        if (chunk.isEmpty) continue;
        written += chunk.length;
        if (written > entry.byteLength) {
          throw BackupFormatException(
            'Entry "${entry.name}" yielded more than declared '
            '${entry.byteLength} bytes',
          );
        }
        yield chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
      }
      if (written != entry.byteLength) {
        throw BackupFormatException(
          'Entry "${entry.name}" yielded $written bytes, expected '
          '${entry.byteLength}',
        );
      }
    }
  }

  /// Decodes a framed `OHVA` v1 stream, invoking [onEntry] for each binary
  /// entry sequentially so callers can write blobs straight to disk without
  /// holding the entire archive in RAM.
  ///
  /// Returns the decoded JSON manifest map.
  static Future<Map<String, dynamic>> decodeStream(
    Stream<List<int>> stream, {
    required VaultArchiveEntryHandler onEntry,
  }) async {
    final reader = _ArchiveStreamReader(stream);
    try {
      final header = await reader.readExact(9);
      if (header == null) {
        throw BackupFormatException('Archive stream too short for header');
      }
      if (!listEquals(header.sublist(0, 4), _archiveMagic)) {
        throw BackupFormatException('Invalid vault archive magic bytes');
      }
      if (header[4] != _archiveVersion) {
        throw BackupFormatException(
          'Unsupported vault archive version: ${header[4]}',
        );
      }
      final manifestLen = ByteData.sublistView(header).getUint32(5, Endian.big);
      if (manifestLen > _maxManifestBytes) {
        throw BackupFormatException(
          'Archive manifest too large: $manifestLen bytes',
        );
      }
      final manifestBytes = await reader.readExact(manifestLen);
      if (manifestBytes == null) {
        throw BackupFormatException('Truncated archive manifest');
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(manifestBytes));
      } on Object {
        throw BackupFormatException('Archive manifest is not valid JSON');
      }
      if (decoded is! Map<String, dynamic>) {
        throw BackupFormatException('Archive manifest must be a JSON object');
      }

      final countBytes = await reader.readExact(4);
      if (countBytes == null) {
        throw BackupFormatException('Truncated archive entry count');
      }
      final entryCount =
          ByteData.sublistView(countBytes).getUint32(0, Endian.big);

      for (var i = 0; i < entryCount; i++) {
        final nameLenBytes = await reader.readExact(4);
        if (nameLenBytes == null) {
          throw BackupFormatException('Truncated entry $i name length');
        }
        final nameLen =
            ByteData.sublistView(nameLenBytes).getUint32(0, Endian.big);
        if (nameLen == 0 || nameLen > _maxEntryNameBytes) {
          throw BackupFormatException(
            'Invalid entry $i name length: $nameLen',
          );
        }
        final nameBytes = await reader.readExact(nameLen);
        if (nameBytes == null) {
          throw BackupFormatException('Truncated entry $i name');
        }
        final name = utf8.decode(nameBytes);

        final sizeBytes = await reader.readExact(8);
        if (sizeBytes == null) {
          throw BackupFormatException('Truncated entry "$name" size');
        }
        final sizeBd = ByteData.sublistView(sizeBytes);
        final hi = sizeBd.getUint32(0, Endian.big);
        final lo = sizeBd.getUint32(4, Endian.big);
        final byteLength = hi * 0x100000000 + lo;

        var consumed = 0;
        Stream<Uint8List> entryStream() async* {
          var remaining = byteLength;
          while (remaining > 0) {
            final toRead = remaining > 65536 ? 65536 : remaining;
            final chunk = await reader.readUpTo(toRead);
            if (chunk == null || chunk.isEmpty) {
              throw BackupFormatException(
                'Truncated binary payload for entry "$name"',
              );
            }
            remaining -= chunk.length;
            consumed += chunk.length;
            yield chunk;
          }
        }

        await onEntry(name, byteLength, entryStream());
        if (consumed < byteLength) {
          // Drain unread bytes if handler skipped them so stream stays aligned.
          var left = byteLength - consumed;
          while (left > 0) {
            final toRead = left > 65536 ? 65536 : left;
            final chunk = await reader.readUpTo(toRead);
            if (chunk == null || chunk.isEmpty) {
              throw BackupFormatException(
                'Truncated binary payload for entry "$name"',
              );
            }
            left -= chunk.length;
          }
        }
      }

      if (await reader.hasMoreBytes()) {
        throw BackupFormatException(
          'Unexpected trailing bytes after vault archive entries',
        );
      }
      return decoded;
    } finally {
      await reader.cancel();
    }
  }
}

class _ArchiveStreamReader {
  _ArchiveStreamReader(Stream<List<int>> stream)
      : _iterator = StreamIterator<List<int>>(stream);

  final StreamIterator<List<int>> _iterator;
  Uint8List _buffer = Uint8List(0);
  int _offset = 0;
  bool _eof = false;

  int get _available => _buffer.length - _offset;

  Future<bool> _ensureAtLeastOne() async {
    if (_available > 0) return true;
    if (_eof) return false;
    while (true) {
      final moved = await _iterator.moveNext();
      if (!moved) {
        _eof = true;
        return false;
      }
      final next = _iterator.current;
      if (next.isNotEmpty) {
        _buffer = next is Uint8List ? next : Uint8List.fromList(next);
        _offset = 0;
        return true;
      }
    }
  }

  Future<Uint8List?> readUpTo(int maxBytes) async {
    if (maxBytes <= 0) return Uint8List(0);
    if (!await _ensureAtLeastOne()) return null;
    final take = _available < maxBytes ? _available : maxBytes;
    final out = Uint8List.fromList(
      Uint8List.sublistView(_buffer, _offset, _offset + take),
    );
    _offset += take;
    if (_offset == _buffer.length) {
      _buffer = Uint8List(0);
      _offset = 0;
    }
    return out;
  }

  Future<Uint8List?> readExact(int count) async {
    if (count == 0) return Uint8List(0);
    final builder = BytesBuilder(copy: false);
    var remaining = count;
    while (remaining > 0) {
      final chunk = await readUpTo(remaining);
      if (chunk == null) return null;
      builder.add(chunk);
      remaining -= chunk.length;
    }
    return builder.toBytes();
  }

  Future<bool> hasMoreBytes() => _ensureAtLeastOne();

  Future<void> cancel() => _iterator.cancel();
}
