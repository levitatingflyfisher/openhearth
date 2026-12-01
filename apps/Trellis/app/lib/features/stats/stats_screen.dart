/// AntennaPod-style Listening and Study Stats screen.
///
/// Calm, low-text layout with tabular figures, 1px hairline dividers, and
/// Tufte-clean proportional bars:
/// - Period selector (7d / 30d / All time)
/// - Total listening time and time saved via playback speed
/// - Episode completion percentage
/// - Top podcasts ranked by hours listened
/// - Reading and course review streak, cards mastered, and finished works
/// - 1-tap Mind Library JSON snapshot export
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../../db/database.dart';
import '../backup/backup_gateway.dart';
import '../shared/capped_body.dart';
import 'listening_stats_store.dart';

/// Formats a duration in milliseconds concisely (e.g. `0 min`, `42 min`,
/// `3 h 15 min`, `12 h`).
String formatStatsDuration(int ms) {
  if (ms <= 0) return '0 min';
  final totalMin = (ms / 60000).round();
  if (totalMin < 60) return '$totalMin min';
  final h = totalMin ~/ 60;
  final m = totalMin % 60;
  return m == 0 ? '$h h' : '$h h $m min';
}

class StatsScreen extends StatefulWidget {
  final AppDatabase db;
  final Profile profile;
  final BackupGateway gateway;
  final DateTime Function()? now;

  StatsScreen({
    super.key,
    required this.db,
    required this.profile,
    BackupGateway? gateway,
    this.now,
  }) : gateway = gateway ?? FilePickerBackupGateway();

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  late final ListeningStatsStore _store =
      ListeningStatsStore(widget.db, now: widget.now);
  StatsRange _range = StatsRange.month;
  StatsSnapshot? _snapshot;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final snap = await _store.loadSnapshot(widget.profile.id, _range);
    if (!mounted) return;
    setState(() => _snapshot = snap);
  }

  void _selectRange(StatsRange next) {
    if (next == _range) return;
    setState(() => _range = next);
    unawaited(_load());
  }

  Future<void> _exportMindSnapshot() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final jsonText = await _store.exportMindSnapshotJson(widget.profile);
      final slug = widget.profile.name
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
          .replaceAll(RegExp(r'^-|-$'), '');
      final name = '${slug.isEmpty ? 'trellis' : slug}-mind-snapshot.json';
      final saved = await widget.gateway.saveBytes(
        name,
        Uint8List.fromList(utf8.encode(jsonText)),
      );
      if (!mounted) return;
      if (saved) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Mind snapshot exported.')),
          );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snap = _snapshot;
    return Scaffold(
      key: const Key('stats-screen'),
      appBar: AppBar(
        title: const Text('Listening and study stats'),
        actions: [
          OhBarActions(children: [
            OhBarAction(
              key: const Key('stats-export-mind'),
              icon: Icons.ios_share_outlined,
              label: 'Export',
              onPressed: _exporting ? null : () => unawaited(_exportMindSnapshot()),
            ),
          ]),
        ],
      ),
      body: CappedBody(
        child: snap == null
            ? const Center(child: CircularProgressIndicator())
            : SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                        child: SegmentedButton<StatsRange>(
                          key: const Key('stats-range-selector'),
                          showSelectedIcon: false,
                          segments: [
                            for (final r in StatsRange.values)
                              ButtonSegment(
                                value: r,
                                label: Text(r.label, key: Key('stats-range-${r.name}')),
                              ),
                          ],
                          selected: {_range},
                          onSelectionChanged: (s) => _selectRange(s.first),
                        ),
                      ),
                      const Divider(height: 1),
                      _metricRow(
                        theme,
                        key: const Key('stats-listening-time'),
                        label: 'Listening time',
                        value: formatStatsDuration(snap.listenedMs),
                      ),
                      const Divider(height: 1),
                      _metricRow(
                        theme,
                        key: const Key('stats-speed-saved'),
                        label: 'Saved by playback speed',
                        value: formatStatsDuration(snap.savedBySpeedMs),
                      ),
                      if (snap.savedByTrimMs > 0) ...[
                        const Divider(height: 1),
                        _metricRow(
                          theme,
                          key: const Key('stats-trim-saved'),
                          label: 'Saved by silence trim',
                          value: formatStatsDuration(snap.savedByTrimMs),
                        ),
                      ],
                      const Divider(height: 1),
                      _metricRow(
                        theme,
                        key: const Key('stats-completion'),
                        label: 'Episode completion',
                        value: snap.completionPercent == null
                            ? 'None yet'
                            : '${snap.completionPercent}% (${snap.episodesCompleted} of ${snap.episodesStarted})',
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                        child: Text(
                          'Top podcasts',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      if (snap.topPodcasts.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                          child: Text(
                            'No podcast listening recorded in this period.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      else
                        _topPodcastBars(theme, snap.topPodcasts),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                        child: Text(
                          'Reading and study',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      _metricRow(
                        theme,
                        key: const Key('stats-active-days'),
                        label: 'Active reading days',
                        value: snap.activeReadingDays == 1
                            ? '1 day'
                            : '${snap.activeReadingDays} days',
                      ),
                      const Divider(height: 1),
                      _metricRow(
                        theme,
                        key: const Key('stats-cards-mastered'),
                        label: 'Course cards mastered',
                        value: '${snap.cardsMastered}',
                      ),
                      const Divider(height: 1),
                      _metricRow(
                        theme,
                        key: const Key('stats-cards-reviewed'),
                        label: 'Reviews completed',
                        value: '${snap.cardsReviewed}',
                      ),
                      const Divider(height: 1),
                      _metricRow(
                        theme,
                        key: const Key('stats-works-finished'),
                        label: 'Works finished',
                        value: '${snap.worksFinished}',
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                        child: SizedBox(
                          height: 48,
                          child: OutlinedButton.icon(
                            key: const Key('stats-export-mind-button'),
                            onPressed: _exporting
                                ? null
                                : () => unawaited(_exportMindSnapshot()),
                            icon: const Icon(Icons.download_outlined),
                            label: const Text('Export Mind Snapshot (JSON)'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _metricRow(
    ThemeData theme, {
    required Key key,
    required String label,
    required String value,
  }) {
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final valueMaxWidth = (constraints.maxWidth * 0.45).clamp(64.0, 260.0);
          return Row(
            children: [
              Expanded(
                child: Text(label, style: theme.textTheme.bodyLarge),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: valueMaxWidth),
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _topPodcastBars(ThemeData theme, List<PodcastStat> podcasts) {
    final maxMs = podcasts.first.listenedMs.clamp(1, 1 << 50);
    return Column(
      children: [
        for (var i = 0; i < podcasts.length; i++) ...[
          Padding(
            key: Key('stats-podcast-$i'),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        podcasts[i].title,
                        style: theme.textTheme.bodyMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      formatStatsDuration(podcasts[i].listenedMs),
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: (podcasts[i].listenedMs / maxMs).clamp(0.02, 1.0),
                    minHeight: 6,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  ),
                ),
              ],
            ),
          ),
          if (i < podcasts.length - 1) const Divider(height: 1, indent: 16),
        ],
      ],
    );
  }
}
