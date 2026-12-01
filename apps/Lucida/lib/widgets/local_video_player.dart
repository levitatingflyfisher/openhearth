import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import 'photo_thumbnail_card.dart';

/// Offline local video player backed on Android by Lucida's native
/// `TextureView` + `MediaPlayer` PlatformView (`com.openhearth.lucida/video_view`).
///
/// Supports both in-place local files and decrypted in-memory bytes for Locked
/// Folder videos (with zero unencrypted temp files on disk), muted auto-play
/// looping, 1-tap mute/unmute, play/pause, and a clean progress scrubber.
class LocalVideoPlayerWidget extends StatefulWidget {
  const LocalVideoPlayerWidget({
    super.key,
    required this.asset,
    this.decryptedBytes,
    this.autoPlay = true,
    this.startMuted = true,
    this.showControls = true,
    this.onTapSurface,
  });

  final PhotoAsset asset;
  final Uint8List? decryptedBytes;
  final bool autoPlay;
  final bool startMuted;
  final bool showControls;
  final VoidCallback? onTapSurface;

  @override
  State<LocalVideoPlayerWidget> createState() => _LocalVideoPlayerWidgetState();
}

class _LocalVideoPlayerWidgetState extends State<LocalVideoPlayerWidget> {
  MethodChannel? _channel;
  Timer? _pollTimer;
  late bool _isPlaying;
  late bool _isMuted;
  int _positionMs = 0;
  late int _durationMs;

  bool get _hasNativePlayableSource {
    if (kIsWeb || !Platform.isAndroid) return false;
    if (widget.decryptedBytes != null && widget.decryptedBytes!.isNotEmpty) {
      return true;
    }
    return File(widget.asset.sourcePath).existsSync();
  }

  @override
  void initState() {
    super.initState();
    _isPlaying = widget.autoPlay;
    _isMuted = widget.startMuted;
    _durationMs = widget.asset.durationMs ?? 0;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  void _onPlatformViewCreated(int viewId) {
    _channel = MethodChannel('com.openhearth.lucida/video_view_$viewId');
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      _syncFromNative();
    });
  }

  Future<void> _syncFromNative() async {
    final ch = _channel;
    if (ch == null || !mounted) return;
    try {
      final raw = await ch.invokeMapMethod<String, dynamic>('getPlaybackState');
      if (raw == null || !mounted) return;
      final playing = (raw['isPlaying'] as bool?) ?? _isPlaying;
      final pos = (raw['positionMs'] as num?)?.toInt() ?? _positionMs;
      final dur = (raw['durationMs'] as num?)?.toInt() ?? _durationMs;
      final muted = (raw['muted'] as bool?) ?? _isMuted;
      if (playing != _isPlaying ||
          pos != _positionMs ||
          dur != _durationMs ||
          muted != _isMuted) {
        setState(() {
          _isPlaying = playing;
          _positionMs = pos;
          if (dur > 0) _durationMs = dur;
          _isMuted = muted;
        });
      }
    } on PlatformException {
      // Ignore transient platform view teardown ticks.
    } on MissingPluginException {
      _pollTimer?.cancel();
    }
  }

  Future<void> _toggleMute() async {
    final next = !_isMuted;
    setState(() => _isMuted = next);
    try {
      await _channel?.invokeMethod<void>('setMuted', next);
    } on Object {
      // Keep UI state in sync in test/non-Android hosts.
    }
  }

  Future<void> _togglePlayPause() async {
    final next = !_isPlaying;
    setState(() => _isPlaying = next);
    try {
      await _channel?.invokeMethod<void>('setPlaying', next);
    } on Object {
      // Keep UI state in sync in test/non-Android hosts.
    }
  }

  Future<void> _seekTo(double fraction) async {
    final total = _durationMs > 0 ? _durationMs : 10000;
    final targetMs = (fraction.clamp(0.0, 1.0) * total).round();
    setState(() => _positionMs = targetMs);
    try {
      await _channel?.invokeMethod<void>('seekTo', targetMs);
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
            child: _hasNativePlayableSource
                ? AndroidView(
                    viewType: 'com.openhearth.lucida/video_view',
                    creationParamsCodec: const StandardMessageCodec(),
                    creationParams: <String, Object?>{
                      'sourcePath': widget.decryptedBytes == null
                          ? widget.asset.sourcePath
                          : null,
                      'videoBytes': widget.decryptedBytes,
                      'autoPlay': widget.autoPlay,
                      'muted': widget.startMuted,
                      'looping': true,
                    },
                    onPlatformViewCreated: _onPlatformViewCreated,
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
