import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/photo_asset.dart';
import '../services/dam_service.dart';
import '../services/punctum_bridge.dart';
import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';
import 'locked_folder_screen.dart';

/// Full-screen Photo Viewer, Non-Destructive Film LUT / Crop Editor, Corporate
/// DAM Inspector, Decoupled PunctumTemporis Day-Key Bridge, and 1-Tap EXIF-
/// Stripped Privacy Share Guard.
class PhotoDetailScreen extends ConsumerStatefulWidget {
  const PhotoDetailScreen({super.key, required this.assetId});

  final String assetId;

  @override
  ConsumerState<PhotoDetailScreen> createState() => _PhotoDetailScreenState();
}

class _PhotoDetailScreenState extends ConsumerState<PhotoDetailScreen> {
  final TextEditingController _quickCaptionCtrl = TextEditingController();
  final TextEditingController _tagInputCtrl = TextEditingController();
  final TextEditingController _personInputCtrl = TextEditingController();
  bool _captionSynced = false;
  bool _stripExifOnShare = true;

  @override
  void dispose() {
    _quickCaptionCtrl.dispose();
    _tagInputCtrl.dispose();
    _personInputCtrl.dispose();
    super.dispose();
  }

  Future<void> _update(PhotoAsset updated) async {
    await ref.read(lucidaProvider.notifier).updateAsset(updated);
  }

  Future<void> _handlePrivacyShare(PhotoAsset asset) async {
    final prep = DamService.prepareForShare(
      asset,
      stripExifAndGps: _stripExifOnShare,
    );

    if (prep.requiresClearanceConfirmation) {
      final confirmed = await showOhConfirm(
        context,
        title: 'Share Private photo "${asset.displayTitle}"?',
        message: prep.clearanceWarning,
        confirmLabel: 'Share Private Photo',
        destructive: true,
      );
      if (!confirmed || !mounted) return;
    }

    if (!mounted) return;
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
                  'Privacy Share Package Ready',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: OhSpacing.xs),
                Text(
                  'Clearance: ${asset.clearance.label} | '
                  'Film LUT: ${prep.appliedFilmPreset.label}',
                  style: Theme.of(ctx).textTheme.bodyMedium,
                ),
                const SizedBox(height: OhSpacing.sm),
                Text(
                  prep.stripExifAndGps
                      ? 'EXIF & GPS Stripped: '
                          '${prep.strippedFields.isEmpty ? 'Clean copy (no sensitive EXIF present)' : prep.strippedFields.join(', ')}'
                      : 'Original EXIF & GPS preserved for trusted recipient.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: OhSpacing.md),
                FilledButton.icon(
                  key: const Key('confirm_share_package_button'),
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          prep.stripExifAndGps
                              ? 'Prepared EXIF-stripped share copy of "${asset.displayTitle}"'
                              : 'Prepared share copy of "${asset.displayTitle}"',
                        ),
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
                  'PunctumTemporis Day Handoff (${asset.dayKey})',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: OhSpacing.xs),
                Text(
                  'Open decoupled JSON contract (${PunctumBridge.defaultFileName}). '
                  'GPS is stripped by default.',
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
                      const SnackBar(
                        content: Text('Copied PunctumTemporis handoff JSON'),
                      ),
                    );
                  },
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('Copy Handoff JSON'),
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
        title: const Text('XMP Sidecar Preview'),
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
      title: 'Move "${asset.displayTitle}" to Locked Folder?',
      message:
          'This photo and its metadata will be encrypted locally with '
          'ChaCha20-Poly1305 AEAD and hidden from Library, Search, Smart '
          'Albums, People, Places, Memories, and PunctumTemporis.',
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

  Future<void> _removePhoto(PhotoAsset asset) async {
    await ref.read(lucidaProvider.notifier).softDeleteAsset(asset.id);
    if (!mounted) return;
    Navigator.of(context).pop(asset);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final asset = state.findOpenAsset(widget.assetId);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    if (asset == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Photo Detail')),
        body: OhErrorState(
          title: 'This photo is no longer in the active library',
          message: 'It may have been removed or restored from another backup.',
          retryLabel: 'Back to Library',
          onRetry: () => Navigator.of(context).pop(),
        ),
      );
    }

    if (!_captionSynced) {
      _quickCaptionCtrl.text = asset.editRecipe.quickCaption;
      _captionSynced = true;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(asset.displayTitle),
        actions: [
          OhBarActions(
            children: [
              OhBarAction(
                key: const Key('detail_share_bar_button'),
                icon: Icons.ios_share_outlined,
                label: 'Share',
                onPressed: () => _handlePrivacyShare(asset),
              ),
              OhBarAction(
                key: const Key('detail_bar_delete_button'),
                icon: Icons.delete_outline,
                label: 'Delete',
                onPressed: () => _removePhoto(asset),
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: ListView(
          key: const Key('photo_detail_list'),
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            // Live Non-Destructive Photo Canvas
            ClipRRect(
              borderRadius: OhRadii.md,
              child: SizedBox(
                height: 240,
                child: PhotoCanvasView(
                  asset: asset,
                  compact: false,
                  applyAspectCrop: true,
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // One-Handed Quick Culling Strip (centre-low reach)
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Quick Cull & Rate', style: theme.textTheme.titleSmall),
                    const SizedBox(height: OhSpacing.sm),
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
                            asset.isFavorite
                                ? Icons.favorite
                                : Icons.favorite_border,
                            size: 18,
                          ),
                          label: const Text('Favorite'),
                          onSelected: (v) =>
                              _update(asset.copyWith(isFavorite: v)),
                        ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    // 1..5 Star rating buttons (48x48dp hit targets)
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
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
                              asset.copyWith(
                                rating: asset.rating == star ? 0 : star,
                              ),
                            ),
                            icon: Icon(
                              star <= asset.rating
                                  ? Icons.star
                                  : Icons.star_border,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.sm),

            // Non-Destructive Film Presets, Crop, Exposure & Snapchat Overlay
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Non-Destructive Film & Edit',
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                        if (asset.isEdited)
                          TextButton(
                            key: const Key('reset_edit_button'),
                            onPressed: () {
                              _quickCaptionCtrl.clear();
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
                    const SizedBox(height: OhSpacing.xs),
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
                    const SizedBox(height: OhSpacing.sm),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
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
                    const SizedBox(height: OhSpacing.sm),
                    Text(
                      'Exposure (${asset.editRecipe.exposure.toStringAsFixed(2)})',
                      style: theme.textTheme.bodySmall,
                    ),
                    Slider(
                      value: asset.editRecipe.exposure.clamp(-1.0, 1.0),
                      min: -1.0,
                      max: 1.0,
                      onChanged: (v) => _update(
                        asset.copyWith(
                          editRecipe: asset.editRecipe.copyWith(exposure: v),
                        ),
                      ),
                    ),
                    Text(
                      'Warmth (${asset.editRecipe.warmth.toStringAsFixed(2)})',
                      style: theme.textTheme.bodySmall,
                    ),
                    Slider(
                      value: asset.editRecipe.warmth.clamp(-1.0, 1.0),
                      min: -1.0,
                      max: 1.0,
                      onChanged: (v) => _update(
                        asset.copyWith(
                          editRecipe: asset.editRecipe.copyWith(warmth: v),
                        ),
                      ),
                    ),
                    Text(
                      'Contrast (${asset.editRecipe.contrast.toStringAsFixed(2)})',
                      style: theme.textTheme.bodySmall,
                    ),
                    Slider(
                      value: asset.editRecipe.contrast.clamp(-1.0, 1.0),
                      min: -1.0,
                      max: 1.0,
                      onChanged: (v) => _update(
                        asset.copyWith(
                          editRecipe: asset.editRecipe.copyWith(contrast: v),
                        ),
                      ),
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    TextField(
                      key: const Key('quick_caption_field'),
                      controller: _quickCaptionCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Quick Caption Overlay',
                        hintText: 'Add a short overlay line...',
                      ),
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
                      title: const Text('Film Date Stamp Overlay'),
                      subtitle: Text('Shows ${asset.dayKey} on photo corner'),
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
            const SizedBox(height: OhSpacing.sm),

            // Decoupled PunctumTemporis Day Highlight Bridge Card
            if (state.punctumBridgeEnabled)
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'PunctumTemporis Day Handoff (${asset.dayKey})',
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      SwitchListTile(
                        key: const Key('punctum_highlight_switch'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text("Pick as Day's Highlight"),
                        subtitle: const Text(
                          'Marks this photo for open YYYY-MM-DD JSON handoff.',
                        ),
                        value: asset.punctumHighlight,
                        onChanged: (v) => _update(
                          asset.copyWith(punctumHighlight: v),
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const Key('export_punctum_handoff_button'),
                        onPressed: () => _showPunctumHandoffSheet(asset),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.today_outlined),
                        label: const Text('Send to PunctumTemporis (Day Key)'),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: OhSpacing.sm),

            // Expandable Corporate DAM Metadata, Rights & EXIF Inspector
            Card(
              child: ExpansionTile(
                key: const Key('dam_inspector_tile'),
                initiallyExpanded: true,
                title: const Text('DAM Rights, Tags & EXIF Inspector'),
                subtitle: Text(
                  '${asset.clearance.label} | ${asset.exif.cameraSummary}',
                ),
                childrenPadding: OhSpacing.insetMd,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Rights & Family Clearance',
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.xs),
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
                  const SizedBox(height: OhSpacing.md),

                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Color Label',
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      for (final label in ColorLabel.values)
                        ChoiceChip(
                          selected: asset.colorLabel == label,
                          label: Text(label.label),
                          onSelected: (_) =>
                              _update(asset.copyWith(colorLabel: label)),
                        ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.md),

                  // Hierarchical Tags
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Hierarchical Tags',
                      style: theme.textTheme.labelLarge,
                    ),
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
                  const SizedBox(height: OhSpacing.xs),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _tagInputCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Add tag (e.g. events/birthday)',
                          ),
                        ),
                      ),
                      const SizedBox(width: OhSpacing.xs),
                      OutlinedButton(
                        onPressed: () {
                          final next = _tagInputCtrl.text.trim();
                          if (next.isEmpty) return;
                          _tagInputCtrl.clear();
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
                  const SizedBox(height: OhSpacing.md),

                  // People
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'People & Pets',
                      style: theme.textTheme.labelLarge,
                    ),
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
                  const SizedBox(height: OhSpacing.xs),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _personInputCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Tag person or pet',
                          ),
                        ),
                      ),
                      const SizedBox(width: OhSpacing.xs),
                      OutlinedButton(
                        onPressed: () {
                          final next = _personInputCtrl.text.trim();
                          if (next.isEmpty) return;
                          _personInputCtrl.clear();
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
                  const SizedBox(height: OhSpacing.md),

                  // Technical EXIF, Storage Mode, Revisions & SHA-256 Checksum
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Storage Mode: ${asset.storageMode.shortBadge}\n'
                      'Revisions Recorded: ${asset.revisionCount}\n'
                      'Path: ${asset.sourcePath}\n'
                      'Camera: ${asset.exif.cameraSummary}\n'
                      'Lens: ${asset.exif.lensModel.isEmpty ? 'N/A' : asset.exif.lensModel}\n'
                      'Exposure: ${asset.exif.exposureSummary}\n'
                      'Place: ${asset.exif.placeLabel.isEmpty ? 'No place label' : asset.exif.placeLabel}\n'
                      'Dimensions: ${asset.exif.width}x${asset.exif.height} (${asset.exif.colorProfile})\n'
                      'SHA-256: ${asset.sha256Hex.length >= 16 ? '${asset.sha256Hex.substring(0, 16)}...' : asset.sha256Hex}\n'
                      'Integrity: ${asset.bitRotDetected ? 'BIT-ROT WARNING' : 'Checksum verified'}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      OutlinedButton.icon(
                        key: const Key('view_xmp_sidecar_button'),
                        onPressed: () => _showXmpSidecarDialog(asset),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.code_outlined),
                        label: const Text('Preview XMP Sidecar'),
                      ),
                      if (asset.revisionCount > 1)
                        OutlinedButton.icon(
                          key: const Key('revert_to_original_button'),
                          onPressed: () async {
                            final reverted = await ref
                                .read(lucidaProvider.notifier)
                                .revertAssetToRevision(asset.id, 1);
                            _quickCaptionCtrl.text =
                                reverted.editRecipe.quickCaption;
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Reverted metadata and edits to original revision 1.',
                                ),
                              ),
                            );
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.history_outlined),
                          label: const Text('Revert to Original'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Privacy & Calm Memory Controls (3 cleanly separated tiers)
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Privacy & Calm Memory',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    SwitchListTile(
                      key: const Key('detail_mute_memories_switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text("Don't feature in Memories"),
                      subtitle: const Text(
                        'Keeps this photo in Library & Search, but excludes it from Throwbacks.',
                      ),
                      value: state.memoryMutes.isAssetDirectlyMuted(asset.id),
                      onChanged: (v) => ref
                          .read(lucidaProvider.notifier)
                          .setAssetMutedInMemories(asset.id, v),
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Wrap(
                      spacing: OhSpacing.sm,
                      runSpacing: OhSpacing.sm,
                      children: [
                        if (asset.isArchived)
                          FilledButton.tonalIcon(
                            key: const Key('detail_unarchive_button'),
                            onPressed: () async {
                              await ref
                                  .read(lucidaProvider.notifier)
                                  .unarchiveAsset(asset.id);
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Restored "${asset.displayTitle}" to Library.',
                                  ),
                                ),
                              );
                            },
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.unarchive_outlined),
                            label: const Text('Restore to Library'),
                          )
                        else
                          OutlinedButton.icon(
                            key: const Key('detail_archive_button'),
                            onPressed: () async {
                              await ref
                                  .read(lucidaProvider.notifier)
                                  .archiveAsset(asset.id);
                              if (!context.mounted) return;
                              Navigator.of(context).pop();
                            },
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.archive_outlined),
                            label: const Text('Move to Archive (Out of Sight)'),
                          ),
                        OutlinedButton.icon(
                          key: const Key('detail_lock_button'),
                          onPressed: () => _moveToLockedFolder(asset),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.lock_outline),
                          label: const Text('Move to Locked Folder'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // 1-Tap EXIF-Strip Privacy Share & Delete Actions
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SwitchListTile(
                      key: const Key('strip_exif_share_switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Strip EXIF & GPS on Share'),
                      subtitle: const Text(
                        'Removes location coordinates and camera telemetry.',
                      ),
                      value: _stripExifOnShare,
                      onChanged: (v) => setState(() => _stripExifOnShare = v),
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Wrap(
                      spacing: OhSpacing.sm,
                      runSpacing: OhSpacing.sm,
                      children: [
                        FilledButton.icon(
                          key: const Key('privacy_share_button'),
                          onPressed: () => _handlePrivacyShare(asset),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.shield_outlined),
                          label: Text(
                            _stripExifOnShare
                                ? 'Share (EXIF Stripped)'
                                : 'Share with EXIF',
                          ),
                        ),
                        TextButton.icon(
                          key: const Key('detail_delete_button'),
                          onPressed: () => _removePhoto(asset),
                          style: TextButton.styleFrom(
                            foregroundColor: roles.urgency,
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('Remove from Library'),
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
