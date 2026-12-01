import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// LRU-bounded in-memory cache of extracted video key-frame JPEG thumbnails.
///
/// Uses Lucida's zero-dependency Android `MediaMetadataRetriever` bridge on
/// `com.openhearth.lucida/video_texture` (`extractVideoKeyFrame`), executing
/// extraction off the UI thread. Locked-vault thumbnails are tagged so
/// [evictLockedEntries] immediately zeroizes and removes every locked frame
/// whenever the Locked Folder locks.
class VideoThumbnailCache {
  VideoThumbnailCache._();

  static final VideoThumbnailCache instance = VideoThumbnailCache._();

  static const MethodChannel _channel = MethodChannel(
    'com.openhearth.lucida/video_texture',
  );

  static const int maxEntries = 64;
  static const int maxTotalBytes = 16 * 1024 * 1024; // 16 MiB

  final LinkedHashMap<String, _CachedThumb> _cache =
      LinkedHashMap<String, _CachedThumb>();
  final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};
  int _totalBytes = 0;
  int _lockedEpoch = 0;

  static String _cacheKey(String assetId, int maxWidth, bool isLocked) =>
      '${isLocked ? 'L' : 'O'}:$assetId:$maxWidth';

  /// Synchronously returns a cached video key-frame thumbnail if present.
  Uint8List? peek(
    String assetId, {
    int maxWidth = 320,
    bool isLocked = false,
  }) {
    final key = _cacheKey(assetId, maxWidth, isLocked);
    final entry = _cache.remove(key);
    if (entry == null) return null;
    _cache[key] = entry;
    return entry.bytes;
  }

  /// Extracts (or returns cached) a key-frame JPEG for a local or decrypted
  /// video asset. Deduplicates concurrent requests per key.
  Future<Uint8List?> getKeyFrame({
    required String assetId,
    String? sourcePath,
    Uint8List? videoBytes,
    int maxWidth = 320,
    bool isLocked = false,
  }) async {
    final cached = peek(assetId, maxWidth: maxWidth, isLocked: isLocked);
    if (cached != null) return cached;

    if (kIsWeb || !Platform.isAndroid) {
      return null;
    }
    if ((videoBytes == null || videoBytes.isEmpty) &&
        (sourcePath == null || sourcePath.isEmpty)) {
      return null;
    }

    final key = _cacheKey(assetId, maxWidth, isLocked);
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final epoch = isLocked ? _lockedEpoch : 0;
    final future = _extractNative(
      sourcePath: videoBytes == null ? sourcePath : null,
      videoBytes: videoBytes,
      maxWidth: maxWidth,
    ).then((bytes) {
      _inFlight.remove(key);
      if (bytes == null || bytes.isEmpty) return null;
      if (isLocked && epoch != _lockedEpoch) {
        _zeroize(bytes);
        return null;
      }
      _put(key, bytes, isLocked: isLocked);
      return bytes;
    }).catchError((Object _) {
      _inFlight.remove(key);
      return null;
    });

    _inFlight[key] = future;
    return future;
  }

  Future<Uint8List?> _extractNative({
    String? sourcePath,
    Uint8List? videoBytes,
    required int maxWidth,
  }) async {
    try {
      return await _channel.invokeMethod<Uint8List>(
        'extractVideoKeyFrame',
        <String, Object?>{
          'sourcePath': sourcePath,
          'videoBytes': videoBytes,
          'maxWidth': maxWidth,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Inserts a thumbnail directly (useful for tests and pre-warmed frames).
  @visibleForTesting
  void putForTest(
    String assetId,
    Uint8List bytes, {
    int maxWidth = 320,
    bool isLocked = false,
  }) {
    _put(
      _cacheKey(assetId, maxWidth, isLocked),
      Uint8List.fromList(bytes),
      isLocked: isLocked,
    );
  }

  void _put(String key, Uint8List bytes, {required bool isLocked}) {
    final existing = _cache.remove(key);
    if (existing != null) {
      _totalBytes -= existing.bytes.length;
      if (existing.isLocked) _zeroize(existing.bytes);
    }
    if (bytes.length > maxTotalBytes) return;

    while (_cache.isNotEmpty &&
        (_cache.length >= maxEntries ||
            _totalBytes + bytes.length > maxTotalBytes)) {
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey);
      if (removed != null) {
        _totalBytes -= removed.bytes.length;
        if (removed.isLocked) _zeroize(removed.bytes);
      }
    }

    _cache[key] = _CachedThumb(bytes: bytes, isLocked: isLocked);
    _totalBytes += bytes.length;
  }

  /// Immediately zeroizes and evicts all locked-vault video key-frame
  /// thumbnails and invalidates any in-flight locked extractions.
  void evictLockedEntries() {
    _lockedEpoch++;
    final lockedKeys = <String>[
      for (final entry in _cache.entries)
        if (entry.value.isLocked) entry.key,
    ];
    for (final key in lockedKeys) {
      final removed = _cache.remove(key);
      if (removed != null) {
        _totalBytes -= removed.bytes.length;
        _zeroize(removed.bytes);
      }
    }
    _inFlight.removeWhere((k, _) => k.startsWith('L:'));
  }

  /// Clears the entire video thumbnail cache (for tests or memory pressure).
  void clearAll() {
    _lockedEpoch++;
    for (final entry in _cache.values) {
      if (entry.isLocked) _zeroize(entry.bytes);
    }
    _cache.clear();
    _inFlight.clear();
    _totalBytes = 0;
  }

  static void _zeroize(Uint8List buf) {
    for (var i = 0; i < buf.length; i++) {
      buf[i] = 0;
    }
  }
}

class _CachedThumb {
  const _CachedThumb({required this.bytes, required this.isLocked});

  final Uint8List bytes;
  final bool isLocked;
}
