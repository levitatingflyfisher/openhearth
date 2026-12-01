import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Persistence backend for Lucida's in-place catalog index, virtual/disk
/// file reads (used for SHA-256 dedup and bit-rot checksum audits), and
/// encrypted Locked Folder blobs.
abstract class LucidaStorageBackend {
  Future<String?> readCatalogJson();
  Future<void> writeCatalogJson(String jsonText);

  /// Reads raw bytes of an indexed in-place photo at [sourcePath], or null if
  /// the file is missing or unreadable.
  Future<Uint8List?> readSourceFileBytes(String sourcePath);

  /// Writes raw bytes back to [sourcePath] when restoring an asset from the
  /// Locked Folder back into the open library.
  Future<void> writeSourceFileBytes(String sourcePath, Uint8List bytes);

  /// Removes open unencrypted bytes at [sourcePath] after a photo is sealed
  /// into the AEAD Locked Folder.
  Future<void> deleteSourceFileBytes(String sourcePath);

  /// Writes an XMP or JSON sidecar beside an asset or inside the vault sidecar
  /// folder.
  Future<void> writeSidecar(String sidecarPath, String content);

  /// Reads a previously written sidecar string, or null if absent.
  Future<String?> readSidecar(String sidecarPath);

  /// Reads an encrypted Locked Folder blob at relative [blobKey] (for example
  /// `locked/meta.json` or `locked/<assetId>.lclock`).
  Future<Uint8List?> readLockedBlob(String blobKey);

  /// Atomically writes an encrypted Locked Folder blob at relative [blobKey].
  Future<void> writeLockedBlob(String blobKey, Uint8List bytes);

  /// Deletes an encrypted Locked Folder blob at relative [blobKey].
  Future<void> deleteLockedBlob(String blobKey);

  /// Lists all relative Locked Folder blob keys stored under `locked/`.
  Future<List<String>> listLockedBlobKeys();

  /// Copies an untouched original photo into Lucida's organized local vault
  /// under [relativePath] (for example `2026/06/a1b2c3d4_IMG_1024.jpg`) when
  /// running in Manage & Organize Originals mode. Returns the stored path.
  Future<String> writeManagedOriginal(String relativePath, Uint8List bytes);
}

/// Local filesystem storage backend. Keeps originals in-place and stores only
/// the catalog index, optional sidecars, and encrypted Locked Folder blobs
/// locally.
class FileLucidaStorage implements LucidaStorageBackend {
  FileLucidaStorage({this.overrideRootDir});

  final Directory? overrideRootDir;
  Future<Directory>? _cachedRootDirFuture;
  Future<Directory>? _cachedLockedDirFuture;

  Future<Directory> _rootDir() {
    final existing = _cachedRootDirFuture;
    if (existing != null) return existing;
    final future = _resolveRootDir().catchError((Object err, StackTrace st) {
      _cachedRootDirFuture = null;
      Error.throwWithStackTrace(err, st);
    });
    _cachedRootDirFuture = future;
    return future;
  }

  Future<Directory> _resolveRootDir() async {
    if (overrideRootDir != null) {
      if (!await overrideRootDir!.exists()) {
        await overrideRootDir!.create(recursive: true);
      }
      return overrideRootDir!;
    }
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(appDir.path, 'lucida_vault'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _lockedDir() {
    final existing = _cachedLockedDirFuture;
    if (existing != null) return existing;
    final future = _resolveLockedDir().catchError((Object err, StackTrace st) {
      _cachedLockedDirFuture = null;
      Error.throwWithStackTrace(err, st);
    });
    _cachedLockedDirFuture = future;
    return future;
  }

  Future<Directory> _resolveLockedDir() async {
    final root = await _rootDir();
    final lockedRoot = Directory(p.join(root.path, 'locked'));
    if (!await lockedRoot.exists()) {
      await lockedRoot.create(recursive: true);
    }
    return lockedRoot;
  }

  Future<File> _lockedBlobFile(String blobKey) async {
    final lockedRoot = await _lockedDir();
    final cleanName = blobKey.startsWith('locked/')
        ? blobKey.substring('locked/'.length)
        : blobKey;
    final sanitized = cleanName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return File(p.join(lockedRoot.path, sanitized));
  }

  @override
  Future<String?> readCatalogJson() async {
    final root = await _rootDir();
    final file = File(p.join(root.path, 'catalog.json'));
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  @override
  Future<void> writeCatalogJson(String jsonText) async {
    final root = await _rootDir();
    final file = File(p.join(root.path, 'catalog.json'));
    final tmp = File(p.join(root.path, 'catalog.json.tmp'));
    await tmp.writeAsString(jsonText);
    await tmp.rename(file.path);
  }

  @override
  Future<Uint8List?> readSourceFileBytes(String sourcePath) async {
    final file = File(sourcePath);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> writeSourceFileBytes(String sourcePath, Uint8List bytes) async {
    final file = File(sourcePath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsBytes(bytes, flush: true);
  }

  @override
  Future<void> deleteSourceFileBytes(String sourcePath) async {
    final file = File(sourcePath);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> writeSidecar(String sidecarPath, String content) async {
    final file = File(sidecarPath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsString(content);
  }

  @override
  Future<String?> readSidecar(String sidecarPath) async {
    final file = File(sidecarPath);
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  @override
  Future<Uint8List?> readLockedBlob(String blobKey) async {
    final file = await _lockedBlobFile(blobKey);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> writeLockedBlob(String blobKey, Uint8List bytes) async {
    final file = await _lockedBlobFile(blobKey);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
  }

  @override
  Future<void> deleteLockedBlob(String blobKey) async {
    final file = await _lockedBlobFile(blobKey);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<List<String>> listLockedBlobKeys() async {
    final root = await _rootDir();
    final lockedRoot = Directory(p.join(root.path, 'locked'));
    if (!await lockedRoot.exists()) return const [];
    final keys = <String>[];
    await for (final entity in lockedRoot.list(followLinks: false)) {
      if (entity is File && !entity.path.endsWith('.tmp')) {
        keys.add('locked/${p.basename(entity.path)}');
      }
    }
    keys.sort();
    return keys;
  }

  @override
  Future<String> writeManagedOriginal(
    String relativePath,
    Uint8List bytes,
  ) async {
    final root = await _rootDir();
    final safeParts = relativePath
        .split('/')
        .where((seg) => seg.isNotEmpty && seg != '.' && seg != '..')
        .map((seg) => seg.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_'))
        .toList();
    final dest = File(p.joinAll([root.path, 'originals', ...safeParts]));
    if (!await dest.parent.exists()) {
      await dest.parent.create(recursive: true);
    }
    if (!await dest.exists() || await dest.length() != bytes.length) {
      final tmp = File('${dest.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(dest.path);
    }
    return dest.path;
  }
}

/// Deterministic in-memory storage backend for unit and widget tests, including
/// a virtual filesystem map so bit-rot, SHA-256 verification, and Locked Folder
/// AEAD encryption run against real byte buffers.
class InMemoryLucidaStorage implements LucidaStorageBackend {
  String? _catalogJson;
  final Map<String, Uint8List> virtualFiles = {};
  final Map<String, String> sidecars = {};
  final Map<String, Uint8List> lockedBlobs = {};

  void putVirtualFile(String sourcePath, Uint8List bytes) {
    virtualFiles[sourcePath] = Uint8List.fromList(bytes);
  }

  void deleteVirtualFile(String sourcePath) {
    virtualFiles.remove(sourcePath);
  }

  @override
  Future<String?> readCatalogJson() async => _catalogJson;

  @override
  Future<void> writeCatalogJson(String jsonText) async {
    _catalogJson = jsonText;
  }

  @override
  Future<Uint8List?> readSourceFileBytes(String sourcePath) async {
    final bytes = virtualFiles[sourcePath];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<void> writeSourceFileBytes(String sourcePath, Uint8List bytes) async {
    virtualFiles[sourcePath] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteSourceFileBytes(String sourcePath) async {
    virtualFiles.remove(sourcePath);
  }

  @override
  Future<void> writeSidecar(String sidecarPath, String content) async {
    sidecars[sidecarPath] = content;
  }

  @override
  Future<String?> readSidecar(String sidecarPath) async {
    return sidecars[sidecarPath];
  }

  @override
  Future<Uint8List?> readLockedBlob(String blobKey) async {
    final bytes = lockedBlobs[blobKey];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<void> writeLockedBlob(String blobKey, Uint8List bytes) async {
    lockedBlobs[blobKey] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteLockedBlob(String blobKey) async {
    lockedBlobs.remove(blobKey);
  }

  @override
  Future<List<String>> listLockedBlobKeys() async {
    final keys = lockedBlobs.keys.toList()..sort();
    return keys;
  }

  @override
  Future<String> writeManagedOriginal(
    String relativePath,
    Uint8List bytes,
  ) async {
    final clean = relativePath.startsWith('/')
        ? relativePath.substring(1)
        : relativePath;
    final storedPath = '/vault/originals/$clean';
    virtualFiles[storedPath] = Uint8List.fromList(bytes);
    return storedPath;
  }
}
