// state_store_native: the device (dart:io) state blob store.
//
// Atomicity: [write] writes to a unique per-write temp file
// (state.v1.enc.<seq>.<nonce>.tmp), flushes, then renames over the real file
// so a kill mid-write leaves the previous state intact (POSIX rename
// semantics). Stray temp files from prior crashes are cleaned once at
// startup/init and in [clear], never inside [read].
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sodium/sodium.dart' show Sodium;

import 'state_store.dart';

const _stateFileName = 'state.v1.enc';

/// Bootstrap's platform-selected constructor (mirrored on web). Returns the
/// device store: an [EncryptedStateStore] over a file in [directory].
StateStore createPersistentStateStore(
  Sodium sodium, {
  required String directory,
  required Uint8List stateKey,
  Map<String, Object?> Function(Map<String, Object?>)? migrate,
}) =>
    EncryptedFileStateStore(sodium,
        directory: directory, stateKey: stateKey, migrate: migrate);

/// The atomic file blob store. Cleans stray temp files once at startup/init
/// and uses unique per-write temp filenames so concurrent reads never race
/// with in-flight writes.
class FileStateBlobStore implements StateBlobStore {
  static final Random _rng = Random.secure();

  final String directory;
  int _writeSeq = 0;

  FileStateBlobStore(this.directory) {
    _cleanStrayTempsSync();
  }

  File get _file => File('$directory/$_stateFileName');

  static bool _isTempName(String name) =>
      name == '$_stateFileName.tmp' ||
      (name.startsWith('$_stateFileName.') && name.endsWith('.tmp'));

  String _nextTempPath() {
    final nonce = _rng.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    final seq = _writeSeq++;
    return '$directory/$_stateFileName.$seq.$nonce.tmp';
  }

  void _cleanStrayTempsSync() {
    final dir = Directory(directory);
    if (!dir.existsSync()) return;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.path.split(Platform.pathSeparator).last;
      if (_isTempName(name)) {
        try {
          entity.deleteSync();
        } on FileSystemException {
          // Best-effort cleanup of leftover crash residue.
        }
      }
    }
  }

  @override
  Future<Uint8List?> read() async {
    if (!await _file.exists()) return null;
    return _file.readAsBytes();
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final tmp = File(_nextTempPath());
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(_file.path); // atomic on POSIX
    } on Object {
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // Best-effort cleanup of our own failed temp file.
      }
      rethrow;
    }
  }

  @override
  Future<void> clear() async {
    final dir = Directory(directory);
    if (await dir.exists()) {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.path.split(Platform.pathSeparator).last;
        if (_isTempName(name)) {
          try {
            await entity.delete();
          } on FileSystemException {
            // Ignore concurrent removal.
          }
        }
      }
    }
    if (await _file.exists()) await _file.delete();
  }
}

/// The device state store, unchanged in name and constructor for the W3 test
/// suite and bootstrap: file-backed [EncryptedStateStore].
class EncryptedFileStateStore extends EncryptedStateStore {
  EncryptedFileStateStore(
    super.sodium, {
    required String directory,
    required super.stateKey,
    super.migrate,
  }) : super(blobs: FileStateBlobStore(directory));
}
