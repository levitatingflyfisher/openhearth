import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/locked_folder_service.dart';
import 'photo_thumbnail_card.dart';

/// Offline local video player backed on Android by Lucida's native
/// Flutter `TextureRegistry` + `MediaPlayer` bridge
/// (`com.openhearth.lucida/video_texture`).
///
/// For Private Vault videos, streams decrypted byte ranges in O(1) RAM via
/// [LockedFolderService.openVideoPlaybackSession] (native `KSL3` chunked AEAD
/// `MediaDataSource` on Android with zero `INTERNET` permission, or ephemeral
/// authenticated `127.0.0.1` loopback HTTP `206 Partial Content` streaming),
/// writing zero plaintext files to disk and cleanly releasing hardware
/// decoders whenever switching videos, swiping off-page, or backgrounding.
class LocalVideoPlayerWidget extends StatefulWidget {
  const LocalVideoPlayerWidget({
    super.key,
    required this.asset,
    this.decryptedBytes,
    this.lockedService,
    this.posterBytes,
    this.isActive = true,
    this.autoPlay = true,
    this.startMuted = true,
    this.showControls = true,
    this.externalPlaying,
    this.externalMuted,
    this.onMutedChanged,
    this.onTapSurface,
  });

  final PhotoAsset asset;
  final Uint8List? decryptedBytes;
  final LockedFolderService? lockedService;
  final Uint8List? posterBytes;
  final bool isActive;
  final bool autoPlay;
  final bool startMuted;
  final bool showControls;
  final bool? externalPlaying;
  final bool? externalMuted;
  final ValueChanged<bool>? onMutedChanged;
  final VoidCallback? onTapSurface;

  @override
  State<LocalVideoPlayerWidget> createState() => _LocalVideoPlayerWidgetState();
}

class _LocalVideoPlayerWidgetState extends State<LocalVideoPlayerWidget>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel(
    'com.openhearth.lucida/video_texture',
  );
  static final Map<int, _LocalVideoPlayerWidgetState> _sessionListeners =
      <int, _LocalVideoPlayerWidgetState>{};
  static bool _channelHandlerRegistered = false;

  static void _ensureChannelHandlerRegistered() {
    if (_channelHandlerRegistered) return;
    _channelHandlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onSessionEvent') return;
      final args = call.arguments;
      if (args is! Map) return;
      final id = (args['textureId'] as num?)?.toInt();
      if (id == null) return;
      _sessionListeners[id]?._handleNativeSessionEvent(
        Map<String, dynamic>.from(args),
      );
    });
  }

  Timer? _pollTimer;
  int? _textureId;
  int _sessionGeneration = 0;
  VaultVideoPlaybackHandle? _playbackHandle;
  LockedDecryptTask? _posterTask;
  Uint8List? _loadedPosterBytes;

  int _videoWidth = 0;
  int _videoHeight = 0;
  late bool _isPlaying;
  late bool _isMuted;
  bool _userToggledMute = false;
  bool _wasPlayingBeforeBackground = false;
  bool _syncInFlight = false;
  bool _isPreparing = false;
  bool _isPrepared = false;
  bool _hasPlaybackError = false;
  int _positionMs = 0;
  late int _durationMs;

  bool get _isLockedVideo => widget.lockedService != null;

  Uint8List? get _effectivePosterBytes =>
      widget.posterBytes ??
      _loadedPosterBytes ??
      widget.lockedService?.peekVideoThumbnailBytes(widget.asset.id);

  double get _displayAspectRatio {
    if (_videoWidth > 0 && _videoHeight > 0) {
      return (_videoWidth / _videoHeight).clamp(0.2, 5.0);
    }
    return 16 / 9;
  }

  @override
  void initState() {
    super.initState();
    _ensureChannelHandlerRegistered();
    WidgetsBinding.instance.addObserver(this);
    _isPlaying = widget.externalPlaying ?? widget.autoPlay;
    _isMuted = widget.externalMuted ?? widget.startMuted;
    _durationMs = widget.asset.durationMs ?? 0;
    _loadPosterIfNeeded();
    if (widget.isActive) {
      unawaited(_startPlaybackSession());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _pollTimer?.cancel();
      _pollTimer = null;
      if (_isLockedVideo &&
          (state == AppLifecycleState.paused ||
              state == AppLifecycleState.hidden ||
              state == AppLifecycleState.detached)) {
        // Vault auto-locks on background: immediately cancel in-flight stream
        // and release native decoder + key handle.
        _sessionGeneration++;
        unawaited(_disposePlaybackSession());
        return;
      }
      if (_isPlaying) {
        _wasPlayingBeforeBackground = true;
        unawaited(_setPlaying(false));
      }
    } else if (state == AppLifecycleState.resumed && mounted) {
      if (!widget.isActive) return;
      if (_textureId != null && _pollTimer == null) {
        _pollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
          _syncFromNative();
        });
      }
      if (_wasPlayingBeforeBackground) {
        _wasPlayingBeforeBackground = false;
        unawaited(_setPlaying(true));
      }
    }
  }

  @override
  void didUpdateWidget(covariant LocalVideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sourceChanged = oldWidget.asset.id != widget.asset.id ||
        oldWidget.asset.sourcePath != widget.asset.sourcePath ||
        oldWidget.decryptedBytes != widget.decryptedBytes ||
        oldWidget.lockedService != widget.lockedService;

    if (sourceChanged) {
      _posterTask?.cancel();
      _posterTask = null;
      _loadedPosterBytes = null;
      _sessionGeneration++;
      unawaited(_disposePlaybackSession());
      _isPlaying = widget.externalPlaying ?? widget.autoPlay;
      _isMuted = widget.externalMuted ?? widget.startMuted;
      _userToggledMute = false;
      _positionMs = 0;
      _durationMs = widget.asset.durationMs ?? 0;
      _videoWidth = 0;
      _videoHeight = 0;
      _isPrepared = false;
      _isPreparing = false;
      _hasPlaybackError = false;
      _loadPosterIfNeeded();
      if (widget.isActive) {
        unawaited(_startPlaybackSession());
      }
      return;
    }

    if (oldWidget.isActive != widget.isActive) {
      if (!widget.isActive) {
        _sessionGeneration++;
        unawaited(_disposePlaybackSession());
        if (mounted) {
          setState(() {
            _isPreparing = false;
            _isPrepared = false;
          });
        }
      } else {
        // Sync sticky volume preference right before becoming active so
        // pre-built adjacent carousel pages pick up the latest mute toggle.
        _isMuted = widget.externalMuted ?? widget.startMuted;
        _userToggledMute = false;
        _isPlaying = widget.externalPlaying ?? widget.autoPlay;
        unawaited(_startPlaybackSession());
      }
      return;
    }

    if (widget.externalMuted == null &&
        oldWidget.startMuted != widget.startMuted &&
        (!widget.isActive || !_userToggledMute)) {
      if (widget.isActive) {
        unawaited(_setMuted(widget.startMuted));
      } else {
        _isMuted = widget.startMuted;
      }
    }

    if (widget.externalPlaying != null &&
        widget.externalPlaying != _isPlaying) {
      unawaited(_setPlaying(widget.externalPlaying!));
    }
    if (widget.externalMuted != null && widget.externalMuted != _isMuted) {
      unawaited(_setMuted(widget.externalMuted!));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessionGeneration++;
    _posterTask?.cancel();
    _posterTask = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    unawaited(_disposePlaybackSession());
    super.dispose();
  }

  void _loadPosterIfNeeded() {
    if (widget.posterBytes != null && widget.posterBytes!.isNotEmpty) return;
    final svc = widget.lockedService;
    if (svc == null || !svc.isUnlocked) return;
    final cached = svc.peekVideoThumbnailBytes(widget.asset.id);
    if (cached != null) {
      _loadedPosterBytes = cached;
      return;
    }
    final targetId = widget.asset.id;
    final task = svc.requestVideoThumbnailBytes(targetId);
    _posterTask = task;
    unawaited(
      task.future.then((bytes) {
        if (!mounted || task.isCancelled || widget.asset.id != targetId) return;
        if (bytes != null && bytes.isNotEmpty) {
          setState(() => _loadedPosterBytes = bytes);
        }
      }).catchError((Object _) {}),
    );
  }

  Future<void> _startPlaybackSession() async {
    final gen = ++_sessionGeneration;
    await _disposePlaybackSession();
    if (!mounted || gen != _sessionGeneration || !widget.isActive) return;

    if (kIsWeb || !Platform.isAndroid) {
      // Non-Android / Dart VM widget test host: keep lightweight mock controls
      // responsive without attempting Android native MethodChannel creation.
      if (_isLockedVideo && widget.lockedService!.isUnlocked) {
        // Still validate streaming session setup lazily if needed on desktop;
        // do not block widget tests.
      }
      return;
    }

    if (mounted) {
      setState(() {
        _isPreparing = true;
        _isPrepared = false;
        _hasPlaybackError = false;
      });
    }

    VaultVideoPlaybackHandle? handle;
    try {
      final initialMuted = widget.externalMuted ?? _isMuted;
      final createArgs = <String, Object?>{
        'autoPlay': widget.externalPlaying ?? _isPlaying,
        'muted': initialMuted,
        'looping': true,
        'isLocked': _isLockedVideo,
      };

      final lockedSvc = widget.lockedService;
      if (lockedSvc != null) {
        if (!lockedSvc.isUnlocked) {
          if (mounted && gen == _sessionGeneration) {
            setState(() => _isPreparing = false);
          }
          return;
        }
        handle = await lockedSvc.openVideoPlaybackSession(widget.asset.id);
        if (!mounted || gen != _sessionGeneration || !widget.isActive) {
          await handle.dispose();
          return;
        }
        _playbackHandle = handle;
        if (handle.usesNativeKsl3) {
          createArgs['ksl3FilePath'] = handle.ksl3FilePath;
          createArgs['ksl3Key'] = handle.ksl3KeyBytes;
          createArgs['ksl3AssetId'] = handle.assetId;
        } else if (handle.streamUrl != null) {
          createArgs['streamUrl'] = handle.streamUrl.toString();
        } else if (handle.fallbackBytes != null &&
            handle.fallbackBytes!.isNotEmpty) {
          createArgs['videoBytes'] = handle.fallbackBytes;
        } else {
          await handle.dispose();
          _playbackHandle = null;
          if (mounted && gen == _sessionGeneration) {
            setState(() {
              _isPreparing = false;
              _hasPlaybackError = true;
            });
          }
          return;
        }
      } else if (widget.decryptedBytes != null &&
          widget.decryptedBytes!.isNotEmpty) {
        createArgs['videoBytes'] = widget.decryptedBytes;
      } else {
        final exists = await File(widget.asset.sourcePath).exists();
        if (!mounted || gen != _sessionGeneration || !widget.isActive) return;
        if (!exists) {
          setState(() => _isPreparing = false);
          return;
        }
        createArgs['sourcePath'] = widget.asset.sourcePath;
      }

      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'create',
        createArgs,
      );
      if (raw == null) {
        await handle?.dispose();
        if (identical(_playbackHandle, handle)) _playbackHandle = null;
        if (mounted && gen == _sessionGeneration) {
          setState(() {
            _isPreparing = false;
            _hasPlaybackError = _isLockedVideo;
          });
        }
        return;
      }
      final id = (raw['textureId'] as num?)?.toInt();
      if (id == null) {
        await handle?.dispose();
        if (identical(_playbackHandle, handle)) _playbackHandle = null;
        if (mounted && gen == _sessionGeneration) {
          setState(() {
            _isPreparing = false;
            _hasPlaybackError = true;
          });
        }
        return;
      }
      if (!mounted || gen != _sessionGeneration || !widget.isActive) {
        await _channel.invokeMethod<void>('dispose', id);
        await handle?.dispose();
        if (identical(_playbackHandle, handle)) _playbackHandle = null;
        return;
      }

      _sessionListeners[id] = this;
      setState(() {
        _textureId = id;
        final w = (raw['videoWidth'] as num?)?.toInt() ?? 0;
        final h = (raw['videoHeight'] as num?)?.toInt() ?? 0;
        if (w > 0 && h > 0) {
          _videoWidth = w;
          _videoHeight = h;
        }
      });
      if (widget.externalPlaying != null) {
        unawaited(_setPlaying(widget.externalPlaying!));
      }
      final desiredMuted = widget.externalMuted ?? _isMuted;
      if (desiredMuted != initialMuted || widget.externalMuted != null) {
        unawaited(_setMuted(desiredMuted));
      }
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        _syncFromNative();
      });
      unawaited(_syncFromNative());
    } on MissingPluginException {
      // Expected in Dart VM widget tests.
      if (mounted && gen == _sessionGeneration) {
        setState(() => _isPreparing = false);
      }
    } on Object {
      await handle?.dispose();
      if (identical(_playbackHandle, handle)) _playbackHandle = null;
      if (mounted && gen == _sessionGeneration) {
        setState(() {
          _isPreparing = false;
          _isPrepared = false;
          _hasPlaybackError = true;
        });
      }
    }
  }

  void _handleNativeSessionEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final id = (event['textureId'] as num?)?.toInt();
    if (id == null || id != _textureId) return;
    final type = event['type'] as String?;
    if (type == 'prepared') {
      final w = (event['videoWidth'] as num?)?.toInt() ?? _videoWidth;
      final h = (event['videoHeight'] as num?)?.toInt() ?? _videoHeight;
      final dur = (event['durationMs'] as num?)?.toInt() ?? _durationMs;
      final playing = (event['isPlaying'] as bool?) ?? _isPlaying;
      setState(() {
        _isPrepared = true;
        _isPreparing = false;
        _hasPlaybackError = false;
        _isPlaying = playing;
        if (dur > 0) _durationMs = dur;
        if (w > 0 && h > 0) {
          _videoWidth = w;
          _videoHeight = h;
        }
      });
    } else if (type == 'videoSize') {
      final w = (event['videoWidth'] as num?)?.toInt() ?? 0;
      final h = (event['videoHeight'] as num?)?.toInt() ?? 0;
      if (w > 0 && h > 0 && (w != _videoWidth || h != _videoHeight)) {
        setState(() {
          _videoWidth = w;
          _videoHeight = h;
        });
      }
    } else if (type == 'error') {
      _pollTimer?.cancel();
      _pollTimer = null;
      setState(() {
        _isPreparing = false;
        _isPrepared = false;
        _hasPlaybackError = true;
        _isPlaying = false;
      });
    }
  }

  Future<void> _disposePlaybackSession() async {
    final id = _textureId;
    _textureId = null;
    if (id != null && identical(_sessionListeners[id], this)) {
      _sessionListeners.remove(id);
    }
    _pollTimer?.cancel();
    _pollTimer = null;
    final handle = _playbackHandle;
    _playbackHandle = null;
    if (id != null) {
      try {
        await _channel.invokeMethod<void>('dispose', id);
      } on Object {
        // Ignore teardown races.
      }
    }
    if (handle != null) {
      try {
        await handle.dispose();
      } on Object {
        // Ignore teardown races.
      }
    }
  }

  Future<void> _syncFromNative() async {
    final id = _textureId;
    if (id == null || !mounted || _syncInFlight) return;
    _syncInFlight = true;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getPlaybackState',
        id,
      );
      if (raw == null || !mounted || _textureId != id) return;
      final prepared = (raw['prepared'] as bool?) ?? _isPrepared;
      final hasErr = (raw['hasError'] as bool?) ?? false;
      final playing = (raw['isPlaying'] as bool?) ?? _isPlaying;
      final pos = (raw['positionMs'] as num?)?.toInt() ?? _positionMs;
      final dur = (raw['durationMs'] as num?)?.toInt() ?? _durationMs;
      final muted = (raw['muted'] as bool?) ?? _isMuted;
      final w = (raw['videoWidth'] as num?)?.toInt() ?? _videoWidth;
      final h = (raw['videoHeight'] as num?)?.toInt() ?? _videoHeight;
      if (hasErr) {
        _pollTimer?.cancel();
        _pollTimer = null;
        setState(() {
          _isPreparing = false;
          _isPrepared = false;
          _hasPlaybackError = true;
          _isPlaying = false;
        });
        return;
      }
      if (prepared != _isPrepared ||
          (_isPreparing && prepared) ||
          playing != _isPlaying ||
          pos != _positionMs ||
          dur != _durationMs ||
          muted != _isMuted ||
          w != _videoWidth ||
          h != _videoHeight) {
        setState(() {
          _isPrepared = prepared;
          if (prepared) {
            _isPreparing = false;
            _hasPlaybackError = false;
            _isPlaying = playing;
          }
          _positionMs = pos;
          if (dur > 0) _durationMs = dur;
          _isMuted = muted;
          if (w > 0 && h > 0) {
            _videoWidth = w;
            _videoHeight = h;
          }
        });
      }
    } on PlatformException {
      // Ignore transient teardown ticks.
    } on MissingPluginException {
      _pollTimer?.cancel();
    } finally {
      _syncInFlight = false;
    }
  }

  Future<void> _setMuted(bool next) async {
    if (mounted) {
      setState(() => _isMuted = next);
    } else {
      _isMuted = next;
    }
    final id = _textureId;
    if (id == null) return;
    try {
      await _channel.invokeMethod<void>('setMuted', <String, Object?>{
        'textureId': id,
        'muted': next,
      });
    } on Object {
      // Keep UI state in sync in test/non-Android hosts.
    }
  }

  Future<void> _toggleMute() {
    _userToggledMute = true;
    final next = !_isMuted;
    widget.onMutedChanged?.call(next);
    return _setMuted(next);
  }

  Future<void> _setPlaying(bool next) async {
    if (mounted) {
      setState(() => _isPlaying = next);
    } else {
      _isPlaying = next;
    }
    final id = _textureId;
    if (id == null) return;
    try {
      await _channel.invokeMethod<void>('setPlaying', <String, Object?>{
        'textureId': id,
        'playing': next,
      });
    } on Object {
      // Keep UI state in sync in test/non-Android hosts.
    }
  }

  Future<void> _togglePlayPause() => _setPlaying(!_isPlaying);

  Future<void> _seekTo(double fraction) async {
    final total = _durationMs > 0 ? _durationMs : 10000;
    final targetMs = (fraction.clamp(0.0, 1.0) * total).round();
    setState(() => _positionMs = targetMs);
    final id = _textureId;
    if (id == null) return;
    try {
      await _channel.invokeMethod<void>('seekTo', <String, Object?>{
        'textureId': id,
        'positionMs': targetMs,
      });
    } on Object {
      // Keep UI state in sync in test/non-Android hosts.
    }
  }

  static String _formatMs(int ms) {
    final totalSeconds = (ms / 1000).round().clamp(0, 35999);
    final mins = totalSeconds ~/ 60;
    final secs = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final totalMs = _durationMs > 0 ? _durationMs : 10000;
    final progress = (_positionMs / totalMs).clamp(0.0, 1.0);
    final showLiveTexture = _textureId != null && _isPrepared && !_hasPlaybackError;
    final isNonAndroidFallback = kIsWeb || !Platform.isAndroid;

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTapSurface,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (showLiveTexture)
                  Center(
                    child: AspectRatio(
                      aspectRatio: _displayAspectRatio,
                      child: Texture(
                        key: ValueKey<int>(_textureId!),
                        textureId: _textureId!,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
                  )
                else
                  PhotoCanvasView(
                    asset: widget.asset,
                    videoPosterBytes: _effectivePosterBytes,
                    fit: BoxFit.contain,
                    compact: false,
                    showDateStampOverlay: false,
                    isLockedVault: _isLockedVideo,
                  ),
                if (_isPreparing && !showLiveTexture && !_hasPlaybackError)
                  const Center(
                    child: CircularProgressIndicator(
                      key: Key('video_loading_indicator'),
                      color: Colors.white,
                      strokeWidth: 2.5,
                    ),
                  )
                else if (_hasPlaybackError)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: OhSpacing.md,
                        vertical: OhSpacing.sm,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.78),
                        borderRadius: OhRadii.md,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: Colors.white70,
                            size: 28,
                          ),
                          const SizedBox(height: OhSpacing.xs),
                          Text(
                            'Video could not start',
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(color: Colors.white),
                          ),
                          const SizedBox(height: OhSpacing.xs),
                          FilledButton.icon(
                            key: const Key('video_retry_button'),
                            onPressed: _startPlaybackSession,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.refresh),
                            label: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (isNonAndroidFallback && !showLiveTexture)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: OhSpacing.md,
                        vertical: OhSpacing.xs,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.62),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _isPlaying ? Icons.play_arrow : Icons.pause,
                            color: Colors.white,
                            size: 20,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _isPlaying
                                ? (_isMuted ? 'Auto-play (muted)' : 'Playing')
                                : 'Paused',
                            style: Theme.of(context)
                                .textTheme
                                .labelMedium
                                ?.copyWith(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (widget.showControls)
            Positioned(
              left: OhSpacing.md,
              right: OhSpacing.md,
              bottom: 84,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: OhSpacing.xs,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.65),
                  borderRadius: OhRadii.md,
                ),
                child: Row(
                  children: [
                    IconButton(
                      key: const Key('video_play_pause_button'),
                      tooltip: _isPlaying ? 'Pause video' : 'Play video',
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      onPressed: _togglePlayPause,
                      icon: Icon(
                        _isPlaying ? Icons.pause : Icons.play_arrow,
                        color: Colors.white,
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: Colors.white,
                          inactiveTrackColor: Colors.white30,
                          thumbColor: Colors.white,
                        ),
                        child: Slider(
                          key: const Key('video_progress_slider'),
                          value: progress,
                          onChanged: _seekTo,
                        ),
                      ),
                    ),
                    Text(
                      _durationMs > 0
                          ? '${_formatMs(_positionMs)}/${_formatMs(_durationMs)}'
                          : _formatMs(_positionMs),
                      style: Theme.of(context)
                          .textTheme
                          .labelSmall
                          ?.copyWith(color: Colors.white70),
                    ),
                    IconButton(
                      key: const Key('video_mute_toggle_button'),
                      tooltip: _isMuted ? 'Unmute video' : 'Mute video',
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      onPressed: _toggleMute,
                      icon: Icon(
                        _isMuted ? Icons.volume_off : Icons.volume_up,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
