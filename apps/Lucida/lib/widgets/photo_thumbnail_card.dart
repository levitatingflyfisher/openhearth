import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';

/// Visual photo renderer that displays real local image files when present, or
/// a crisp film-toned placeholder frame when an indexed path is synthetic/demo,
/// always applying the asset's live non-destructive [PhotoEditRecipe] matrix,
/// rotation, crop aspect, and Snapchat-style caption/date-stamp overlays.
class PhotoCanvasView extends StatelessWidget {
  const PhotoCanvasView({
    super.key,
    required this.asset,
    this.imageBytes,
    this.fit = BoxFit.cover,
    this.compact = false,
    this.applyAspectCrop = false,
    this.showDateStampOverlay = true,
  });

  final PhotoAsset asset;
  final Uint8List? imageBytes;
  final BoxFit fit;
  final bool compact;
  final bool applyAspectCrop;
  final bool showDateStampOverlay;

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

  Widget _buildBaseImage(BuildContext context) {
    if (asset.isVideo) {
      return _buildArtFrame(context);
    }
    if (imageBytes != null && imageBytes!.isNotEmpty) {
      return Image.memory(
        imageBytes!,
        fit: fit,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _buildArtFrame(context),
      );
    }
    final file = File(asset.sourcePath);
    if (file.existsSync() && asset.byteSize > 128) {
      return Image.file(
        file,
        fit: fit,
        errorBuilder: (_, _, _) => _buildArtFrame(context),
      );
    }
    return _buildArtFrame(context);
  }

  Widget _buildArtFrame(BuildContext context) {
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
              size: compact ? 28 : 54,
              color: Colors.white.withValues(alpha: 0.85),
            ),
          ),
          if (!compact && asset.editRecipe.quickCaption.isEmpty)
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
    final recipe = asset.editRecipe;
    Widget content = ColorFiltered(
      colorFilter: ColorFilter.matrix(recipe.toColorMatrix()),
      child: RotatedBox(
        quarterTurns: recipe.quarterTurns % 4,
        child: _buildBaseImage(context),
      ),
    );

    if (applyAspectCrop && recipe.cropAspect.ratio != null) {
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
                horizontal: compact ? 6 : OhSpacing.md,
                vertical: compact ? 3 : OhSpacing.xs,
              ),
              child: Text(
                recipe.quickCaption,
                textAlign: TextAlign.center,
                maxLines: compact ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
          ),
        // Classic film camera date-stamp overlay (full-size canvas or when enabled)
        if (recipe.showDateStamp && showDateStampOverlay)
          Positioned(
            right: compact ? 4 : OhSpacing.sm,
            bottom: recipe.quickCaption.isNotEmpty
                ? (compact ? 24 : 40)
                : (compact ? 4 : OhSpacing.sm),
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
  });

  final PhotoAsset asset;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final Uint8List? imageBytes;
  final int stackCount;
  final bool isSelected;
  final bool batchMode;
  final bool showPunctumBadge;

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
