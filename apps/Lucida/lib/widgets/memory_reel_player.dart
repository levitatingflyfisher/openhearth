import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/memory_reel.dart';
import '../models/photo_asset.dart';
import '../services/locked_folder_service.dart';
import 'local_video_player.dart';
import 'photo_thumbnail_card.dart';

/// Animated short memory reel player with Ken Burns pan/zoom motion, story
/// progress bars, scrubber, and play/pause/prev/next controls.
///
/// Used identically by both Main Memories and Locked Memories. When
/// [isLockedVault] is true, ZERO Share or external export actions exist.
class MemoryReelPlayerScreen extends StatefulWidget {
  const MemoryReelPlayerScreen({
    super.key,
    required this.reel,
    required this.assets,
    this.memoryBytesById = const {},
    this.loadBytes,
    this.lockedService,
    this.isLockedVault = false,
    this.initialMuted = false,
    this.onMutedChanged,
    this.slideDuration = const Duration(seconds: 4),
    this.onOpenAsset,
  });

  final MemoryReel reel;
  final List<PhotoAsset> assets;
  final Map<String, Uint8List> memoryBytesById;
  final Future<Uint8List?> Function(String assetId)? loadBytes;
  final LockedFolderService? lockedService;
  final bool isLockedVault;
  final bool initialMuted;
  final ValueChanged<bool>? onMutedChanged;
  final Duration slideDuration;
  final void Function(PhotoAsset asset)? onOpenAsset;

  @override
  State<MemoryReelPlayerScreen> createState() => _MemoryReelPlayerScreenState();
}

class _MemoryReelPlayerScreenState extends State<MemoryReelPlayerScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  int _index = 0;
  bool _playing = true;
  late bool _muted;
  final Map<String, Uint8List> _lazyBytes = <String, Uint8List>{};

  void _ensureSlideBytes(int idx) {
    final loader = widget.loadBytes;
    if (loader == null || widget.assets.isEmpty) return;
    final indices = <int>{
      idx.clamp(0, widget.assets.length - 1),
      (idx + 1) % widget.assets.length,
    };
    for (final i in indices) {
      final slideAsset = widget.assets[i];
      if (slideAsset.isVideo && widget.lockedService != null) {
        // Locked videos stream via openVideoPlaybackSession in O(1) RAM.
        continue;
      }
      final id = slideAsset.id;
      if (widget.memoryBytesById.containsKey(id) || _lazyBytes.containsKey(id)) {
        continue;
      }
      unawaited(
        loader(id).then((bytes) {
          if (!mounted || bytes == null) return;
          setState(() {
            _lazyBytes[id] = bytes;
            // Keep only a small sliding window around the current slide.
            if (_lazyBytes.length > 4) {
              final keep = {
                widget.assets[_index.clamp(0, widget.assets.length - 1)].id,
                widget.assets[(_index + 1) % widget.assets.length].id,
              };
              _lazyBytes.removeWhere((k, _) => !keep.contains(k));
            }
          });
        }).catchError((Object _) {
          // Ignore corrupted or locked-mid-flight blobs.
        }),
      );
    }
  }

  Duration _durationForIndex(int idx) {
    if (widget.assets.isEmpty) return widget.slideDuration;
    final asset = widget.assets[idx.clamp(0, widget.assets.length - 1)];
    if (!asset.isVideo) return widget.slideDuration;
    final rawMs = asset.durationMs;
    if (rawMs != null && rawMs > 0) {
      return Duration(milliseconds: rawMs.clamp(4000, 15000));
    }
    return const Duration(seconds: 8);
  }

  @override
  void initState() {
    super.initState();
    _muted = widget.initialMuted;
    _controller = AnimationController(
      vsync: this,
      duration: _durationForIndex(0),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _advanceSlide();
        }
      });
    if (widget.assets.isNotEmpty) {
      _ensureSlideBytes(0);
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _lazyBytes.clear();
    _controller.dispose();
    super.dispose();
  }

  void _advanceSlide() {
    if (widget.assets.isEmpty) return;
    final next = (_index + 1) % widget.assets.length;
    setState(() {
      _index = next;
    });
    _ensureSlideBytes(next);
    _controller.duration = _durationForIndex(next);
    _controller.forward(from: 0.0);
  }

  void _prevSlide() {
    if (widget.assets.isEmpty) return;
    final prev = (_index - 1 + widget.assets.length) % widget.assets.length;
    setState(() {
      _index = prev;
    });
    _ensureSlideBytes(prev);
    _controller.duration = _durationForIndex(prev);
    if (_playing) {
      _controller.forward(from: 0.0);
    } else {
      _controller.value = 0.0;
    }
  }

  void _nextSlide() {
    if (widget.assets.isEmpty) return;
    final next = (_index + 1) % widget.assets.length;
    setState(() {
      _index = next;
    });
    _ensureSlideBytes(next);
    _controller.duration = _durationForIndex(next);
    if (_playing) {
      _controller.forward(from: 0.0);
    } else {
      _controller.value = 0.0;
    }
  }

  void _togglePlayPause() {
    if (widget.assets.isEmpty) return;
    setState(() {
      _playing = !_playing;
      if (_playing) {
        _controller.forward();
      } else {
        _controller.stop();
      }
    });
  }

  void _toggleMuted() {
    final next = !_muted;
    setState(() {
      _muted = next;
    });
    widget.onMutedChanged?.call(next);
  }

  void _scrubTo(double totalFraction) {
    if (widget.assets.isEmpty) return;
    final total = widget.assets.length;
    final scaled = (totalFraction.clamp(0.0, 0.9999)) * total;
    final nextIdx = scaled.floor().clamp(0, total - 1);
    final withinSlide = (scaled - nextIdx).clamp(0.0, 1.0);
    setState(() {
      _index = nextIdx;
      _controller.duration = _durationForIndex(nextIdx);
      _controller.value = withinSlide;
      if (_playing) {
        _controller.forward();
      }
    });
    _ensureSlideBytes(nextIdx);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final assets = widget.assets;

    if (assets.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: Text(widget.reel.title),
        ),
        body: const Center(
          child: Text(
            'No photos in reel',
            style: TextStyle(color: Colors.white70),
          ),
        ),
      );
    }

    final current = assets[_index.clamp(0, assets.length - 1)];
    final bytes = _lazyBytes[current.id] ?? widget.memoryBytesById[current.id];
    final panDirection = _index.isEven ? 1.0 : -1.0;

    return Scaffold(
      key: Key(
        widget.isLockedVault
            ? 'locked_reel_player_screen'
            : 'open_reel_player_screen',
      ),
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Live hardware-decoded video stage for videos; Ken Burns pan/zoom for still photos.
            if (current.isVideo)
              SizedBox.expand(
                key: ValueKey('reel_video_stage_${current.id}'),
                child: LocalVideoPlayerWidget(
                  key: ValueKey('reel_video_player_${current.id}'),
                  asset: current,
                  decryptedBytes: widget.lockedService == null ? bytes : null,
                  lockedService: widget.lockedService,
                  autoPlay: _playing,
                  startMuted: _muted,
                  externalPlaying: _playing,
                  externalMuted: _muted,
                  showControls: false,
                ),
              )
            else
              AnimatedBuilder(
                animation: _controller,
                builder: (context, child) {
                  final t = Curves.easeInOut.transform(_controller.value);
                  final scale = 1.0 + (0.12 * t);
                  final dx = panDirection * 14.0 * (t - 0.5);
                  final dy = -8.0 * (t - 0.5);
                  return ClipRect(
                    child: Transform.translate(
                      offset: Offset(dx, dy),
                      child: Transform.scale(
                        scale: scale,
                        child: child,
                      ),
                    ),
                  );
                },
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 350),
                  child: SizedBox.expand(
                    key: ValueKey(current.id),
                    child: PhotoCanvasView(
                      asset: current,
                      imageBytes: bytes,
                      fit: BoxFit.cover,
                      compact: false,
                    ),
                  ),
                ),
              ),

            // Subtle top & bottom contrast scrims for crisp legibility
            IgnorePointer(
              child: Column(
                children: [
                  Container(
                    height: 110,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.72),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    height: 180,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.82),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Top progress bars + header (NO Share button when locked!)
            Positioned(
              top: OhSpacing.xs,
              left: OhSpacing.sm,
              right: OhSpacing.sm,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedBuilder(
                    animation: _controller,
                    builder: (_, _) => Row(
                      children: [
                        for (var i = 0; i < assets.length; i++)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(2),
                                child: LinearProgressIndicator(
                                  minHeight: 3,
                                  value: i < _index
                                      ? 1.0
                                      : (i == _index ? _controller.value : 0.0),
                                  backgroundColor: Colors.white30,
                                  valueColor:
                                      const AlwaysStoppedAnimation<Color>(
                                    Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Row(
                    children: [
                      if (widget.isLockedVault)
                        const Padding(
                          padding: EdgeInsets.only(right: OhSpacing.xs),
                          child: Icon(
                            Icons.lock_outline,
                            size: 18,
                            color: Colors.white,
                          ),
                        ),
                      Expanded(
                        child: Text(
                          widget.reel.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        '${_index + 1}/${assets.length}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: Colors.white70,
                        ),
                      ),
                      if (current.isVideo) ...[
                        const SizedBox(width: OhSpacing.xs),
                        IconButton(
                          key: const Key('reel_mute_button'),
                          tooltip: _muted ? 'Unmute video' : 'Mute video',
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          onPressed: _toggleMuted,
                          icon: Icon(
                            _muted ? Icons.volume_off : Icons.volume_up,
                            color: Colors.white,
                          ),
                        ),
                      ],
                      const SizedBox(width: OhSpacing.xs),
                      IconButton(
                        key: const Key('reel_close_button'),
                        tooltip: 'Close reel',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close, color: Colors.white),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Bottom title/date overlay + playback scrubber & controls
            Positioned(
              left: OhSpacing.md,
              right: OhSpacing.md,
              bottom: OhSpacing.md,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    current.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    current.exif.placeLabel.isNotEmpty
                        ? '${current.dayKey} | ${current.exif.placeLabel}'
                        : current.dayKey,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: Colors.white70,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  AnimatedBuilder(
                    animation: _controller,
                    builder: (_, _) {
                      final totalProgress =
                          (_index + _controller.value) / assets.length;
                      return SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: Colors.white,
                          inactiveTrackColor: Colors.white30,
                          thumbColor: Colors.white,
                        ),
                        child: Slider(
                          key: const Key('reel_progress_slider'),
                          value: totalProgress.clamp(0.0, 1.0),
                          onChanged: _scrubTo,
                        ),
                      );
                    },
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        key: const Key('reel_prev_button'),
                        tooltip: 'Previous photo',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: _prevSlide,
                        icon: const Icon(
                          Icons.skip_previous,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                      const SizedBox(width: OhSpacing.sm),
                      IconButton(
                        key: const Key('reel_play_pause_button'),
                        tooltip: _playing ? 'Pause reel' : 'Play reel',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: _togglePlayPause,
                        icon: Icon(
                          _playing
                              ? Icons.pause_circle_filled
                              : Icons.play_circle_filled,
                          color: Colors.white,
                          size: 40,
                        ),
                      ),
                      const SizedBox(width: OhSpacing.sm),
                      IconButton(
                        key: const Key('reel_next_button'),
                        tooltip: 'Next photo',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: _nextSlide,
                        icon: const Icon(
                          Icons.skip_next,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                      if (widget.onOpenAsset != null) ...[
                        const SizedBox(width: OhSpacing.sm),
                        IconButton(
                          key: const Key('reel_open_photo_button'),
                          tooltip: 'Open photo',
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          onPressed: () {
                            _controller.stop();
                            setState(() => _playing = false);
                            widget.onOpenAsset!(current);
                          },
                          icon: const Icon(
                            Icons.open_in_full,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact dialog for creating a custom short memory reel from selected photos.
Future<({String title, List<String> assetIds})?> showNewReelDialog(
  BuildContext context, {
  required List<PhotoAsset> assets,
  Map<String, Uint8List> memoryBytesById = const {},
  bool isLockedVault = false,
}) {
  return showDialog<({String title, List<String> assetIds})>(
    context: context,
    builder: (_) => _NewReelDialog(
      assets: assets,
      memoryBytesById: memoryBytesById,
      isLockedVault: isLockedVault,
    ),
  );
}

class _NewReelDialog extends StatefulWidget {
  const _NewReelDialog({
    required this.assets,
    required this.memoryBytesById,
    required this.isLockedVault,
  });

  final List<PhotoAsset> assets;
  final Map<String, Uint8List> memoryBytesById;
  final bool isLockedVault;

  @override
  State<_NewReelDialog> createState() => _NewReelDialogState();
}

class _NewReelDialogState extends State<_NewReelDialog> {
  final TextEditingController _titleCtrl = TextEditingController();
  late final Set<String> _selected;

  @override
  void initState() {
    super.initState();
    _selected = {for (final a in widget.assets.take(4)) a.id};
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.isLockedVault ? 'New Locked Reel' : 'New Reel'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('new_reel_title_field'),
                controller: _titleCtrl,
                decoration: const InputDecoration(
                  labelText: 'Title',
                  hintText: 'Weekend Highlights',
                ),
              ),
              const SizedBox(height: OhSpacing.sm),
              Text(
                '${_selected.length} selected',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: OhSpacing.xs),
              Wrap(
                spacing: OhSpacing.xs,
                runSpacing: OhSpacing.xs,
                children: [
                  for (final asset in widget.assets)
                    FilterChip(
                      key: Key('new_reel_pick_${asset.id}'),
                      selected: _selected.contains(asset.id),
                      avatar: SizedBox(
                        width: 24,
                        height: 24,
                        child: ClipOval(
                          child: PhotoCanvasView(
                            asset: asset,
                            imageBytes: widget.memoryBytesById[asset.id],
                            compact: true,
                            showDateStampOverlay: false,
                          ),
                        ),
                      ),
                      label: Text(
                        asset.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onSelected: (on) {
                        setState(() {
                          if (on) {
                            _selected.add(asset.id);
                          } else {
                            _selected.remove(asset.id);
                          }
                        });
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('confirm_new_reel_button'),
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.of(context).pop((
                    title: _titleCtrl.text.trim(),
                    assetIds: [
                      for (final a in widget.assets)
                        if (_selected.contains(a.id)) a.id,
                    ],
                  )),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Create'),
        ),
      ],
    );
  }
}
