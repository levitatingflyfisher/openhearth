import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/locked_folder_service.dart';
import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';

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

/// Full-screen decrypted photo viewer & editor strictly inside the unlocked
/// Locked Folder.
///
/// Mirrors main Photo Detail parity (InteractiveViewer pinch-zoom, favorite,
/// pick/reject, stars, non-destructive presets/crop/rotate/caption, tags,
/// people, revision history & revert, unlock back to Library, delete with
/// Undo) with ZERO Share or external export actions.
class LockedPhotoDetailScreen extends ConsumerStatefulWidget {
  const LockedPhotoDetailScreen({super.key, required this.assetId});

  final String assetId;

  @override
  ConsumerState<LockedPhotoDetailScreen> createState() =>
      _LockedPhotoDetailScreenState();
}

class _LockedPhotoDetailScreenState
    extends ConsumerState<LockedPhotoDetailScreen> {
  final TextEditingController _captionCtrl = TextEditingController();
  final TextEditingController _tagCtrl = TextEditingController();
  final TextEditingController _personCtrl = TextEditingController();
  bool _captionSynced = false;
  Uint8List? _loadedBytes;
  bool _loadingBytes = false;

  @override
  void initState() {
    super.initState();
    _ensureBytesLoaded();
  }

  @override
  void dispose() {
    _captionCtrl.dispose();
    _tagCtrl.dispose();
    _personCtrl.dispose();
    super.dispose();
  }

  Future<void> _ensureBytesLoaded() async {
    final svc = ref.read(lucidaLockedFolderServiceProvider);
    if (!svc.isUnlocked) return;
    final cached = svc.peekDecryptedBytes(widget.assetId);
    if (cached != null) {
      _loadedBytes = cached;
      return;
    }
    setState(() => _loadingBytes = true);
    try {
      final bytes = await svc.getDecryptedBytes(widget.assetId);
      if (mounted) {
        setState(() {
          _loadedBytes = bytes;
          _loadingBytes = false;
        });
      }
    } on Object {
      if (mounted) {
        setState(() => _loadingBytes = false);
      }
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

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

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

    final LockedFolderEntry? entry = state.findLockedEntry(widget.assetId);
    if (entry == null) {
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

    final asset = entry.asset;
    final bytes = _loadedBytes ?? state.lockedDecryptedBytes[asset.id];
    if (!_captionSynced) {
      _captionCtrl.text = asset.editRecipe.quickCaption;
      _captionSynced = true;
    }

    return Scaffold(
      key: const Key('locked_photo_detail_screen'),
      appBar: AppBar(
        title: Text(asset.displayTitle),
        actions: [
          // Strict privacy boundary: Unlock & Delete ONLY. Zero Share button.
          OhBarActions(
            children: [
              OhBarAction(
                key: const Key('locked_detail_unlock_button'),
                icon: Icons.lock_open_outlined,
                label: 'Unlock',
                onPressed: () => _unlockToLibrary(asset),
              ),
              OhBarAction(
                key: const Key('locked_detail_delete_button'),
                icon: Icons.delete_outline,
                label: 'Delete',
                onPressed: () => _deleteLocked(asset),
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: ListView(
          key: const Key('locked_photo_detail_list'),
          padding: const EdgeInsets.only(
            top: OhSpacing.xs,
            bottom: OhSpacing.xl,
          ),
          children: [
            // Full-bleed pinch-zoom decrypted photo stage
            ClipRRect(
              borderRadius: OhRadii.md,
              child: Container(
                height: 360,
                color: Colors.black,
                child: _loadingBytes && bytes == null
                    ? const Center(child: CircularProgressIndicator())
                    : InteractiveViewer(
                        key: const Key('locked_photo_interactive_viewer'),
                        minScale: 1.0,
                        maxScale: 4.0,
                        child: PhotoCanvasView(
                          asset: asset,
                          imageBytes: bytes,
                          fit: BoxFit.contain,
                          compact: false,
                          applyAspectCrop: true,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: OhSpacing.sm),

            // Quick Cull, Favorite & Stars
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilterChip(
                  key: const Key('locked_detail_favorite_chip'),
                  selected: asset.isFavorite,
                  avatar: Icon(
                    asset.isFavorite ? Icons.favorite : Icons.favorite_border,
                    size: 18,
                  ),
                  label: const Text('Favorite'),
                  onSelected: (v) => _save(asset.copyWith(isFavorite: v)),
                ),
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

            // Non-Destructive Edit Tile
            Card(
              child: ExpansionTile(
                key: const Key('locked_detail_edit_tile'),
                initiallyExpanded: false,
                title: const Text('Edit'),
                subtitle: Text(
                  asset.isEdited
                      ? asset.editRecipe.filmPreset.label
                      : 'Natural',
                ),
                childrenPadding: OhSpacing.insetMd,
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
                  const SizedBox(height: OhSpacing.sm),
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
                  const SizedBox(height: OhSpacing.sm),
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
                        editRecipe: asset.editRecipe.copyWith(showDateStamp: v),
                      ),
                    ),
                  ),
                  if (asset.isEdited)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () {
                          _captionCtrl.clear();
                          _save(
                            asset.copyWith(editRecipe: const PhotoEditRecipe()),
                          );
                        },
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        child: const Text('Reset edits'),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: OhSpacing.xs),

            // Tags, People & Revisions
            Card(
              child: ExpansionTile(
                key: const Key('locked_detail_info_tile'),
                initiallyExpanded: false,
                title: const Text('Tags & Info'),
                subtitle: Text(
                  '${asset.dayKey} | Rev ${asset.revisionCount}',
                ),
                childrenPadding: OhSpacing.insetMd,
                children: [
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
                  const SizedBox(height: OhSpacing.sm),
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
                      '${asset.dayKey} | AEAD encrypted | Rev ${asset.revisionCount}',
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
                          if (!context.mounted) return;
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

            // Bottom quick action bar (Unlock / Delete, zero Share)
            Wrap(
              spacing: OhSpacing.sm,
              runSpacing: OhSpacing.sm,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => _unlockToLibrary(asset),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.lock_open_outlined),
                  label: const Text('Unlock to Photos'),
                ),
                TextButton.icon(
                  onPressed: () => _deleteLocked(asset),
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
