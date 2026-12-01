import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/photo_asset.dart';
import '../services/locked_folder_service.dart';
import 'local_video_player.dart';
import 'photo_thumbnail_card.dart';

/// Full-screen edge-to-edge media page supporting:
/// - Smooth pinch-to-zoom (1.0x to 5.0x) via [InteractiveViewer]
/// - Double-tap zoom toggle (1.0x <-> 2.5x) focused on tap coordinates
/// - Single-tap callback to toggle immersive chrome visibility
/// - Zoom state callback so an enclosing [PageView] disables horizontal swipe
///   while zoomed > 1.05x
/// - Muted auto-play looping for local video assets via [LocalVideoPlayerWidget]
class ZoomableMediaPage extends StatefulWidget {
  const ZoomableMediaPage({
    super.key,
    required this.asset,
    this.imageBytes,
    this.videoPosterBytes,
    this.lockedService,
    this.isActivePage = true,
    this.viewerKey,
    this.showVideoControls = true,
    this.startVideoMuted = true,
    this.onVideoMutedChanged,
    this.onSingleTap,
    this.onZoomChanged,
  });

  final PhotoAsset asset;
  final Uint8List? imageBytes;
  final Uint8List? videoPosterBytes;
  final LockedFolderService? lockedService;
  final bool isActivePage;
  final Key? viewerKey;
  final bool showVideoControls;
  final bool startVideoMuted;
  final ValueChanged<bool>? onVideoMutedChanged;
  final VoidCallback? onSingleTap;
  final ValueChanged<bool>? onZoomChanged;

  @override
  State<ZoomableMediaPage> createState() => _ZoomableMediaPageState();
}

class _ZoomableMediaPageState extends State<ZoomableMediaPage>
    with SingleTickerProviderStateMixin {
  final TransformationController _transformCtrl = TransformationController();
  late final AnimationController _zoomAnimCtrl;
  Animation<Matrix4>? _matrixAnim;
  Offset _doubleTapLocalPos = Offset.zero;
  bool _isZoomed = false;

  static const double _doubleTapScale = 2.5;

  @override
  void initState() {
    super.initState();
    _zoomAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        final anim = _matrixAnim;
        if (anim != null) {
          _transformCtrl.value = anim.value;
        }
      });
    _transformCtrl.addListener(_handleTransformChange);
  }

  @override
  void dispose() {
    _transformCtrl.removeListener(_handleTransformChange);
    _transformCtrl.dispose();
    _zoomAnimCtrl.dispose();
    super.dispose();
  }

  void _handleTransformChange() {
    final scale = _transformCtrl.value.getMaxScaleOnAxis();
    final zoomed = scale > 1.05;
    if (zoomed != _isZoomed) {
      _isZoomed = zoomed;
      widget.onZoomChanged?.call(zoomed);
    }
  }

  void _handleDoubleTap() {
    final currentScale = _transformCtrl.value.getMaxScaleOnAxis();
    final Matrix4 target;
    if (currentScale > 1.05) {
      target = Matrix4.identity();
    } else {
      final dx = -_doubleTapLocalPos.dx * (_doubleTapScale - 1.0);
      final dy = -_doubleTapLocalPos.dy * (_doubleTapScale - 1.0);
      target = Matrix4.identity()
        ..translateByDouble(dx, dy, 0.0, 1.0)
        ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1.0, 1.0);
    }
    _matrixAnim = Matrix4Tween(
      begin: _transformCtrl.value,
      end: target,
    ).animate(
      CurvedAnimation(parent: _zoomAnimCtrl, curve: Curves.easeOutCubic),
    );
    _zoomAnimCtrl.forward(from: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.asset.isVideo) {
      return LocalVideoPlayerWidget(
        key: Key('video_player_${widget.asset.id}'),
        asset: widget.asset,
        decryptedBytes: widget.lockedService == null ? widget.imageBytes : null,
        lockedService: widget.lockedService,
        posterBytes: widget.videoPosterBytes,
        isActive: widget.isActivePage,
        autoPlay: true,
        startMuted: widget.startVideoMuted,
        showControls: widget.showVideoControls,
        onMutedChanged: widget.onVideoMutedChanged,
        onTapSurface: widget.onSingleTap,
      );
    }

    return GestureDetector(
      key: Key('zoom_gesture_${widget.asset.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onSingleTap,
      onDoubleTapDown: (details) => _doubleTapLocalPos = details.localPosition,
      onDoubleTap: _handleDoubleTap,
      child: ColoredBox(
        color: Colors.black,
        child: InteractiveViewer(
          key: widget.viewerKey ?? Key('interactive_viewer_${widget.asset.id}'),
          transformationController: _transformCtrl,
          minScale: 1.0,
          maxScale: 5.0,
          panEnabled: true,
          scaleEnabled: true,
          child: SizedBox.expand(
            child: PhotoCanvasView(
              asset: widget.asset,
              imageBytes: widget.imageBytes,
              fit: BoxFit.contain,
              compact: false,
              applyAspectCrop: true,
            ),
          ),
        ),
      ),
    );
  }
}
