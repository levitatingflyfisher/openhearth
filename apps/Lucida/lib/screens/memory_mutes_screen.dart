import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/memory_mute.dart';
import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';

/// Dedicated Calm-Memory Mutes screen.
///
/// Lets household members suppress specific people, date chapters (with
/// optional yearly anniversary suppression), or individual photos from
/// "On This Day" and "This Week Highlights" without archiving or deleting the
/// photos from the Library or Search.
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

    // Combine all known people in the library with any custom muted names.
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
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Calm Throwbacks Only',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      'Muting keeps photos completely intact in your Library '
                      'and Search. It only stops them from surfacing in '
                      '"On This Day" and "This Week Highlights".',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Section 1: Muted People
            Text(
              'Muted People (${mutes.mutedPeople.length})',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (allPeople.isEmpty)
                      Text(
                        'No tagged people yet. Add any name below to keep '
                        'them out of Throwbacks.',
                        style: theme.textTheme.bodySmall,
                      )
                    else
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
                              onSelected: (selected) => notifier
                                  .setPersonMutedInMemories(person, selected),
                            ),
                        ],
                      ),
                    const SizedBox(height: OhSpacing.sm),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('custom_mute_person_field'),
                            controller: _customPersonCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Mute another person by name',
                            ),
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
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Section 2: Muted Date Ranges
            Text(
              'Muted Date Ranges (${mutes.mutedDateRanges.length})',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            if (mutes.mutedDateRanges.isEmpty)
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'No muted date ranges yet. Suppress a difficult week '
                        'or season (and optionally its future anniversaries).',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      OutlinedButton.icon(
                        key: const Key('add_muted_date_button'),
                        onPressed: _showAddDateRangeDialog,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.date_range_outlined),
                        label: const Text('Add Muted Date Range'),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              for (final range in mutes.mutedDateRanges)
                Card(
                  key: Key('muted_range_${range.id}'),
                  margin: const EdgeInsets.only(bottom: OhSpacing.xs),
                  child: Padding(
                    padding: OhSpacing.insetMd,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          range.label,
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${range.startDay} to ${range.endDay} | '
                          '${range.muteAnniversaries ? 'Anniversaries muted' : 'Exact dates only'}',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: OhSpacing.xs),
                        TextButton.icon(
                          key: Key('remove_muted_range_${range.id}'),
                          onPressed: () =>
                              notifier.removeMutedDateRange(range.id),
                          style: TextButton.styleFrom(
                            foregroundColor: roles.urgency,
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('Remove Mute'),
                        ),
                      ],
                    ),
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('add_muted_date_button'),
                  onPressed: _showAddDateRangeDialog,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.date_range_outlined),
                  label: const Text('Add Another Date Range'),
                ),
              ),
            ],
            const SizedBox(height: OhSpacing.md),

            // Section 3: Individually Muted Photos
            Text(
              'Muted Photos (${mutes.mutedAssetIds.length})',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            if (mutedAssets.isEmpty)
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Text(
                    'No individual photos muted. Toggle "Don\'t feature in '
                    'Memories" on any Photo Detail screen or Throwback card.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              )
            else
              for (final asset in mutedAssets)
                Card(
                  key: Key('muted_photo_card_${asset.id}'),
                  margin: const EdgeInsets.only(bottom: OhSpacing.xs),
                  child: Padding(
                    padding: OhSpacing.insetMd,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 52,
                              height: 52,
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
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    asset.displayTitle,
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  Text(
                                    asset.dayKey,
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: OhSpacing.xs),
                        OutlinedButton.icon(
                          key: Key('unmute_photo_${asset.id}'),
                          onPressed: () =>
                              notifier.setAssetMutedInMemories(asset.id, false),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.visibility_outlined),
                          label: const Text('Allow in Memories'),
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
      title: const Text('Mute Date Range in Memories'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('mute_range_label_field'),
              controller: _labelCtrl,
              decoration: const InputDecoration(
                labelText: 'Label (optional)',
                hintText: 'e.g. Hospital Week',
              ),
            ),
            const SizedBox(height: OhSpacing.sm),
            TextField(
              key: const Key('mute_range_start_field'),
              controller: _startCtrl,
              decoration: const InputDecoration(
                labelText: 'Start date (YYYY-MM-DD)',
              ),
            ),
            const SizedBox(height: OhSpacing.sm),
            TextField(
              key: const Key('mute_range_end_field'),
              controller: _endCtrl,
              decoration: const InputDecoration(
                labelText: 'End date (YYYY-MM-DD)',
              ),
            ),
            const SizedBox(height: OhSpacing.xs),
            SwitchListTile(
              key: const Key('mute_range_anniversary_switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Also mute yearly anniversaries'),
              subtitle: const Text(
                'Suppresses "1 Year Ago / 2 Years Ago" throwbacks for these dates.',
              ),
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
                _validationError =
                    'Enter valid calendar dates in YYYY-MM-DD format.';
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
          child: const Text('Mute Dates'),
        ),
      ],
    );
  }
}
