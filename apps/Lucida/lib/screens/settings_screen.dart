import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../models/photo_asset.dart';
import '../services/lucida_courier_service.dart';
import '../state/lucida_providers.dart';
import 'archived_screen.dart';
import 'locked_folder_screen.dart';
import 'memory_mutes_screen.dart';

/// Vault Settings, Ghost-Tier Privacy Guarantee, In-Place Folder Status,
/// Offline ML Queue Toggle, Decoupled PunctumTemporis Bridge Toggle,
/// `.ohbk` Encrypted Backup, and Recently Deleted Recovery screen.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(lucidaProvider);
    final notifier = ref.read(lucidaProvider.notifier);
    final themePref = ref.watch(lucidaThemeModeProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final ml = state.mlQueueStatus;
    final photoCount = state.assets.length;
    final folderCount = state.indexedFolders.length;
    final stackCount = state.burstStacks.where((s) => s.isMultiShot).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Vault'),
      ),
      body: OhPage(
        child: ListView(
          key: const Key('settings_list_view'),
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            // Ghost-tier privacy & in-place storage status
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.verified_user_outlined,
                          color: roles.success,
                        ),
                        const SizedBox(width: OhSpacing.sm),
                        Expanded(
                          child: Text(
                            'Private Local Photo Vault',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    Text(
                      'Offline | $photoCount ${photoCount == 1 ? 'photo' : 'photos'} | '
                      '$folderCount ${folderCount == 1 ? 'folder' : 'folders'} | '
                      '$stackCount ${stackCount == 1 ? 'stack' : 'stacks'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (state.hasSamplePhotos) ...[
                      const SizedBox(height: OhSpacing.sm),
                      FilledButton.tonalIcon(
                        key: const Key('settings_remove_examples_button'),
                        onPressed: () async {
                          final removed = await notifier.removeSamplePhotos();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Removed $removed example '
                                '${removed == 1 ? 'photo' : 'photos'}.',
                              ),
                            ),
                          );
                        },
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.delete_sweep_outlined),
                        label: Text(
                          'Remove examples (${state.samplePhotoCount})',
                        ),
                      ),
                    ],
                    if (state.indexedFolders.isNotEmpty) ...[
                      const SizedBox(height: OhSpacing.xs),
                      Wrap(
                        spacing: OhSpacing.xs,
                        runSpacing: OhSpacing.xs,
                        children: [
                          for (final folder in state.indexedFolders.take(4))
                            Chip(
                              avatar: const Icon(
                                Icons.folder_outlined,
                                size: 16,
                              ),
                              label: Text(folder),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.sm),

            // Compact Originals Mode Switcher
            Card(
              key: const Key('settings_storage_mode_card'),
              child: Padding(
                padding: OhSpacing.insetSm,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Originals',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        ChoiceChip(
                          key: const Key('settings_mode_index_in_place'),
                          selected: state.storageMode ==
                              LibraryStorageMode.indexInPlace,
                          label: const Text('Keep in place'),
                          onSelected: (_) => notifier
                              .setStorageMode(LibraryStorageMode.indexInPlace),
                        ),
                        ChoiceChip(
                          key: const Key('settings_mode_managed_versioned'),
                          selected: state.storageMode ==
                              LibraryStorageMode.managedVersioned,
                          label: const Text('Organize copies'),
                          onSelected: (_) => notifier.setStorageMode(
                            LibraryStorageMode.managedVersioned,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      state.storageMode.description,
                      key: const Key('settings_active_mode_badge'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.sm),

            // On-device face & text search indexing
            Card(
              child: Padding(
                padding: OhSpacing.insetSm,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      key: const Key('offline_ml_toggle'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('On-device face & text search'),
                      subtitle: Text(
                        '${ml.indexedCount} indexed | ${ml.pendingCount} pending',
                      ),
                      value: state.localMlEnabled,
                      onChanged: notifier.setLocalMlEnabled,
                    ),
                    OutlinedButton.icon(
                      key: const Key('run_ml_index_pass_button'),
                      onPressed: () async {
                        final count = await notifier.runLocalMlPass();
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              count == 0
                                  ? 'All photos indexed.'
                                  : 'Indexed $count ${count == 1 ? 'photo' : 'photos'}.',
                            ),
                          ),
                        );
                      },
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.memory_outlined),
                      label: const Text('Index now'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.sm),

            // Decoupled Punctum Temporis day link toggle
            Card(
              child: Padding(
                padding: OhSpacing.insetSm,
                child: SwitchListTile(
                  key: const Key('punctum_bridge_toggle'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Punctum Temporis Day Link'),
                  subtitle: Text('${state.importedPunctumDays.length} linked days'),
                  value: state.punctumBridgeEnabled,
                  onChanged: notifier.setPunctumBridgeEnabled,
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.sm),

            // Privacy Controls
            Card(
              child: Column(
                children: [
                  SwitchListTile(
                    key: const Key('settings_thumbnail_preview_blur_toggle'),
                    secondary: Icon(
                      state.blurPreviewThumbnails
                          ? Icons.blur_on_outlined
                          : Icons.hd_outlined,
                    ),
                    title: const Text('Blurred preview thumbnails'),
                    subtitle: Text(
                      state.blurPreviewThumbnails
                          ? 'Blurred previews in photo & video grids until opened'
                          : 'Sharp key frames in photo & video grids',
                    ),
                    value: state.blurPreviewThumbnails,
                    onChanged: (blur) => notifier.setThumbnailPreviewMode(
                      blur
                          ? ThumbnailPreviewMode.blurredPreviews
                          : ThumbnailPreviewMode.sharpKeyFrames,
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('settings_open_archived'),
                    leading: const Icon(Icons.archive_outlined),
                    title: const Text('Archived'),
                    subtitle: Text('${state.archivedAssets.length}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const ArchivedScreen(),
                        ),
                      );
                    },
                  ),
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('settings_open_memory_mutes'),
                    leading: const Icon(Icons.notifications_off_outlined),
                    title: const Text('Memory Mutes'),
                    subtitle: Text('${state.memoryMutes.totalRuleCount} rules'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const MemoryMutesScreen(),
                        ),
                      );
                    },
                  ),
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('settings_open_locked_folder'),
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
                ],
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Appearance selector
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: OhSpacing.sm,
                vertical: OhSpacing.xs,
              ),
              child: Text('Appearance', style: theme.textTheme.titleSmall),
            ),
            Wrap(
              spacing: OhSpacing.sm,
              runSpacing: OhSpacing.sm,
              children: [
                for (final pref in OhThemeModePreference.values)
                  ChoiceChip(
                    selected: themePref == pref,
                    avatar: Icon(pref.icon, size: 18),
                    label: Text(pref.label),
                    onSelected: (_) => ref
                        .read(lucidaThemeModeProvider.notifier)
                        .setPreference(pref),
                  ),
              ],
            ),
            const SizedBox(height: OhSpacing.md),

            // Offline OpenHearth Courier album handoff & EXIF policy summary
            Card(
              key: const Key('settings_courier_card'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const ListTile(
                    leading: Icon(Icons.enhanced_encryption_outlined),
                    title: Text('OpenHearth Courier'),
                    subtitle: Text(
                      'Offline E2EE album handoff with zero network permissions.',
                    ),
                  ),
                  const Divider(height: 1),
                  const ListTile(
                    leading: Icon(Icons.photo_camera_outlined),
                    title: Text('1-Tap EXIF defaults'),
                    subtitle: Text(
                      'Family Courier sync keeps Date & GPS. External shares strip GPS & EXIF.',
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('settings_create_courier_album_link'),
                    leading: const Icon(Icons.key_outlined),
                    title: const Text('Create read-only album capability'),
                    subtitle: const Text(
                      'Copies an isolated frame key for offline Quick Share or AirDrop.',
                    ),
                    trailing: const Icon(Icons.copy_outlined),
                    onTap: () async {
                      final cap = await LucidaCourierService
                          .createReadOnlyAlbumCapability(
                        albumId: 'lucida-family-frame',
                        label: 'Family Frame',
                      );
                      await Clipboard.setData(
                        ClipboardData(text: cap.toCapabilityFragment()),
                      );
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Copied encrypted album capability link.'),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Shared OpenHearth encrypted backup section (sanctuary_backup_ui)
            const BackupSettingsSection(
              title: 'Encrypted Catalog & Edits Backup (.ohbk)',
            ),

            // Recently deleted recovery section
            if (state.deletedAssets.isNotEmpty) ...[
              const Divider(),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: OhSpacing.md,
                  vertical: OhSpacing.sm,
                ),
                child: Text(
                  'Recently Removed (${state.deletedAssets.length})',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              for (final deleted in state.deletedAssets)
                Card(
                  margin: const EdgeInsets.only(bottom: OhSpacing.sm),
                  child: Padding(
                    padding: OhSpacing.insetMd,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          deleted.displayTitle,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: OhSpacing.xs),
                        Text(
                          '${deleted.dayKey} | ${deleted.sourcePath}',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: OhSpacing.sm),
                        Wrap(
                          spacing: OhSpacing.sm,
                          runSpacing: OhSpacing.sm,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () =>
                                  notifier.restoreAssets([deleted.id]),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.restore),
                              label: const Text('Restore'),
                            ),
                            TextButton.icon(
                              onPressed: () async {
                                final confirmed = await showOhConfirm(
                                  context,
                                  title:
                                      'Remove "${deleted.displayTitle}" from index?',
                                  message:
                                      'This forgets its Lucida ratings and edits. Your original file on disk stays untouched.',
                                  confirmLabel: 'Forget Index Entry',
                                  destructive: true,
                                );
                                if (confirmed) {
                                  await notifier
                                      .purgeAssetFromIndex(deleted.id);
                                }
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: roles.urgency,
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.delete_forever_outlined),
                              label: const Text('Forget'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
