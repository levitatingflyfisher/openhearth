import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../services/punctum_bridge.dart';
import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';
import 'locked_folder_screen.dart';
import 'photo_detail_screen.dart';

/// Smart Search, People & Pets, Offline Places, Dynamic Corporate DAM Smart
/// Albums, PunctumTemporis Month Coverage, and SHA-256 Integrity Audit screen.
class SearchDamScreen extends ConsumerStatefulWidget {
  const SearchDamScreen({super.key});

  @override
  ConsumerState<SearchDamScreen> createState() => _SearchDamScreenState();
}

class _SearchDamScreenState extends ConsumerState<SearchDamScreen> {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _applyQuery(String q) {
    _searchCtrl.text = q;
    ref.read(lucidaProvider.notifier).setSearchQuery(q);
  }

  Future<void> _showCreateSmartAlbumDialog() async {
    final nameCtrl = TextEditingController();
    final exprCtrl = TextEditingController(
      text: _searchCtrl.text.trim().isNotEmpty
          ? _searchCtrl.text.trim()
          : 'rating >= 4 AND clearance == grandparentsOk',
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save Smart Album'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('smart_album_name_field'),
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Album name'),
              ),
              const SizedBox(height: OhSpacing.sm),
              TextField(
                key: const Key('smart_album_query_field'),
                controller: exprCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Filter rule',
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
            key: const Key('save_smart_album_confirm_button'),
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Save Album'),
          ),
        ],
      ),
    );
    if (ok == true &&
        nameCtrl.text.trim().isNotEmpty &&
        exprCtrl.text.trim().isNotEmpty) {
      await ref.read(lucidaProvider.notifier).addSmartAlbum(
            name: nameCtrl.text.trim(),
            queryExpression: exprCtrl.text.trim(),
          );
    }
    nameCtrl.dispose();
    exprCtrl.dispose();
  }

  Future<void> _showImportPunctumDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import Punctum Temporis Days'),
        content: SingleChildScrollView(
          child: TextField(
            key: const Key('punctum_import_json_field'),
            controller: ctrl,
            maxLines: 5,
            decoration: const InputDecoration(
              labelText: 'Paste day export JSON',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_punctum_import_button'),
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Import Days'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      try {
        final days = await ref
            .read(lucidaProvider.notifier)
            .importPunctumSnapshotJson(ctrl.text.trim());
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Linked ${days.length} Punctum Temporis '
              '${days.length == 1 ? 'day' : 'days'}',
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
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final notifier = ref.read(lucidaProvider.notifier);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final coverage = notifier.currentMonthPunctumCoverage();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Search'),
        actions: [
          OhBarActions(
            children: [
              OhBarAction(
                key: const Key('new_smart_album_button'),
                icon: Icons.playlist_add_outlined,
                label: 'Save',
                onPressed: _showCreateSmartAlbumDialog,
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: CustomScrollView(
          key: const Key('search_dam_list'),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: OhSpacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const Key('dam_search_field'),
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        labelText: 'Search photos',
                        hintText: 'People, places, tags',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: state.searchQuery.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear search',
                                onPressed: () => _applyQuery(''),
                                icon: const Icon(Icons.clear),
                              ),
                      ),
                      onChanged: notifier.setSearchQuery,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        ActionChip(
                          label: const Text('4★+'),
                          onPressed: () => _applyQuery('rating >= 4'),
                        ),
                        ActionChip(
                          label: const Text('Grandparents OK'),
                          onPressed: () =>
                              _applyQuery('clearance == grandparentsOk'),
                        ),
                        ActionChip(
                          label: const Text('Picks'),
                          onPressed: () => _applyQuery('flag == pick'),
                        ),
                        ActionChip(
                          label: const Text('Family'),
                          onPressed: () => _applyQuery('tag:family'),
                        ),
                        FilterChip(
                          key: const Key('search_include_archived_chip'),
                          selected: state.includeArchivedInSearch,
                          avatar: const Icon(Icons.archive_outlined, size: 16),
                          label: const Text('Archived'),
                          onSelected: notifier.setIncludeArchivedInSearch,
                        ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.md),
                  ],
                ),
              ),
            ),

            // Search Results when query active (virtualized SliverList)
            if (state.searchQuery.trim().isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: OhSpacing.xs),
                  child: Text(
                    'Matching Photos (${state.searchHits.length})',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ),
              if (state.searchHits.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: OhSpacing.md),
                    child: Card(
                      child: Padding(
                        padding: OhSpacing.insetMd,
                        child: Text(
                          'No photos matched "${state.searchQuery}". Try another keyword, person, place, or filter.',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.only(bottom: OhSpacing.md),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (ctx, index) {
                        final hit = state.searchHits[index];
                        return Card(
                          margin: const EdgeInsets.only(bottom: OhSpacing.xs),
                          child: ListTile(
                            key: Key('search_hit_${hit.asset.id}'),
                            contentPadding: OhSpacing.insetSm,
                            leading: SizedBox(
                              width: 56,
                              height: 56,
                              child: ClipRRect(
                                borderRadius: OhRadii.sm,
                                child: PhotoCanvasView(
                                  asset: hit.asset,
                                  compact: true,
                                  blurPreview: state.blurPreviewThumbnails,
                                ),
                              ),
                            ),
                            title: Text(hit.asset.displayTitle),
                            subtitle: Text(
                              '${hit.asset.dayKey} | ${hit.asset.rating}★ | '
                              '${hit.asset.clearance.label}'
                              '${hit.matchedReasons.isNotEmpty ? ' | ${hit.matchedReasons.join(', ')}' : ''}',
                            ),
                            onTap: () {
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      PhotoDetailScreen(assetId: hit.asset.id),
                                ),
                              );
                            },
                          ),
                        );
                      },
                      childCount: state.searchHits.length,
                    ),
                  ),
                ),
            ],

            // Saved Smart Albums (uses cached O(1) counts from LucidaState)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: OhSpacing.xl),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Smart Albums', style: theme.textTheme.titleMedium),
                    const SizedBox(height: OhSpacing.xs),
                    for (final album in state.smartAlbums) ...[
                      Builder(
                        builder: (_) {
                          final count = state.smartAlbumCounts[album.id] ?? 0;
                          final countLabel =
                              count == 1 ? '1 match' : '$count matches';
                          final detail = album.description.isNotEmpty
                              ? album.description
                              : album.queryExpression;
                          return Card(
                            margin: const EdgeInsets.only(bottom: OhSpacing.xs),
                            child: ListTile(
                              key: Key('smart_album_${album.id}'),
                              title: Text(album.name),
                              subtitle: Text(
                                '$countLabel | $detail',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: album.isBuiltIn
                                  ? const Icon(Icons.chevron_right)
                                  : IconButton(
                                      tooltip: 'Delete smart album',
                                      onPressed: () =>
                                          notifier.deleteSmartAlbum(album.id),
                                      icon: const Icon(Icons.delete_outline),
                                    ),
                              onTap: () => _applyQuery(album.queryExpression),
                            ),
                          );
                        },
                      ),
                    ],
                    const SizedBox(height: OhSpacing.md),

                    // People
                    Text('People', style: theme.textTheme.titleMedium),
                    const SizedBox(height: OhSpacing.xs),
                    if (state.peopleClusters.isEmpty)
                      Text(
                        'No people tagged',
                        style: theme.textTheme.bodySmall,
                      )
                    else
                      Wrap(
                        spacing: OhSpacing.xs,
                        runSpacing: OhSpacing.xs,
                        children: [
                          for (final person in state.peopleClusters)
                            ActionChip(
                              key: Key('person_chip_${person.name}'),
                              avatar: const Icon(Icons.person_outline, size: 18),
                              label: Text('${person.name} (${person.assetCount})'),
                              onPressed: () =>
                                  _applyQuery('person == "${person.name}"'),
                            ),
                        ],
                      ),
                    const SizedBox(height: OhSpacing.md),

                    // Places
                    Text(
                      'Places',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    if (state.placeClusters.isEmpty)
                      Text(
                        'No places yet',
                        style: theme.textTheme.bodySmall,
                      )
                    else
                      Wrap(
                        spacing: OhSpacing.xs,
                        runSpacing: OhSpacing.xs,
                        children: [
                          for (final place in state.placeClusters)
                            ActionChip(
                              key: Key('place_chip_${place.label}'),
                              avatar: const Icon(Icons.place_outlined, size: 18),
                              label: Text('${place.label} (${place.assetCount})'),
                              onPressed: () =>
                                  _applyQuery('place == "${place.label}"'),
                            ),
                        ],
                      ),
                    const SizedBox(height: OhSpacing.md),

                    // PunctumTemporis Decoupled Month Coverage Card
                    if (state.punctumBridgeEnabled)
                      Card(
                        child: Padding(
                          padding: OhSpacing.insetMd,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Punctum Temporis Day Coverage (${coverage.year}-${coverage.month.toString().padLeft(2, '0')})',
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: OhSpacing.xs),
                              Text(
                                '${coverage.coveredDayKeys.length} of ${coverage.totalDays} days highlighted | '
                                '${coverage.gapDayKeys.length} ${coverage.gapDayKeys.length == 1 ? 'open day' : 'open days'}',
                                style: theme.textTheme.bodySmall,
                              ),
                              const SizedBox(height: OhSpacing.sm),
                              Wrap(
                                spacing: OhSpacing.xs,
                                runSpacing: OhSpacing.xs,
                                children: [
                                  OutlinedButton.icon(
                                    key: const Key('export_all_punctum_button'),
                                    onPressed: () async {
                                      final json =
                                          notifier.exportPunctumHandoffJson();
                                      await Clipboard.setData(
                                        ClipboardData(text: json),
                                      );
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                            'Copied ${PunctumBridge.defaultFileName} to clipboard',
                                          ),
                                        ),
                                      );
                                    },
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size(48, 48),
                                    ),
                                    icon: const Icon(Icons.ios_share_outlined),
                                    label: const Text('Export Handoff'),
                                  ),
                                  OutlinedButton.icon(
                                    key: const Key(
                                      'import_punctum_snapshot_button',
                                    ),
                                    onPressed: _showImportPunctumDialog,
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size(48, 48),
                                    ),
                                    icon: const Icon(Icons.download_outlined),
                                    label: const Text('Import Snapshot'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    const SizedBox(height: OhSpacing.md),

                    // Locked Folder quick entry
                    Card(
                      child: ListTile(
                        key: const Key('search_open_locked_folder'),
                        leading: const Icon(Icons.lock_outline),
                        title: const Text('Locked'),
                        subtitle: Text(
                          !state.lockedFolderConfigured
                              ? 'Set PIN'
                              : '${state.lockedFolderCount} items',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const LockedFolderScreen(),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: OhSpacing.md),

                    // Integrity check card
                    Card(
                      child: Padding(
                        padding: OhSpacing.insetSm,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Integrity',
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: OhSpacing.xs),
                            Text(
                              'Duplicates: ${state.duplicateGroups.length}'
                              '${state.lastIntegrityAudit == null ? '' : ' | ${state.lastIntegrityAudit!.verifiedCount}/${state.lastIntegrityAudit!.totalScanned} ok'}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: state.lastIntegrityAudit != null &&
                                        !state.lastIntegrityAudit!.isHealthy
                                    ? roles.urgency
                                    : null,
                              ),
                            ),
                            const SizedBox(height: OhSpacing.sm),
                            FilledButton.icon(
                              key: const Key('run_integrity_audit_button'),
                              onPressed: () async {
                                final report =
                                    await notifier.runIntegrityAudit();
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Integrity sweep complete: ${report.verifiedCount} ok, '
                                      '${report.corruptedIds.length} corrupted, '
                                      '${report.missingFileIds.length} missing',
                                    ),
                                  ),
                                );
                              },
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.verified_outlined),
                              label: const Text('Verify files'),
                            ),
                          ],
                        ),
                      ),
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
