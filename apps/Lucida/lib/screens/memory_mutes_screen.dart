import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/memory_mute.dart';
import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';

/// Dedicated Memory Mutes screen for suppressing specific people, date ranges,
/// or photos from Memories without deleting or archiving them.
class MemoryMutesScreen extends ConsumerStatefulWidget {
  const MemoryMutesScreen({super.key});

  @override
  ConsumerState<MemoryMutesScreen> createState() => _MemoryMutesScreenState();
}

class _MemoryMutesScreenState extends ConsumerState<MemoryMutesScreen> {
  final TextEditingController _customPersonCtrl = TextEditingController();

  @override
  void dispose() {
    _customPersonCtrl.dispose();
    super.dispose();
  }

  Future<void> _addCustomMutedPerson() async {
    final name = _customPersonCtrl.text.trim();
    if (name.isEmpty) return;
    _customPersonCtrl.clear();
    await ref
        .read(lucidaProvider.notifier)
        .setPersonMutedInMemories(name, true);
  }

  Future<void> _showAddDateRangeDialog() async {
    final result = await showDialog<
        ({String label, String startDay, String endDay, bool muteAnniversaries})>(
      context: context,
      builder: (_) => const _AddMutedDateRangeDialog(),
    );
    if (result != null && mounted) {
      await ref.read(lucidaProvider.notifier).addMutedDateRange(
            label: result.label,
            startDay: result.startDay,
            endDay: result.endDay,
            muteAnniversaries: result.muteAnniversaries,
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final notifier = ref.read(lucidaProvider.notifier);
    final mutes = state.memoryMutes;
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    final knownPeopleMap = <String, String>{};
    for (final cluster in state.peopleClusters) {
      knownPeopleMap[cluster.name.toLowerCase()] = cluster.name;
    }
    for (final mutedName in mutes.mutedPeople) {
      knownPeopleMap.putIfAbsent(mutedName.toLowerCase(), () => mutedName);
    }
    final allPeople = knownPeopleMap.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    final mutedAssets = [
      for (final id in mutes.mutedAssetIds)
        if (state.findOpenAsset(id) != null) state.findOpenAsset(id)!,
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Memory Mutes'),
        actions: [
          OhBarActions(
            children: [
              OhBarAction(
                key: const Key('add_muted_date_bar_button'),
                icon: Icons.date_range_outlined,
                label: 'Mute Dates',
                onPressed: _showAddDateRangeDialog,
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: ListView(
          key: const Key('memory_mutes_list_view'),
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            Text(
              'Muted People (${mutes.mutedPeople.length})',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            if (allPeople.isNotEmpty) ...[
              Wrap(
                spacing: OhSpacing.xs,
                runSpacing: OhSpacing.xs,
                children: [
                  for (final person in allPeople)
                    FilterChip(
                      key: Key('mute_person_chip_$person'),
                      selected: mutes.isPersonMuted(person),
                      avatar: Icon(
                        mutes.isPersonMuted(person)
                            ? Icons.notifications_off_outlined
                            : Icons.person_outline,
                        size: 18,
                      ),
                      label: Text(person),
                      onSelected: (selected) =>
                          notifier.setPersonMutedInMemories(person, selected),
                    ),
                ],
              ),
              const SizedBox(height: OhSpacing.sm),
            ],
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('custom_mute_person_field'),
                    controller: _customPersonCtrl,
                    decoration: const InputDecoration(labelText: 'Add person'),
                    onSubmitted: (_) => _addCustomMutedPerson(),
                  ),
                ),
                const SizedBox(width: OhSpacing.xs),
                OutlinedButton(
                  key: const Key('custom_mute_person_button'),
                  onPressed: _addCustomMutedPerson,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  child: const Text('Mute'),
                ),
              ],
            ),
            const SizedBox(height: OhSpacing.md),
            const Divider(height: 1),
            const SizedBox(height: OhSpacing.md),

            Text(
              'Muted Date Ranges (${mutes.mutedDateRanges.length})',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            for (final range in mutes.mutedDateRanges) ...[
              ListTile(
                key: Key('muted_range_${range.id}'),
                contentPadding: EdgeInsets.zero,
                title: Text(range.label),
                subtitle: Text(
                  '${range.startDay} to ${range.endDay}'
                  '${range.muteAnniversaries ? ' | Anniversaries muted' : ''}',
                ),
                trailing: TextButton(
                  key: Key('remove_muted_range_${range.id}'),
                  onPressed: () => notifier.removeMutedDateRange(range.id),
                  style: TextButton.styleFrom(
                    foregroundColor: roles.urgency,
                    minimumSize: const Size(48, 48),
                  ),
                  child: const Text('Remove'),
                ),
              ),
              const Divider(height: 1),
            ],
            const SizedBox(height: OhSpacing.xs),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const Key('add_muted_date_button'),
                onPressed: _showAddDateRangeDialog,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.date_range_outlined),
                label: const Text('Mute dates'),
              ),
            ),
            const SizedBox(height: OhSpacing.md),
            const Divider(height: 1),
            const SizedBox(height: OhSpacing.md),

            Text(
              'Muted Photos (${mutes.mutedAssetIds.length})',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            if (mutedAssets.isEmpty)
              Text('None', style: theme.textTheme.bodySmall)
            else
              for (final asset in mutedAssets) ...[
                ListTile(
                  key: Key('muted_photo_card_${asset.id}'),
                  contentPadding: EdgeInsets.zero,
                  leading: SizedBox(
                    width: 48,
                    height: 48,
                    child: ClipRRect(
                      borderRadius: OhRadii.sm,
                      child: PhotoCanvasView(asset: asset, compact: true),
                    ),
                  ),
                  title: Text(
                    asset.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(asset.dayKey),
                  trailing: TextButton(
                    key: Key('unmute_photo_${asset.id}'),
                    onPressed: () =>
                        notifier.setAssetMutedInMemories(asset.id, false),
                    style:
                        TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    child: const Text('Allow'),
                  ),
                ),
                const Divider(height: 1),
              ],
            if (state.dismissedOpenReelIds.isNotEmpty) ...[
              const SizedBox(height: OhSpacing.md),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('mutes_restore_dismissed_reels_button'),
                  onPressed: notifier.restoreDismissedOpenReels,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.restore),
                  label: Text(
                    'Restore dismissed (${state.dismissedOpenReelIds.length})',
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

class _AddMutedDateRangeDialog extends StatefulWidget {
  const _AddMutedDateRangeDialog();

  @override
  State<_AddMutedDateRangeDialog> createState() =>
      _AddMutedDateRangeDialogState();
}

class _AddMutedDateRangeDialogState extends State<_AddMutedDateRangeDialog> {
  final TextEditingController _labelCtrl = TextEditingController();
  final TextEditingController _startCtrl =
      TextEditingController(text: '2024-11-10');
  final TextEditingController _endCtrl =
      TextEditingController(text: '2024-11-17');
  bool _muteAnniversaries = true;
  String? _validationError;

  @override
  void dispose() {
    _labelCtrl.dispose();
    _startCtrl.dispose();
    _endCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Mute Dates'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('mute_range_label_field'),
              controller: _labelCtrl,
              decoration: const InputDecoration(
                labelText: 'Label',
                hintText: 'Optional',
              ),
            ),
            const SizedBox(height: OhSpacing.sm),
            TextField(
              key: const Key('mute_range_start_field'),
              controller: _startCtrl,
              decoration: const InputDecoration(
                labelText: 'Start (YYYY-MM-DD)',
              ),
            ),
            const SizedBox(height: OhSpacing.sm),
            TextField(
              key: const Key('mute_range_end_field'),
              controller: _endCtrl,
              decoration: const InputDecoration(
                labelText: 'End (YYYY-MM-DD)',
              ),
            ),
            const SizedBox(height: OhSpacing.xs),
            SwitchListTile(
              key: const Key('mute_range_anniversary_switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Mute yearly anniversaries'),
              value: _muteAnniversaries,
              onChanged: (v) => setState(() => _muteAnniversaries = v),
            ),
            if (_validationError != null) ...[
              const SizedBox(height: OhSpacing.xs),
              Text(
                _validationError!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: OhColorRoles.of(context).urgency,
                    ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('mute_range_save_button'),
          onPressed: () {
            final s = _startCtrl.text.trim();
            final e = _endCtrl.text.trim();
            if (!MutedDateRange.isValidDay(s) ||
                !MutedDateRange.isValidDay(e)) {
              setState(() {
                _validationError = 'Use YYYY-MM-DD format.';
              });
              return;
            }
            Navigator.of(context).pop((
              label: _labelCtrl.text.trim(),
              startDay: s,
              endDay: e,
              muteAnniversaries: _muteAnniversaries,
            ));
          },
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
