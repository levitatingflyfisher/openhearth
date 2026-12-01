import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';
import 'photo_detail_screen.dart';

/// Dedicated Out-of-Sight Archived shelf.
///
/// Archived photos stay intact in-place on local or NAS storage (never deleted
/// and never re-encrypted), while staying out of the main Library grid, default
/// Search results, Smart Burst Stacks, and "On This Day" Throwbacks.
class ArchivedScreen extends ConsumerStatefulWidget {
  const ArchivedScreen({super.key});

  @override
  ConsumerState<ArchivedScreen> createState() => _ArchivedScreenState();
}

class _ArchivedScreenState extends ConsumerState<ArchivedScreen> {
  final OhUndoController _undoController = OhUndoController();

  @override
  void dispose() {
    _undoController.dispose();
    super.dispose();
  }

  Future<void> _restoreAsset(String assetId, String title) async {
    await ref.read(lucidaProvider.notifier).unarchiveAsset(assetId);
    if (!mounted) return;
    _undoController.show(
      message: 'Restored "$title" to Library',
      onUndo: () => ref.read(lucidaProvider.notifier).archiveAsset(assetId),
    );
  }

  Future<void> _restoreAll(List<String> ids) async {
    if (ids.isEmpty) return;
    await ref.read(lucidaProvider.notifier).unarchiveAssets(ids);
    if (!mounted) return;
    _undoController.show(
      message: 'Restored ${ids.length} '
          '${ids.length == 1 ? 'photo' : 'photos'} to Library',
      onUndo: () async {
        for (final id in ids) {
          await ref.read(lucidaProvider.notifier).archiveAsset(id);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final archived = state.archivedAssets;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Archived (Out of Sight)'),
        actions: [
          if (archived.isNotEmpty)
            OhBarActions(
              children: [
                OhBarAction(
                  key: const Key('archived_restore_all_button'),
                  icon: Icons.unarchive_outlined,
                  label: 'Restore All',
                  onPressed: () =>
                      _restoreAll(archived.map((a) => a.id).toList()),
                ),
              ],
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: OhPage(
              child: ListView(
                key: const Key('archived_list_view'),
                padding: const EdgeInsets.only(
                  top: OhSpacing.sm,
                  bottom: OhSpacing.xl,
                ),
                children: [
                  Card(
                    child: Padding(
                      padding: OhSpacing.insetMd,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Non-Destructive Clutter Shelf',
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: OhSpacing.xs),
                          Text(
                            'Archived photos stay intact in-place on your device. '
                            'They stay hidden from the main Library grid, default '
                            'Search, Smart Burst Stacks, and Memories until you '
                            'restore them.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  if (archived.isEmpty)
                    Card(
                      child: Padding(
                        padding: OhSpacing.insetLg,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.archive_outlined,
                              size: 48,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(height: OhSpacing.sm),
                            Text(
                              'No Archived Photos',
                              style: theme.textTheme.titleMedium,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: OhSpacing.xs),
                            Text(
                              'Move screenshots, receipts, or clutter to Archive '
                              'from Photo Detail or Library multi-select.',
                              style: theme.textTheme.bodySmall,
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    for (final asset in archived)
                      Card(
                        key: Key('archived_card_${asset.id}'),
                        margin: const EdgeInsets.only(bottom: OhSpacing.sm),
                        child: Padding(
                          padding: OhSpacing.insetMd,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              InkWell(
                                borderRadius: OhRadii.sm,
                                onTap: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) =>
                                          PhotoDetailScreen(assetId: asset.id),
                                    ),
                                  );
                                },
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SizedBox(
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
                                    const SizedBox(width: OhSpacing.sm),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            asset.displayTitle,
                                            style: theme.textTheme.titleMedium,
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '${asset.dayKey}${asset.exif.placeLabel.isNotEmpty ? ' | ${asset.exif.placeLabel}' : ''}',
                                            style: theme.textTheme.bodySmall,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: OhSpacing.sm),
                              Wrap(
                                spacing: OhSpacing.sm,
                                runSpacing: OhSpacing.sm,
                                children: [
                                  FilledButton.tonalIcon(
                                    key: Key('unarchive_${asset.id}'),
                                    onPressed: () => _restoreAsset(
                                      asset.id,
                                      asset.displayTitle,
                                    ),
                                    style: FilledButton.styleFrom(
                                      minimumSize: const Size(48, 48),
                                    ),
                                    icon: const Icon(Icons.unarchive_outlined),
                                    label: const Text('Restore to Library'),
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
          ),
          OhUndoBar(controller: _undoController),
        ],
      ),
    );
  }
}
