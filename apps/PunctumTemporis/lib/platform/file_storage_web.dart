import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import '../models/storage_asset.dart';

// -- JS interop types for the Origin Private File System (OPFS) API ----------

@JS('navigator.storage')
external _StorageManager get _storageManager;

extension type _StorageManager._(JSObject _) implements JSObject {
  external JSPromise<_FileSystemDirectoryHandle> getDirectory();
}

extension type _GetHandleOptions._(JSObject _) implements JSObject {
  external factory _GetHandleOptions({bool create});
}

extension type _RemoveEntryOptions._(JSObject _) implements JSObject {
  external factory _RemoveEntryOptions({bool recursive});
}

extension type _FileSystemDirectoryHandle._(JSObject _) implements JSObject {
  external JSPromise<_FileSystemDirectoryHandle> getDirectoryHandle(
      String name, _GetHandleOptions options);
  external JSPromise<_FileSystemFileHandle> getFileHandle(
      String name, _GetHandleOptions options);
  external JSPromise<JSAny?> removeEntry(
      String name, _RemoveEntryOptions options);
}

extension type _FileSystemFileHandle._(JSObject _) implements JSObject {
  external JSPromise<_FileSystemWritableFileStream> createWritable();
  external JSPromise<_WebFile> getFile();
}

extension type _FileSystemWritableFileStream._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> write(JSAny data);
  external JSPromise<JSAny?> close();
}

extension type _WebFile._(JSObject _) implements JSObject {
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

extension type _DomErrorLike._(JSObject _) implements JSObject {
  external JSString? get name;
}

@JS('URL.createObjectURL')
external String _createObjectURL(JSObject blob);

@JS('URL.revokeObjectURL')
external void _revokeObjectURL(String url);

extension type _Blob._(JSObject _) implements JSObject {
  external factory _Blob(JSArray<JSAny?> parts, _BlobOptions options);
}

extension type _BlobOptions._(JSObject _) implements JSObject {
  external factory _BlobOptions({String type});
}

// -- Path and error helpers --------------------------------------------------

const _opfsScheme = 'opfs://';

/// Strips the opfs:// sentinel and returns [dirParts, filename].
/// e.g. 'opfs://clips/abc.mp4' -> (['clips'], 'abc.mp4')
(List<String>, String) _parsePath(String path) {
  final relative = path.startsWith(_opfsScheme)
      ? path.substring(_opfsScheme.length)
      : path;
  final parts = relative.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) {
    throw StorageIOException('Empty OPFS path', path: path);
  }
  final filename = parts.last;
  final dirs =
      parts.length > 1 ? parts.sublist(0, parts.length - 1) : <String>[];
  return (dirs, filename);
}

String? _extractJsErrorName(Object error) {
  try {
    final jsAny = error as JSAny?;
    if (jsAny != null && jsAny.isA<JSObject>()) {
      return (jsAny as _DomErrorLike).name?.toDart;
    }
  } catch (_) {}
  return null;
}

Future<_FileSystemDirectoryHandle> _getRoot() async {
  return (await _storageManager.getDirectory().toDart);
}

/// Navigates to the parent directory handle, creating directories as needed.
Future<_FileSystemDirectoryHandle> _getParentDir(
    _FileSystemDirectoryHandle root, List<String> dirs,
    {bool create = true}) async {
  var current = root;
  for (final dir in dirs) {
    if (dir.isEmpty) continue;
    current = await current
        .getDirectoryHandle(dir, _GetHandleOptions(create: create))
        .toDart;
  }
  return current;
}

// -- FileStorage public API (mirrors file_storage_native.dart) ---------------

class FileStorage {
  // -- Directories and portable path resolution ------------------------------

  static Future<String> appDocDir() async => _opfsScheme;

  /// Web has no external storage concept; returns null.
  static Future<String?> externalStorageDir() async => null;

  /// Joins [base] and [segment] without creating triple-slash `opfs:///` paths.
  static String joinPath(String base, String segment) {
    final cleanSeg = segment.replaceFirst(RegExp(r'^/+'), '');
    if (base == _opfsScheme || base.isEmpty) {
      return '$_opfsScheme$cleanSeg';
    }
    final cleanBase =
        base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    return '$cleanBase/$cleanSeg';
  }

  /// Resolves OPFS storage roots for the web sandbox.
  static Future<StorageRoots> resolveRoots() async {
    final appDoc = await appDocDir();
    final compiledDir = joinPath(appDoc, 'compiled');
    return StorageRoots(
      appDocDir: appDoc,
      clipsDir: joinPath(appDoc, 'clips'),
      thumbnailsDir: joinPath(appDoc, 'thumbnails'),
      facesDir: joinPath(appDoc, 'faces'),
      audioDir: joinPath(appDoc, 'audio'),
      publicCompiledDir: compiledDir,
      privateCompiledDir: compiledDir,
      metadataPath: joinPath(appDoc, 'metadata.json'),
      hasExternalCompiledDir: false,
    );
  }

  /// Resolves a portable ([scope], [assetName]) pair into an OPFS path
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

  /// On web, OPFS directories are created on demand during writes.
  static Future<void> ensureDir(String path) async {}

  // -- Existence -------------------------------------------------------------

  /// Checks whether [path] exists in OPFS. Returns false only on
  /// `NotFoundError`; rethrows other OPFS failures as [StorageIOException].
  static Future<bool> exists(String path) => runOpfsOperation<bool>(
        () async {
          final (dirs, filename) = _parsePath(path);
          final root = await _getRoot();
          final parent = await _getParentDir(root, dirs, create: false);
          await parent
              .getFileHandle(filename, _GetHandleOptions(create: false))
              .toDart;
          return true;
        },
        path: path,
        onNotFound: () => false,
        extractErrorName: _extractJsErrorName,
      );

  /// Directory existence: always returns false on web (migration is Android-only).
  static Future<bool> dirExists(String path) async => false;

  // -- Read ------------------------------------------------------------------

  /// Reads [path] from OPFS. Returns null only on `NotFoundError`; rethrows
  /// all other OPFS errors as [StorageIOException] so read-error protection
  /// blocks subsequent overwrites.
  static Future<Uint8List?> readBytes(String path) =>
      runOpfsOperation<Uint8List?>(
        () async {
          final (dirs, filename) = _parsePath(path);
          final root = await _getRoot();
          final parent = await _getParentDir(root, dirs, create: false);
          final fileHandle = await parent
              .getFileHandle(filename, _GetHandleOptions(create: false))
              .toDart;
          final webFile = await fileHandle.getFile().toDart;
          final buffer = await webFile.arrayBuffer().toDart;
          return buffer.toDart.asUint8List();
        },
        path: path,
        onNotFound: () => null,
        extractErrorName: _extractJsErrorName,
      );

  static Future<String?> readString(String path) async {
    final bytes = await readBytes(path);
    if (bytes == null) return null;
    return utf8.decode(bytes);
  }

  // -- Write -----------------------------------------------------------------

  static Future<void> writeBytes(String path, Uint8List bytes) async {
    try {
      final (dirs, filename) = _parsePath(path);
      final root = await _getRoot();
      final parent = await _getParentDir(root, dirs, create: true);
      final fileHandle = await parent
          .getFileHandle(filename, _GetHandleOptions(create: true))
          .toDart;
      final writable = await fileHandle.createWritable().toDart;
      await writable.write(bytes.toJS).toDart;
      await writable.close().toDart;
    } catch (e) {
      if (e is StorageIOException) rethrow;
      final name = _extractJsErrorName(e);
      throw StorageIOException(
        'OPFS write failed (${name ?? e.runtimeType})',
        path: path,
        cause: e,
      );
    }
  }

  static Future<void> writeString(String path, String content) async {
    await writeBytes(path, Uint8List.fromList(utf8.encode(content)));
  }

  // -- Delete / Copy ---------------------------------------------------------

  /// Deletes [path] from OPFS. Ignores only `NotFoundError`; rethrows other
  /// failures as [StorageIOException].
  static Future<void> deleteFile(String path) => runOpfsOperation<void>(
        () async {
          final (dirs, filename) = _parsePath(path);
          final root = await _getRoot();
          final parent = await _getParentDir(root, dirs, create: false);
          await parent
              .removeEntry(filename, _RemoveEntryOptions(recursive: false))
              .toDart;
        },
        path: path,
        onNotFound: () {},
        extractErrorName: _extractJsErrorName,
      );

  static Future<void> copyFile(String sourcePath, String destPath) async {
    final bytes = await readBytes(sourcePath);
    if (bytes != null) await writeBytes(destPath, bytes);
  }

  /// OPFS has no rename here, so this copies and then removes. It throws
  /// when the source cannot be read, because [copyFile] would skip a missing
  /// source and the caller is relying on the bytes being kept.
  static Future<void> moveFile(String sourcePath, String destPath) async {
    final bytes = await readBytes(sourcePath);
    if (bytes == null) throw StateError('Could not read the file to move it.');
    await writeBytes(destPath, bytes);
    await deleteFile(sourcePath);
  }

  // -- Web-only helpers ------------------------------------------------------

  /// Triggers a browser download of [bytes] as a file named [filename].
  static Future<void> downloadFile(
      Uint8List bytes, String filename, String mimeType) async {
    final blob = _Blob(
      [bytes.toJS].toJS,
      _BlobOptions(type: mimeType),
    );
    final url = _createObjectURL(blob);
    final anchor = _createDownloadAnchor(url, filename);
    _clickElement(anchor);
    Future.delayed(const Duration(seconds: 2), () => _revokeObjectURL(url));
  }

  /// Creates an in-memory blob URL for [bytes] (used for video playback).
  static String? createObjectUrl(Uint8List bytes, String mimeType) {
    final blob = _Blob(
      [bytes.toJS].toJS,
      _BlobOptions(type: mimeType),
    );
    return _createObjectURL(blob);
  }

  /// Revokes a blob URL created by [createObjectUrl].
  static void revokeObjectUrl(String url) {
    _revokeObjectURL(url);
  }
}

// -- DOM helpers for download trigger ----------------------------------------

@JS('document.createElement')
external JSObject _domCreateElement(String tag);

@JS()
extension type _AnchorElement._(JSObject _) implements JSObject {
  external set href(String value);
  external set download(String value);
  external void click();
}

JSObject _createDownloadAnchor(String url, String filename) {
  final a = _domCreateElement('a') as _AnchorElement;
  a.href = url;
  a.download = filename;
  return a as JSObject;
}

void _clickElement(JSObject element) {
  (element as _AnchorElement).click();
}
