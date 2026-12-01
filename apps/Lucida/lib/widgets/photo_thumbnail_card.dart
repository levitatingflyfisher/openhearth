import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/locked_folder_service.dart';
import '../services/video_thumbnail_cache.dart';

/// Bounded LRU cache of `File(path).exists()` results so scrolling grids never
/// execute blocking `existsSync()` syscalls on the UI thread during `build()`.
class _SourceFileExistsCache {
  static const int _maxEntries = 2048;
  static final LinkedHashMap<String, bool> _cache =
      LinkedHashMap<String, bool>();
  static final Map<String, Future<bool>> _inFlight = <String, Future<bool>>{};

  static bool? peek(String path) {
    final val = _cache.remove(path);
    if (val != null) {
      _cache[path] = val;
    }
    return val;
  }

  static Future<bool> check(String path) {
    final cached = peek(path);
    if (cached != null) return Future<bool>.value(cached);
    final pending = _inFlight[path];
    if (pending != null) return pending;

    final future = File(path).exists().then((exists) {
      _inFlight.remove(path);
      if (_cache.length >= _maxEntries) {
        _cache.remove(_cache.keys.first);
      }
      _cache[path] = exists;
      return exists;
    }).catchError((Object _) {
      _inFlight.remove(path);
      return false;
    });
    _inFlight[path] = future;
    return future;
  }
}

/// Visual photo & video thumbnail renderer that displays real local image files
/// (downscaled via `cacheWidth` to prevent full-resolution multi-megabyte GPU
/// decoding in grids), real Android video key frames via [VideoThumbnailCache],
/// or a film-toned fallback frame for synthetic assets.
///
/// Supports [blurPreview] for the Vault Settings Blurred Previews vs. Sharp Key
/// Frames toggle, and skips `ColorFiltered` offscreen saveLayers on unedited
/// photos.
class PhotoCanvasView extends StatefulWidget {
  const PhotoCanvasView({
    super.key,
    required this.asset,
    this.imageBytes,
    this.videoPosterBytes,
    this.fit = BoxFit.cover,
    this.compact = false,
    this.applyAspectCrop = false,
    this.showDateStampOverlay = true,
    this.blurPreview = false,
    this.isLockedVault = false,
    this.decodeWidth,
  });

  final PhotoAsset asset;
  final Uint8List? imageBytes;
  final Uint8List? videoPosterBytes;
  final BoxFit fit;
  final bool compact;
  final bool applyAspectCrop;
  final bool showDateStampOverlay;
  final bool blurPreview;
  final bool isLockedVault;
  final int? decodeWidth;

  @override
  State<PhotoCanvasView> createState() => _PhotoCanvasViewState();
}

class _PhotoCanvasViewState extends State<PhotoCanvasView> {
  bool? _fileExists;
  Uint8List? _videoKeyFrame;
  VideoThumbTask? _videoThumbTask;
  ValueNotifier<bool>? _scrollNotifier;
  bool _deferredPending = false;
  bool _initialResolved = false;

  int get _videoThumbMaxWidth =>
      widget.blurPreview ? 128 : (widget.compact ? 320 : 640);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialResolved) {
      _initialResolved = true;
      _resolveAsyncSources();
    }
  }

  @override
  void didUpdateWidget(covariant PhotoCanvasView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id ||
        oldWidget.asset.sourcePath != widget.asset.sourcePath ||
        oldWidget.asset.isVideo != widget.asset.isVideo ||
        oldWidget.imageBytes != widget.imageBytes ||
        oldWidget.videoPosterBytes != widget.videoPosterBytes ||
        oldWidget.blurPreview != widget.blurPreview ||
        oldWidget.isLockedVault != widget.isLockedVault) {
      _cancelPendingWork();
      _fileExists = null;
      _videoKeyFrame = null;
      _resolveAsyncSources();
    }
  }

  @override
  void dispose() {
    _cancelPendingWork();
    super.dispose();
  }

  void _cancelPendingWork() {
    _videoThumbTask?.cancel();
    _videoThumbTask = null;
    _detachScrollListener();
    _deferredPending = false;
  }

  void _detachScrollListener() {
    _scrollNotifier?.removeListener(_onScrollStateChanged);
    _scrollNotifier = null;
  }

  void _onScrollStateChanged() {
    if (!mounted || !_deferredPending) return;
    if (!Scrollable.recommendDeferredLoadingForContext(context)) {
      _detachScrollListener();
      _deferredPending = false;
      _resolveAsyncSources();
    }
  }

  bool _deferIfFastFlinging() {
    if (!widget.compact) return false;
    if (!Scrollable.recommendDeferredLoadingForContext(context)) {
      return false;
    }
    final scrollable = Scrollable.maybeOf(context);
    final notifier = scrollable?.position.isScrollingNotifier;
    if (notifier == null) return false;
    _deferredPending = true;
    if (!identical(_scrollNotifier, notifier)) {
      _detachScrollListener();
      _scrollNotifier = notifier;
      notifier.addListener(_onScrollStateChanged);
    }
    return true;
  }

  void _resolveAsyncSources() {
    final asset = widget.asset;
    if (asset.isVideo) {
      // Pre-decrypted tiny .lcthumb poster renders directly without touching
      // MediaMetadataRetriever or multi-MB video bytes!
      if (widget.videoPosterBytes != null &&
          widget.videoPosterBytes!.isNotEmpty) {
        _videoKeyFrame = widget.videoPosterBytes;
        return;
      }
      final cachedThumb = VideoThumbnailCache.instance.peek(
        asset.id,
        maxWidth: _videoThumbMaxWidth,
        isLocked: widget.isLockedVault,
      );
      if (cachedThumb != null) {
        _videoKeyFrame = cachedThumb;
        return;
      }
      // Locked videos must NEVER pass giant decrypted video blobs over
      // MethodChannel from grid tiles; they use .lcthumb via videoPosterBytes.
      if (!widget.isLockedVault) {
        if (_deferIfFastFlinging()) return;
        final targetId = asset.id;
        _videoThumbTask?.cancel();
        final task = VideoThumbnailCache.instance.requestKeyFrame(
          assetId: asset.id,
          sourcePath: asset.sourcePath,
          videoBytes: null,
          maxWidth: _videoThumbMaxWidth,
          isLocked: false,
        );
        _videoThumbTask = task;
        unawaited(
          task.future.then((frame) {
            if (!mounted || task.isCancelled || widget.asset.id != targetId) {
              return;
            }
            if (frame != null && frame.isNotEmpty) {
              setState(() => _videoKeyFrame = frame);
            }
          }),
        );
      }
      return;
    }

    if (widget.imageBytes != null && widget.imageBytes!.isNotEmpty) return;
    if (asset.byteSize <= 128) {
      _fileExists = false;
      return;
    }

    final cachedExists = _SourceFileExistsCache.peek(asset.sourcePath);
    if (cachedExists != null) {
      _fileExists = cachedExists;
      return;
    }

    if (_deferIfFastFlinging()) return;

    final targetPath = asset.sourcePath;
    unawaited(
      _SourceFileExistsCache.check(targetPath).then((exists) {
        if (!mounted || widget.asset.sourcePath != targetPath) return;
        if (_fileExists != exists) {
          setState(() => _fileExists = exists);
        }
      }),
    );
  }

  static List<Color> _paletteForSeed(int seed) {
    final palettes = <List<Color>>[
      const [
        Color.fromARGB(255, 58, 92, 118),
        Color.fromARGB(255, 198, 128, 84),
      ],
      const [
        Color.fromARGB(255, 68, 102, 74),
        Color.fromARGB(255, 209, 170, 104),
      ],
      const [
        Color.fromARGB(255, 92, 74, 108),
        Color.fromARGB(255, 196, 134, 112),
      ],
      const [
        Color.fromARGB(255, 76, 86, 98),
        Color.fromARGB(255, 152, 174, 184),
      ],
      const [
        Color.fromARGB(255, 132, 76, 56),
        Color.fromARGB(255, 218, 180, 126),
      ],
      const [
        Color.fromARGB(255, 52, 82, 88),
        Color.fromARGB(255, 146, 176, 148),
      ],
    ];
    return palettes[seed.abs() % palettes.length];
  }

  int? _resolveCacheWidth(BuildContext context) {
    if (widget.decodeWidth != null) {
      return widget.blurPreview
          ? widget.decodeWidth!.clamp(64, 160)
          : widget.decodeWidth;
    }
    if (widget.blurPreview) {
      return widget.compact ? 96 : 144;
    }
    if (widget.compact) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      return (180 * dpr).round().clamp(240, 480);
    }
    return null;
  }

  ImageProvider _boundedProvider(ImageProvider base, int? maxDim) {
    if (maxDim == null) return base;
    return ResizeImage(
      base,
      width: maxDim,
      height: maxDim,
      policy: ResizeImagePolicy.fit,
    );
  }

  Widget _buildBaseImage(BuildContext context) {
    final asset = widget.asset;
    final cacheWidth = _resolveCacheWidth(context);

    if (asset.isVideo) {
      final keyFrame = widget.videoPosterBytes ?? _videoKeyFrame;
      if (keyFrame != null && keyFrame.isNotEmpty) {
        return Image(
          image: _boundedProvider(MemoryImage(keyFrame), cacheWidth),
          key: Key('video_keyframe_${asset.id}'),
          fit: widget.fit,
          gaplessPlayback: true,
          filterQuality:
              widget.blurPreview ? FilterQuality.low : FilterQuality.medium,
          errorBuilder: (_, _, _) => _buildArtFrame(context),
        );
      }
      return _buildArtFrame(context);
    }

    if (widget.imageBytes != null && widget.imageBytes!.isNotEmpty) {
      return Image(
        image: _boundedProvider(MemoryImage(widget.imageBytes!), cacheWidth),
        fit: widget.fit,
        gaplessPlayback: true,
        filterQuality:
            widget.blurPreview ? FilterQuality.low : FilterQuality.medium,
        errorBuilder: (_, _, _) => _buildArtFrame(context),
      );
    }

    if (_fileExists == true && asset.byteSize > 128) {
      return Image(
        image: _boundedProvider(FileImage(File(asset.sourcePath)), cacheWidth),
        fit: widget.fit,
        gaplessPlayback: true,
        filterQuality:
            widget.blurPreview ? FilterQuality.low : FilterQuality.medium,
        errorBuilder: (_, _, _) => _buildArtFrame(context),
      );
    }
    return _buildArtFrame(context);
  }

  Widget _buildArtFrame(BuildContext context) {
    final asset = widget.asset;
    final colors = _paletteForSeed(asset.previewPaletteSeed);
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Align(
            alignment: Alignment.bottomCenter,
            child: FractionallySizedBox(
              heightFactor: 0.42,
              widthFactor: 1.0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.45),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Center(
            child: Icon(
              _iconForAsset(asset),
              size: widget.compact ? 28 : 54,
              color: Colors.white.withValues(alpha: 0.85),
            ),
          ),
          if (!widget.compact && asset.editRecipe.quickCaption.isEmpty)
            Positioned(
              left: OhSpacing.md,
              right: OhSpacing.md,
              bottom: OhSpacing.md,
              child: Text(
                asset.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static IconData _iconForAsset(PhotoAsset asset) {
    if (asset.isVideo) {
      return Icons.videocam_outlined;
    }
    if (asset.clearance == PhotoClearance.privateVault) {
      return Icons.lock_outline;
    }
    if (asset.tags.any((t) => t.contains('pets'))) {
      return Icons.pets_outlined;
    }
    if (asset.tags.any((t) => t.contains('mountain'))) {
      return Icons.landscape_outlined;
    }
    if (asset.tags.any((t) => t.contains('lake'))) {
      return Icons.water_outlined;
    }
    if (asset.tags.any((t) => t.contains('food') || t.contains('baking'))) {
      return Icons.bakery_dining_outlined;
    }
    return Icons.photo_camera_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final asset = widget.asset;
    final recipe = asset.editRecipe;
    Widget content = _buildBaseImage(context);

    final turns = recipe.quarterTurns % 4;
    if (turns != 0) {
      content = RotatedBox(quarterTurns: turns, child: content);
    }

    if (recipe.hasColorAdjustments) {
      content = ColorFiltered(
        colorFilter: ColorFilter.matrix(recipe.toColorMatrix()),
        child: content,
      );
    }

    if (widget.blurPreview) {
      content = ClipRect(
        child: ImageFiltered(
          key: Key('blurred_preview_${asset.id}'),
          imageFilter: ui.ImageFilter.blur(
            sigmaX: 12.0,
            sigmaY: 12.0,
            tileMode: ui.TileMode.clamp,
          ),
          child: content,
        ),
      );
    }

    if (widget.applyAspectCrop && recipe.cropAspect.ratio != null) {
      content = AspectRatio(
        aspectRatio: recipe.cropAspect.ratio!,
        child: ClipRect(child: content),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        // Quick caption strip pinned cleanly to the bottom edge so it never covers the subject
        if (recipe.quickCaption.isNotEmpty)
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              color: Colors.black.withValues(alpha: 0.62),
              padding: EdgeInsets.symmetric(
                horizontal: widget.compact ? 6 : OhSpacing.md,
                vertical: widget.compact ? 3 : OhSpacing.xs,
              ),
              child: Text(
                recipe.quickCaption,
                textAlign: TextAlign.center,
                maxLines: widget.compact ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
          ),
        // Classic film camera date-stamp overlay (full-size canvas or when enabled)
        if (recipe.showDateStamp && widget.showDateStampOverlay)
          Positioned(
            right: widget.compact ? 4 : OhSpacing.sm,
            bottom: recipe.quickCaption.isNotEmpty
                ? (widget.compact ? 24 : 40)
                : (widget.compact ? 4 : OhSpacing.sm),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                asset.dayKey,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: const Color.fromARGB(255, 255, 198, 92),
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Lazily decrypts a single Locked Folder asset on demand in a background
/// isolate ONLY when this widget is mounted in the viewport, backed by
/// [LockedFolderService]'s bounded LRU cache.
class LazyLockedPhotoView extends StatefulWidget {
  const LazyLockedPhotoView({
    super.key,
    required this.lockedService,
    required this.entry,
    this.fit = BoxFit.cover,
    this.compact = true,
    this.showDateStampOverlay = false,
    this.blurPreview = false,
    this.decodeWidth,
  });

  final LockedFolderService lockedService;
  final LockedFolderEntry entry;
  final BoxFit fit;
  final bool compact;
  final bool showDateStampOverlay;
  final bool blurPreview;
  final int? decodeWidth;

  @override
  State<LazyLockedPhotoView> createState() => _LazyLockedPhotoViewState();
}

class _LazyLockedPhotoViewState extends State<LazyLockedPhotoView> {
  Uint8List? _bytes;
  LockedDecryptTask? _decryptTask;
  ValueNotifier<bool>? _scrollNotifier;
  bool _deferredPending = false;
  bool _initialResolved = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialResolved) {
      _initialResolved = true;
      _loadIfNeeded();
    }
  }

  @override
  void didUpdateWidget(covariant LazyLockedPhotoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.asset.id != widget.entry.asset.id ||
        oldWidget.lockedService != widget.lockedService) {
      _cancelPendingDecrypt();
      _bytes = null;
      _loadIfNeeded();
    }
  }

  @override
  void dispose() {
    _cancelPendingDecrypt();
    super.dispose();
  }

  void _cancelPendingDecrypt() {
    _decryptTask?.cancel();
    _decryptTask = null;
    _detachScrollListener();
    _deferredPending = false;
  }

  void _detachScrollListener() {
    _scrollNotifier?.removeListener(_onScrollStateChanged);
    _scrollNotifier = null;
  }

  void _onScrollStateChanged() {
    if (!mounted || !_deferredPending) return;
    if (!Scrollable.recommendDeferredLoadingForContext(context)) {
      _detachScrollListener();
      _deferredPending = false;
      _loadIfNeeded();
    }
  }

  bool _deferIfFastFlinging() {
    if (!widget.compact) return false;
    if (!Scrollable.recommendDeferredLoadingForContext(context)) {
      return false;
    }
    final scrollable = Scrollable.maybeOf(context);
    final notifier = scrollable?.position.isScrollingNotifier;
    if (notifier == null) return false;
    _deferredPending = true;
    if (!identical(_scrollNotifier, notifier)) {
      _detachScrollListener();
      _scrollNotifier = notifier;
      notifier.addListener(_onScrollStateChanged);
    }
    return true;
  }

  void _loadIfNeeded() {
    final asset = widget.entry.asset;
    final assetId = asset.id;
    final svc = widget.lockedService;
    if (!svc.isUnlocked || !widget.entry.hasEncryptedBytes) return;

    if (asset.isVideo) {
      // Vault grid videos ONLY decrypt their tiny ~20 KB .lcthumb sidecar,
      // NEVER the multi-megabyte encrypted .lclock video blob!
      final cachedThumb = svc.peekVideoThumbnailBytes(assetId);
      if (cachedThumb != null) {
        _bytes = cachedThumb;
        return;
      }
      if (_deferIfFastFlinging()) return;
      _decryptTask?.cancel();
      final task = svc.requestVideoThumbnailBytes(assetId);
      _decryptTask = task;
      unawaited(
        task.future.then((thumb) {
          if (!mounted || task.isCancelled || widget.entry.asset.id != assetId) {
            return;
          }
          if (thumb != null && svc.isUnlocked) {
            setState(() => _bytes = thumb);
          }
        }).catchError((Object _) {
          // Missing/unreadable sidecar falls back cleanly to art frame.
        }),
      );
      return;
    }

    final cached = svc.peekDecryptedBytes(assetId);
    if (cached != null) {
      _bytes = cached;
      return;
    }

    if (_deferIfFastFlinging()) return;

    _decryptTask?.cancel();
    final task = svc.requestDecryptedBytes(assetId);
    _decryptTask = task;
    unawaited(
      task.future.then((bytes) {
        if (!mounted || task.isCancelled || widget.entry.asset.id != assetId) {
          return;
        }
        if (bytes != null && svc.isUnlocked) {
          setState(() => _bytes = bytes);
        }
      }).catchError((Object _) {
        // Corrupted or locked-mid-flight blob falls back cleanly to art frame.
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final svc = widget.lockedService;
    final asset = widget.entry.asset;
    if (asset.isVideo) {
      final effectiveThumb = svc.isUnlocked
          ? (_bytes ?? svc.peekVideoThumbnailBytes(asset.id))
          : null;
      return PhotoCanvasView(
        asset: asset,
        videoPosterBytes: effectiveThumb,
        fit: widget.fit,
        compact: widget.compact,
        showDateStampOverlay: widget.showDateStampOverlay,
        blurPreview: widget.blurPreview,
        isLockedVault: true,
        decodeWidth: widget.decodeWidth,
      );
    }

    final effectiveBytes = svc.isUnlocked
        ? (_bytes ?? svc.peekDecryptedBytes(asset.id))
        : null;
    return PhotoCanvasView(
      asset: asset,
      imageBytes: effectiveBytes,
      fit: widget.fit,
      compact: widget.compact,
      showDateStampOverlay: widget.showDateStampOverlay,
      blurPreview: widget.blurPreview,
      isLockedVault: true,
      decodeWidth: widget.decodeWidth,
    );
  }
}

/// Crisp Instagram-style grid tile with Apple Photos stack badge, Corporate DAM
/// star/pick/clearance indicators, and PunctumTemporis day-highlight badge.
class PhotoGridTile extends StatelessWidget {
  const PhotoGridTile({
    super.key,
    required this.asset,
    required this.onTap,
    required this.onLongPress,
    this.imageBytes,
    this.stackCount = 1,
    this.isSelected = false,
    this.batchMode = false,
    this.showPunctumBadge = false,
    this.blurPreview = false,
  });

  final PhotoAsset asset;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final Uint8List? imageBytes;
  final int stackCount;
  final bool isSelected;
  final bool batchMode;
  final bool showPunctumBadge;
  final bool blurPreview;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final roles = OhColorRoles.of(context);

    return Semantics(
      button: true,
      selected: isSelected,
      label:
          '${asset.displayTitle}, ${asset.dayKey}, ${asset.rating} stars, ${asset.clearance.label}',
      child: Material(
        clipBehavior: Clip.antiAlias,
        borderRadius: OhRadii.sm,
        child: InkWell(
          key: Key('photo_tile_${asset.id}'),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Stack(
            fit: StackFit.expand,
            children: [
              PhotoCanvasView(
                asset: asset,
                imageBytes: imageBytes,
                compact: true,
                showDateStampOverlay: false,
                blurPreview: blurPreview,
              ),
              // Top-left: selection circle or burst stack count
              Positioned(
                top: 4,
                left: 4,
                child: batchMode
                    ? Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isSelected
                              ? scheme.primary
                              : Colors.black.withValues(alpha: 0.45),
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                        child: isSelected
                            ? Icon(
                                Icons.check,
                                size: 15,
                                color: scheme.onPrimary,
                              )
                            : null,
                      )
                    : (stackCount > 1
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.68),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '+${stackCount - 1}',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          )
                        : const SizedBox.shrink()),
              ),
              // Top-right: Video duration/play badge, Private clearance lock, or Punctum badge
              Positioned(
                top: 4,
                right: 4,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (asset.isVideo)
                      Container(
                        key: Key('video_badge_${asset.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.play_arrow,
                              size: 12,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              asset.formattedDuration,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 10,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    if (asset.clearance == PhotoClearance.privateVault)
                      Padding(
                        padding: EdgeInsets.only(left: asset.isVideo ? 2 : 0),
                        child: _MiniBadge(
                          icon: Icons.lock,
                          bg: roles.urgency,
                          fg: Colors.white,
                        ),
                      ),
                    if (showPunctumBadge && asset.punctumHighlight)
                      Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: _MiniBadge(
                          icon: Icons.today,
                          bg: scheme.primary,
                          fg: scheme.onPrimary,
                        ),
                      ),
                  ],
                ),
              ),
              // Bottom row: cleanly separated left badges (max 2) and optional compact date stamp
              Positioned(
                left: 4,
                right: 4,
                bottom: asset.editRecipe.quickCaption.isNotEmpty ? 26 : 4,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (asset.isFavorite)
                              const _MiniBadge(
                                icon: Icons.favorite,
                                bg: Color.fromARGB(185, 0, 0, 0),
                                fg: Colors.white,
                              )
                            else if (asset.cullFlag == CullFlag.pick)
                              _MiniBadge(
                                icon: Icons.flag,
                                bg: roles.success,
                                fg: Colors.white,
                              )
                            else if (asset.cullFlag == CullFlag.reject)
                              _MiniBadge(
                                icon: Icons.close,
                                bg: roles.urgency,
                                fg: Colors.white,
                              ),
                            if (asset.rating > 0)
                              Padding(
                                padding: EdgeInsets.only(
                                  left: (asset.isFavorite ||
                                          asset.cullFlag != CullFlag.unflagged)
                                      ? 2
                                      : 0,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.65),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '${asset.rating}★',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                        ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (asset.editRecipe.showDateStamp) ...[
                      const SizedBox(width: 4),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              _compactDateLabel(asset.dayKey),
                              maxLines: 1,
                              softWrap: false,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color:
                                        const Color.fromARGB(255, 255, 198, 92),
                                    fontWeight: FontWeight.w700,
                                    fontSize: 10,
                                  ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (isSelected)
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: scheme.primary, width: 3),
                      borderRadius: OhRadii.sm,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge({
    required this.icon,
    required this.bg,
    required this.fg,
  });

  final IconData icon;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icon, size: 12, color: fg),
    );
  }
}

/// Formats `YYYY-MM-DD` as a compact grid-tile label like `Dec 3`.
String _compactDateLabel(String dayKey) {
  final parts = dayKey.split('-');
  if (parts.length != 3) return dayKey;
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (month == null || day == null || month < 1 || month > 12) {
    return dayKey;
  }
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[month - 1]} $day';
}
