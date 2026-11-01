/// Knowledge Notebook ("What I Know"): gathers every captured highlight,
/// 1-tap recall card, mastered concept, and open "Ask Steward" question across
/// all books and courses, grouped by topic.
library;

import 'package:flutter/material.dart';

import '../../db/database.dart' hide Alignment;
import '../backup/backup_gateway.dart';
import '../intake/paste_intake.dart' show epochDayUtcNow;
import '../reader/reader_doors.dart';
import '../reader/reader_screen.dart';
import '../shared/capped_body.dart';
import 'knowledge_notebook_store.dart';
import 'reading_digest_sheet.dart';

enum _NotebookFilter { all, notes, mastered, questions }

class KnowledgeNotebookScreen extends StatefulWidget {
  const KnowledgeNotebookScreen({
    super.key,
    required this.db,
    required this.profile,
    this.readerDoors,
    this.gateway,
  });

  final AppDatabase db;
  final Profile profile;
  final ReaderDoors? readerDoors;
  final BackupGateway? gateway;

  @override
  State<KnowledgeNotebookScreen> createState() =>
      _KnowledgeNotebookScreenState();
}

class _KnowledgeNotebookScreenState extends State<KnowledgeNotebookScreen> {
  late final KnowledgeNotebookStore _store = KnowledgeNotebookStore(widget.db);
  KnowledgeNotebookSnapshot? _snapshot;
  _NotebookFilter _filter = _NotebookFilter.all;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final snap = await _store.loadSnapshot(
      widget.profile.id,
      todayEpochDay: epochDayUtcNow(),
    );
    if (!mounted) return;
    setState(() => _snapshot = snap);
  }

  Future<void> _jumpToPassage(KnowledgeCapture entry) async {
    final workId = entry.workId;
    if (workId == null) return;
    final work = await widget.db.spineDao.workById(workId);
    if (work == null || !mounted) return;
    final segs = await widget.db.spineDao.segmentsOf(workId);
    final pos = await widget.db.spineDao.position(
      profileId: widget.profile.id,
      workId: workId,
    );
    if (!mounted) return;
    final doors = widget.readerDoors;
    if (doors != null) {
      await doors.open(
        context,
        db: widget.db,
        profileId: widget.profile.id,
        work: work,
        position: pos,
        segmentCount: segs.length,
        startSegmentIdx: entry.segmentIdx,
        openOnPage: true,
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(
          db: widget.db,
          profileId: widget.profile.id,
          work: work,
          startSegmentIdx: entry.segmentIdx,
          openOnPage: true,
        ),
      ),
    );
  }

  Future<void> _promoteToCard(KnowledgeCapture entry) async {
    await _store.captureQuickCard(
      profileId: widget.profile.id,
      sentence: entry.text,
      workTitle: entry.workTitle,
      focusWord: entry.highlight,
      workId: entry.workId,
      segmentIdx: entry.segmentIdx,
      topic: entry.topic,
    );
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Added recall card to My cards.')),
      );
  }

  Future<void> _toggleResolved(KnowledgeCapture entry) async {
    await _store.setQuestionResolved(
      widget.profile.id,
      entry.id,
      !entry.resolved,
    );
    await _load();
  }

  Future<void> _deleteEntry(KnowledgeCapture entry) async {
    await _store.removeEntry(widget.profile.id, entry.id);
    await _load();
  }

  Future<void> _openDigest() => showReadingDigestSheet(
        context,
        db: widget.db,
        profile: widget.profile,
        gateway: widget.gateway,
      );

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('What I Know'),
        actions: [
          TextButton.icon(
            key: const Key('notebook-export-digest'),
            onPressed: _openDigest,
            icon: const Icon(Icons.summarize_outlined),
            label: const Text('Steward brief'),
          ),
        ],
      ),
      body: CappedBody(
        child: switch (snap) {
          null => const Center(child: CircularProgressIndicator()),
          _ when snap.isEmpty => _EmptyNotebook(onOpenDigest: _openDigest),
          _ => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _summaryStrip(snap, theme),
                _filterRow(snap),
                Expanded(child: _topicList(snap, theme)),
              ],
            ),
        },
      ),
    );
  }

  Widget _summaryStrip(KnowledgeNotebookSnapshot snap, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        '${snap.notes.length} notes · '
        '${snap.masteredConcepts.length} mastered concepts · '
        '${snap.openQuestions.length} open Steward questions',
        key: const Key('notebook-summary'),
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _filterRow(KnowledgeNotebookSnapshot snap) {
    Widget chip(_NotebookFilter value, String label) => ChoiceChip(
          key: Key('notebook-filter-${value.name}'),
          label: Text(label),
          selected: _filter == value,
          onSelected: (_) => setState(() => _filter = value),
        );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          chip(_NotebookFilter.all, 'All'),
          const SizedBox(width: 8),
          chip(_NotebookFilter.notes, 'Notes (${snap.notes.length + snap.cards.length})'),
          const SizedBox(width: 8),
          chip(_NotebookFilter.mastered, 'Mastered (${snap.masteredConcepts.length})'),
          const SizedBox(width: 8),
          chip(_NotebookFilter.questions, 'Ask Steward (${snap.openQuestions.length})'),
        ],
      ),
    );
  }

  Widget _topicList(KnowledgeNotebookSnapshot snap, ThemeData theme) {
    final visibleGroups = <TopicKnowledgeGroup>[];
    for (final g in snap.byTopic) {
      final hasNotes = g.notes.isNotEmpty || g.cards.isNotEmpty;
      final hasMastered = g.masteredConcepts.isNotEmpty;
      final hasQuestions = g.questions.isNotEmpty;
      final include = switch (_filter) {
        _NotebookFilter.all => true,
        _NotebookFilter.notes => hasNotes,
        _NotebookFilter.mastered => hasMastered,
        _NotebookFilter.questions => hasQuestions,
      };
      if (include) visibleGroups.add(g);
    }

    if (visibleGroups.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Nothing under this filter yet.',
            style: theme.textTheme.bodyLarge,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      itemCount: visibleGroups.length,
      itemBuilder: (context, idx) {
        final group = visibleGroups[idx];
        return _topicSection(group, theme);
      },
    );
  }

  Widget _topicSection(TopicKnowledgeGroup group, ThemeData theme) {
    final showNotes =
        _filter == _NotebookFilter.all || _filter == _NotebookFilter.notes;
    final showMastered =
        _filter == _NotebookFilter.all || _filter == _NotebookFilter.mastered;
    final showQuestions =
        _filter == _NotebookFilter.all || _filter == _NotebookFilter.questions;

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              group.topic,
              key: Key('notebook-topic-${group.topic}'),
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (showQuestions)
            for (final q in group.questions) _questionCard(q, theme),
          if (showNotes) ...[
            for (final n in group.notes) _captureCard(n, theme),
            for (final c in group.cards) _captureCard(c, theme),
          ],
          if (showMastered)
            for (final m in group.masteredConcepts) _masteredCard(m, theme),
        ],
      ),
    );
  }

  Widget _captureCard(KnowledgeCapture entry, ThemeData theme) {
    final isCard = entry.kind == CaptureKind.card;
    return Card(
      key: Key('notebook-entry-${entry.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isCard ? Icons.style_outlined : Icons.bookmark_outline,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    isCard
                        ? '${entry.workTitle} · Recall card'
                        : '${entry.workTitle} · Note',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => _deleteEntry(entry),
                ),
              ],
            ),
            Text(entry.text, style: theme.textTheme.bodyLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (!isCard)
                  TextButton.icon(
                    key: Key('notebook-make-card-${entry.id}'),
                    onPressed: () => _promoteToCard(entry),
                    icon: const Icon(Icons.bolt_outlined, size: 18),
                    label: const Text('Turn into card'),
                  ),
                if (entry.workId != null)
                  TextButton.icon(
                    key: Key('notebook-jump-${entry.id}'),
                    onPressed: () => _jumpToPassage(entry),
                    icon: const Icon(Icons.menu_book_outlined, size: 18),
                    label: const Text('Jump back'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _questionCard(KnowledgeCapture entry, ThemeData theme) {
    return Card(
      key: Key('notebook-question-${entry.id}'),
      color: entry.resolved
          ? theme.colorScheme.surfaceContainerLow
          : theme.colorScheme.secondaryContainer,
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  entry.resolved
                      ? Icons.check_circle_outline
                      : Icons.help_outline,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    entry.resolved
                        ? 'Asked Steward (resolved) · ${entry.workTitle}'
                        : 'Ask Steward · ${entry.workTitle}',
                    style: theme.textTheme.labelMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => _deleteEntry(entry),
                ),
              ],
            ),
            if (entry.question != null) ...[
              Text(
                entry.question!,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
            ],
            Text(
              '“${entry.text}”',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton.icon(
                  key: Key('notebook-resolve-${entry.id}'),
                  onPressed: () => _toggleResolved(entry),
                  icon: Icon(
                    entry.resolved ? Icons.replay : Icons.check,
                    size: 18,
                  ),
                  label: Text(entry.resolved ? 'Reopen' : 'Mark answered'),
                ),
                if (entry.workId != null)
                  TextButton.icon(
                    onPressed: () => _jumpToPassage(entry),
                    icon: const Icon(Icons.menu_book_outlined, size: 18),
                    label: const Text('Jump back'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _masteredCard(MasteredConceptSummary m, ThemeData theme) {
    final stab = m.averageStabilityDays > 0
        ? ' · ~${m.averageStabilityDays.round()}d stability'
        : '';
    return Card(
      key: Key('notebook-mastered-${m.courseId}-${m.nodeId}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(Icons.verified_outlined, color: theme.colorScheme.primary),
        title: Text(m.nodeTitle),
        subtitle: Text(
          '${m.courseTitle} · ${m.masteredItems}/${m.totalItems} mastered$stab',
        ),
      ),
    );
  }
}

class _EmptyNotebook extends StatelessWidget {
  const _EmptyNotebook({required this.onOpenDigest});

  final VoidCallback onOpenDigest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.auto_stories_outlined,
                size: 56,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                'Your Knowledge Notebook is ready.',
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Hold any word while reading to keep a note, draft a 1-tap '
                'recall card, or flag a question for your Steward. Mastered '
                'course concepts gather here automatically.',
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              OutlinedButton.icon(
                onPressed: onOpenDigest,
                icon: const Icon(Icons.summarize_outlined),
                label: const Text('Preview Steward brief'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
