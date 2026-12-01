import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';
import 'photo_detail_screen.dart';

/// Focused Search screen: query field, quick filters, matching photos,
/// Smart Albums, People, and Places.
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
                decoration: const InputDecoration(labelText: 'Filter rule'),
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
            child: const Text('Save'),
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

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final notifier = ref.read(lucidaProvider.notifier);
    final theme = Theme.of(context);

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
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: const Text('4★+'),
                            onPressed: () => _applyQuery('rating >= 4'),
                          ),
                          const SizedBox(width: OhSpacing.xs),
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: const Text('Grandparents OK'),
                            onPressed: () =>
                                _applyQuery('clearance == grandparentsOk'),
                          ),
                          const SizedBox(width: OhSpacing.xs),
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: const Text('Picks'),
                            onPressed: () => _applyQuery('flag == pick'),
                          ),
                          const SizedBox(width: OhSpacing.xs),
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: const Text('Family'),
                            onPressed: () => _applyQuery('tag:family'),
                          ),
                          const SizedBox(width: OhSpacing.xs),
                          FilterChip(
                            key: const Key('search_include_archived_chip'),
                            visualDensity: VisualDensity.compact,
                            selected: state.includeArchivedInSearch,
                            avatar: const Icon(Icons.archive_outlined, size: 16),
                            label: const Text('Archived'),
                            onSelected: notifier.setIncludeArchivedInSearch,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OhSpacing.md),
                  ],
                ),
              ),
            ),

            if (state.searchQuery.trim().isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: OhSpacing.xs),
                  child: Text(
                    'Results (${state.searchHits.length})',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ),
              if (state.searchHits.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: OhSpacing.md),
                    child: Text(
                      'No matching photos',
                      style: theme.textTheme.bodyMedium,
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
                        return Column(
                          children: [
                            ListTile(
                              key: Key('search_hit_${hit.asset.id}'),
                              contentPadding: EdgeInsets.zero,
                              leading: SizedBox(
                                width: 52,
                                height: 52,
                                child: ClipRRect(
                                  borderRadius: OhRadii.sm,
                                  child: PhotoCanvasView(
                                    asset: hit.asset,
                                    compact: true,
                                    blurPreview: state.blurPreviewThumbnails,
                                  ),
                                ),
                              ),
                              title: Text(
                                hit.asset.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                hit.asset.rating > 0
                                    ? '${hit.asset.dayKey} | ${hit.asset.rating}★'
                                    : hit.asset.dayKey,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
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
                            const Divider(height: 1),
                          ],
                        );
                      },
                      childCount: state.searchHits.length,
                    ),
                  ),
                ),
            ],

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
                          return Column(
                            children: [
                              ListTile(
                                key: Key('smart_album_${album.id}'),
                                contentPadding: EdgeInsets.zero,
                                title: Text(album.name),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '$count',
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    const SizedBox(width: 4),
                                    if (album.isBuiltIn)
                                      const Icon(Icons.chevron_right)
                                    else
                                      IconButton(
                                        tooltip: 'Delete smart album',
                                        constraints: const BoxConstraints(
                                          minWidth: 48,
                                          minHeight: 48,
                                        ),
                                        onPressed: () => notifier
                                            .deleteSmartAlbum(album.id),
                                        icon: const Icon(Icons.delete_outline),
                                      ),
                                  ],
                                ),
                                onTap: () => _applyQuery(album.queryExpression),
                              ),
                              const Divider(height: 1),
                            ],
                          );
                        },
                      ),
                    ],
                    if (state.peopleClusters.isNotEmpty) ...[
                      const SizedBox(height: OhSpacing.md),
                      Text('People', style: theme.textTheme.titleMedium),
                      const SizedBox(height: OhSpacing.xs),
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
                    ],
                    if (state.placeClusters.isNotEmpty) ...[
                      const SizedBox(height: OhSpacing.md),
                      Text('Places', style: theme.textTheme.titleMedium),
                      const SizedBox(height: OhSpacing.xs),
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
                    ],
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
