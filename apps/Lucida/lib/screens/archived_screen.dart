import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';
import 'photo_detail_screen.dart';

/// Dedicated Archived shelf (out of main Photos grid, intact on disk).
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
        title: const Text('Archived'),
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
              child: archived.isEmpty
                  ? Center(
                      key: const Key('archived_list_view'),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.archive_outlined,
                            size: 44,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(height: OhSpacing.sm),
                          Text(
                            'No Archived Photos',
                            style: theme.textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      key: const Key('archived_list_view'),
                      padding: const EdgeInsets.only(
                        top: OhSpacing.xs,
                        bottom: OhSpacing.xl,
                      ),
                      itemCount: archived.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (ctx, index) {
                        final asset = archived[index];
                        return ListTile(
                          key: Key('archived_card_${asset.id}'),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: OhSpacing.xs,
                          ),
                          leading: SizedBox(
                            width: 52,
                            height: 52,
                            child: ClipRRect(
                              borderRadius: OhRadii.sm,
                              child: PhotoCanvasView(
                                asset: asset,
                                compact: true,
                                blurPreview: state.blurPreviewThumbnails,
                              ),
                            ),
                          ),
                          title: Text(
                            asset.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            asset.dayKey,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: TextButton(
                            key: Key('unarchive_${asset.id}'),
                            onPressed: () =>
                                _restoreAsset(asset.id, asset.displayTitle),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            child: const Text('Restore'),
                          ),
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    PhotoDetailScreen(assetId: asset.id),
                              ),
                            );
                          },
                        );
                      },
                    ),
            ),
          ),
          OhUndoBar(controller: _undoController),
        ],
      ),
    );
  }
}
