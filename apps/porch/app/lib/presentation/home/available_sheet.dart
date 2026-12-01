// The Available sheet (§3.4 step 1): group multi-select, expiry
// (30 m / 1 h / 2 h / 4 h / custom), tag presets + short custom tag.
import 'package:flutter/material.dart';

/// What the user picked; the home screen turns it into a tap.
class AvailableChoice {
  final List<String> groupUuids;
  final String tag;
  final int durationSeconds;
  const AvailableChoice({
    required this.groupUuids,
    required this.tag,
    required this.durationSeconds,
  });
}

class SheetGroup {
  final String uuid;
  final String name;
  final bool preselected;
  const SheetGroup(
      {required this.uuid, required this.name, required this.preselected});
}

// Words, not emoji: the self-hosted web build has no colour-emoji font, so
// an emoji preset drew as a box there (and on any friend's PWA feed).
const presetTags = ['walking', 'chores', 'driving', 'at my desk', 'reading'];
const durationChoices = [(1800, '30 m'), (3600, '1 h'), (7200, '2 h'), (14400, '4 h')];

class AvailableSheet extends StatefulWidget {
  final List<SheetGroup> groups;
  final int defaultDurationSeconds;
  const AvailableSheet({
    super.key,
    required this.groups,
    required this.defaultDurationSeconds,
  });

  @override
  State<AvailableSheet> createState() => _AvailableSheetState();
}

class _AvailableSheetState extends State<AvailableSheet> {
  late final Set<String> _selected = {
    for (final g in widget.groups)
      if (g.preselected) g.uuid,
  };
  late int _duration = widget.defaultDurationSeconds;
  bool _customDuration = false;
  String _presetTag = '';
  final _customMinutesCtl = TextEditingController();
  final _customTagCtl = TextEditingController();

  @override
  void dispose() {
    _customMinutesCtl.dispose();
    _customTagCtl.dispose();
    super.dispose();
  }

  int? get _customMinutes {
    final mins = int.tryParse(_customMinutesCtl.text.trim());
    return (mins == null || mins <= 0) ? null : mins;
  }

  bool get _canConfirm =>
      _selected.isNotEmpty && (!_customDuration || _customMinutes != null);

  void _confirm() {
    var duration = _duration;
    if (_customDuration) {
      final mins = _customMinutes;
      if (mins == null) return;
      duration = mins * 60;
    }
    final custom = _customTagCtl.text.trim();
    Navigator.of(context).pop(AvailableChoice(
      groupUuids: _selected.toList(),
      tag: custom.isNotEmpty ? custom : _presetTag,
      durationSeconds: duration.clamp(60, 14400),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: 20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Turn on your porch light',
                style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            Text('Who sees it', style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            for (var i = 0; i < widget.groups.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(widget.groups[i].name),
                value: _selected.contains(widget.groups[i].uuid),
                onChanged: (on) => setState(() {
                  (on ?? false)
                      ? _selected.add(widget.groups[i].uuid)
                      : _selected.remove(widget.groups[i].uuid);
                }),
              ),
            ],
            const Divider(height: 1),
            const SizedBox(height: 16),
            Text('For how long', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            Builder(builder: (context) {
              final foundIdx =
                  durationChoices.indexWhere((c) => c.$1 == _duration);
              final idx = foundIdx < 0 ? 1 : foundIdx;
              return Row(
                children: [
                  IconButton.outlined(
                    key: const ValueKey('duration-minus'),
                    tooltip: 'Shorter duration',
                    constraints:
                        const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed: !_customDuration && idx > 0
                        ? () => setState(() {
                              _duration = durationChoices[idx - 1].$1;
                              _customDuration = false;
                            })
                        : null,
                    icon: const Icon(Icons.remove),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        _customDuration ? 'Custom' : durationChoices[idx].$2,
                        key: const ValueKey('duration-value'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ),
                  IconButton.outlined(
                    key: const ValueKey('duration-plus'),
                    tooltip: 'Longer duration',
                    constraints:
                        const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed:
                        !_customDuration && idx < durationChoices.length - 1
                            ? () => setState(() {
                                  _duration = durationChoices[idx + 1].$1;
                                  _customDuration = false;
                                })
                            : null,
                    icon: const Icon(Icons.add),
                  ),
                ],
              );
            }),
            SwitchListTile(
              key: const ValueKey('custom-duration-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Custom'),
              value: _customDuration,
              onChanged: (on) => setState(() => _customDuration = on),
            ),
            if (_customDuration)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  controller: _customMinutesCtl,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Minutes',
                    helperText: 'How many minutes, e.g. 45',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            const Divider(height: 1),
            const SizedBox(height: 16),
            Text("What you’re up to (optional)",
                style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            for (var i = 0; i < presetTags.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(presetTags[i]),
                trailing: _presetTag == presetTags[i]
                    ? Icon(Icons.check, color: theme.colorScheme.primary)
                    : null,
                onTap: () => setState(() {
                  _presetTag =
                      _presetTag == presetTags[i] ? '' : presetTags[i];
                }),
              ),
            ],
            const Divider(height: 1),
            const SizedBox(height: 8),
            TextField(
              controller: _customTagCtl,
              maxLength: 24,
              decoration: const InputDecoration(
                labelText: 'Custom tag',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _canConfirm ? _confirm : null,
              child: const Text('Turn on the porch light'),
            ),
          ],
        ),
      ),
    );
  }
}
