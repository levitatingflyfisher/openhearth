import 'dart:io';
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import '../models/storage_asset.dart';

/// Native (Android) file storage: thin wrappers around dart:io + path_provider.
/// Physical paths are resolved from portable scopes at this boundary.
class FileStorage {
  // -- Directories and portable path resolution ------------------------------

  static Future<String> appDocDir() async {
    final dir = await getApplicationDocumentsDirectory();
    return dir.path;
  }

  static Future<String?> externalStorageDir() async {
    try {
      final dir = await getExternalStorageDirectory();
      return dir?.path;
    } catch (_) {
      return null;
    }
  }

  /// Joins [base] and [segment] with a single forward slash.
  static String joinPath(String base, String segment) {
    final cleanSeg = segment.replaceFirst(RegExp(r'^/+'), '');
    if (base.isEmpty) return cleanSeg;
    if (base == '/') return '/$cleanSeg';
    final cleanBase =
        base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    return '$cleanBase/$cleanSeg';
  }

  /// Resolves the physical storage roots for this device.
  static Future<StorageRoots> resolveRoots() async {
    final appDoc = await appDocDir();
    final privateCompiledDir = joinPath(appDoc, 'compiled');
    final externalBase = await externalStorageDir();
    final bool hasExternal;
    final String publicCompiledDir;
    if (externalBase != null) {
      final basePath = externalBase.split('Android')[0];
      publicCompiledDir =
          joinPath(basePath, 'Movies/PunctumTemporis/compilations');
      hasExternal = true;
    } else {
      publicCompiledDir = privateCompiledDir;
      hasExternal = false;
    }
    return StorageRoots(
      appDocDir: appDoc,
      clipsDir: joinPath(appDoc, 'clips'),
      thumbnailsDir: joinPath(appDoc, 'thumbnails'),
      facesDir: joinPath(appDoc, 'faces'),
      audioDir: joinPath(appDoc, 'audio'),
      publicCompiledDir: publicCompiledDir,
      privateCompiledDir: privateCompiledDir,
      metadataPath: joinPath(appDoc, 'metadata.json'),
      hasExternalCompiledDir: hasExternal,
    );
  }

  /// Resolves a portable ([scope], [assetName]) pair into a physical path
  /// guaranteed to stay within the directory for [scope].
  static String resolveScopePath(
    StorageRoots roots,
    StorageScope scope,
    String assetName, {
    required String fallback,
  }) {
    return joinPath(
        roots.dirFor(scope), safeAssetBasename(assetName, fallback));
  }

  static Future<void> ensureDir(String path) async {
    await Directory(path).create(recursive: true);
  }

  // -- Existence -------------------------------------------------------------

  static Future<bool> exists(String path) async {
    return File(path).exists();
  }

  static Future<bool> dirExists(String path) async {
    return Directory(path).exists();
  }

  // -- Read ------------------------------------------------------------------

  static Future<Uint8List?> readBytes(String path) async {
    final f = File(path);
    if (!await f.exists()) return null;
    try {
      return await f.readAsBytes();
    } on PathNotFoundException {
      return null;
    }
  }

  static Future<String?> readString(String path) async {
    final f = File(path);
    if (!await f.exists()) return null;
    try {
      return await f.readAsString();
    } on PathNotFoundException {
      return null;
    }
  }

  // -- Write -----------------------------------------------------------------

  static int _tempWrites = 0;

  static File _uniqueTempFile(String path) => File(
      '$path.$pid.${DateTime.now().microsecondsSinceEpoch}.${_tempWrites++}.tmp');

  /// Writes binary bytes atomically via a unique temporary file in the same
  /// folder, flushed to disk before rename.
  static Future<void> writeBytes(String path, Uint8List bytes) async {
    final temp = _uniqueTempFile(path);
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(path);
    } catch (_) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {
        // Report the original write or rename error.
      }
      rethrow;
    }
  }

  /// Replaces [path] whole or not at all. A plain write truncates first, so
  /// a kill or a full disk partway through would damage metadata.json, the
  /// only record of which clip belongs to which day. The new content goes to
  /// a unique temporary file in the same folder and reaches the disk before
  /// the rename swaps it in as one step.
  static Future<void> writeString(String path, String content) async {
    final temp = _uniqueTempFile(path);
    try {
      await temp.writeAsString(content, flush: true);
      await temp.rename(path);
    } catch (_) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {
        // The write's own failure is the one worth reporting.
      }
      rethrow;
    }
  }

  // -- Delete / Copy ---------------------------------------------------------

  static Future<void> deleteFile(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  static Future<void> copyFile(String sourcePath, String destPath) async {
    await File(sourcePath).copy(destPath);
  }

  /// Moves a file within one folder. A rename needs no free space, so it
  /// still works on the full disk that may have broken the file.
  static Future<void> moveFile(String sourcePath, String destPath) async {
    await File(sourcePath).rename(destPath);
  }

  // -- Web-only helpers (no-op on native) ------------------------------------

  /// Triggers a browser download of bytes. No-op on native (file is written to path instead).
  static Future<void> downloadFile(
      Uint8List bytes, String filename, String mimeType) async {
    // On native, caller should use share_plus or save to external storage directly.
    // This method is a no-op; callers check kIsWeb before calling.
  }

  /// Creates an object URL for in-memory bytes (for video playback).
  /// Returns null on native; use file:// path directly.
  static String? createObjectUrl(Uint8List bytes, String mimeType) => null;

  /// Revokes an object URL previously created by [createObjectUrl]. No-op on native.
  static void revokeObjectUrl(String url) {}
}
