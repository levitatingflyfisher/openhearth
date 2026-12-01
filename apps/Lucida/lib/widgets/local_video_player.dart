import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import 'photo_thumbnail_card.dart';

/// Offline local video player backed on Android by Lucida's native
/// Flutter `TextureRegistry` + `MediaPlayer` bridge
/// (`com.openhearth.lucida/video_texture`).
///
/// Renders decoded video frames directly onto a Flutter GPU `Texture` widget
/// (avoiding Android PlatformView black-screen bugs), supports decrypted
/// in-memory bytes for Locked Folder videos with zero unencrypted temp files,
/// muted auto-play looping, 1-tap mute/unmute, play/pause, and scrubbing.
class LocalVideoPlayerWidget extends StatefulWidget {
  const LocalVideoPlayerWidget({
    super.key,
    required this.asset,
    this.decryptedBytes,
    this.autoPlay = true,
    this.startMuted = true,
    this.showControls = true,
    this.externalPlaying,
    this.externalMuted,
    this.onTapSurface,
  });

  final PhotoAsset asset;
  final Uint8List? decryptedBytes;
  final bool autoPlay;
  final bool startMuted;
  final bool showControls;
  final bool? externalPlaying;
  final bool? externalMuted;
  final VoidCallback? onTapSurface;

  @override
  State<LocalVideoPlayerWidget> createState() => _LocalVideoPlayerWidgetState();
}

class _LocalVideoPlayerWidgetState extends State<LocalVideoPlayerWidget>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel(
    'com.openhearth.lucida/video_texture',
  );

  Timer? _pollTimer;
  int? _textureId;
  int _videoWidth = 0;
  int _videoHeight = 0;
  late bool _isPlaying;
  late bool _isMuted;
  bool _wasPlayingBeforeBackground = false;
  bool _syncInFlight = false;
  int _positionMs = 0;
  late int _durationMs;

  bool get _hasNativePlayableSource {
    if (kIsWeb || !Platform.isAndroid) return false;
    if (widget.decryptedBytes != null && widget.decryptedBytes!.isNotEmpty) {
      return true;
    }
    return File(widget.asset.sourcePath).existsSync();
  }

  double get _displayAspectRatio {
    if (_videoWidth > 0 && _videoHeight > 0) {
      return (_videoWidth / _videoHeight).clamp(0.2, 5.0);
    }
    return 16 / 9;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isPlaying = widget.externalPlaying ?? widget.autoPlay;
    _isMuted = widget.externalMuted ?? widget.startMuted;
    _durationMs = widget.asset.durationMs ?? 0;
    if (_hasNativePlayableSource) {
      unawaited(_initNativeTexture());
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
      if (_isPlaying) {
        _wasPlayingBeforeBackground = true;
        unawaited(_setPlaying(false));
      }
    } else if (state == AppLifecycleState.resumed && mounted) {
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
    if (oldWidget.asset.id != widget.asset.id ||
        oldWidget.asset.sourcePath != widget.asset.sourcePath ||
        oldWidget.decryptedBytes != widget.decryptedBytes) {
      unawaited(_disposeNativeTexture());
      _isPlaying = widget.externalPlaying ?? widget.autoPlay;
      _isMuted = widget.externalMuted ?? widget.startMuted;
      _positionMs = 0;
      _durationMs = widget.asset.durationMs ?? 0;
      _videoWidth = 0;
      _videoHeight = 0;
      if (_hasNativePlayableSource) {
        unawaited(_initNativeTexture());
      }
      return;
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
    _pollTimer?.cancel();
    unawaited(_disposeNativeTexture());
    super.dispose();
  }

  Future<void> _initNativeTexture() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'create',
        <String, Object?>{
          'sourcePath':
              widget.decryptedBytes == null ? widget.asset.sourcePath : null,
          'videoBytes': widget.decryptedBytes,
          'autoPlay': widget.externalPlaying ?? widget.autoPlay,
          'muted': widget.externalMuted ?? widget.startMuted,
          'looping': true,
        },
      );
      if (raw == null) return;
      final id = (raw['textureId'] as num?)?.toInt();
      if (id == null) return;
      if (!mounted) {
        await _channel.invokeMethod<void>('dispose', id);
        return;
      }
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
      if (widget.externalMuted != null) {
        unawaited(_setMuted(widget.externalMuted!));
      }
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        _syncFromNative();
      });
    } on PlatformException {
      // Fall back to static preview when native decoder is unavailable.
    } on MissingPluginException {
      // Expected in Dart VM widget tests.
    }
  }

  Future<void> _disposeNativeTexture() async {
    final id = _textureId;
    _textureId = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (id == null) return;
    try {
      await _channel.invokeMethod<void>('dispose', id);
    } on Object {
      // Ignore teardown races.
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
      if (raw == null || !mounted) return;
      final playing = (raw['isPlaying'] as bool?) ?? _isPlaying;
      final pos = (raw['positionMs'] as num?)?.toInt() ?? _positionMs;
      final dur = (raw['durationMs'] as num?)?.toInt() ?? _durationMs;
      final muted = (raw['muted'] as bool?) ?? _isMuted;
      final w = (raw['videoWidth'] as num?)?.toInt() ?? _videoWidth;
      final h = (raw['videoHeight'] as num?)?.toInt() ?? _videoHeight;
      if (playing != _isPlaying ||
          pos != _positionMs ||
          dur != _durationMs ||
          muted != _isMuted ||
          w != _videoWidth ||
          h != _videoHeight) {
        setState(() {
          _isPlaying = playing;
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

  Future<void> _toggleMute() => _setMuted(!_isMuted);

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

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTapSurface,
            child: _textureId != null
                ? Center(
                    child: AspectRatio(
                      aspectRatio: _displayAspectRatio,
                      child: Texture(
                        key: ValueKey<int>(_textureId!),
                        textureId: _textureId!,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      PhotoCanvasView(
                        asset: widget.asset,
                        fit: BoxFit.contain,
                        compact: false,
                        showDateStampOverlay: false,
                      ),
                      if (!_hasNativePlayableSource)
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
                                  _isPlaying
                                      ? Icons.play_arrow
                                      : Icons.pause,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  _isPlaying
                                      ? (_isMuted
                                          ? 'Auto-play (muted)'
                                          : 'Playing')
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
