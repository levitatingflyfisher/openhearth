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

  /// Reads the last known-good backup copy of a critical Locked Folder blob
  /// (for example `locked/index.lclock` or `locked/meta.json`) if primary
  /// recovery is ever needed after an abrupt OS kill mid-write.
  Future<Uint8List?> readLockedBlobBackup(String blobKey) async => null;

  /// Atomically writes an encrypted Locked Folder blob at relative [blobKey].
  Future<void> writeLockedBlob(String blobKey, Uint8List bytes);

  /// Deletes an encrypted Locked Folder blob at relative [blobKey].
  Future<void> deleteLockedBlob(String blobKey);

  /// Lists all relative Locked Folder blob keys stored under `locked/`.
  Future<List<String>> listLockedBlobKeys();

  /// Returns the backing local [File] for [blobKey] when stored directly on
  /// disk, or null for virtual/in-memory backends.
  Future<File?> resolveLockedBlobFile(String blobKey) async => null;

  /// Returns the destination filesystem path for [blobKey] when backed by
  /// local disk storage (even before the file exists), or null for virtual
  /// backends.
  Future<String?> resolveLockedBlobTargetPath(String blobKey) async => null;

  /// Returns the backing local [File] for [sourcePath] when stored directly on
  /// disk and present, or null for virtual/in-memory backends.
  Future<File?> resolveSourceFile(String sourcePath) async => null;

  /// Returns the byte length of [blobKey] without loading its contents into
  /// memory, or null if absent.
  Future<int?> lockedBlobLength(String blobKey) async {
    final raw = await readLockedBlob(blobKey);
    return raw?.length;
  }

  /// Reads up to [length] bytes starting at [offset] from [blobKey] without
  /// loading the entire blob into memory. Returns null if absent.
  Future<Uint8List?> readLockedBlobRange(
    String blobKey,
    int offset,
    int length,
  ) async {
    final raw = await readLockedBlob(blobKey);
    if (raw == null) return null;
    if (offset < 0 || offset >= raw.length || length <= 0) {
      return Uint8List(0);
    }
    final end = offset + length > raw.length ? raw.length : offset + length;
    return Uint8List.fromList(Uint8List.sublistView(raw, offset, end));
  }

  /// Atomically writes [blobKey] from a byte [Stream] in bounded memory.
  Future<void> writeLockedBlobFromStream(
    String blobKey,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    await writeLockedBlob(blobKey, builder.takeBytes());
  }

  /// Writes restored source bytes to [sourcePath] from a byte [Stream] in
  /// bounded memory.
  Future<void> writeSourceFileFromStream(
    String sourcePath,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    await writeSourceFileBytes(sourcePath, builder.takeBytes());
  }

  /// Copies an untouched original photo into Lucida's organized local vault
  /// under [relativePath] (for example `2026/06/a1b2c3d4_IMG_1024.jpg`) when
  /// running in Manage & Organize Originals mode. Returns the stored path.
  Future<String> writeManagedOriginal(String relativePath, Uint8List bytes);

  /// Streams an untouched original photo or video into Lucida's organized
  /// local vault under [relativePath] in O(1) RAM. Returns the stored path.
  Future<String> writeManagedOriginalFromStream(
    String relativePath,
    int expectedByteLength,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    return writeManagedOriginal(relativePath, builder.takeBytes());
  }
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
  Future<File?> resolveSourceFile(String sourcePath) async {
    final file = File(sourcePath);
    return await file.exists() ? file : null;
  }

  @override
  Future<void> writeSourceFileFromStream(
    String sourcePath,
    Stream<List<int>> chunks,
  ) async {
    final file = File(sourcePath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    final tmp = File('${file.path}.tmp');
    final sink = tmp.openWrite();
    try {
      await for (final chunk in chunks) {
        sink.add(chunk);
      }
      await sink.flush();
    } catch (_) {
      await sink.close();
      if (await tmp.exists()) {
        await tmp.delete();
      }
      rethrow;
    }
    await sink.close();
    await tmp.rename(file.path);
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
  Future<Uint8List?> readLockedBlobBackup(String blobKey) async {
    final file = await _lockedBlobFile(blobKey);
    final bak = File('${file.path}.bak');
    if (!await bak.exists()) return null;
    return bak.readAsBytes();
  }

  static bool _shouldKeepBackupCopy(String blobKey) =>
      blobKey == 'locked/index.lclock' || blobKey == 'locked/meta.json';

  @override
  Future<void> writeLockedBlob(String blobKey, Uint8List bytes) async {
    final file = await _lockedBlobFile(blobKey);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    if (_shouldKeepBackupCopy(blobKey) && await file.exists()) {
      try {
        final existingBytes = await file.readAsBytes();
        if (existingBytes.isNotEmpty) {
          final bakTmp = File('${file.path}.bak.tmp');
          await bakTmp.writeAsBytes(existingBytes, flush: true);
          await bakTmp.rename('${file.path}.bak');
        }
      } on Object {
        // Backup rotation is best-effort; never block primary atomic commit.
      }
    }
    await tmp.rename(file.path);
  }

  @override
  Future<File?> resolveLockedBlobFile(String blobKey) async {
    final file = await _lockedBlobFile(blobKey);
    return await file.exists() ? file : null;
  }

  @override
  Future<String?> resolveLockedBlobTargetPath(String blobKey) async {
    final file = await _lockedBlobFile(blobKey);
    return file.path;
  }

  @override
  Future<int?> lockedBlobLength(String blobKey) async {
    final file = await _lockedBlobFile(blobKey);
    if (!await file.exists()) return null;
    return file.length();
  }

  @override
  Future<Uint8List?> readLockedBlobRange(
    String blobKey,
    int offset,
    int length,
  ) async {
    final file = await _lockedBlobFile(blobKey);
    if (!await file.exists()) return null;
    if (offset < 0 || length <= 0) return Uint8List(0);
    final raf = await file.open(mode: FileMode.read);
    try {
      final totalLen = await raf.length();
      if (offset >= totalLen) return Uint8List(0);
      await raf.setPosition(offset);
      final toRead = offset + length > totalLen ? totalLen - offset : length;
      return await raf.read(toRead);
    } finally {
      await raf.close();
    }
  }

  @override
  Future<void> writeLockedBlobFromStream(
    String blobKey,
    Stream<List<int>> chunks,
  ) async {
    final file = await _lockedBlobFile(blobKey);
    final tmp = File('${file.path}.tmp');
    final sink = tmp.openWrite();
    try {
      await for (final chunk in chunks) {
        sink.add(chunk);
      }
      await sink.flush();
    } catch (_) {
      await sink.close();
      if (await tmp.exists()) {
        await tmp.delete();
      }
      rethrow;
    }
    await sink.close();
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
      if (entity is File &&
          !entity.path.endsWith('.tmp') &&
          !entity.path.endsWith('.ksl3tmp') &&
          !entity.path.endsWith('.bak')) {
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

  @override
  Future<String> writeManagedOriginalFromStream(
    String relativePath,
    int expectedByteLength,
    Stream<List<int>> chunks,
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
    if (!await dest.exists() || await dest.length() != expectedByteLength) {
      final tmp = File('${dest.path}.tmp');
      final sink = tmp.openWrite();
      try {
        await for (final chunk in chunks) {
          sink.add(chunk);
        }
        await sink.flush();
      } catch (_) {
        await sink.close();
        if (await tmp.exists()) {
          await tmp.delete();
        }
        rethrow;
      }
      await sink.close();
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
  final Map<String, Uint8List> lockedBlobBackups = {};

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
  Future<Uint8List?> readLockedBlobBackup(String blobKey) async {
    final bytes = lockedBlobBackups[blobKey];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<void> writeLockedBlob(String blobKey, Uint8List bytes) async {
    if (blobKey == 'locked/index.lclock' || blobKey == 'locked/meta.json') {
      final previous = lockedBlobs[blobKey];
      if (previous != null && previous.isNotEmpty) {
        lockedBlobBackups[blobKey] = Uint8List.fromList(previous);
      }
    }
    lockedBlobs[blobKey] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteLockedBlob(String blobKey) async {
    lockedBlobs.remove(blobKey);
    lockedBlobBackups.remove(blobKey);
  }

  @override
  Future<List<String>> listLockedBlobKeys() async {
    final keys = lockedBlobs.keys.toList()..sort();
    return keys;
  }

  @override
  Future<File?> resolveLockedBlobFile(String blobKey) async => null;

  @override
  Future<String?> resolveLockedBlobTargetPath(String blobKey) async => null;

  @override
  Future<File?> resolveSourceFile(String sourcePath) async => null;

  @override
  Future<int?> lockedBlobLength(String blobKey) async =>
      lockedBlobs[blobKey]?.length;

  @override
  Future<Uint8List?> readLockedBlobRange(
    String blobKey,
    int offset,
    int length,
  ) async {
    final raw = lockedBlobs[blobKey];
    if (raw == null) return null;
    if (offset < 0 || offset >= raw.length || length <= 0) {
      return Uint8List(0);
    }
    final end = offset + length > raw.length ? raw.length : offset + length;
    return Uint8List.fromList(Uint8List.sublistView(raw, offset, end));
  }

  @override
  Future<void> writeLockedBlobFromStream(
    String blobKey,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    await writeLockedBlob(blobKey, builder.takeBytes());
  }

  @override
  Future<void> writeSourceFileFromStream(
    String sourcePath,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    await writeSourceFileBytes(sourcePath, builder.takeBytes());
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

  @override
  Future<String> writeManagedOriginalFromStream(
    String relativePath,
    int expectedByteLength,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    return writeManagedOriginal(relativePath, builder.takeBytes());
  }
}
