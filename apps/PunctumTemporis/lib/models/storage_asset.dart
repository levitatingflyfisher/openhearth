import 'dart:async';

/// Typed storage scope for app-managed media assets.
///
/// Domain models persist a logical asset identifier (safe filename basename
/// plus scope) instead of raw OS or OPFS absolute paths. Physical paths are
/// resolved at the FileStorage boundary using [StorageRoots].
enum StorageScope {
  clips,
  thumbnails,
  faces,
  audio,
  publicMovies,
  privateApp,
}

/// Strips any directory prefix, traversal segments (`.` and `..`), quotes, and
/// control characters so the returned string is always a single safe filename
/// basename. Falls back to [fallback] when nothing usable remains.
String safeAssetBasename(String raw, String fallback) {
  final cleaned = raw.replaceAll(RegExp(r'[\x00-\x1F\x7F\x22]'), '').trim();
  final segs = cleaned
      .split(RegExp(r'[/\\]'))
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  if (segs.isEmpty) return fallback;
  final candidate = segs.last;
  if (candidate.contains('..') || candidate == '.') return fallback;
  return candidate;
}

/// Returns true when [token] is a single safe asset identifier (such as a UUID
/// or safe filename stem) with no separators, traversal, quotes, or control
/// characters.
bool isSafeAssetToken(String token) {
  if (token.isEmpty) return false;
  if (token == '.' || token == '..') return false;
  if (token.contains('/') || token.contains('\\') || token.contains('..')) {
    return false;
  }
  return !RegExp(r'[\x00-\x1F\x7F\x22]').hasMatch(token);
}

/// Resolved physical directory roots for the current device or browser sandbox.
///
/// Created once per [StorageService.initialize] at the FileStorage boundary and
/// never serialized into portable domain models.
class StorageRoots {
  final String appDocDir;
  final String clipsDir;
  final String thumbnailsDir;
  final String facesDir;
  final String audioDir;
  final String publicCompiledDir;
  final String privateCompiledDir;
  final String metadataPath;
  final bool hasExternalCompiledDir;

  const StorageRoots({
    required this.appDocDir,
    required this.clipsDir,
    required this.thumbnailsDir,
    required this.facesDir,
    required this.audioDir,
    required this.publicCompiledDir,
    required this.privateCompiledDir,
    required this.metadataPath,
    required this.hasExternalCompiledDir,
  });

  /// Returns the resolved directory root for [scope].
  String dirFor(StorageScope scope) => switch (scope) {
        StorageScope.clips => clipsDir,
        StorageScope.thumbnails => thumbnailsDir,
        StorageScope.faces => facesDir,
        StorageScope.audio => audioDir,
        StorageScope.publicMovies => publicCompiledDir,
        StorageScope.privateApp => privateCompiledDir,
      };
}

/// Thrown when a storage operation fails due to an I/O, permission, quota, or
/// platform error, distinct from a missing file (which returns `null` from
/// reads or `false` from existence checks).
class StorageIOException implements Exception {
  final String message;
  final String? path;
  final Object? cause;

  const StorageIOException(this.message, {this.path, this.cause});

  @override
  String toString() {
    final buf = StringBuffer('StorageIOException: $message');
    if (path != null) buf.write(' (path: $path)');
    if (cause != null) buf.write(' [cause: $cause]');
    return buf.toString();
  }
}

/// Classifies an OPFS/DOM error name or thrown object.
///
/// Only `NotFoundError` means a missing file or parent directory. Every other
/// error (`NotAllowedError`, `SecurityError`, `NotReadableError`,
/// `InvalidStateError`, `QuotaExceededError`, or unknown errors) is an I/O
/// failure and must propagate so read-error protection blocks overwrites.
bool isOpfsNotFoundError({String? errorName, Object? error}) {
  if (errorName == 'NotFoundError') return true;
  if (errorName != null && errorName.isNotEmpty) return false;
  final text = error?.toString() ?? '';
  return text.contains('NotFoundError');
}

/// Executes an OPFS operation, converting only `NotFoundError` via [onNotFound]
/// and rethrowing all other failures as [StorageIOException].
Future<T> runOpfsOperation<T>(
  Future<T> Function() action, {
  required String path,
  required T Function() onNotFound,
  String? Function(Object error)? extractErrorName,
}) async {
  try {
    return await action();
  } catch (e) {
    final name = extractErrorName?.call(e);
    if (isOpfsNotFoundError(errorName: name, error: e)) {
      return onNotFound();
    }
    if (e is StorageIOException) rethrow;
    throw StorageIOException(
      'OPFS operation failed (${name ?? e.runtimeType})',
      path: path,
      cause: e,
    );
  }
}
