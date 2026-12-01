import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:oh_courier/oh_courier.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/dam_service.dart';
import '../services/lucida_courier_service.dart';
import '../services/punctum_bridge.dart';
import '../state/lucida_providers.dart';
import '../widgets/zoomable_media_page.dart';
import 'locked_folder_screen.dart';

/// Full-screen edge-to-edge immersive photo & local video lightbox with:
/// - Swipeable [PageView] carousel across the current photo list
/// - Pinch-to-zoom (1.0x..5.0x) and double-tap 2.5x zoom toggle
/// - Single-tap minimal chrome toggle
/// - Muted auto-play looping for local videos
/// - Slide-up Edit & Info bottom sheet for non-destructive edits, tags,
///   revision history, rights clearance, and privacy sharing
class PhotoDetailScreen extends ConsumerStatefulWidget {
  const PhotoDetailScreen({
    super.key,
    required this.assetId,
    this.assetIds,
  });

  final String assetId;
  final List<String>? assetIds;

  @override
  ConsumerState<PhotoDetailScreen> createState() => _PhotoDetailScreenState();
}

class _PhotoDetailScreenState extends ConsumerState<PhotoDetailScreen> {
  late final PageController _pageController;
  late List<String> _carouselIds;
  late int _currentIndex;
  bool _chromeVisible = true;
  bool _isZoomed = false;
  bool _stripExifOnShare = true;

  @override
  void initState() {
    super.initState();
    final initialIds = widget.assetIds;
    if (initialIds != null && initialIds.contains(widget.assetId)) {
      _carouselIds = List<String>.from(initialIds);
    } else {
      _carouselIds = [widget.assetId];
    }
    _currentIndex = _carouselIds.indexOf(widget.assetId).clamp(
          0,
          _carouselIds.length - 1,
        );
    _pageController = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  List<String> _resolvedIds(LucidaState state) {
    final valid = _carouselIds
        .where((id) => state.findOpenAsset(id) != null)
        .toList();
    if (valid.isNotEmpty) return valid;
    if (state.findOpenAsset(widget.assetId) != null) return [widget.assetId];
    return const [];
  }

  Future<void> _update(PhotoAsset updated) async {
    await ref.read(lucidaProvider.notifier).updateAsset(updated);
  }

  Future<void> _removePhoto(PhotoAsset asset) async {
    await ref.read(lucidaProvider.notifier).softDeleteAsset(asset.id);
    if (!mounted) return;
    Navigator.of(context).pop(asset);
  }

  Future<void> _handlePrivacyShare(PhotoAsset asset) async {
    final initialPrep = DamService.prepareForShare(
      asset,
      stripExifAndGps: _stripExifOnShare,
    );

    if (initialPrep.requiresClearanceConfirmation) {
      final confirmed = await showOhConfirm(
        context,
        title: 'Share Private photo "${asset.displayTitle}"?',
        message: initialPrep.clearanceWarning,
        confirmLabel: 'Share Private Photo',
        destructive: true,
      );
      if (!confirmed || !mounted) return;
    }

    if (!mounted) return;
    var isFamilyCourier = !_stripExifOnShare;
    var exifPolicy = _stripExifOnShare
        ? ExifSharePolicy.stripGpsAndExif
        : ExifSharePolicy.keepFullExif;
    var buildingCourier = false;
    LucidaCourierPackage? courierPackage;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final stripActive = exifPolicy == ExifSharePolicy.stripGpsAndExif;
          final prep = DamService.prepareForShare(
            asset,
            stripExifAndGps: stripActive,
          );
          final theme = Theme.of(ctx);

          return SafeArea(
            child: Padding(
              padding: OhSpacing.insetMd,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Privacy Share Package Ready',
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      '${asset.clearance.label} | ${prep.appliedFilmPreset.label}',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      prep.stripExifAndGps
                          ? 'EXIF & GPS Stripped: '
                              '${prep.strippedFields.isEmpty ? 'Clean copy' : prep.strippedFields.join(', ')}'
                          : 'Keep EXIF (Date & GPS): Original capture date, camera, and GPS preserved.',
                      key: const Key('share_exif_status_text'),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    const Divider(height: 1),
                    SwitchListTile(
                      key: const Key('courier_family_sync_switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Family Courier Sync'),
                      subtitle: Text(
                        isFamilyCourier
                            ? 'Spouse & family sync defaults to Keep EXIF (Date & GPS)'
                            : 'External share defaults to Strip GPS & EXIF',
                      ),
                      value: isFamilyCourier,
                      onChanged: (family) {
                        final nextPolicy = ExifSharePolicy.defaultForRecipient(
                          isFamilyCourier: family,
                        );
                        setSheetState(() {
                          isFamilyCourier = family;
                          exifPolicy = nextPolicy;
                          courierPackage = null;
                        });
                        setState(() {
                          _stripExifOnShare =
                              nextPolicy == ExifSharePolicy.stripGpsAndExif;
                        });
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      key: const Key('courier_keep_exif_switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Keep EXIF (Date & GPS)'),
                      subtitle: Text(
                        exifPolicy == ExifSharePolicy.keepFullExif
                            ? 'Preserves capture date, camera info, and GPS for spouse sync'
                            : 'Removes JPEG APP1 EXIF, GPS coordinates, and comments',
                      ),
                      value: exifPolicy == ExifSharePolicy.keepFullExif,
                      onChanged: (keepExif) {
                        final nextPolicy = keepExif
                            ? ExifSharePolicy.keepFullExif
                            : ExifSharePolicy.stripGpsAndExif;
                        setSheetState(() {
                          exifPolicy = nextPolicy;
                          courierPackage = null;
                        });
                        setState(() {
                          _stripExifOnShare = !keepExif;
                        });
                      },
                    ),
                    const Divider(height: 1),
                    const SizedBox(height: OhSpacing.sm),
                    if (courierPackage != null) ...[
                      Container(
                        key: const Key('courier_handoff_ready_banner'),
                        padding: OhSpacing.insetSm,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: OhRadii.sm,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Encrypted Courier Handoff Ready (${courierPackage!.chunkCount} AEAD chunk, 0 network permissions)',
                              style: theme.textTheme.labelMedium,
                            ),
                            const SizedBox(height: OhSpacing.xs),
                            SelectableText(
                              courierPackage!.capabilityFragment,
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: OhSpacing.sm),
                    ],
                    OutlinedButton.icon(
                      key: const Key('prepare_courier_handoff_button'),
                      onPressed: buildingCourier
                          ? null
                          : () async {
                              setSheetState(() => buildingCourier = true);
                              try {
                                final pkg = await LucidaCourierService
                                    .preparePhotoHandoff(
                                  asset: asset,
                                  mode: isFamilyCourier
                                      ? LucidaCourierRecipientMode
                                          .familyCourierSync
                                      : LucidaCourierRecipientMode
                                          .externalShare,
                                  exifPolicyOverride: exifPolicy,
                                );
                                if (!ctx.mounted) return;
                                setSheetState(() {
                                  courierPackage = pkg;
                                  buildingCourier = false;
                                });
                                try {
                                  await Clipboard.setData(
                                    ClipboardData(text: pkg.capabilityFragment),
                                  );
                                } on Object {
                                  // Clipboard channel is optional on headless test targets.
                                }
                              } on Object {
                                if (!ctx.mounted) return;
                                setSheetState(() => buildingCourier = false);
                              }
                            },
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.enhanced_encryption_outlined),
                      label: Text(
                        buildingCourier
                            ? 'Encrypting Courier handoff...'
                            : 'Copy Encrypted Courier Handoff',
                      ),
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    FilledButton.icon(
                      key: const Key('confirm_share_package_button'),
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Prepared "${asset.displayTitle}"'),
                          ),
                        );
                      },
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.verified_user_outlined),
                      label: const Text('Done'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showPunctumHandoffSheet(PhotoAsset asset) async {
    final handoff = PunctumBridge.exportHandoffJson(
      [asset.copyWith(punctumHighlight: true)],
      exportedAt: ref.read(lucidaClockProvider).now().toUtc(),
      includeGps: false,
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: OhSpacing.insetMd,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Punctum Handoff (${asset.dayKey})',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: OhSpacing.sm),
                Container(
                  padding: OhSpacing.insetSm,
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                    borderRadius: OhRadii.sm,
                  ),
                  child: SelectableText(
                    handoff,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: OhSpacing.md),
                FilledButton.icon(
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    await Clipboard.setData(ClipboardData(text: handoff));
                    if (!ctx.mounted) return;
                    Navigator.of(ctx).pop();
                    messenger.showSnackBar(
                      const SnackBar(content: Text('Copied handoff JSON')),
                    );
                  },
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('Copy JSON'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showXmpSidecarDialog(PhotoAsset asset) async {
    final xml = asset.toXmpSidecarXml();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('XMP Sidecar'),
        content: SingleChildScrollView(
          child: SelectableText(
            xml,
            style: Theme.of(ctx).textTheme.bodySmall,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _moveToLockedFolder(PhotoAsset asset) async {
    final confirmed = await showOhConfirm(
      context,
      title: 'Lock "${asset.displayTitle}"?',
      message: 'Encrypted locally and hidden from Photos, Search, and Memories.',
      confirmLabel: 'Encrypt & Lock',
    );
    if (!confirmed || !mounted) return;

    final ready = await ensureLockedFolderUnlocked(context, ref);
    if (!ready || !mounted) return;

    try {
      await ref
          .read(lucidaProvider.notifier)
          .moveAssetToLockedFolder(asset.id);
      ref.read(lucidaProvider.notifier).lockLockedFolder();
      if (!mounted) return;
      Navigator.of(context).pop();
    } on Object catch (e) {
      ref.read(lucidaProvider.notifier).lockLockedFolder();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _openEditInfoSheet(
    String assetId, {
    bool expandInfo = false,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _OpenEditInfoSheet(
        assetId: assetId,
        expandInfo: expandInfo,
        stripExifOnShare: _stripExifOnShare,
        onStripExifChanged: (v) => setState(() => _stripExifOnShare = v),
        onShare: _handlePrivacyShare,
        onPunctum: _showPunctumHandoffSheet,
        onXmp: _showXmpSidecarDialog,
        onLock: _moveToLockedFolder,
        onDelete: _removePhoto,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final videoVolumePref = ref.watch(lucidaVideoVolumeProvider);
    final ids = _resolvedIds(state);

    if (ids.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Photo')),
        body: OhErrorState(
          title: 'Photo removed',
          message: 'No longer in active library.',
          retryLabel: 'Back',
          onRetry: () => Navigator.of(context).pop(),
        ),
      );
    }

    final safeIdx = _currentIndex.clamp(0, ids.length - 1);
    final currentAsset = state.findOpenAsset(ids[safeIdx])!;

    return Scaffold(
      key: const Key('photo_lightbox_screen'),
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Edge-to-edge swipeable full-screen media carousel
          PageView.builder(
            key: const Key('photo_lightbox_pager'),
            controller: _pageController,
            physics: _isZoomed
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            itemCount: ids.length,
            onPageChanged: (idx) {
              setState(() {
                _currentIndex = idx;
                _isZoomed = false;
              });
            },
            itemBuilder: (ctx, idx) {
              final item = state.findOpenAsset(ids[idx]);
              if (item == null) return const SizedBox.shrink();
              return ZoomableMediaPage(
                key: ValueKey('page_${item.id}'),
                asset: item,
                isActivePage: idx == safeIdx,
                viewerKey: idx == safeIdx
                    ? const Key('photo_detail_interactive_viewer')
                    : null,
                showVideoControls: _chromeVisible,
                startVideoMuted: videoVolumePref.initialMuted,
                onVideoMutedChanged: (muted) => ref
                    .read(lucidaVideoVolumeProvider.notifier)
                    .recordUserMuteChoice(muted),
                onSingleTap: () =>
                    setState(() => _chromeVisible = !_chromeVisible),
                onZoomChanged: (zoomed) {
                  if (mounted && idx == _currentIndex) {
                    setState(() => _isZoomed = zoomed);
                  }
                },
              );
            },
          ),

          // Minimal floating top bar (hidden cleanly on tap)
          if (_chromeVisible)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                key: const Key('lightbox_top_bar'),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.78),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    children: [
                      IconButton(
                        key: const Key('lightbox_back_button'),
                        tooltip: 'Back',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          Icons.arrow_back,
                          color: Colors.white,
                        ),
                      ),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              currentAsset.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleSmall
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                            Text(
                              ids.length > 1
                                  ? '${currentAsset.dayKey} | ${safeIdx + 1}/${ids.length}'
                                  : currentAsset.dayKey,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: Colors.white70),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const Key('detail_share_bar_button'),
                        tooltip: 'Share',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => _handlePrivacyShare(currentAsset),
                        icon: const Icon(
                          Icons.ios_share_outlined,
                          color: Colors.white,
                        ),
                      ),
                      IconButton(
                        key: const Key('detail_bar_delete_button'),
                        tooltip: 'Delete',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => _removePhoto(currentAsset),
                        icon: const Icon(
                          Icons.delete_outline,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Minimal floating bottom action bar (hidden cleanly on tap)
          if (_chromeVisible)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                key: const Key('lightbox_bottom_bar'),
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
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: OhSpacing.sm,
                      vertical: OhSpacing.xs,
                    ),
                    child: Row(
                      children: [
                        _LightboxAction(
                          buttonKey: const Key('lightbox_favorite_button'),
                          icon: currentAsset.isFavorite
                              ? Icons.favorite
                              : Icons.favorite_border,
                          label: 'Fav',
                          onPressed: () => _update(
                            currentAsset.copyWith(
                              isFavorite: !currentAsset.isFavorite,
                            ),
                          ),
                        ),
                        _LightboxAction(
                          buttonKey: const Key('lightbox_edit_button'),
                          icon: Icons.tune_outlined,
                          label: 'Edit',
                          onPressed: () => _openEditInfoSheet(currentAsset.id),
                        ),
                        _LightboxAction(
                          buttonKey: const Key('lightbox_info_button'),
                          icon: Icons.info_outline,
                          label: 'Info',
                          onPressed: () => _openEditInfoSheet(
                            currentAsset.id,
                            expandInfo: true,
                          ),
                        ),
                        _LightboxAction(
                          buttonKey: const Key('privacy_share_button'),
                          icon: Icons.ios_share_outlined,
                          label: 'Share',
                          onPressed: () => _handlePrivacyShare(currentAsset),
                        ),
                        _LightboxAction(
                          buttonKey: const Key('detail_delete_button'),
                          icon: Icons.delete_outline,
                          label: 'Delete',
                          onPressed: () => _removePhoto(currentAsset),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _LightboxAction extends StatelessWidget {
  const _LightboxAction({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      key: buttonKey,
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10),
      ),
      icon: Icon(icon, size: 20, color: Colors.white),
      label: Text(label),
    );
  }
}

class _OpenEditInfoSheet extends ConsumerStatefulWidget {
  const _OpenEditInfoSheet({
    required this.assetId,
    required this.expandInfo,
    required this.stripExifOnShare,
    required this.onStripExifChanged,
    required this.onShare,
    required this.onPunctum,
    required this.onXmp,
    required this.onLock,
    required this.onDelete,
  });

  final String assetId;
  final bool expandInfo;
  final bool stripExifOnShare;
  final ValueChanged<bool> onStripExifChanged;
  final Future<void> Function(PhotoAsset asset) onShare;
  final Future<void> Function(PhotoAsset asset) onPunctum;
  final Future<void> Function(PhotoAsset asset) onXmp;
  final Future<void> Function(PhotoAsset asset) onLock;
  final Future<void> Function(PhotoAsset asset) onDelete;

  @override
  ConsumerState<_OpenEditInfoSheet> createState() => _OpenEditInfoSheetState();
}

class _OpenEditInfoSheetState extends ConsumerState<_OpenEditInfoSheet> {
  final TextEditingController _captionCtrl = TextEditingController();
  final TextEditingController _tagCtrl = TextEditingController();
  final TextEditingController _personCtrl = TextEditingController();
  bool _captionSynced = false;
  late bool _stripExif;

  @override
  void initState() {
    super.initState();
    _stripExif = widget.stripExifOnShare;
  }

  @override
  void dispose() {
    _captionCtrl.dispose();
    _tagCtrl.dispose();
    _personCtrl.dispose();
    super.dispose();
  }

  Future<void> _update(PhotoAsset updated) async {
    await ref.read(lucidaProvider.notifier).updateAsset(updated);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final asset = state.findOpenAsset(widget.assetId);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    if (asset == null) {
      return const SafeArea(
        child: Padding(
          padding: OhSpacing.insetMd,
          child: Text('Photo removed'),
        ),
      );
    }

    if (!_captionSynced) {
      _captionCtrl.text = asset.editRecipe.quickCaption;
      _captionSynced = true;
    }

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (ctx, scrollController) => SafeArea(
        child: ListView(
          key: const Key('photo_detail_list'),
          controller: scrollController,
          padding: OhSpacing.insetMd,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    asset.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: 'Close sheet',
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: () => Navigator.of(ctx).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),

            // Quick Cull & Stars
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              children: [
                ChoiceChip(
                  key: const Key('cull_pick_chip'),
                  selected: asset.cullFlag == CullFlag.pick,
                  avatar: const Icon(Icons.flag_outlined, size: 18),
                  label: const Text('Pick'),
                  onSelected: (_) => _update(
                    asset.copyWith(
                      cullFlag: asset.cullFlag == CullFlag.pick
                          ? CullFlag.unflagged
                          : CullFlag.pick,
                    ),
                  ),
                ),
                ChoiceChip(
                  key: const Key('cull_reject_chip'),
                  selected: asset.cullFlag == CullFlag.reject,
                  avatar: const Icon(Icons.close, size: 18),
                  label: const Text('Reject'),
                  onSelected: (_) => _update(
                    asset.copyWith(
                      cullFlag: asset.cullFlag == CullFlag.reject
                          ? CullFlag.unflagged
                          : CullFlag.reject,
                    ),
                  ),
                ),
                FilterChip(
                  key: const Key('cull_favorite_chip'),
                  selected: asset.isFavorite,
                  avatar: Icon(
                    asset.isFavorite ? Icons.favorite : Icons.favorite_border,
                    size: 18,
                  ),
                  label: const Text('Favorite'),
                  onSelected: (v) => _update(asset.copyWith(isFavorite: v)),
                ),
              ],
            ),
            Wrap(
              spacing: 2,
              children: [
                for (var star = 1; star <= 5; star++)
                  IconButton(
                    key: Key('star_button_$star'),
                    tooltip: 'Rate $star stars',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: () => _update(
                      asset.copyWith(rating: asset.rating == star ? 0 : star),
                    ),
                    icon: Icon(
                      star <= asset.rating ? Icons.star : Icons.star_border,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: OhSpacing.xs),

            // Non-destructive Edit controls
            if (!asset.isVideo) ...[
              Card(
                child: Padding(
                  padding: OhSpacing.insetSm,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text('Edit', style: theme.textTheme.titleSmall),
                          ),
                          if (asset.isEdited)
                            TextButton(
                              key: const Key('reset_edit_button'),
                              onPressed: () {
                                _captionCtrl.clear();
                                _update(
                                  asset.copyWith(
                                    editRecipe: const PhotoEditRecipe(),
                                  ),
                                );
                              },
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              child: const Text('Reset'),
                            ),
                        ],
                      ),
                      Wrap(
                        spacing: OhSpacing.xs,
                        runSpacing: OhSpacing.xs,
                        children: [
                          for (final preset in FilmPreset.values)
                            ChoiceChip(
                              key: Key('preset_${preset.name}'),
                              selected: asset.editRecipe.filmPreset == preset,
                              label: Text(preset.label),
                              onSelected: (_) => _update(
                                asset.copyWith(
                                  editRecipe: asset.editRecipe.copyWith(
                                    filmPreset: preset,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      Wrap(
                        spacing: OhSpacing.xs,
                        runSpacing: OhSpacing.xs,
                        children: [
                          for (final aspect in CropAspect.values)
                            ChoiceChip(
                              key: Key('crop_${aspect.name}'),
                              selected: asset.editRecipe.cropAspect == aspect,
                              label: Text(aspect.label),
                              onSelected: (_) => _update(
                                asset.copyWith(
                                  editRecipe: asset.editRecipe.copyWith(
                                    cropAspect: aspect,
                                  ),
                                ),
                              ),
                            ),
                          OutlinedButton.icon(
                            key: const Key('rotate_button'),
                            onPressed: () => _update(
                              asset.copyWith(
                                editRecipe: asset.editRecipe.copyWith(
                                  quarterTurns:
                                      (asset.editRecipe.quarterTurns + 1) % 4,
                                ),
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.rotate_right),
                            label: const Text('Rotate'),
                          ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      TextField(
                        key: const Key('quick_caption_field'),
                        controller: _captionCtrl,
                        decoration: const InputDecoration(labelText: 'Caption'),
                        onSubmitted: (val) => _update(
                          asset.copyWith(
                            editRecipe: asset.editRecipe.copyWith(
                              quickCaption: val.trim(),
                            ),
                          ),
                        ),
                      ),
                      SwitchListTile(
                        key: const Key('date_stamp_switch'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Date stamp'),
                        value: asset.editRecipe.showDateStamp,
                        onChanged: (v) => _update(
                          asset.copyWith(
                            editRecipe: asset.editRecipe.copyWith(
                              showDateStamp: v,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.xs),
            ],

            // Tags, Rights, EXIF & Revisions
            Card(
              child: ExpansionTile(
                key: const Key('dam_inspector_tile'),
                initiallyExpanded: widget.expandInfo,
                title: const Text('Tags & Info'),
                subtitle: Text(
                  '${asset.clearance.label} | Rev ${asset.revisionCount}',
                ),
                childrenPadding: OhSpacing.insetSm,
                children: [
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      for (final c in PhotoClearance.values)
                        ChoiceChip(
                          key: Key('clearance_${c.name}'),
                          selected: asset.clearance == c,
                          label: Text(c.label),
                          onSelected: (_) =>
                              _update(asset.copyWith(clearance: c)),
                        ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      for (final tag in asset.tags)
                        InputChip(
                          label: Text(tag),
                          onDeleted: () => _update(
                            asset.copyWith(
                              tags: asset.tags.where((t) => t != tag).toList(),
                            ),
                          ),
                        ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _tagCtrl,
                          decoration: const InputDecoration(labelText: 'Add tag'),
                        ),
                      ),
                      const SizedBox(width: OhSpacing.xs),
                      OutlinedButton(
                        onPressed: () {
                          final next = _tagCtrl.text.trim();
                          if (next.isEmpty) return;
                          _tagCtrl.clear();
                          _update(
                            asset.copyWith(
                              tags: {...asset.tags, next}.toList()..sort(),
                            ),
                          );
                        },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        child: const Text('Add'),
                      ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      for (final person in asset.people)
                        InputChip(
                          label: Text(person),
                          onDeleted: () => _update(
                            asset.copyWith(
                              people: asset.people
                                  .where((p) => p != person)
                                  .toList(),
                            ),
                          ),
                        ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _personCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Add person',
                          ),
                        ),
                      ),
                      const SizedBox(width: OhSpacing.xs),
                      OutlinedButton(
                        onPressed: () {
                          final next = _personCtrl.text.trim();
                          if (next.isEmpty) return;
                          _personCtrl.clear();
                          _update(
                            asset.copyWith(
                              people: {...asset.people, next}.toList()..sort(),
                            ),
                          );
                        },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        child: const Text('Add'),
                      ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${asset.mediaType.label} | ${asset.storageMode.shortBadge} | Rev ${asset.revisionCount}\n'
                      '${asset.dayKey} | ${asset.exif.cameraSummary}\n'
                      '${asset.sourcePath}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      OutlinedButton.icon(
                        key: const Key('view_xmp_sidecar_button'),
                        onPressed: () => widget.onXmp(asset),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.code_outlined),
                        label: const Text('XMP'),
                      ),
                      if (asset.revisionCount > 1)
                        OutlinedButton.icon(
                          key: const Key('revert_to_original_button'),
                          onPressed: () async {
                            final reverted = await ref
                                .read(lucidaProvider.notifier)
                                .revertAssetToRevision(asset.id, 1);
                            _captionCtrl.text =
                                reverted.editRecipe.quickCaption;
                            if (!ctx.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Reverted to original'),
                              ),
                            );
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.history_outlined),
                          label: const Text('Revert'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: OhSpacing.xs),

            // Privacy, Archive, Lock & Punctum
            Card(
              child: Padding(
                padding: OhSpacing.insetSm,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (state.punctumBridgeEnabled)
                      SwitchListTile(
                        key: const Key('punctum_highlight_switch'),
                        contentPadding: EdgeInsets.zero,
                        title: Text('Day highlight (${asset.dayKey})'),
                        value: asset.punctumHighlight,
                        onChanged: (v) => _update(
                          asset.copyWith(punctumHighlight: v),
                        ),
                      ),
                    SwitchListTile(
                      key: const Key('detail_mute_memories_switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Mute in Memories'),
                      value: state.memoryMutes.isAssetDirectlyMuted(asset.id),
                      onChanged: (v) => ref
                          .read(lucidaProvider.notifier)
                          .setAssetMutedInMemories(asset.id, v),
                    ),
                    SwitchListTile(
                      key: const Key('strip_exif_share_switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Strip EXIF on share'),
                      value: _stripExif,
                      onChanged: (v) {
                        setState(() => _stripExif = v);
                        widget.onStripExifChanged(v);
                      },
                    ),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        if (state.punctumBridgeEnabled)
                          OutlinedButton.icon(
                            key: const Key('export_punctum_handoff_button'),
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              widget.onPunctum(asset);
                            },
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.today_outlined),
                            label: const Text('Punctum'),
                          ),
                        if (asset.isArchived)
                          FilledButton.tonalIcon(
                            key: const Key('detail_unarchive_button'),
                            onPressed: () async {
                              await ref
                                  .read(lucidaProvider.notifier)
                                  .unarchiveAsset(asset.id);
                              if (!ctx.mounted) return;
                              Navigator.of(ctx).pop();
                            },
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.unarchive_outlined),
                            label: const Text('Unarchive'),
                          )
                        else
                          OutlinedButton.icon(
                            key: const Key('detail_archive_button'),
                            onPressed: () async {
                              await ref
                                  .read(lucidaProvider.notifier)
                                  .archiveAsset(asset.id);
                              if (!ctx.mounted) return;
                              Navigator.of(ctx).pop();
                              if (mounted) Navigator.of(context).pop();
                            },
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.archive_outlined),
                            label: const Text('Archive'),
                          ),
                        OutlinedButton.icon(
                          key: const Key('detail_lock_button'),
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            widget.onLock(asset);
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.lock_outline),
                          label: const Text('Lock'),
                        ),
                        TextButton.icon(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            widget.onDelete(asset);
                          },
                          style: TextButton.styleFrom(
                            foregroundColor: roles.urgency,
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('Remove'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
