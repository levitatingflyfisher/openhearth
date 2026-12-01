import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/dam_service.dart';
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

  @override
  void dispose() {
    _undoController.dispose();
    super.dispose();
  }

  Future<void> _importLocalPhoto() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.first;
      final path = file.path ?? '/local/imports/${file.name}';
      final bytes = file.bytes ?? Uint8List.fromList(utf8.encode(path));
      final res = await ref.read(lucidaProvider.notifier).ingestPhoto(
            sourcePath: path,
            fileBytes: bytes,
            title: file.name,
          );
      if (!mounted) return;
      final msg = res.isExactDuplicate
          ? 'Indexed "${res.asset.displayTitle}" (SHA-256 duplicate flagged)'
          : 'Indexed "${res.asset.displayTitle}" in-place';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg)),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _showQuickIndexDialog() async {
    final pathCtrl = TextEditingController(
      text: '/nas/photos/2026/family/IMG_9001.jpg',
    );
    final titleCtrl = TextEditingController();
    final placeCtrl = TextEditingController();
    final tagsCtrl = TextEditingController(text: 'family/moments');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Index In-Place Photo'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('index_path_field'),
                controller: pathCtrl,
                decoration: const InputDecoration(
                  labelText: 'Local or NAS file path',
                ),
              ),
              const SizedBox(height: OhSpacing.sm),
              TextField(
                key: const Key('index_title_field'),
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'Photo title'),
              ),
              const SizedBox(height: OhSpacing.sm),
              TextField(
                controller: placeCtrl,
                decoration: const InputDecoration(
                  labelText: 'Offline place label',
                ),
              ),
              const SizedBox(height: OhSpacing.sm),
              TextField(
                controller: tagsCtrl,
                decoration: const InputDecoration(
                  labelText: 'Hierarchical tags (comma-separated)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_index_photo_button'),
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Index Photo'),
          ),
        ],
      ),
    );

    if (confirmed == true && pathCtrl.text.trim().isNotEmpty) {
      final path = pathCtrl.text.trim();
      final tags = tagsCtrl.text
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList();
      final bytes = Uint8List.fromList(
        utf8.encode('LUCIDA_INPLACE|$path|${titleCtrl.text.trim()}'),
      );
      await ref.read(lucidaProvider.notifier).ingestPhoto(
            sourcePath: path,
            fileBytes: bytes,
            title: titleCtrl.text.trim(),
            tags: tags,
            exif: PhotoExifMetadata(placeLabel: placeCtrl.text.trim()),
          );
    }
    pathCtrl.dispose();
    titleCtrl.dispose();
    placeCtrl.dispose();
    tagsCtrl.dispose();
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

  void _openDetail(String assetId) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PhotoDetailScreen(assetId: assetId),
      ),
    );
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
                  onPressed: _showQuickIndexDialog,
                ),
                OhBarOverflow<String>(
                  label: 'More',
                  onSelected: (choice) {
                    if (choice == 'pick_file') {
                      _importLocalPhoto();
                    } else if (choice == 'toggle_stacks') {
                      notifier.toggleCollapseStacks();
                    } else if (choice == 'open_archived') {
                      _openArchived();
                    } else if (choice == 'open_mutes') {
                      _openMemoryMutes();
                    } else if (choice == 'open_locked') {
                      _openLockedFolder();
                    } else if (choice == 'load_sample') {
                      notifier.loadSampleHouseholdLibrary();
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'pick_file',
                      child: Text('Pick image file from device'),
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
                    const PopupMenuItem(
                      value: 'load_sample',
                      child: Text('Load sample household memories'),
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
                            onIndexPath: _showQuickIndexDialog,
                            onLoadSamples: notifier.loadSampleHouseholdLibrary,
                          )
                        : OhPage(
                            child: CustomScrollView(
                              key: const Key('library_scroll_view'),
                              slivers: [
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

class _EmptyLibraryView extends StatelessWidget {
  const _EmptyLibraryView({
    required this.onIndexPath,
    required this.onLoadSamples,
  });

  final VoidCallback onIndexPath;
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
                'Keep your photos right in your own folders on this device or '
                'home drive. Originals stay untouched, with zero cloud upload.',
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: OhSpacing.lg),
              Wrap(
                spacing: OhSpacing.sm,
                runSpacing: OhSpacing.sm,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const Key('empty_load_sample_button'),
                    onPressed: onLoadSamples,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: const Text('Load Sample Memories'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('empty_index_photo_button'),
                    onPressed: onIndexPath,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Index Local Photo'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
