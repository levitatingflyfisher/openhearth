import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../models/photo_asset.dart';
import '../services/lucida_courier_service.dart';
import '../services/punctum_bridge.dart';
import '../state/lucida_providers.dart';
import 'archived_screen.dart';
import 'locked_folder_screen.dart';
import 'memory_mutes_screen.dart';

/// App Settings & Library Utilities: Originals mode, Blurred previews,
/// Archived shelf, Memory Mutes, On-device search indexing, File integrity,
/// Punctum Temporis handoff, Courier album key, Appearance, `.ohbk` Backup,
/// and Recently Removed recovery.
///
/// Strictly separated from the Private Vault tab.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _showImportPunctumDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import Punctum Days'),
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
            child: const Text('Import'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      try {
        final days = await ref
            .read(lucidaProvider.notifier)
            .importPunctumSnapshotJson(ctrl.text.trim());
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Linked ${days.length} ${days.length == 1 ? 'day' : 'days'}',
            ),
          ),
        );
      } on Object catch (e) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ohFriendlyErrorMessage(e))),
        );
      }
    }
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(lucidaProvider);
    final notifier = ref.read(lucidaProvider.notifier);
    final themePref = ref.watch(lucidaThemeModeProvider);
    final videoVolumePref = ref.watch(lucidaVideoVolumeProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final ml = state.mlQueueStatus;
    final coverage = notifier.currentMonthPunctumCoverage();

    return Scaffold(
      key: const Key('settings_screen'),
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: OhPage(
        child: ListView(
          key: const Key('settings_list_view'),
          padding: const EdgeInsets.only(
            top: OhSpacing.xs,
            bottom: OhSpacing.xl,
          ),
          children: [
            _SectionHeader(label: 'Library'),
            Padding(
              padding: const EdgeInsets.only(bottom: OhSpacing.sm),
              child: SegmentedButton<LibraryStorageMode>(
                key: const Key('settings_storage_mode_card'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment<LibraryStorageMode>(
                    value: LibraryStorageMode.indexInPlace,
                    label: Text(
                      'Keep in place',
                      key: Key('settings_mode_index_in_place'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment<LibraryStorageMode>(
                    value: LibraryStorageMode.managedVersioned,
                    label: Text(
                      'Organize copies',
                      key: Key('settings_mode_managed_versioned'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {state.storageMode},
                onSelectionChanged: (selection) {
                  if (selection.isNotEmpty) {
                    notifier.setStorageMode(selection.first);
                  }
                },
              ),
            ),
            const Divider(height: 1),
            SwitchListTile(
              key: const Key('settings_thumbnail_preview_blur_toggle'),
              contentPadding: EdgeInsets.zero,
              secondary: Icon(
                state.blurPreviewThumbnails
                    ? Icons.blur_on_outlined
                    : Icons.hd_outlined,
              ),
              title: const Text('Blurred previews'),
              value: state.blurPreviewThumbnails,
              onChanged: (blur) => notifier.setThumbnailPreviewMode(
                blur
                    ? ThumbnailPreviewMode.blurredPreviews
                    : ThumbnailPreviewMode.sharpKeyFrames,
              ),
            ),
            const Divider(height: 1),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                videoVolumePref.initialMuted
                    ? Icons.volume_off_outlined
                    : Icons.volume_up_outlined,
              ),
              title: const Text('Video sound'),
              subtitle: Text(
                videoVolumePref.summaryLabel,
                key: const Key('settings_video_volume_summary'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: OhSpacing.sm),
              child: SegmentedButton<VideoVolumeMode>(
                key: const Key('settings_video_volume_mode'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment<VideoVolumeMode>(
                    value: VideoVolumeMode.rememberLast,
                    label: Text(
                      'Remember',
                      key: Key('settings_video_volume_remember'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment<VideoVolumeMode>(
                    value: VideoVolumeMode.alwaysMuted,
                    label: Text(
                      'Muted',
                      key: Key('settings_video_volume_muted'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment<VideoVolumeMode>(
                    value: VideoVolumeMode.alwaysOn,
                    label: Text(
                      'Sound on',
                      key: Key('settings_video_volume_on'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {videoVolumePref.mode},
                onSelectionChanged: (selection) {
                  if (selection.isNotEmpty) {
                    ref
                        .read(lucidaVideoVolumeProvider.notifier)
                        .setMode(selection.first);
                  }
                },
              ),
            ),
            const Divider(height: 1),
            ListTile(
              key: const Key('settings_open_archived'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.archive_outlined),
              title: const Text('Archived'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${state.archivedAssets.length}',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right),
                ],
              ),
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
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.notifications_off_outlined),
              title: const Text('Memory Mutes'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${state.memoryMutes.totalRuleCount}',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right),
                ],
              ),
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
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.lock_outline),
              title: const Text('Private Vault'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const LockedFolderScreen(),
                  ),
                );
              },
            ),
            if (state.hasSamplePhotos) ...[
              const Divider(height: 1),
              ListTile(
                key: const Key('settings_remove_examples_button'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.delete_sweep_outlined),
                title: Text('Remove examples (${state.samplePhotoCount})'),
                onTap: () async {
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
              ),
            ],

            const SizedBox(height: OhSpacing.md),
            _SectionHeader(label: 'Tools'),
            SwitchListTile(
              key: const Key('offline_ml_toggle'),
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.memory_outlined),
              title: const Text('On-device search'),
              subtitle: Text('${ml.indexedCount} indexed'),
              value: state.localMlEnabled,
              onChanged: notifier.setLocalMlEnabled,
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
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
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Index now'),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.verified_outlined),
              title: const Text('File integrity'),
              subtitle: Text(
                state.lastIntegrityAudit == null
                    ? '${state.duplicateGroups.length} duplicates'
                    : '${state.lastIntegrityAudit!.verifiedCount}/${state.lastIntegrityAudit!.totalScanned} verified',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: state.lastIntegrityAudit != null &&
                          !state.lastIntegrityAudit!.isHealthy
                      ? roles.urgency
                      : null,
                ),
              ),
              trailing: TextButton(
                key: const Key('run_integrity_audit_button'),
                onPressed: () async {
                  final report = await notifier.runIntegrityAudit();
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
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                child: const Text('Verify'),
              ),
            ),
            const Divider(height: 1),
            SwitchListTile(
              key: const Key('punctum_bridge_toggle'),
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.today_outlined),
              title: const Text('Punctum Temporis'),
              subtitle: Text(
                '${coverage.coveredDayKeys.length}/${coverage.totalDays} days',
              ),
              value: state.punctumBridgeEnabled,
              onChanged: notifier.setPunctumBridgeEnabled,
            ),
            if (state.punctumBridgeEnabled)
              Padding(
                padding: const EdgeInsets.only(bottom: OhSpacing.xs),
                child: Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  children: [
                    TextButton.icon(
                      key: const Key('export_all_punctum_button'),
                      onPressed: () async {
                        final json = notifier.exportPunctumHandoffJson();
                        await Clipboard.setData(ClipboardData(text: json));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Copied ${PunctumBridge.defaultFileName}',
                            ),
                          ),
                        );
                      },
                      style:
                          TextButton.styleFrom(minimumSize: const Size(48, 48)),
                      icon: const Icon(Icons.ios_share_outlined, size: 18),
                      label: const Text('Export'),
                    ),
                    TextButton.icon(
                      key: const Key('import_punctum_snapshot_button'),
                      onPressed: () => _showImportPunctumDialog(context, ref),
                      style:
                          TextButton.styleFrom(minimumSize: const Size(48, 48)),
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: const Text('Import'),
                    ),
                  ],
                ),
              ),
            const Divider(height: 1),
            ListTile(
              key: const Key('settings_create_courier_album_link'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.key_outlined),
              title: const Text('Courier album key'),
              trailing: const Icon(Icons.copy_outlined),
              onTap: () async {
                final cap =
                    await LucidaCourierService.createReadOnlyAlbumCapability(
                  albumId: 'lucida-family-frame',
                  label: 'Family Frame',
                );
                await Clipboard.setData(
                  ClipboardData(text: cap.toCapabilityFragment()),
                );
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Copied album key.')),
                );
              },
            ),

            const SizedBox(height: OhSpacing.md),
            _SectionHeader(label: 'Appearance'),
            SegmentedButton<OhThemeModePreference>(
              showSelectedIcon: false,
              segments: [
                for (final pref in OhThemeModePreference.values)
                  ButtonSegment<OhThemeModePreference>(
                    value: pref,
                    label: Text(
                      pref.label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              selected: {themePref},
              onSelectionChanged: (sel) {
                if (sel.isNotEmpty) {
                  ref
                      .read(lucidaThemeModeProvider.notifier)
                      .setPreference(sel.first);
                }
              },
            ),

            const SizedBox(height: OhSpacing.md),
            const BackupSettingsSection(
              title: 'Encrypted Catalog & Edits Backup (.ohbk)',
            ),

            if (state.deletedAssets.isNotEmpty) ...[
              const SizedBox(height: OhSpacing.md),
              _SectionHeader(
                label: 'Recently removed (${state.deletedAssets.length})',
              ),
              for (final deleted in state.deletedAssets) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    deleted.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(deleted.dayKey),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: () => notifier.restoreAssets([deleted.id]),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        child: const Text('Restore'),
                      ),
                      TextButton(
                        onPressed: () async {
                          final confirmed = await showOhConfirm(
                            context,
                            title: 'Forget "${deleted.displayTitle}"?',
                            message: 'Original file on disk stays untouched.',
                            confirmLabel: 'Forget',
                            destructive: true,
                          );
                          if (confirmed) {
                            await notifier.purgeAssetFromIndex(deleted.id);
                          }
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: roles.urgency,
                          minimumSize: const Size(48, 48),
                        ),
                        child: const Text('Forget'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: OhSpacing.xs, bottom: OhSpacing.xs),
      child: Text(
        label,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
