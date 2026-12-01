import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Cancellable handle for a queued video key-frame extraction.
class VideoThumbTask {
  VideoThumbTask({
    required this.future,
    required VoidCallback onCancel,
  }) : _onCancel = onCancel;

  final Future<Uint8List?> future;
  final VoidCallback _onCancel;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel();
  }
}

class _VideoThumbJob {
  _VideoThumbJob({
    required this.key,
    required this.sourcePath,
    required this.videoBytes,
    required this.maxWidth,
    required this.isLocked,
    required this.epoch,
  });

  final String key;
  final String? sourcePath;
  final Uint8List? videoBytes;
  final int maxWidth;
  final bool isLocked;
  final int epoch;
  final Completer<Uint8List?> completer = Completer<Uint8List?>();
  int activeWaiters = 0;
  bool started = false;
  bool completed = false;

  void completeSafe(Uint8List? value) {
    if (completed) return;
    completed = true;
    if (!completer.isCompleted) {
      completer.complete(value);
    }
  }
}

/// LRU-bounded in-memory cache of extracted video key-frame JPEG thumbnails
/// with bounded concurrency, LIFO viewport priority, and off-screen
/// cancellation.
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
  static const int maxConcurrentExtractions = 2;

  final LinkedHashMap<String, _CachedThumb> _cache =
      LinkedHashMap<String, _CachedThumb>();
  final Map<String, _VideoThumbJob> _inFlight = <String, _VideoThumbJob>{};
  final List<_VideoThumbJob> _pendingQueue = <_VideoThumbJob>[];
  int _activeCount = 0;
  int _peakConcurrent = 0;
  int _cancelledCount = 0;
  bool _pumpScheduled = false;
  int _totalBytes = 0;
  int _lockedEpoch = 0;
  int _globalEpoch = 0;

  @visibleForTesting
  Future<Uint8List?> Function({
    String? sourcePath,
    Uint8List? videoBytes,
    required int maxWidth,
  })? extractorOverrideForTest;

  int get activeExtractionCount => _activeCount;
  int get pendingExtractionCount => _pendingQueue.length;
  int get peakConcurrentExtractions => _peakConcurrent;
  int get cancelledExtractionCount => _cancelledCount;

  @visibleForTesting
  void resetMetrics() {
    _peakConcurrent = _activeCount;
    _cancelledCount = 0;
  }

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

  /// Requests a cancellable key-frame JPEG extraction with bounded concurrency
  /// and LIFO viewport priority.
  VideoThumbTask requestKeyFrame({
    required String assetId,
    String? sourcePath,
    Uint8List? videoBytes,
    int maxWidth = 320,
    bool isLocked = false,
  }) {
    final cached = peek(assetId, maxWidth: maxWidth, isLocked: isLocked);
    if (cached != null) {
      return VideoThumbTask(
        future: Future<Uint8List?>.value(cached),
        onCancel: () {},
      );
    }

    if (extractorOverrideForTest == null && (kIsWeb || !Platform.isAndroid)) {
      return VideoThumbTask(
        future: Future<Uint8List?>.value(null),
        onCancel: () {},
      );
    }
    if ((videoBytes == null || videoBytes.isEmpty) &&
        (sourcePath == null || sourcePath.isEmpty)) {
      return VideoThumbTask(
        future: Future<Uint8List?>.value(null),
        onCancel: () {},
      );
    }

    final key = _cacheKey(assetId, maxWidth, isLocked);
    final epoch = isLocked ? _lockedEpoch : _globalEpoch;
    var job = _inFlight[key];
    if (job != null && !job.completed && job.epoch == epoch) {
      job.activeWaiters++;
      if (!job.started) {
        _pendingQueue.remove(job);
        _pendingQueue.add(job);
      }
    } else {
      job = _VideoThumbJob(
        key: key,
        sourcePath: videoBytes == null ? sourcePath : null,
        videoBytes: videoBytes,
        maxWidth: maxWidth,
        isLocked: isLocked,
        epoch: epoch,
      )..activeWaiters = 1;
      _inFlight[key] = job;
      _pendingQueue.add(job);
      _schedulePump();
    }

    final capturedJob = job;
    return VideoThumbTask(
      future: capturedJob.completer.future,
      onCancel: () {
        if (capturedJob.completed) return;
        if (capturedJob.activeWaiters > 0) {
          capturedJob.activeWaiters--;
        }
        if (capturedJob.activeWaiters == 0 && !capturedJob.started) {
          _pendingQueue.remove(capturedJob);
          if (identical(_inFlight[key], capturedJob)) {
            _inFlight.remove(key);
          }
          _cancelledCount++;
          capturedJob.completeSafe(null);
        }
      },
    );
  }

  /// Extracts (or returns cached) a key-frame JPEG for a local or decrypted
  /// video asset. Deduplicates concurrent requests per key.
  Future<Uint8List?> getKeyFrame({
    required String assetId,
    String? sourcePath,
    Uint8List? videoBytes,
    int maxWidth = 320,
    bool isLocked = false,
  }) {
    return requestKeyFrame(
      assetId: assetId,
      sourcePath: sourcePath,
      videoBytes: videoBytes,
      maxWidth: maxWidth,
      isLocked: isLocked,
    ).future;
  }

  void _schedulePump() {
    if (_pumpScheduled) return;
    _pumpScheduled = true;
    scheduleMicrotask(() {
      _pumpScheduled = false;
      _pumpQueue();
    });
  }

  void _pumpQueue() {
    while (_activeCount < maxConcurrentExtractions && _pendingQueue.isNotEmpty) {
      final job = _pendingQueue.removeLast();
      if (job.completed) continue;
      final currentEpoch = job.isLocked ? _lockedEpoch : _globalEpoch;
      if (job.activeWaiters <= 0 || job.epoch != currentEpoch) {
        if (identical(_inFlight[job.key], job)) {
          _inFlight.remove(job.key);
        }
        if (job.activeWaiters <= 0) {
          _cancelledCount++;
        }
        job.completeSafe(null);
        continue;
      }

      job.started = true;
      _activeCount++;
      if (_activeCount > _peakConcurrent) {
        _peakConcurrent = _activeCount;
      }
      unawaited(_runJob(job));
    }
  }

  Future<void> _runJob(_VideoThumbJob job) async {
    try {
      final bytes = await _extractNative(
        sourcePath: job.sourcePath,
        videoBytes: job.videoBytes,
        maxWidth: job.maxWidth,
      );
      final currentEpoch = job.isLocked ? _lockedEpoch : _globalEpoch;
      if (bytes == null || bytes.isEmpty) {
        job.completeSafe(null);
        return;
      }
      if (job.epoch != currentEpoch) {
        if (job.isLocked) _zeroize(bytes);
        job.completeSafe(null);
        return;
      }
      _put(job.key, bytes, isLocked: job.isLocked);
      job.completeSafe(job.activeWaiters > 0 ? bytes : null);
    } on Object {
      job.completeSafe(null);
    } finally {
      if (identical(_inFlight[job.key], job)) {
        _inFlight.remove(job.key);
      }
      _activeCount--;
      _pumpQueue();
    }
  }

  Future<Uint8List?> _extractNative({
    String? sourcePath,
    Uint8List? videoBytes,
    required int maxWidth,
  }) async {
    final override = extractorOverrideForTest;
    if (override != null) {
      return override(
        sourcePath: sourcePath,
        videoBytes: videoBytes,
        maxWidth: maxWidth,
      );
    }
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

  /// Extracts a key-frame JPEG directly from a local unencrypted video file
  /// path (used once at lock/seal time to generate a tiny `.lcthumb` sidecar).
  Future<Uint8List?> extractKeyFrameFromFile(
    String sourcePath, {
    int maxWidth = 320,
  }) async {
    if (sourcePath.isEmpty) return null;
    final override = extractorOverrideForTest;
    if (override != null) {
      return override(
        sourcePath: sourcePath,
        videoBytes: null,
        maxWidth: maxWidth,
      );
    }
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<Uint8List>(
        'extractVideoKeyFrame',
        <String, Object?>{
          'sourcePath': sourcePath,
          'videoBytes': null,
          'maxWidth': maxWidth,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Extracts a key-frame JPEG directly from a `KSL3` chunked AEAD video file
  /// on disk via native Android `ChunkedAeadMediaDataSource` in O(1) RAM
  /// without ever decrypting the full video into Dart memory.
  Future<Uint8List?> extractKeyFrameFromKsl3File({
    required String ksl3FilePath,
    required Uint8List keyBytes,
    required String assetId,
    int maxWidth = 320,
  }) async {
    if (ksl3FilePath.isEmpty || keyBytes.length != 32) return null;
    final override = extractorOverrideForTest;
    if (override != null) {
      return override(
        sourcePath: ksl3FilePath,
        videoBytes: null,
        maxWidth: maxWidth,
      );
    }
    if (kIsWeb || !Platform.isAndroid) return null;
    final keyCopy = Uint8List.fromList(keyBytes);
    try {
      return await _channel.invokeMethod<Uint8List>(
        'extractVideoKeyFrame',
        <String, Object?>{
          'ksl3FilePath': ksl3FilePath,
          'ksl3Key': keyCopy,
          'ksl3AssetId': assetId,
          'maxWidth': maxWidth,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } finally {
      _zeroize(keyCopy);
    }
  }

  /// Inserts a decrypted locked-vault video thumbnail into the bounded LRU
  /// cache so subsequent grid builds render synchronously and [evictLockedEntries]
  /// zeroizes it immediately on lock.
  void putLockedThumbnail(
    String assetId,
    Uint8List bytes, {
    int maxWidth = 320,
  }) {
    if (bytes.isEmpty) return;
    _put(
      _cacheKey(assetId, maxWidth, true),
      Uint8List.fromList(bytes),
      isLocked: true,
    );
  }

  /// Immediately disposes all locked-vault native Android video player
  /// sessions (called on vault lock or app backgrounding).
  static void disposeAllLockedNativeSessions() {
    if (kIsWeb || !Platform.isAndroid) return;
    unawaited(
      _channel
          .invokeMethod<void>('disposeLockedSessions')
          .catchError((Object _) {}),
    );
  }

  /// Atomically upgrades a legacy `KSL1`/`KSL2` video blob on disk to `KSL3`
  /// using Android native hardware-backed BoringSSL ChaCha20-Poly1305 off the
  /// UI thread. Returns `false` if unavailable so caller can fall back.
  static Future<bool> upgradeLegacyBlobToKsl3Native({
    required String blobFilePath,
    required Uint8List keyBytes,
    required String assetId,
    required String metaJson,
    required int chunkSize,
  }) async {
    if (kIsWeb || !Platform.isAndroid || keyBytes.length != 32) return false;
    final keyCopy = Uint8List.fromList(keyBytes);
    try {
      final ok = await _channel.invokeMethod<bool>(
        'upgradeLegacyBlobToKsl3',
        <String, Object?>{
          'blobFilePath': blobFilePath,
          'keyBytes': keyCopy,
          'assetId': assetId,
          'metaJson': metaJson,
          'chunkSize': chunkSize,
        },
      );
      return ok ?? false;
    } on Object {
      return false;
    } finally {
      _zeroize(keyCopy);
    }
  }

  /// Streams a plaintext local video file directly into an authenticated
  /// `KSL3` chunked AEAD file on disk using Android native BoringSSL off the
  /// UI thread. Returns `false` if unavailable so caller can fall back.
  static Future<bool> sealFileToKsl3Native({
    required String sourceFilePath,
    required String destFilePath,
    required Uint8List keyBytes,
    required String assetId,
    required String metaJson,
    required int chunkSize,
  }) async {
    if (kIsWeb || !Platform.isAndroid || keyBytes.length != 32) return false;
    final keyCopy = Uint8List.fromList(keyBytes);
    try {
      final ok = await _channel.invokeMethod<bool>(
        'sealFileToKsl3',
        <String, Object?>{
          'sourceFilePath': sourceFilePath,
          'destFilePath': destFilePath,
          'keyBytes': keyCopy,
          'assetId': assetId,
          'metaJson': metaJson,
          'chunkSize': chunkSize,
        },
      );
      return ok ?? false;
    } on Object {
      return false;
    } finally {
      _zeroize(keyCopy);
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

  /// Cancels all queued video key-frame extractions cleanly (called on
  /// background/pause so in-flight work never piles up across app resume).
  void cancelAllPending() {
    _globalEpoch++;
    final queued = List<_VideoThumbJob>.from(_pendingQueue);
    _pendingQueue.clear();
    for (final job in queued) {
      _cancelledCount++;
      job.activeWaiters = 0;
      job.completeSafe(null);
      if (identical(_inFlight[job.key], job)) {
        _inFlight.remove(job.key);
      }
    }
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
    _pendingQueue.removeWhere((job) {
      if (!job.isLocked) return false;
      job.activeWaiters = 0;
      job.completeSafe(null);
      return true;
    });
    final lockedInFlight = <String>[
      for (final entry in _inFlight.entries)
        if (entry.value.isLocked) entry.key,
    ];
    for (final key in lockedInFlight) {
      final job = _inFlight.remove(key);
      job?.activeWaiters = 0;
      job?.completeSafe(null);
    }
  }

  /// Clears the entire video thumbnail cache (for tests or memory pressure).
  void clearAll() {
    _lockedEpoch++;
    _globalEpoch++;
    for (final entry in _cache.values) {
      if (entry.isLocked) _zeroize(entry.bytes);
    }
    _cache.clear();
    final queued = List<_VideoThumbJob>.from(_pendingQueue);
    _pendingQueue.clear();
    for (final job in queued) {
      job.activeWaiters = 0;
      job.completeSafe(null);
    }
    final active = List<_VideoThumbJob>.from(_inFlight.values);
    _inFlight.clear();
    for (final job in active) {
      job.activeWaiters = 0;
      job.completeSafe(null);
    }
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
