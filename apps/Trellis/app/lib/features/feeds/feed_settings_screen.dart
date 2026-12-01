import 'package:flutter/material.dart';

import '../../db/database.dart';
import '../models/consent.dart';
import '../player/speed_control.dart';
import '../shared/capped_body.dart';
import 'auto_download.dart';
import 'feed_rules.dart';

/// Seconds to skip at a show's start or before its end; null is Off.
const List<int?> skipSecondsPresets = [null, 5, 10, 15, 30, 45, 60];

/// How many of the newest episodes keep their downloaded audio; null keeps all.
const List<int?> keepLatestPresets = [null, 1, 3, 5, 10, 25];

const double _feedMinSpeed = 0.5;
const double _feedMaxSpeed = 3.0;
const int _feedSpeedDivisions = 25;

String _secondsLabel(int? v) => v == null ? 'Off' : '$v s';
String _keepLabel(int? v) => v == null ? 'All' : '$v';

/// Calm per-podcast playback settings screen with full-width rows separated by
/// 1px hairline dividers, a speed stepper + slider, and zero chip clouds.
class FeedSettingsScreen extends StatefulWidget {
  final AppDatabase db;
  final Feed feed;

  /// Whether this device can run an auto-download pass; the switch is
  /// offered only then (ADR-0018).
  final bool offerAutoDownload;
  const FeedSettingsScreen({
    super.key,
    required this.db,
    required this.feed,
    this.offerAutoDownload = false,
  });

  @override
  State<FeedSettingsScreen> createState() => _FeedSettingsScreenState();
}

class _FeedSettingsScreenState extends State<FeedSettingsScreen> {
  double? _speedOverride;
  int? _skipIntro;
  int? _skipOutro;
  int? _keepLatest;
  bool? _dspEnabled;
  late bool _autoDownload = widget.feed.autoDownload;

  late List<FeedRule> _rules;
  late final TextEditingController _ruleTextController;
  FeedRuleField _draftField = FeedRuleField.title;
  FeedRuleMatch _draftMatch = FeedRuleMatch.contains;
  FeedRuleAction _draftAction = FeedRuleAction.skip;

  @override
  void initState() {
    super.initState();
    _speedOverride = widget.feed.speedOverride;
    _skipIntro = widget.feed.skipIntroSeconds;
    _skipOutro = widget.feed.skipOutroSeconds;
    _keepLatest = widget.feed.keepLatestAudio;
    _rules = decodeFeedRules(widget.feed.rulesJson);
    _ruleTextController = TextEditingController();
    _dspEnabled = widget.feed.dspEnabled;
  }

  @override
  void dispose() {
    _ruleTextController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.db.feedsDao.updatePlaybackSettings(
      widget.feed.id,
      speedOverride: _speedOverride,
      skipIntroSeconds: _skipIntro,
      skipOutroSeconds: _skipOutro,
      keepLatestAudio: _keepLatest,
      dspEnabled: _dspEnabled,
    );
    await widget.db.feedsDao.setRules(widget.feed.id, encodeFeedRules(_rules));
    if (_autoDownload != widget.feed.autoDownload) {
      await setFeedAutoDownload(widget.db, widget.feed.id, _autoDownload);
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// Turning it on is consent to downloads nobody taps for, so it passes
  /// the same dialog a tapped Download does (ADR-0003 law 6).
  Future<void> _toggleAutoDownload(bool on) async {
    if (on) {
      final ok = await confirmDownload(context, items: const [
        DownloadItem('New episodes of this show as they arrive: up to '
            '$autoDownloadPerFeedCap each time feeds are checked, only on '
            'Wi-Fi'),
      ]);
      if (!ok) return;
    }
    if (mounted) setState(() => _autoDownload = on);
  }

  void _addRule() {
    final text = _ruleTextController.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _rules = [
        ..._rules,
        FeedRule(
          field: _draftField,
          match: _draftMatch,
          text: text,
          action: _draftAction,
        ),
      ];
      _ruleTextController.clear();
    });
  }

  void _deleteRule(int index) =>
      setState(() => _rules = [..._rules]..removeAt(index));

  String _fieldLabel(FeedRuleField f) => switch (f) {
        FeedRuleField.title => 'Title',
        FeedRuleField.description => 'Description',
      };

  String _matchLabel(FeedRuleMatch m) => switch (m) {
        FeedRuleMatch.contains => 'contains',
        FeedRuleMatch.notContains => 'doesn’t contain',
      };

  String _actionLabel(FeedRuleAction a) => switch (a) {
        FeedRuleAction.skip => 'Skip',
        FeedRuleAction.markReadOnArrival => 'Mark read',
        FeedRuleAction.autoKeep => 'Auto-keep',
      };

  /// Returns the ordered step list for a nullable int setting, inserting any
  /// custom previously saved value in sorted order so nothing saved is lost.
  List<int?> _stepsWithCurrent(List<int?> presets, int? current) {
    if (current == null || presets.contains(current)) return presets;
    final nums = [for (final p in presets) ?p, current]..sort();
    return [null, ...nums];
  }

  void _stepPreset({
    required List<int?> presets,
    required int? current,
    required int delta,
    required ValueChanged<int?> onChanged,
  }) {
    final steps = _stepsWithCurrent(presets, current);
    final idx = steps.indexOf(current);
    final nextIdx = (idx + delta).clamp(0, steps.length - 1);
    onChanged(steps[nextIdx]);
  }

  void _stepSpeed(double delta) {
    final base = _speedOverride ?? 1.0;
    final next = clampSpeed((base + delta).clamp(_feedMinSpeed, _feedMaxSpeed));
    setState(() => _speedOverride = next);
  }

  Widget _stepperRow({
    required String label,
    required String keyPrefix,
    required String valueLabel,
    required bool canDecrement,
    required bool canIncrement,
    required VoidCallback onDecrement,
    required VoidCallback onIncrement,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(child: Text(label, style: theme.textTheme.bodyLarge)),
          IconButton.outlined(
            key: Key('$keyPrefix-down'),
            tooltip: 'Decrease $label',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: const Icon(Icons.remove),
            onPressed: canDecrement ? onDecrement : null,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 68),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                valueLabel,
                key: Key('$keyPrefix-value'),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          IconButton.outlined(
            key: Key('$keyPrefix-up'),
            tooltip: 'Increase $label',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: const Icon(Icons.add),
            onPressed: canIncrement ? onIncrement : null,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final feedName =
        widget.feed.title.isEmpty ? widget.feed.url : widget.feed.title;
    final hasSpeedOverride = _speedOverride != null;
    final activeSpeed = _speedOverride ?? 1.0;
    final sliderSpeed = activeSpeed.clamp(_feedMinSpeed, _feedMaxSpeed);

    final introSteps = _stepsWithCurrent(skipSecondsPresets, _skipIntro);
    final introIdx = introSteps.indexOf(_skipIntro);

    final outroSteps = _stepsWithCurrent(skipSecondsPresets, _skipOutro);
    final outroIdx = outroSteps.indexOf(_skipOutro);

    final keepSteps = _stepsWithCurrent(keepLatestPresets, _keepLatest);
    final keepIdx = keepSteps.indexOf(_keepLatest);

    return Scaffold(
      appBar: AppBar(title: const Text('Playback settings')),
      body: CappedBody(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                child: Text(
                  feedName,
                  style: theme.textTheme.titleMedium,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                key: const Key('feed-settings-speed-override'),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                title: const Text('Apply speed to this podcast only'),
                value: hasSpeedOverride,
                onChanged: (on) => setState(() {
                  _speedOverride = on ? (activeSpeed) : null;
                }),
              ),
              if (hasSpeedOverride)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Speed',
                              style: theme.textTheme.bodyLarge,
                            ),
                          ),
                          IconButton.outlined(
                            key: const Key('feed-settings-speed-down'),
                            tooltip: 'Slower',
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            icon: const Icon(Icons.remove),
                            onPressed: activeSpeed > _feedMinSpeed + 0.001
                                ? () => _stepSpeed(-0.1)
                                : null,
                          ),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 68),
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              child: Text(
                                speedLabel(activeSpeed),
                                key: const Key('feed-settings-speed-value'),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          IconButton.outlined(
                            key: const Key('feed-settings-speed-up'),
                            tooltip: 'Faster',
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            icon: const Icon(Icons.add),
                            onPressed: activeSpeed < _feedMaxSpeed - 0.001
                                ? () => _stepSpeed(0.1)
                                : null,
                          ),
                        ],
                      ),
                      Slider(
                        key: const Key('feed-settings-speed-slider'),
                        value: sliderSpeed,
                        min: _feedMinSpeed,
                        max: _feedMaxSpeed,
                        divisions: _feedSpeedDivisions,
                        label: speedLabel(sliderSpeed),
                        onChanged: (v) =>
                            setState(() => _speedOverride = clampSpeed(v)),
                      ),
                    ],
                  ),
                ),
              const Divider(height: 1),
              _stepperRow(
                label: 'Skip intro',
                keyPrefix: 'feed-settings-skip-intro',
                valueLabel: _secondsLabel(_skipIntro),
                canDecrement: introIdx > 0,
                canIncrement: introIdx < introSteps.length - 1,
                onDecrement: () => _stepPreset(
                  presets: skipSecondsPresets,
                  current: _skipIntro,
                  delta: -1,
                  onChanged: (v) => setState(() => _skipIntro = v),
                ),
                onIncrement: () => _stepPreset(
                  presets: skipSecondsPresets,
                  current: _skipIntro,
                  delta: 1,
                  onChanged: (v) => setState(() => _skipIntro = v),
                ),
              ),
              const Divider(height: 1),
              _stepperRow(
                label: 'Skip outro',
                keyPrefix: 'feed-settings-skip-outro',
                valueLabel: _secondsLabel(_skipOutro),
                canDecrement: outroIdx > 0,
                canIncrement: outroIdx < outroSteps.length - 1,
                onDecrement: () => _stepPreset(
                  presets: skipSecondsPresets,
                  current: _skipOutro,
                  delta: -1,
                  onChanged: (v) => setState(() => _skipOutro = v),
                ),
                onIncrement: () => _stepPreset(
                  presets: skipSecondsPresets,
                  current: _skipOutro,
                  delta: 1,
                  onChanged: (v) => setState(() => _skipOutro = v),
                ),
              ),
              const Divider(height: 1),
              _stepperRow(
                label: 'Keep newest audio',
                keyPrefix: 'feed-settings-keep-latest-audio',
                valueLabel: _keepLabel(_keepLatest),
                canDecrement: keepIdx > 0,
                canIncrement: keepIdx < keepSteps.length - 1,
                onDecrement: () => _stepPreset(
                  presets: keepLatestPresets,
                  current: _keepLatest,
                  delta: -1,
                  onChanged: (v) => setState(() => _keepLatest = v),
                ),
                onIncrement: () => _stepPreset(
                  presets: keepLatestPresets,
                  current: _keepLatest,
                  delta: 1,
                  onChanged: (v) => setState(() => _keepLatest = v),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Trim silence', style: theme.textTheme.bodyLarge),
                    const SizedBox(height: 10),
                    SegmentedButton<bool?>(
                      key: const Key('feed-settings-dsp'),
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment<bool?>(
                          value: null,
                          label: Text('Default'),
                        ),
                        ButtonSegment<bool?>(
                          value: true,
                          label: Text('On'),
                        ),
                        ButtonSegment<bool?>(
                          value: false,
                          label: Text('Off'),
                        ),
                      ],
                      selected: {_dspEnabled},
                      onSelectionChanged: (s) =>
                          setState(() => _dspEnabled = s.first),
                    ),
                  ],
                ),
              ),
              if (widget.offerAutoDownload) ...[
                const Divider(height: 1),
                SwitchListTile(
                  key: const Key('feed-settings-auto-download'),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  title: const Text('Download new episodes on Wi-Fi'),
                  value: _autoDownload,
                  onChanged: _toggleAutoDownload,
                ),
              ],
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                child: Text('Rules', style: theme.textTheme.titleMedium),
              ),
              for (var i = 0; i < _rules.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _ruleTile(i, _rules[i]),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<FeedRuleField>(
                      showSelectedIcon: false,
                      segments: [
                        for (final f in FeedRuleField.values)
                          ButtonSegment(
                            value: f,
                            label: Text(
                              _fieldLabel(f),
                              key: Key('rule-field-${f.name}'),
                            ),
                          ),
                      ],
                      selected: {_draftField},
                      onSelectionChanged: (s) =>
                          setState(() => _draftField = s.first),
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<FeedRuleMatch>(
                      showSelectedIcon: false,
                      segments: [
                        for (final m in FeedRuleMatch.values)
                          ButtonSegment(
                            value: m,
                            label: Text(
                              _matchLabel(m),
                              key: Key('rule-match-${m.name}'),
                            ),
                          ),
                      ],
                      selected: {_draftMatch},
                      onSelectionChanged: (s) =>
                          setState(() => _draftMatch = s.first),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('rule-text'),
                      controller: _ruleTextController,
                      decoration: const InputDecoration(
                        hintText: 'Text to match, e.g. sponsored',
                      ),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<FeedRuleAction>(
                      showSelectedIcon: false,
                      segments: [
                        for (final a in FeedRuleAction.values)
                          ButtonSegment(
                            value: a,
                            label: Text(
                              _actionLabel(a),
                              key: Key('rule-action-${a.name}'),
                            ),
                          ),
                      ],
                      selected: {_draftAction},
                      onSelectionChanged: (s) =>
                          setState(() => _draftAction = s.first),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 48,
                      child: OutlinedButton(
                        key: const Key('rule-add'),
                        onPressed: _addRule,
                        child: const Text('Add rule'),
                      ),
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      height: 48,
                      child: FilledButton(
                        key: const Key('feed-settings-save'),
                        onPressed: _save,
                        child: const Text('Save'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ruleTile(int index, FeedRule rule) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${_fieldLabel(rule.field)} ${_matchLabel(rule.match)} '
              '“${rule.text}”: ${_actionLabel(rule.action)}',
              overflow: TextOverflow.ellipsis,
              maxLines: 2,
            ),
          ),
          IconButton(
            key: Key('rule-delete-$index'),
            tooltip: 'Delete this rule',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _deleteRule(index),
          ),
        ],
      ),
    );
  }
}
