/// 5-Minute Focus (Daily Review): calm, thumb-friendly daily recall over kept
/// words, audio captures, and reading highlights.
///
/// Uses a three-choice recall bar (Forgot / Fuzzy / Got It) that maps cleanly
/// onto FSRS-5 or Classic SM-2 (Again / Hard / Good), shows a "Why This
/// Matters" source-context snippet from the original book, article, or
/// episode, and offers a 1-tap "Jump Back to Passage" return door.
library;

import 'package:flutter/material.dart';
import 'package:loom_core/loom_core.dart' as core;
import 'package:study_core/study_core.dart' as study;

import '../../db/database.dart' hide Alignment;
import '../intake/paste_intake.dart' show epochDayUtcNow;
import '../models/format.dart' show formatClock;
import '../reader/reader_doors.dart';
import '../reader/reader_screen.dart';
import '../shared/capped_body.dart';
import 'recall_choice.dart';

class _QueueItem {
  final String sourceType;
  final int sourceId;

  /// Null for a source never graded.
  final study.StudyCard? card;

  /// The word (ledger) or the resolved sentence (capture).
  final String headline;

  /// Attribution line (book/work title and timestamp when from audio).
  final String? byline;

  /// Surrounding passage snippet explaining "Why This Matters".
  final String? contextSnippet;

  /// Optional work and segment index for 1-tap "Jump Back to Passage".
  final int? workId;
  final int? segmentIdx;

  final bool pending;

  const _QueueItem({
    required this.sourceType,
    required this.sourceId,
    required this.card,
    required this.headline,
    this.byline,
    this.contextSnippet,
    this.workId,
    this.segmentIdx,
    this.pending = false,
  });

  Key get key => ValueKey('$sourceType:$sourceId');
}

class DailyReviewScreen extends StatefulWidget {
  final AppDatabase db;
  final int profileId;
  final ReaderDoors? readerDoors;

  const DailyReviewScreen({
    super.key,
    required this.db,
    required this.profileId,
    this.readerDoors,
  });

  @override
  State<DailyReviewScreen> createState() => _DailyReviewScreenState();
}

class _DailyReviewScreenState extends State<DailyReviewScreen> {
  late final int _today = epochDayUtcNow();
  List<_QueueItem>? _queue;
  int _reviewed = 0;
  study.Scheduler _scheduler = study.Scheduler.fsrs;

  /// Fixed at load for the "N of M" progress counter.
  int _total = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final all = await widget.db.dailyReviewDao.loadAll(widget.profileId);
    final due = all.entries
        .where((e) => e.value == null || e.value!.progress.isDue(_today))
        .toList();
    final schedulerName =
        await widget.db.profilesDao.scheduler(widget.profileId);

    final words = {
      for (final w in await widget.db.ledgerDao.wordsOf(widget.profileId))
        w.id: w,
    };
    final captures = {
      for (final c
          in await widget.db.capturesDao.capturesOfProfile(widget.profileId))
        c.id: c,
    };

    final items = <_QueueItem>[];
    for (final entry in due) {
      final parts = entry.key.split(':');
      final sourceType = parts[0];
      final sourceId = int.parse(parts[1]);
      if (sourceType == 'ledger') {
        final w = words[sourceId];
        if (w == null) continue;
        final ctx = await _ledgerContext(w);
        items.add(
          _QueueItem(
            sourceType: sourceType,
            sourceId: sourceId,
            card: entry.value,
            headline: w.word,
            byline: ctx?.byline,
            contextSnippet: ctx?.snippet,
            workId: w.sourceWorkId,
            segmentIdx: ctx?.segmentIdx,
          ),
        );
        continue;
      }
      final capture = captures[sourceId];
      if (capture == null) continue;
      final details = await _captureDetails(capture);
      items.add(
        _QueueItem(
          sourceType: sourceType,
          sourceId: sourceId,
          card: entry.value,
          headline: details.sentence ?? '',
          byline: details.byline,
          contextSnippet: details.contextSnippet,
          workId: capture.workId,
          segmentIdx: details.segmentIdx,
          pending: details.sentence == null,
        ),
      );
    }
    if (!mounted) return;
    setState(() {
      _scheduler = schedulerName == study.Scheduler.classic.name
          ? study.Scheduler.classic
          : study.Scheduler.fsrs;
      _queue = items;
      _total = items.length;
    });
  }

  /// Resolves the book/article title and exact passage sentence where a kept
  /// ledger word appeared, powering "Why This Matters" and "Jump Back".
  Future<({String byline, String? snippet, int? segmentIdx})?> _ledgerContext(
    WordLedgerRow word,
  ) async {
    final workId = word.sourceWorkId;
    if (workId == null) return null;
    final work = await widget.db.spineDao.workById(workId);
    if (work == null) return null;
    final needle = word.word.toLowerCase();
    // Fast O(1) lookup when segmentIdx provenance was recorded on WordLedger.
    final pinnedIdx = word.segmentIdx;
    final segments = await widget.db.spineDao.segmentsOf(workId);
    if (pinnedIdx != null) {
      for (final seg in segments) {
        if (seg.idx == pinnedIdx) {
          String? foundSentence;
          for (final s in core.splitSentences(seg.body)) {
            if (s.text.toLowerCase().contains(needle)) {
              foundSentence = s.text.trim();
              break;
            }
          }
          return (
            byline: work.title,
            snippet: foundSentence ?? seg.body.trim(),
            segmentIdx: seg.idx,
          );
        }
      }
    }
    for (final seg in segments) {
      if (seg.body.toLowerCase().contains(needle)) {
        String? foundSentence;
        for (final s in core.splitSentences(seg.body)) {
          if (s.text.toLowerCase().contains(needle)) {
            foundSentence = s.text.trim();
            break;
          }
        }
        return (
          byline: work.title,
          snippet: foundSentence ?? seg.body.trim(),
          segmentIdx: seg.idx,
        );
      }
    }
    return (byline: work.title, snippet: null, segmentIdx: 0);
  }

  /// Resolves a capture's byline, bound sentence, and surrounding passage
  /// context at render time straight from the content spine.
  Future<
      ({
        String byline,
        String? sentence,
        String? contextSnippet,
        int? segmentIdx,
      })> _captureDetails(CaptureRow capture) async {
    final work = await widget.db.spineDao.workById(capture.workId);
    final title = work?.title ?? 'A captured moment';
    final byline = '$title · ${formatClock(capture.positionMs)}';
    final alignmentRows = await widget.db.spineDao.alignmentsOf(capture.workId);
    if (alignmentRows.isEmpty) {
      return (
        byline: byline,
        sentence: null,
        contextSnippet: null,
        segmentIdx: null,
      );
    }
    final spine = core.Spine(
      segments: const [],
      layers: const [],
      alignments: [
        for (final a in alignmentRows)
          core.Alignment(
            segmentIdx: a.segmentIdx,
            tStartMs: a.tStartMs,
            tEndMs: a.tEndMs,
          ),
      ],
    );
    final segmentIdx =
        spine.positionAtAudioTime(capture.positionMs).segmentIdx;
    final segments = await widget.db.spineDao.segmentsOf(capture.workId);
    final pos = segments.indexWhere((s) => s.idx == segmentIdx);
    final sentence = pos >= 0 ? segments[pos].body : null;

    // Build a brief surrounding context snippet from neighboring segments.
    String? contextSnippet;
    if (pos >= 0) {
      final neighbors = <String>[];
      if (pos > 0) neighbors.add(segments[pos - 1].body.trim());
      if (pos + 1 < segments.length) {
        neighbors.add(segments[pos + 1].body.trim());
      }
      if (neighbors.isNotEmpty) {
        contextSnippet = neighbors.join(' ');
      }
    }
    return (
      byline: byline,
      sentence: sentence,
      contextSnippet: contextSnippet,
      segmentIdx: segmentIdx,
    );
  }

  Future<void> _jumpBack(_QueueItem item) async {
    final workId = item.workId;
    if (workId == null) return;
    final work = await widget.db.spineDao.workById(workId);
    if (work == null || !mounted) return;
    final segs = await widget.db.spineDao.segmentsOf(workId);
    final pos = await widget.db.spineDao.position(
      profileId: widget.profileId,
      workId: workId,
    );
    if (!mounted) return;
    final doors = widget.readerDoors;
    if (doors != null) {
      await doors.open(
        context,
        db: widget.db,
        profileId: widget.profileId,
        work: work,
        position: pos,
        segmentCount: segs.length,
        startSegmentIdx: item.segmentIdx,
        openOnPage: true,
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(
          db: widget.db,
          profileId: widget.profileId,
          work: work,
          startSegmentIdx: item.segmentIdx,
          openOnPage: true,
        ),
      ),
    );
  }

  Future<void> _gradeChoice(_QueueItem item, RecallChoice choice) async {
    final grade = choice.toGrade();
    final itemId = '${item.sourceType}:${item.sourceId}';
    final card = item.card;
    if (_scheduler == study.Scheduler.fsrs) {
      final before = card?.fsrsToGradeFrom(_today) ??
          study.FsrsCardState.initial(itemId, _today);
      await widget.db.dailyReviewDao.recordGrade(
        profileId: widget.profileId,
        sourceType: item.sourceType,
        sourceId: item.sourceId,
        fsrs: study.scheduleFsrs(before, grade, _today),
      );
    } else {
      final before = card?.classicToGradeFrom() ??
          study.CardState.initial(itemId, const study.SrsDefaults(), _today);
      await widget.db.dailyReviewDao.recordGrade(
        profileId: widget.profileId,
        sourceType: item.sourceType,
        sourceId: item.sourceId,
        classic: study.scheduleSm2(before, grade, _today),
      );
    }
    if (!mounted) return;
    setState(() {
      _queue!.removeWhere(
        (q) => q.sourceType == item.sourceType && q.sourceId == item.sourceId,
      );
      _reviewed++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final queue = _queue;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('5-Minute Focus')),
      body: CappedBody(
        child: switch (queue) {
          null => const Center(child: CircularProgressIndicator()),
          [] => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.spa_outlined,
                      size: 52,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _reviewed > 0
                          ? 'Nothing to review right now. You reviewed '
                              '$_reviewed. Come back later; resurfacing happens '
                              'on its own schedule.'
                          : 'Nothing to review right now. Resurfacing happens '
                              'on its own schedule. Keep a word while you read, '
                              'or a moment while you listen, and it will show '
                              'up here.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge,
                    ),
                  ],
                ),
              ),
            ),
          [final item, ...] => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '~${estimateFocusMinutes(queue.length)} min left',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        '${queue.length} of $_total',
                        key: const Key('review-progress'),
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: Center(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            child: _reviewCard(item, theme),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
        },
      ),
    );
  }

  Widget _reviewCard(_QueueItem item, ThemeData theme) {
    final canJump = item.workId != null;
    return Padding(
      key: item.key,
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (item.byline != null) ...[
            Text(
              item.byline!,
              key: const Key('capture-byline'),
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
          ],
          if (item.headline.isNotEmpty)
            Text(
              item.headline,
              style: theme.textTheme.headlineSmall,
              textAlign: TextAlign.center,
            )
          else if (item.pending)
            Text(
              'Transcript pending.',
              key: const Key('capture-pending'),
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          if (item.contextSnippet != null || canJump) ...[
            const SizedBox(height: 20),
            Container(
              key: const Key('why-this-matters'),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Why this matters',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (item.contextSnippet != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      item.contextSnippet!,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                  if (canJump) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      key: const Key('jump-back-passage'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => _jumpBack(item),
                      icon: const Icon(Icons.menu_book_outlined, size: 18),
                      label: const Text('Jump back to passage'),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 28),
          _threeChoiceBar(item, theme),
        ],
      ),
    );
  }

  /// Ergonomic 3-Choice Recall Bar: Forgot / Fuzzy / Got It.
  /// Stacks cleanly at narrow widths or 2.0x text scale to prevent overflow.
  Widget _threeChoiceBar(_QueueItem item, ThemeData theme) {
    Widget choiceButton({
      required Key key,
      required RecallChoice choice,
      required bool filled,
    }) {
      final style = filled
          ? FilledButton.styleFrom(
              minimumSize: const Size(48, 52),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            )
          : OutlinedButton.styleFrom(
              minimumSize: const Size(48, 52),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            );
      final child = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(choice.label, textAlign: TextAlign.center),
          const SizedBox(height: 2),
          Text(
            choice.caption,
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: filled
                  ? theme.colorScheme.onPrimary.withValues(alpha: 0.9)
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
      return filled
          ? FilledButton(
              key: key,
              onPressed: () => _gradeChoice(item, choice),
              style: style,
              child: child,
            )
          : OutlinedButton(
              key: key,
              onPressed: () => _gradeChoice(item, choice),
              style: style,
              child: child,
            );
    }

    final forgotBtn = choiceButton(
      key: const Key('review-soon'),
      choice: RecallChoice.forgot,
      filled: false,
    );
    final fuzzyBtn = choiceButton(
      key: const Key('review-fuzzy'),
      choice: RecallChoice.fuzzy,
      filled: false,
    );
    final gotItBtn = choiceButton(
      key: const Key('review-eventually'),
      choice: RecallChoice.gotIt,
      filled: true,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(1.0);
        if (constraints.maxWidth < 340 || textScale >= 1.5) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              gotItBtn,
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: forgotBtn),
                  const SizedBox(width: 10),
                  Expanded(child: fuzzyBtn),
                ],
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: forgotBtn),
            const SizedBox(width: 10),
            Expanded(child: fuzzyBtn),
            const SizedBox(width: 10),
            Expanded(child: gotItBtn),
          ],
        );
      },
    );
  }
}
