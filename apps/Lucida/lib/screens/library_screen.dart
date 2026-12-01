import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/dam_service.dart';
import '../services/device_photo_importer.dart';
import '../services/memory_search_service.dart';
import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';
import 'archived_screen.dart';
import 'locked_folder_screen.dart';
import 'memory_mutes_screen.dart';
import 'photo_detail_screen.dart';

/// Primary Library destination combining Instagram's crisp 3-column grid,
/// Apple Photos stepped timeline zoom & burst stacks, Snapchat-style local
/// "On This Day" throwback cards, and Corporate DAM batch culling.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key, this.onOpenSearch});

  final VoidCallback? onOpenSearch;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final OhUndoController _undoController = OhUndoController();
  bool _sampleBannerDismissed = false;

  @override
  void dispose() {
    _undoController.dispose();
    super.dispose();
  }

  Future<void> _loadExamples() async {
    setState(() => _sampleBannerDismissed = false);
    await ref.read(lucidaProvider.notifier).loadSampleHouseholdLibrary();
  }

  Future<void> _removeExamples() async {
    final removed =
        await ref.read(lucidaProvider.notifier).removeSamplePhotos();
    if (!mounted) return;
    setState(() => _sampleBannerDismissed = false);
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          removed == 0
              ? 'No example photos to remove.'
              : 'Removed $removed example ${removed == 1 ? 'photo' : 'photos'}.',
        ),
      ),
    );
  }

  Future<void> _pickPhotosFromPhone() async {
    try {
      final summary =
          await ref.read(lucidaProvider.notifier).pickAndImportPhotos();
      if (!mounted) return;
      if (summary.importedCount > 0 || summary.duplicateCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(summary.message)),
        );
      }
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _scanCameraAndPictures() async {
    try {
      final summary =
          await ref.read(lucidaProvider.notifier).scanPhoneCameraAndPictures();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(summary.message)),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _showAddPhotosSheet() async {
    final summary = await showModalBottomSheet<PhotoImportSummary>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _AddPhotosSheet(),
    );
    if (summary != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(summary.message)),
      );
    }
  }

  void _openArchived() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ArchivedScreen()),
    );
  }

  void _openMemoryMutes() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MemoryMutesScreen()),
    );
  }

  void _openLockedFolder() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const LockedFolderScreen()),
    );
  }

  void _openThrowbackSheet(ThrowbackMemory memory) {
    showModalBottomSheet<void>(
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
                  memory.headline,
                  style: Theme.of(ctx).textTheme.headlineSmall,
                ),
                const SizedBox(height: OhSpacing.xs),
                Text(
                  memory.subtitle,
                  style: Theme.of(ctx).textTheme.bodyMedium,
                ),
                const SizedBox(height: OhSpacing.sm),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _openMemoryMutes();
                    },
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.notifications_off_outlined),
                    label: const Text('Manage Memory Mutes'),
                  ),
                ),
                const SizedBox(height: OhSpacing.md),
                for (final asset in memory.assets)
                  Card(
                    margin: const EdgeInsets.only(bottom: OhSpacing.sm),
                    child: Padding(
                      padding: OhSpacing.insetSm,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: SizedBox(
                              width: 56,
                              height: 56,
                              child: ClipRRect(
                                borderRadius: OhRadii.sm,
                                child: PhotoCanvasView(
                                  asset: asset,
                                  compact: true,
                                ),
                              ),
                            ),
                            title: Text(asset.displayTitle),
                            subtitle: Text(
                              '${asset.dayKey}${asset.exif.placeLabel.isNotEmpty ? ' | ${asset.exif.placeLabel}' : ''}',
                            ),
                            onTap: () {
                              Navigator.of(ctx).pop();
                              _openDetail(asset.id);
                            },
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              key: Key('throwback_mute_asset_${asset.id}'),
                              onPressed: () async {
                                await ref
                                    .read(lucidaProvider.notifier)
                                    .setAssetMutedInMemories(asset.id, true);
                                if (!ctx.mounted) return;
                                Navigator.of(ctx).pop();
                                _undoController.show(
                                  message:
                                      'Muted "${asset.displayTitle}" in Memories',
                                  onUndo: () => ref
                                      .read(lucidaProvider.notifier)
                                      .setAssetMutedInMemories(asset.id, false),
                                );
                              },
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(
                                Icons.notifications_off_outlined,
                              ),
                              label: const Text("Don't feature in Memories"),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openDetail(String assetId) async {
    final removed = await Navigator.of(context).push<PhotoAsset?>(
      MaterialPageRoute<PhotoAsset?>(
        builder: (_) => PhotoDetailScreen(assetId: assetId),
      ),
    );
    if (removed != null && mounted) {
      _undoController.show(
        message: 'Removed "${removed.displayTitle}" from library',
        onUndo: () =>
            ref.read(lucidaProvider.notifier).restoreAssets([removed.id]),
      );
    }
  }

  Future<void> _showBatchTagDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Hierarchical Tag to Selected'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Tag path (e.g. family/kids)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Apply Tag'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await ref.read(lucidaProvider.notifier).applyBatchEdit(
            DamBatchEdit(addTags: [ctrl.text.trim()]),
          );
    }
    ctrl.dispose();
  }

  Future<void> _batchArchive() async {
    final archived =
        await ref.read(lucidaProvider.notifier).archiveSelected();
    if (archived.isEmpty || !mounted) return;
    final ids = archived.map((a) => a.id).toList();
    _undoController.show(
      message: 'Moved ${archived.length} '
          '${archived.length == 1 ? 'photo' : 'photos'} to Archive',
      onUndo: () => ref.read(lucidaProvider.notifier).unarchiveAssets(ids),
    );
  }

  Future<void> _batchMoveToLockedFolder() async {
    final count = ref.read(lucidaProvider).selectedIds.length;
    if (count == 0) return;
    final confirmed = await showOhConfirm(
      context,
      title: 'Move $count ${count == 1 ? 'photo' : 'photos'} to Locked Folder?',
      message:
          'Selected photos will be encrypted locally with ChaCha20-Poly1305 '
          'AEAD and hidden from Library, Search, Smart Albums, People, Places, '
          'Memories, and PunctumTemporis.',
      confirmLabel: 'Encrypt & Lock',
    );
    if (!confirmed || !mounted) return;

    final ready = await ensureLockedFolderUnlocked(context, ref);
    if (!ready || !mounted) return;

    try {
      final moved =
          await ref.read(lucidaProvider.notifier).moveSelectedToLockedFolder();
      ref.read(lucidaProvider.notifier).lockLockedFolder();
      if (!mounted || moved.isEmpty) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Sealed ${moved.length} ${moved.length == 1 ? 'photo' : 'photos'} '
            'inside Locked Folder.',
          ),
        ),
      );
    } on Object catch (e) {
      ref.read(lucidaProvider.notifier).lockLockedFolder();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _batchSoftDelete() async {
    final removed =
        await ref.read(lucidaProvider.notifier).softDeleteSelected();
    if (removed.isEmpty || !mounted) return;
    final ids = removed.map((a) => a.id).toList();
    _undoController.show(
      message: 'Removed ${removed.length} '
          '${removed.length == 1 ? 'photo' : 'photos'} from library',
      onUndo: () => ref.read(lucidaProvider.notifier).restoreAssets(ids),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final notifier = ref.read(lucidaProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final sections = state.timelineSections;
    final stackMap = state.stackByCoverId;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          state.batchMode
              ? '${state.selectedIds.length} Selected'
              : 'Lucida',
        ),
        actions: [
          OhBarActions(
            children: [
              if (state.batchMode)
                OhBarAction(
                  key: const Key('exit_batch_mode_button'),
                  icon: Icons.close,
                  label: 'Done',
                  onPressed: notifier.clearSelection,
                )
              else ...[
                OhBarAction(
                  key: const Key('toggle_batch_select_button'),
                  icon: Icons.checklist_outlined,
                  label: 'Select',
                  onPressed: state.assets.isEmpty
                      ? null
                      : () => notifier.toggleBatchMode(true),
                ),
                OhBarAction(
                  key: const Key('import_photo_button'),
                  icon: Icons.add_photo_alternate_outlined,
                  label: 'Add',
                  onPressed: _showAddPhotosSheet,
                ),
                OhBarOverflow<String>(
                  label: 'More',
                  onSelected: (choice) {
                    if (choice == 'add_photos') {
                      _showAddPhotosSheet();
                    } else if (choice == 'toggle_stacks') {
                      notifier.toggleCollapseStacks();
                    } else if (choice == 'open_archived') {
                      _openArchived();
                    } else if (choice == 'open_mutes') {
                      _openMemoryMutes();
                    } else if (choice == 'open_locked') {
                      _openLockedFolder();
                    } else if (choice == 'remove_sample') {
                      _removeExamples();
                    } else if (choice == 'load_sample') {
                      _loadExamples();
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'add_photos',
                      child: Text('Add or scan photos'),
                    ),
                    PopupMenuItem(
                      value: 'toggle_stacks',
                      child: Text(
                        state.collapseBurstStacks
                            ? 'Expand all burst stacks'
                            : 'Collapse burst stacks',
                      ),
                    ),
                    PopupMenuItem(
                      value: 'open_archived',
                      child: Text(
                        'Archived (Out of Sight) (${state.archivedAssets.length})',
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'open_mutes',
                      child: Text('Memory Mutes'),
                    ),
                    const PopupMenuItem(
                      value: 'open_locked',
                      child: Text('Locked Folder'),
                    ),
                    if (state.hasSamplePhotos)
                      const PopupMenuItem(
                        value: 'remove_sample',
                        child: Text('Remove example photos'),
                      )
                    else
                      const PopupMenuItem(
                        value: 'load_sample',
                        child: Text('Try with example photos'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: !state.isInitialized
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: OhSpacing.sm),
                        Text('Opening local photo catalog...'),
                      ],
                    ),
                  )
                : state.error != null
                    ? OhErrorState.fromError(
                        state.error!,
                        title: 'Could not open your photo catalog',
                        onRetry: notifier.initialize,
                      )
                    : state.assets.isEmpty
                        ? _EmptyLibraryView(
                            storageMode: state.storageMode,
                            onPickPhotos: _pickPhotosFromPhone,
                            onScanCamera: _scanCameraAndPictures,
                            onOpenAddOptions: _showAddPhotosSheet,
                            onLoadSamples: _loadExamples,
                          )
                        : OhPage(
                            child: CustomScrollView(
                              key: const Key('library_scroll_view'),
                              slivers: [
                                // Prominent 1-tap dismissible banner whenever example photos exist
                                if (state.hasSamplePhotos &&
                                    !_sampleBannerDismissed)
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        top: OhSpacing.sm,
                                        bottom: OhSpacing.xs,
                                      ),
                                      child: _ExamplePhotosBanner(
                                        sampleCount: state.samplePhotoCount,
                                        onRemove: _removeExamples,
                                        onDismiss: () => setState(
                                          () => _sampleBannerDismissed = true,
                                        ),
                                      ),
                                    ),
                                  ),

                                // Snapchat / Apple Photos local "On This Day" strip
                                if (state.throwbacks.isNotEmpty)
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        top: OhSpacing.sm,
                                        bottom: OhSpacing.sm,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  'On This Day & Highlights',
                                                  style:
                                                      theme.textTheme.titleSmall,
                                                ),
                                              ),
                                              TextButton.icon(
                                                key: const Key(
                                                  'open_memory_mutes_button',
                                                ),
                                                onPressed: _openMemoryMutes,
                                                style: TextButton.styleFrom(
                                                  minimumSize:
                                                      const Size(48, 48),
                                                ),
                                                icon: const Icon(
                                                  Icons
                                                      .notifications_off_outlined,
                                                  size: 18,
                                                ),
                                                label: const Text('Mutes'),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: OhSpacing.xs),
                                          SingleChildScrollView(
                                            key: const Key('memories_strip'),
                                            scrollDirection: Axis.horizontal,
                                            child: Row(
                                              children: [
                                                for (final mem
                                                    in state.throwbacks)
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: OhSpacing.sm,
                                                    ),
                                                    child: _ThrowbackCard(
                                                      memory: mem,
                                                      onTap: () =>
                                                          _openThrowbackSheet(
                                                        mem,
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),

                                // Compact single-line timeline zoom & burst stack toggle row
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                      bottom: OhSpacing.xs,
                                    ),
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      padding: const EdgeInsets.only(
                                        right: OhSpacing.md,
                                      ),
                                      child: Row(
                                        children: [
                                          for (final zoom
                                              in TimelineZoomLevel.values)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: OhSpacing.xs,
                                              ),
                                              child: ChoiceChip(
                                                key: Key('zoom_${zoom.name}'),
                                                visualDensity:
                                                    VisualDensity.compact,
                                                selected:
                                                    state.zoomLevel == zoom,
                                                label: Text(zoom.label),
                                                onSelected: (_) =>
                                                    notifier.setZoomLevel(zoom),
                                              ),
                                            ),
                                          ActionChip(
                                            key: const Key('stack_toggle_chip'),
                                            visualDensity:
                                                VisualDensity.compact,
                                            avatar: Icon(
                                              state.collapseBurstStacks
                                                  ? Icons.burst_mode
                                                  : Icons.grid_view,
                                              size: 16,
                                            ),
                                            label: Text(
                                              state.collapseBurstStacks
                                                  ? 'Stacks On'
                                                  : 'Stacks Off',
                                            ),
                                            onPressed:
                                                notifier.toggleCollapseStacks,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),

                                // Compact single-line quick filter pills
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                      bottom: OhSpacing.xs,
                                    ),
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      padding: const EdgeInsets.only(
                                        right: OhSpacing.md,
                                      ),
                                      child: Row(
                                        children: [
                                          for (final filter
                                              in LibraryFilter.values)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: OhSpacing.xs,
                                              ),
                                              child: FilterChip(
                                                key: Key(
                                                  'filter_${filter.name}',
                                                ),
                                                visualDensity:
                                                    VisualDensity.compact,
                                                selected:
                                                    state.activeFilter ==
                                                        filter,
                                                label: Text(filter.label),
                                                onSelected: (_) =>
                                                    notifier.setFilter(filter),
                                              ),
                                            ),
                                          if (state.archivedAssets.isNotEmpty)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: OhSpacing.xs,
                                              ),
                                              child: ActionChip(
                                                key: const Key(
                                                  'open_archived_chip',
                                                ),
                                                visualDensity:
                                                    VisualDensity.compact,
                                                avatar: const Icon(
                                                  Icons.archive_outlined,
                                                  size: 16,
                                                ),
                                                label: Text(
                                                  'Archived (${state.archivedAssets.length})',
                                                ),
                                                onPressed: _openArchived,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),

                                if (sections.isEmpty)
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: OhSpacing.xl,
                                      ),
                                      child: Column(
                                        children: [
                                          Text(
                                            'No photos match "${state.activeFilter.label}".',
                                            style: theme.textTheme.titleMedium,
                                            textAlign: TextAlign.center,
                                          ),
                                          const SizedBox(height: OhSpacing.sm),
                                          OutlinedButton(
                                            onPressed: () => notifier
                                                .setFilter(LibraryFilter.all),
                                            style: OutlinedButton.styleFrom(
                                              minimumSize: const Size(48, 48),
                                            ),
                                            child: const Text('Show All Photos'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                else
                                  for (final section in sections) ...[
                                    SliverToBoxAdapter(
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          top: OhSpacing.sm,
                                          bottom: OhSpacing.xs,
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              section.title,
                                              style:
                                                  theme.textTheme.titleMedium,
                                            ),
                                            Text(
                                              section.subtitle,
                                              style: theme.textTheme.bodySmall,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    SliverGrid(
                                      gridDelegate:
                                          const SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: 3,
                                        mainAxisSpacing: 4,
                                        crossAxisSpacing: 4,
                                        childAspectRatio: 1.0,
                                      ),
                                      delegate: SliverChildBuilderDelegate(
                                        (ctx, index) {
                                          final asset = section.assets[index];
                                          final stack = stackMap[asset.id];
                                          final isSelected = state.selectedIds
                                              .contains(asset.id);
                                          return PhotoGridTile(
                                            asset: asset,
                                            stackCount: stack?.count ?? 1,
                                            batchMode: state.batchMode,
                                            isSelected: isSelected,
                                            showPunctumBadge:
                                                state.punctumBridgeEnabled,
                                            onTap: () {
                                              if (state.batchMode) {
                                                notifier
                                                    .toggleSelection(asset.id);
                                              } else {
                                                _openDetail(asset.id);
                                              }
                                            },
                                            onLongPress: () => notifier
                                                .toggleSelection(asset.id),
                                          );
                                        },
                                        childCount: section.assets.length,
                                      ),
                                    ),
                                  ],
                                const SliverToBoxAdapter(
                                  child: SizedBox(height: OhSpacing.xl),
                                ),
                              ],
                            ),
                          ),
          ),

          // Thumb-reachable Corporate DAM Batch Culling Bar
          if (state.batchMode && state.selectedIds.isNotEmpty)
            Material(
              color: scheme.surfaceContainerHigh,
              elevation: 4,
              child: Padding(
                padding: OhSpacing.insetSm,
                child: Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('batch_pick_button'),
                      onPressed: () => notifier.applyBatchEdit(
                        const DamBatchEdit(cullFlag: CullFlag.pick),
                      ),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.flag_outlined),
                      label: const Text('Pick'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('batch_rate5_button'),
                      onPressed: () => notifier.applyBatchEdit(
                        const DamBatchEdit(rating: 5),
                      ),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.star_outline),
                      label: const Text('5★'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('batch_clearance_button'),
                      onPressed: () => notifier.applyBatchEdit(
                        const DamBatchEdit(
                          clearance: PhotoClearance.grandparentsOk,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.verified_outlined),
                      label: const Text('Grandparents OK'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('batch_tag_button'),
                      onPressed: _showBatchTagDialog,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.label_outline),
                      label: const Text('Tag'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('batch_archive_button'),
                      onPressed: _batchArchive,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.archive_outlined),
                      label: const Text('Archive'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('batch_lock_button'),
                      onPressed: _batchMoveToLockedFolder,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.lock_outline),
                      label: const Text('Lock'),
                    ),
                    TextButton.icon(
                      key: const Key('batch_delete_button'),
                      onPressed: _batchSoftDelete,
                      style: TextButton.styleFrom(
                        foregroundColor: OhColorRoles.of(context).urgency,
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Remove'),
                    ),
                  ],
                ),
              ),
            ),

          OhUndoBar(controller: _undoController),
        ],
      ),
    );
  }
}

class _ThrowbackCard extends StatelessWidget {
  const _ThrowbackCard({
    required this.memory,
    required this.onTap,
  });

  final ThrowbackMemory memory;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      width: 210,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('throwback_${memory.id}'),
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 80,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    PhotoCanvasView(
                      asset: memory.cover,
                      compact: true,
                      showDateStampOverlay: false,
                    ),
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          memory.badge,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: OhSpacing.insetSm,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      memory.headline,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      memory.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExamplePhotosBanner extends StatelessWidget {
  const _ExamplePhotosBanner({
    required this.sampleCount,
    required this.onRemove,
    required this.onDismiss,
  });

  final int sampleCount;
  final VoidCallback onRemove;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const Key('example_photos_banner'),
      color: scheme.secondaryContainer,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: OhSpacing.insetSm,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Icon(
                    Icons.auto_awesome_outlined,
                    size: 20,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(width: OhSpacing.xs),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Showing example photos',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: scheme.onSecondaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$sampleCount example '
                          '${sampleCount == 1 ? 'photo' : 'photos'} loaded. '
                          'Your own photos are never touched.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSecondaryContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('dismiss_examples_banner_button'),
                  tooltip: 'Hide example banner',
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: onDismiss,
                  icon: Icon(
                    Icons.close,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ],
            ),
            const SizedBox(height: OhSpacing.xs),
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              children: [
                FilledButton.icon(
                  key: const Key('remove_examples_banner_button'),
                  onPressed: onRemove,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: const Text('Remove examples'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AddPhotosSheet extends ConsumerStatefulWidget {
  const _AddPhotosSheet();

  @override
  ConsumerState<_AddPhotosSheet> createState() => _AddPhotosSheetState();
}

class _AddPhotosSheetState extends ConsumerState<_AddPhotosSheet> {
  final TextEditingController _customPathCtrl = TextEditingController();
  bool _busy = false;
  String? _statusMessage;
  bool _statusIsError = false;
  String? _customPathError;

  @override
  void dispose() {
    _customPathCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPhotos() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
      _customPathError = null;
    });
    try {
      final summary =
          await ref.read(lucidaProvider.notifier).pickAndImportPhotos();
      if (!mounted) return;
      if (summary.importedCount > 0 || summary.duplicateCount > 0) {
        Navigator.of(context).pop(summary);
      } else {
        setState(() {
          _busy = false;
          _statusMessage = summary.message;
          _statusIsError = false;
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusMessage = ohFriendlyErrorMessage(e);
        _statusIsError = true;
      });
    }
  }

  Future<void> _scanCamera() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
      _customPathError = null;
    });
    try {
      final summary =
          await ref.read(lucidaProvider.notifier).scanPhoneCameraAndPictures();
      if (!mounted) return;
      if (summary.status == FolderScanStatus.ok &&
          (summary.importedCount > 0 || summary.duplicateCount > 0)) {
        Navigator.of(context).pop(summary);
      } else {
        setState(() {
          _busy = false;
          _statusMessage = summary.message;
          _statusIsError = summary.status == FolderScanStatus.permissionDenied;
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusMessage = ohFriendlyErrorMessage(e);
        _statusIsError = true;
      });
    }
  }

  Future<void> _scanCustomPath() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _customPathError = null;
      _statusMessage = null;
    });
    try {
      final summary = await ref
          .read(lucidaProvider.notifier)
          .importFromCustomPath(_customPathCtrl.text);
      if (!mounted) return;
      if (summary.status == FolderScanStatus.ok &&
          (summary.importedCount > 0 || summary.duplicateCount > 0)) {
        Navigator.of(context).pop(summary);
      } else {
        setState(() {
          _busy = false;
          _customPathError = summary.message;
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _customPathError = ohFriendlyErrorMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final notifier = ref.read(lucidaProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final roles = OhColorRoles.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          OhSpacing.md,
          OhSpacing.md,
          OhSpacing.md,
          OhSpacing.md + bottomInset,
        ),
        child: SingleChildScrollView(
          key: const Key('add_photos_sheet_scroll'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Add Photos',
                      style: theme.textTheme.headlineSmall,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close add photos sheet',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: OhSpacing.xs),

              // Transparent Dual-Mode Originals Switcher
              Card(
                key: const Key('import_mode_card'),
                margin: EdgeInsets.zero,
                color: scheme.surfaceContainerHighest,
                child: Padding(
                  padding: OhSpacing.insetSm,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        state.storageMode.shortBadge,
                        key: const Key('import_active_mode_badge'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      Wrap(
                        spacing: OhSpacing.xs,
                        runSpacing: OhSpacing.xs,
                        children: [
                          ChoiceChip(
                            key: const Key('import_mode_index_in_place'),
                            selected: state.storageMode ==
                                LibraryStorageMode.indexInPlace,
                            label: const Text('Index in Place'),
                            onSelected: (_) => notifier
                                .setStorageMode(LibraryStorageMode.indexInPlace),
                          ),
                          ChoiceChip(
                            key: const Key('import_mode_managed_versioned'),
                            selected: state.storageMode ==
                                LibraryStorageMode.managedVersioned,
                            label: const Text('Manage & Organize'),
                            onSelected: (_) => notifier.setStorageMode(
                              LibraryStorageMode.managedVersioned,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      Text(
                        state.storageMode.description,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),

              // Primary Phone-First Action 1: Native System Photo Picker
              FilledButton.icon(
                key: const Key('import_pick_photos_button'),
                onPressed: _busy ? null : _pickPhotos,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(48, 52),
                ),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('Pick Photos from Phone'),
              ),
              const SizedBox(height: OhSpacing.xs),
              Text(
                'Uses your phone photo picker. Works immediately with zero storage permission.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: OhSpacing.md),

              // Primary Phone-First Action 2: Scan Camera (DCIM) & Pictures
              OutlinedButton.icon(
                key: const Key('import_scan_camera_button'),
                onPressed: _busy ? null : _scanCamera,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 52),
                ),
                icon: const Icon(Icons.folder_copy_outlined),
                label: const Text('Scan Phone Camera & Pictures'),
              ),
              const SizedBox(height: OhSpacing.xs),
              Text(
                'Scans DCIM and Pictures on this phone after read-only photo permission.',
                style: theme.textTheme.bodySmall,
              ),

              if (_statusMessage != null) ...[
                const SizedBox(height: OhSpacing.md),
                Container(
                  key: const Key('import_status_banner'),
                  padding: OhSpacing.insetSm,
                  decoration: BoxDecoration(
                    color: _statusIsError
                        ? scheme.errorContainer
                        : scheme.surfaceContainerHigh,
                    borderRadius: OhRadii.sm,
                  ),
                  child: Text(
                    _statusMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: _statusIsError
                          ? scheme.onErrorContainer
                          : scheme.onSurface,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: OhSpacing.md),

              // Collapsed Secondary Section: Custom local/mounted path (zero prefilled /nas/)
              Card(
                margin: EdgeInsets.zero,
                child: ExpansionTile(
                  key: const Key('advanced_custom_path_tile'),
                  initiallyExpanded: false,
                  title: const Text(
                    'Advanced: Custom folder or mounted NAS path',
                  ),
                  subtitle: const Text(
                    'For Linux, desktop, or mounted network drives',
                  ),
                  childrenPadding: OhSpacing.insetMd,
                  children: [
                    TextField(
                      key: const Key('custom_path_field'),
                      controller: _customPathCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Folder or image path',
                        hintText: 'e.g. /storage/emulated/0/Pictures',
                      ),
                    ),
                    if (_customPathError != null) ...[
                      const SizedBox(height: OhSpacing.xs),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          _customPathError!,
                          key: const Key('custom_path_error'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: roles.urgency,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: OhSpacing.sm),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        key: const Key('custom_path_scan_button'),
                        onPressed: _busy ? null : _scanCustomPath,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.search),
                        label: const Text('Scan Custom Path'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyLibraryView extends StatelessWidget {
  const _EmptyLibraryView({
    required this.storageMode,
    required this.onPickPhotos,
    required this.onScanCamera,
    required this.onOpenAddOptions,
    required this.onLoadSamples,
  });

  final LibraryStorageMode storageMode;
  final VoidCallback onPickPhotos;
  final VoidCallback onScanCamera;
  final VoidCallback onOpenAddOptions;
  final VoidCallback onLoadSamples;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return OhPage(
      child: Center(
        child: SingleChildScrollView(
          padding: OhSpacing.insetMd,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.photo_library_outlined,
                size: 56,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: OhSpacing.md),
              Text(
                'Your Local Photo Vault Is Ready',
                style: theme.textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: OhSpacing.xs),
              Text(
                'Browse, search, and organize photos completely offline with '
                'zero cloud upload. Originals stay untouched in your folders '
                'unless you turn on versioned organization.',
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: OhSpacing.sm),
              ActionChip(
                key: const Key('empty_storage_mode_chip'),
                avatar: const Icon(Icons.tune, size: 16),
                label: Text(storageMode.shortBadge),
                onPressed: onOpenAddOptions,
              ),
              const SizedBox(height: OhSpacing.lg),
              Wrap(
                spacing: OhSpacing.sm,
                runSpacing: OhSpacing.sm,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const Key('empty_pick_photos_button'),
                    onPressed: onPickPhotos,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Pick Photos from Phone'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('empty_scan_camera_button'),
                    onPressed: onScanCamera,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.folder_copy_outlined),
                    label: const Text('Scan Camera & Pictures'),
                  ),
                ],
              ),
              const SizedBox(height: OhSpacing.md),
              TextButton.icon(
                key: const Key('empty_load_sample_button'),
                onPressed: onLoadSamples,
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                label: const Text('Try with example photos'),
              ),
              Text(
                'Removable in 1 tap. Never touches your own photos.',
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
