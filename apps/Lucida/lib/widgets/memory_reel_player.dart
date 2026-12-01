import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/memory_reel.dart';
import '../models/photo_asset.dart';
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
    this.isLockedVault = false,
    this.slideDuration = const Duration(seconds: 4),
    this.onOpenAsset,
  });

  final MemoryReel reel;
  final List<PhotoAsset> assets;
  final Map<String, Uint8List> memoryBytesById;
  final bool isLockedVault;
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

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.slideDuration,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _advanceSlide();
        }
      });
    if (widget.assets.isNotEmpty) {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _advanceSlide() {
    if (widget.assets.isEmpty) return;
    setState(() {
      _index = (_index + 1) % widget.assets.length;
    });
    _controller.forward(from: 0.0);
  }

  void _prevSlide() {
    if (widget.assets.isEmpty) return;
    setState(() {
      _index = (_index - 1 + widget.assets.length) % widget.assets.length;
    });
    if (_playing) {
      _controller.forward(from: 0.0);
    } else {
      _controller.value = 0.0;
    }
  }

  void _nextSlide() {
    if (widget.assets.isEmpty) return;
    setState(() {
      _index = (_index + 1) % widget.assets.length;
    });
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

  void _scrubTo(double totalFraction) {
    if (widget.assets.isEmpty) return;
    final total = widget.assets.length;
    final scaled = (totalFraction.clamp(0.0, 0.9999)) * total;
    final nextIdx = scaled.floor().clamp(0, total - 1);
    final withinSlide = (scaled - nextIdx).clamp(0.0, 1.0);
    setState(() {
      _index = nextIdx;
      _controller.value = withinSlide;
      if (_playing) {
        _controller.forward();
      }
    });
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
    final bytes = widget.memoryBytesById[current.id];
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
            // Smooth Ken Burns animated photo stage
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
