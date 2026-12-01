import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// Local binary blob persistence backend for encrypted Folio vault artifacts.
abstract class VaultStorageBackend {
  Future<Uint8List?> read(String key);
  Future<void> write(String key, Uint8List bytes);
  Future<void> delete(String key);
  Future<List<String>> listKeys();
}

/// Pure in-memory storage backend used in deterministic unit and widget tests.
class InMemoryVaultStorage implements VaultStorageBackend {
  final Map<String, Uint8List> _entries = <String, Uint8List>{};

  @override
  Future<Uint8List?> read(String key) async {
    final value = _entries[key];
    return value == null ? null : Uint8List.fromList(value);
  }

  @override
  Future<void> write(String key, Uint8List bytes) async {
    _entries[key] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> delete(String key) async {
    _entries.remove(key);
  }

  @override
  Future<List<String>> listKeys() async => _entries.keys.toList()..sort();

  /// Returns raw ciphertext bytes stored for [key] so tests can tamper with disk state.
  Uint8List? debugRawBytes(String key) => _entries[key];

  /// Replaces raw bytes stored for [key] to simulate on-disk tampering.
  void debugOverwriteRawBytes(String key, Uint8List bytes) {
    _entries[key] = Uint8List.fromList(bytes);
  }
}

/// File-backed encrypted blob storage under the app's local documents folder.
class FileVaultStorage implements VaultStorageBackend {
  FileVaultStorage({Future<Directory> Function()? directoryProvider})
      : _directoryProvider = directoryProvider ?? _defaultVaultDirectory;

  final Future<Directory> Function() _directoryProvider;

  static Future<Directory> _defaultVaultDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}folio_vault');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static final _safeKeyPattern = RegExp(r'^[A-Za-z0-9._-]+$');

  String _validateKey(String key) {
    if (key.isEmpty || !_safeKeyPattern.hasMatch(key)) {
      throw ArgumentError.value(key, 'key', 'Invalid vault storage key');
    }
    return key;
  }

  Future<File> _fileFor(String key) async {
    final safe = _validateKey(key);
    final dir = await _directoryProvider();
    return File('${dir.path}${Platform.pathSeparator}$safe');
  }

  @override
  Future<Uint8List?> read(String key) async {
    final file = await _fileFor(key);
    if (!await file.exists()) return null;
    return await file.readAsBytes();
  }

  @override
  Future<void> write(String key, Uint8List bytes) async {
    final file = await _fileFor(key);
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<void> delete(String key) async {
    final file = await _fileFor(key);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<List<String>> listKeys() async {
    final dir = await _directoryProvider();
    if (!await dir.exists()) return const [];
    final entries = await dir.list().toList();
    final names = <String>[];
    for (final entity in entries) {
      if (entity is File) {
        final name = entity.uri.pathSegments.last;
        if (!name.endsWith('.tmp')) {
          names.add(name);
        }
      }
    }
    names.sort();
    return names;
  }
}
