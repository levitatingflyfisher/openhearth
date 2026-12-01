import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/locked_folder_service.dart';
import '../state/lucida_providers.dart';
import '../widgets/zoomable_media_page.dart';

/// Result returned when [LockedPhotoDetailScreen] pops after deleting or
/// unlocking a locked photo.
class LockedDetailActionResult {
  const LockedDetailActionResult.deleted({
    required this.asset,
    required this.bytes,
  }) : wasUnlockedToLibrary = false;

  const LockedDetailActionResult.unlocked({required this.asset})
      : bytes = null,
        wasUnlockedToLibrary = true;

  final PhotoAsset asset;
  final Uint8List? bytes;
  final bool wasUnlockedToLibrary;
}

/// Full-screen edge-to-edge decrypted photo & video lightbox strictly inside
/// the unlocked Locked Folder.
///
/// Supports swipe carousel across all locked photos, pinch/double-tap zoom,
/// muted auto-play video playback from in-memory decrypted bytes, single-tap
/// chrome toggle, and a slide-up Edit & Info sheet with ZERO Share buttons.
class LockedPhotoDetailScreen extends ConsumerStatefulWidget {
  const LockedPhotoDetailScreen({
    super.key,
    required this.assetId,
    this.assetIds,
  });

  final String assetId;
  final List<String>? assetIds;

  @override
  ConsumerState<LockedPhotoDetailScreen> createState() =>
      _LockedPhotoDetailScreenState();
}

class _LockedPhotoDetailScreenState
    extends ConsumerState<LockedPhotoDetailScreen> {
  late final PageController _pageController;
  late List<String> _carouselIds;
  late int _currentIndex;
  bool _chromeVisible = true;
  bool _isZoomed = false;
  final Map<String, Uint8List> _lazyBytes = {};
  final Map<String, Uint8List> _videoPosters = {};
  final Map<String, LockedDecryptTask> _posterTasks = {};

  @override
  void initState() {
    super.initState();
    final initial = widget.assetIds;
    if (initial != null && initial.contains(widget.assetId)) {
      _carouselIds = List<String>.from(initial);
    } else {
      _carouselIds = [widget.assetId];
    }
    _currentIndex = _carouselIds.indexOf(widget.assetId).clamp(
          0,
          _carouselIds.length - 1,
        );
    _pageController = PageController(initialPage: _currentIndex);
    _prefetchWindow(_currentIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    for (final task in _posterTasks.values) {
      task.cancel();
    }
    _posterTasks.clear();
    _videoPosters.clear();
    _lazyBytes.clear();
    super.dispose();
  }

  void _prefetchWindow(int centerIdx) {
    final ids = _carouselIds;
    if (ids.isEmpty) return;
    final svc = ref.read(lucidaLockedFolderServiceProvider);
    final windowIds = <String>{};
    for (var offset = -1; offset <= 1; offset++) {
      final i = centerIdx + offset;
      if (i >= 0 && i < ids.length) {
        final id = ids[i];
        windowIds.add(id);
        final entry = svc.getLockedEntry(id);
        if (entry != null && entry.asset.isVideo) {
          // NEVER decrypt entire multi-MB videos into RAM for carousel
          // prefetching! Load only the tiny .lcthumb poster sidecar.
          _ensureVideoPosterLoaded(id);
        } else {
          _ensureBytesLoaded(id);
        }
      }
    }
    _lazyBytes.removeWhere((id, _) => !windowIds.contains(id));
    _videoPosters.removeWhere((id, _) => !windowIds.contains(id));
    final staleTasks = _posterTasks.keys
        .where((id) => !windowIds.contains(id))
        .toList();
    for (final id in staleTasks) {
      _posterTasks.remove(id)?.cancel();
    }
  }

  void _ensureVideoPosterLoaded(String id) {
    final svc = ref.read(lucidaLockedFolderServiceProvider);
    if (!svc.isUnlocked) return;
    final cached = svc.peekVideoThumbnailBytes(id);
    if (cached != null) {
      _videoPosters[id] = cached;
      return;
    }
    if (_posterTasks.containsKey(id)) return;
    final task = svc.requestVideoThumbnailBytes(id);
    _posterTasks[id] = task;
    task.future.then((bytes) {
      _posterTasks.remove(id);
      if (mounted && !task.isCancelled && bytes != null && svc.isUnlocked) {
        setState(() => _videoPosters[id] = bytes);
      }
    }).catchError((Object _) {
      _posterTasks.remove(id);
    });
  }

  Future<void> _ensureBytesLoaded(String id) async {
    final svc = ref.read(lucidaLockedFolderServiceProvider);
    if (!svc.isUnlocked) return;
    final entry = svc.getLockedEntry(id);
    if (entry != null && entry.asset.isVideo) return;
    final cached = svc.peekDecryptedBytes(id);
    if (cached != null) {
      _lazyBytes[id] = cached;
      return;
    }
    try {
      final bytes = await svc.getDecryptedBytes(id);
      if (mounted && bytes != null && svc.isUnlocked) {
        setState(() => _lazyBytes[id] = bytes);
      }
    } on Object {
      // Fall back gracefully if blob lacks image bytes.
    }
  }

  List<String> _resolvedIds(LucidaState state) {
    final valid = _carouselIds
        .where((id) => state.findLockedEntry(id) != null)
        .toList();
    if (valid.isNotEmpty) return valid;
    if (state.findLockedEntry(widget.assetId) != null) return [widget.assetId];
    return const [];
  }

  Future<void> _save(PhotoAsset updated) async {
    try {
      await ref.read(lucidaProvider.notifier).updateLockedAsset(updated);
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _unlockToLibrary(PhotoAsset asset) async {
    try {
      await ref.read(lucidaProvider.notifier).restoreFromLockedFolder(asset.id);
      if (!mounted) return;
      Navigator.of(context).pop(LockedDetailActionResult.unlocked(asset: asset));
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _deleteLocked(PhotoAsset asset) async {
    try {
      final removed =
          await ref.read(lucidaProvider.notifier).deleteLockedAsset(asset.id);
      if (!mounted || removed == null) return;
      Navigator.of(context).pop(
        LockedDetailActionResult.deleted(
          asset: removed.entry.asset,
          bytes: removed.bytes,
        ),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _openFolioHandoff(PhotoAsset asset) async {
    try {
      final handoff = await ref
          .read(lucidaProvider.notifier)
          .buildFolioVitalExport(asset.id);
      if (!mounted) return;
      final jsonText = handoff.toPrettyJson(includeBase64Bytes: false);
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
                    'OpenHearth Folio Handoff',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    'Suggested Category: ${handoff.suggestedCategory}',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  Container(
                    padding: OhSpacing.insetSm,
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                      borderRadius: OhRadii.sm,
                    ),
                    child: SelectableText(
                      jsonText,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.md),
                  FilledButton.icon(
                    key: const Key('copy_folio_handoff_button'),
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      await Clipboard.setData(ClipboardData(text: jsonText));
                      if (!ctx.mounted) return;
                      Navigator.of(ctx).pop();
                      messenger.showSnackBar(
                        const SnackBar(content: Text('Copied Folio handoff')),
                      );
                    },
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.copy_outlined),
                    label: const Text('Copy Handoff'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } on Object catch (e) {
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
      builder: (_) => _LockedEditInfoSheet(
        assetId: assetId,
        expandInfo: expandInfo,
        onUnlock: _unlockToLibrary,
        onDelete: _deleteLocked,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final videoVolumePref = ref.watch(lucidaVideoVolumeProvider);

    if (!state.lockedFolderUnlocked) {
      return Scaffold(
        appBar: AppBar(title: const Text('Locked')),
        body: OhErrorState(
          title: 'Locked Folder Is Sealed',
          message: 'Unlock to view.',
          retryLabel: 'Back',
          onRetry: () => Navigator.of(context).pop(),
        ),
      );
    }

    final ids = _resolvedIds(state);
    if (ids.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Locked')),
        body: OhErrorState(
          title: 'Photo not found',
          message: 'It may have been unlocked or deleted.',
          retryLabel: 'Back',
          onRetry: () => Navigator.of(context).pop(),
        ),
      );
    }

    final safeIdx = _currentIndex.clamp(0, ids.length - 1);
    final LockedFolderEntry currentEntry = state.findLockedEntry(ids[safeIdx])!;
    final currentAsset = currentEntry.asset;

    return Scaffold(
      key: const Key('locked_photo_detail_screen'),
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Edge-to-edge swipeable decrypted photo/video carousel
          PageView.builder(
            key: const Key('locked_lightbox_pager'),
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
              _prefetchWindow(idx);
            },
            itemBuilder: (ctx, idx) {
              final entry = state.findLockedEntry(ids[idx]);
              if (entry == null) return const SizedBox.shrink();
              final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
              final bytes = entry.asset.isVideo
                  ? null
                  : (_lazyBytes[entry.asset.id] ??
                      state.lockedDecryptedBytes[entry.asset.id]);
              final poster = entry.asset.isVideo
                  ? (_videoPosters[entry.asset.id] ??
                      lockedSvc.peekVideoThumbnailBytes(entry.asset.id))
                  : null;
              return ZoomableMediaPage(
                key: ValueKey('locked_page_${entry.asset.id}'),
                asset: entry.asset,
                imageBytes: bytes,
                videoPosterBytes: poster,
                lockedService: entry.asset.isVideo ? lockedSvc : null,
                isActivePage: idx == safeIdx,
                viewerKey: idx == safeIdx
                    ? const Key('locked_photo_interactive_viewer')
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

          // Minimal floating top bar (Unlock & Delete ONLY, zero Share)
          if (_chromeVisible)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                key: const Key('locked_lightbox_top_bar'),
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
                        key: const Key('locked_lightbox_back_button'),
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
                      const Icon(
                        Icons.lock_outline,
                        size: 16,
                        color: Colors.white70,
                      ),
                      const SizedBox(width: 6),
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
                        key: const Key('locked_detail_unlock_button'),
                        tooltip: 'Unlock',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => _unlockToLibrary(currentAsset),
                        icon: const Icon(
                          Icons.lock_open_outlined,
                          color: Colors.white,
                        ),
                      ),
                      IconButton(
                        key: const Key('locked_detail_delete_button'),
                        tooltip: 'Delete',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => _deleteLocked(currentAsset),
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

          // Minimal floating bottom action bar (ZERO Share anywhere!)
          if (_chromeVisible)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                key: const Key('locked_lightbox_bottom_bar'),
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
                        TextButton.icon(
                          key: const Key('locked_detail_favorite_chip'),
                          onPressed: () => _save(
                            currentAsset.copyWith(
                              isFavorite: !currentAsset.isFavorite,
                            ),
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          icon: Icon(
                            currentAsset.isFavorite
                                ? Icons.favorite
                                : Icons.favorite_border,
                            size: 20,
                            color: Colors.white,
                          ),
                          label: const Text('Fav'),
                        ),
                        TextButton.icon(
                          key: const Key('locked_lightbox_edit_button'),
                          onPressed: () => _openEditInfoSheet(currentAsset.id),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          icon: const Icon(
                            Icons.tune_outlined,
                            size: 20,
                            color: Colors.white,
                          ),
                          label: const Text('Edit'),
                        ),
                        TextButton.icon(
                          key: const Key('locked_lightbox_info_button'),
                          onPressed: () => _openEditInfoSheet(
                            currentAsset.id,
                            expandInfo: true,
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          icon: const Icon(
                            Icons.info_outline,
                            size: 20,
                            color: Colors.white,
                          ),
                          label: const Text('Info'),
                        ),
                        TextButton.icon(
                          key: const Key('locked_detail_folio_handoff_button'),
                          onPressed: () => _openFolioHandoff(currentAsset),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          icon: const Icon(
                            Icons.folder_shared_outlined,
                            size: 20,
                            color: Colors.white,
                          ),
                          label: const Text('Folio'),
                        ),
                        TextButton.icon(
                          onPressed: () => _unlockToLibrary(currentAsset),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          icon: const Icon(
                            Icons.lock_open_outlined,
                            size: 20,
                            color: Colors.white,
                          ),
                          label: const Text('Unlock'),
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

class _LockedEditInfoSheet extends ConsumerStatefulWidget {
  const _LockedEditInfoSheet({
    required this.assetId,
    required this.expandInfo,
    required this.onUnlock,
    required this.onDelete,
  });

  final String assetId;
  final bool expandInfo;
  final Future<void> Function(PhotoAsset asset) onUnlock;
  final Future<void> Function(PhotoAsset asset) onDelete;

  @override
  ConsumerState<_LockedEditInfoSheet> createState() =>
      _LockedEditInfoSheetState();
}

class _LockedEditInfoSheetState extends ConsumerState<_LockedEditInfoSheet> {
  final TextEditingController _captionCtrl = TextEditingController();
  final TextEditingController _tagCtrl = TextEditingController();
  final TextEditingController _personCtrl = TextEditingController();
  bool _captionSynced = false;

  @override
  void dispose() {
    _captionCtrl.dispose();
    _tagCtrl.dispose();
    _personCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFolder(
    BuildContext context,
    LockedFolderEntry entry,
    List<String> folders,
  ) async {
    final current = entry.effectiveFolderName;
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) => _DetailFolderPickerDialog(
        currentFolder: current,
        folders: folders,
      ),
    );
    if (chosen != null && chosen.isNotEmpty && chosen != current && mounted) {
      await ref
          .read(lucidaProvider.notifier)
          .moveLockedAssetToFolder(entry.asset.id, chosen);
    }
  }

  Future<void> _save(PhotoAsset updated) async {
    try {
      await ref.read(lucidaProvider.notifier).updateLockedAsset(updated);
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final entry = state.findLockedEntry(widget.assetId);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    if (entry == null) {
      return const SafeArea(
        child: Padding(
          padding: OhSpacing.insetMd,
          child: Text('Locked item unavailable'),
        ),
      );
    }

    final asset = entry.asset;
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
          key: const Key('locked_photo_detail_list'),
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
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              children: [
                ChoiceChip(
                  key: const Key('locked_detail_pick_chip'),
                  selected: asset.cullFlag == CullFlag.pick,
                  avatar: const Icon(Icons.flag_outlined, size: 18),
                  label: const Text('Pick'),
                  onSelected: (_) => _save(
                    asset.copyWith(
                      cullFlag: asset.cullFlag == CullFlag.pick
                          ? CullFlag.unflagged
                          : CullFlag.pick,
                    ),
                  ),
                ),
                ChoiceChip(
                  key: const Key('locked_detail_reject_chip'),
                  selected: asset.cullFlag == CullFlag.reject,
                  avatar: const Icon(Icons.close, size: 18),
                  label: const Text('Reject'),
                  onSelected: (_) => _save(
                    asset.copyWith(
                      cullFlag: asset.cullFlag == CullFlag.reject
                          ? CullFlag.unflagged
                          : CullFlag.reject,
                    ),
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 2,
              children: [
                for (var star = 1; star <= 5; star++)
                  IconButton(
                    key: Key('locked_star_$star'),
                    tooltip: 'Rate $star stars',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: () => _save(
                      asset.copyWith(rating: asset.rating == star ? 0 : star),
                    ),
                    icon: Icon(
                      star <= asset.rating ? Icons.star : Icons.star_border,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: OhSpacing.xs),

            if (!asset.isVideo) ...[
              Card(
                child: ExpansionTile(
                  key: const Key('locked_detail_edit_tile'),
                  initiallyExpanded: !widget.expandInfo,
                  title: const Text('Edit'),
                  subtitle: Text(
                    asset.isEdited
                        ? asset.editRecipe.filmPreset.label
                        : 'Natural',
                  ),
                  childrenPadding: OhSpacing.insetSm,
                  children: [
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        for (final preset in FilmPreset.values)
                          ChoiceChip(
                            key: Key('locked_preset_${preset.name}'),
                            selected: asset.editRecipe.filmPreset == preset,
                            label: Text(preset.label),
                            onSelected: (_) => _save(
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
                            selected: asset.editRecipe.cropAspect == aspect,
                            label: Text(aspect.label),
                            onSelected: (_) => _save(
                              asset.copyWith(
                                editRecipe: asset.editRecipe.copyWith(
                                  cropAspect: aspect,
                                ),
                              ),
                            ),
                          ),
                        OutlinedButton.icon(
                          key: const Key('locked_rotate_button'),
                          onPressed: () => _save(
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
                      key: const Key('locked_caption_field'),
                      controller: _captionCtrl,
                      decoration: const InputDecoration(labelText: 'Caption'),
                      onSubmitted: (val) => _save(
                        asset.copyWith(
                          editRecipe: asset.editRecipe.copyWith(
                            quickCaption: val.trim(),
                          ),
                        ),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Date stamp'),
                      value: asset.editRecipe.showDateStamp,
                      onChanged: (v) => _save(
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
              const SizedBox(height: OhSpacing.xs),
            ],

            Card(
              child: ExpansionTile(
                key: const Key('locked_detail_info_tile'),
                initiallyExpanded: widget.expandInfo,
                title: const Text('Tags & Info'),
                subtitle: Text(
                  '${entry.effectiveFolderName} | ${asset.dayKey}',
                ),
                childrenPadding: OhSpacing.insetSm,
                children: [
                  ListTile(
                    key: const Key('locked_detail_folder_tile'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder_outlined),
                    title: const Text('Folder'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          entry.effectiveFolderName,
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: () => _pickFolder(
                      context,
                      entry,
                      state.lockedFolders,
                    ),
                  ),
                  const Divider(height: 1),
                  const SizedBox(height: OhSpacing.xs),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      for (final tag in asset.tags)
                        InputChip(
                          label: Text(tag),
                          onDeleted: () => _save(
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
                          key: const Key('locked_tag_field'),
                          controller: _tagCtrl,
                          decoration: const InputDecoration(labelText: 'Add tag'),
                        ),
                      ),
                      const SizedBox(width: OhSpacing.xs),
                      OutlinedButton(
                        key: const Key('locked_add_tag_button'),
                        onPressed: () {
                          final next = _tagCtrl.text.trim();
                          if (next.isEmpty) return;
                          _tagCtrl.clear();
                          _save(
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
                          onDeleted: () => _save(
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
                          _save(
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
                      '${asset.mediaType.label} | ${asset.dayKey} | AEAD encrypted | Rev ${asset.revisionCount}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  if (asset.revisionCount > 1) ...[
                    const SizedBox(height: OhSpacing.xs),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const Key('locked_detail_revert_button'),
                        onPressed: () async {
                          final updated = await ref
                              .read(lucidaProvider.notifier)
                              .revertLockedAssetToRevision(asset.id, 1);
                          _captionCtrl.text =
                              updated.asset.editRecipe.quickCaption;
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
                        label: const Text('Revert to original'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: OhSpacing.sm),
            Wrap(
              spacing: OhSpacing.sm,
              runSpacing: OhSpacing.sm,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    widget.onUnlock(asset);
                  },
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.lock_open_outlined),
                  label: const Text('Unlock to Photos'),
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
                  label: const Text('Delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailFolderPickerDialog extends StatefulWidget {
  const _DetailFolderPickerDialog({
    required this.currentFolder,
    required this.folders,
  });

  final String currentFolder;
  final List<String> folders;

  @override
  State<_DetailFolderPickerDialog> createState() =>
      _DetailFolderPickerDialogState();
}

class _DetailFolderPickerDialogState extends State<_DetailFolderPickerDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Folder'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final folder in widget.folders)
              ListTile(
                key: Key('detail_locked_folder_option_$folder'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_outlined),
                title: Text(folder),
                trailing:
                    folder == widget.currentFolder ? const Icon(Icons.check) : null,
                onTap: () => Navigator.of(context).pop(folder),
              ),
            const SizedBox(height: OhSpacing.xs),
            TextField(
              key: const Key('detail_locked_new_folder_field'),
              controller: _ctrl,
              decoration: const InputDecoration(labelText: 'New folder'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('detail_locked_new_folder_save'),
          onPressed: () {
            final text = _ctrl.text.trim();
            if (text.isEmpty) return;
            Navigator.of(context).pop(text);
          },
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Move'),
        ),
      ],
    );
  }
}
