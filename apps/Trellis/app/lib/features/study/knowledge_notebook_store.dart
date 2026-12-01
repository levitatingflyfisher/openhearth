/// Personal Knowledge Notebook and 1-tap reading capture store.
///
/// Captures quotes/facts (Keep), 1-tap recall cards, and open questions
/// flagged for your Steward ("Ask Steward") in the versioned, backed-up
/// `knowledge_captures` Drift table, while instant recall cards also write
/// straight into the reader's My cards course with passage provenance.
library;

import 'package:drift/drift.dart';
import 'package:study_core/study_core.dart' as study;

import '../../db/database.dart';
import 'card_editing.dart';
import 'card_store.dart';

/// What a reader chose to do with a highlighted quote or word in one tap.
enum CaptureKind { note, card, question }

/// One captured note, instant recall card link, or open question for Steward.
class KnowledgeCapture {
  const KnowledgeCapture({
    required this.id,
    required this.kind,
    required this.text,
    required this.workTitle,
    required this.topic,
    required this.createdAtMs,
    this.highlight,
    this.question,
    this.workId,
    this.segmentIdx,
    this.cardItemId,
    this.resolved = false,
  });

  final String id;
  final CaptureKind kind;

  /// The captured passage, quote, or fact.
  final String text;

  /// Focused word or phrase inside [text], when one was tapped.
  final String? highlight;

  /// Explicit question text for [CaptureKind.question] ("Ask Steward").
  final String? question;

  /// Source work id when captured from a book, article, or episode.
  final int? workId;

  /// Display title of the book, article, episode, or course.
  final String workTitle;

  /// Segment index in the source work for 1-tap "Jump Back to Passage".
  final int? segmentIdx;

  /// Grouping topic (subject, course title, or work title).
  final String topic;

  /// Linked card item id in My cards when [kind] is [CaptureKind.card].
  final String? cardItemId;

  final int createdAtMs;
  final bool resolved;

  KnowledgeCapture copyWith({bool? resolved, String? question}) =>
      KnowledgeCapture(
        id: id,
        kind: kind,
        text: text,
        workTitle: workTitle,
        topic: topic,
        createdAtMs: createdAtMs,
        highlight: highlight,
        question: question ?? this.question,
        workId: workId,
        segmentIdx: segmentIdx,
        cardItemId: cardItemId,
        resolved: resolved ?? this.resolved,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'text': text,
    if (highlight != null) 'highlight': highlight,
    if (question != null) 'question': question,
    if (workId != null) 'workId': workId,
    'workTitle': workTitle,
    if (segmentIdx != null) 'segmentIdx': segmentIdx,
    'topic': topic,
    if (cardItemId != null) 'cardItemId': cardItemId,
    'createdAtMs': createdAtMs,
    if (resolved) 'resolved': true,
  };

  static KnowledgeCapture? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final kindName = raw['kind'];
    final text = raw['text'];
    final workTitle = raw['workTitle'];
    final topic = raw['topic'];
    final createdAtMs = raw['createdAtMs'];
    if (id is! String ||
        kindName is! String ||
        text is! String ||
        workTitle is! String ||
        topic is! String ||
        createdAtMs is! int) {
      return null;
    }
    final kind = switch (kindName) {
      'note' => CaptureKind.note,
      'card' => CaptureKind.card,
      'question' => CaptureKind.question,
      _ => null,
    };
    if (kind == null) return null;
    return KnowledgeCapture(
      id: id,
      kind: kind,
      text: text,
      highlight: raw['highlight'] is String ? raw['highlight'] as String : null,
      question: raw['question'] is String ? raw['question'] as String : null,
      workId: raw['workId'] is int ? raw['workId'] as int : null,
      workTitle: workTitle,
      segmentIdx: raw['segmentIdx'] is int ? raw['segmentIdx'] as int : null,
      topic: topic,
      cardItemId: raw['cardItemId'] is String
          ? raw['cardItemId'] as String
          : null,
      createdAtMs: createdAtMs,
      resolved: raw['resolved'] == true,
    );
  }
}

/// Summary of one mastered concept aggregated from any `.ohcourse`.
class MasteredConceptSummary {
  const MasteredConceptSummary({
    required this.courseId,
    required this.courseTitle,
    required this.topic,
    required this.nodeId,
    required this.nodeTitle,
    required this.summary,
    required this.masteredItems,
    required this.totalItems,
    required this.averageStabilityDays,
  });

  final String courseId;
  final String courseTitle;
  final String topic;
  final String nodeId;
  final String nodeTitle;
  final String summary;
  final int masteredItems;
  final int totalItems;
  final double averageStabilityDays;
}

/// All notes, cards, mastered concepts, and open questions under one topic.
class TopicKnowledgeGroup {
  const TopicKnowledgeGroup({
    required this.topic,
    required this.notes,
    required this.cards,
    required this.questions,
    required this.masteredConcepts,
  });

  final String topic;
  final List<KnowledgeCapture> notes;
  final List<KnowledgeCapture> cards;
  final List<KnowledgeCapture> questions;
  final List<MasteredConceptSummary> masteredConcepts;

  int get totalCount =>
      notes.length + cards.length + questions.length + masteredConcepts.length;
}

/// Full cross-book and cross-course Knowledge Notebook view for one reader.
class KnowledgeNotebookSnapshot {
  const KnowledgeNotebookSnapshot({
    required this.entries,
    required this.masteredConcepts,
    required this.byTopic,
    required this.ledgerWordCount,
    required this.audioCaptureCount,
  });

  final List<KnowledgeCapture> entries;
  final List<MasteredConceptSummary> masteredConcepts;
  final List<TopicKnowledgeGroup> byTopic;
  final int ledgerWordCount;
  final int audioCaptureCount;

  List<KnowledgeCapture> get notes =>
      entries.where((e) => e.kind == CaptureKind.note).toList();

  List<KnowledgeCapture> get cards =>
      entries.where((e) => e.kind == CaptureKind.card).toList();

  List<KnowledgeCapture> get openQuestions => entries
      .where((e) => e.kind == CaptureKind.question && !e.resolved)
      .toList();

  List<KnowledgeCapture> get allQuestions =>
      entries.where((e) => e.kind == CaptureKind.question).toList();

  bool get isEmpty => entries.isEmpty && masteredConcepts.isEmpty;
}

const _stopWords = <String>{
  'about', 'above', 'after', 'again', 'against', 'almost', 'alone', 'along',
  'already', 'also', 'although', 'always', 'among', 'another', 'around',
  'because', 'before', 'being', 'below', 'between', 'could', 'during', 'every',
  'first', 'found', 'from', 'great', 'have', 'into', 'just', 'large', 'later',
  'might', 'more', 'most', 'never', 'other', 'over', 'people', 'really',
  'should', 'since', 'small', 'some', 'still', 'such', 'than', 'that', 'their',
  'them', 'then', 'there', 'these', 'they', 'thing', 'think', 'this', 'those',
  'through', 'under', 'until', 'very', 'water', 'were', 'what', 'when',
  'where', 'which', 'while', 'with', 'without', 'would', 'your',
};

/// Builds a valid 1-tap cloze card draft from [sentence].
///
/// When [focusWord] appears in [sentence], hides [focusWord]. Otherwise picks
/// the strongest content word in [sentence] so a 1-tap highlight immediately
/// becomes a studyable cloze card without manual `{{c1::...}}` editing.
String smartClozeDraft(String sentence, {String? focusWord}) {
  final clean = sentence.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (clean.isEmpty) return '';
  final focus = focusWord?.trim() ?? '';
  if (focus.isNotEmpty) {
    final drafted = clozeFromSentence(clean, focus);
    if (drafted != clean) return drafted;
  }
  final matches = RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(clean);
  RegExpMatch? best;
  var bestScore = -1;
  for (final m in matches) {
    final token = m.group(0)!;
    final lower = token.toLowerCase();
    var score = token.length;
    if (_stopWords.contains(lower)) score -= 6;
    if (m.start > 0 && token[0].toUpperCase() == token[0] &&
        token[0].toLowerCase() != token[0]) {
      score += 3;
    }
    if (score > bestScore) {
      bestScore = score;
      best = m;
    }
  }
  if (best == null) return '{{c1::$clean}}';
  return blankSelection(clean, best.start, best.end);
}

/// Persists and aggregates captured notes, 1-tap cards, and Steward questions.
class KnowledgeNotebookStore {
  const KnowledgeNotebookStore(this.db);

  final AppDatabase db;

  static KnowledgeCapture _fromRow(KnowledgeCaptureRow row) => KnowledgeCapture(
        id: row.id,
        kind: switch (row.kind) {
          'card' => CaptureKind.card,
          'question' => CaptureKind.question,
          _ => CaptureKind.note,
        },
        text: row.textBody,
        highlight: row.highlight,
        question: row.question,
        workId: row.workId,
        workTitle: row.workTitle,
        segmentIdx: row.segmentIdx,
        topic: row.topic,
        cardItemId: row.cardItemId,
        createdAtMs: row.createdAtMs,
        resolved: row.resolved,
      );

  Future<List<KnowledgeCapture>> entriesOf(int profileId) async {
    final rows = await (db.select(db.knowledgeCaptures)
          ..where((k) => k.profileId.equals(profileId))
          ..orderBy([(k) => OrderingTerm.desc(k.createdAtMs)]))
        .get();
    return [for (final r in rows) _fromRow(r)];
  }

  Future<void> _insertEntry(int profileId, KnowledgeCapture entry) =>
      db.into(db.knowledgeCaptures).insertOnConflictUpdate(
            KnowledgeCapturesCompanion.insert(
              id: entry.id,
              profileId: profileId,
              kind: entry.kind.name,
              textBody: entry.text,
              highlight: Value(entry.highlight),
              question: Value(entry.question),
              workId: Value(entry.workId),
              workTitle: entry.workTitle,
              segmentIdx: Value(entry.segmentIdx),
              topic: entry.topic,
              cardItemId: Value(entry.cardItemId),
              createdAtMs: entry.createdAtMs,
              resolved: Value(entry.resolved),
            ),
          );

  String _nextId(String prefix, int nowMs, Set<String> taken) {
    final base = '$prefix-$nowMs';
    if (!taken.contains(base)) return base;
    var n = 2;
    while (taken.contains('$base-$n')) {
      n++;
    }
    return '$base-$n';
  }

  /// Saves a highlighted quote or fact as a Keep note in the Knowledge Notebook.
  Future<KnowledgeCapture> captureNote({
    required int profileId,
    required String text,
    required String workTitle,
    String? highlight,
    int? workId,
    int? segmentIdx,
    String? topic,
    int? nowMs,
  }) async {
    final clean = text.trim();
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final current = await entriesOf(profileId);
    final entry = KnowledgeCapture(
      id: _nextId('note', ts, {for (final e in current) e.id}),
      kind: CaptureKind.note,
      text: clean,
      highlight: highlight?.trim().isEmpty ?? true ? null : highlight!.trim(),
      workId: workId,
      workTitle: workTitle.trim().isEmpty ? 'Reading' : workTitle.trim(),
      segmentIdx: segmentIdx,
      topic: _resolveTopic(topic, workTitle),
      createdAtMs: ts,
    );
    await _insertEntry(profileId, entry);
    return entry;
  }

  /// Turns a reading passage into an instant smart cloze card in My cards AND
  /// logs it in the Knowledge Notebook with full source-passage metadata.
  Future<KnowledgeCapture> captureQuickCard({
    required int profileId,
    required String sentence,
    required String workTitle,
    String? focusWord,
    int? workId,
    int? segmentIdx,
    String? topic,
    int? nowMs,
  }) async {
    final clean = sentence.trim();
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final clozeText = smartClozeDraft(clean, focusWord: focusWord);
    final sourceLabel = segmentIdx == null
        ? workTitle.trim()
        : '${workTitle.trim()} · Passage ${segmentIdx + 1}';
    final draft = CardDraft.cloze(
      clozeText,
      sources: [
        if (sourceLabel.isNotEmpty) sourceLabel,
        clean,
      ],
    );
    final courseRowId = await addToMyCards(
      db,
      profileId,
      draft,
      now: () => ts,
    );
    final row = await db.studyDao.courseRowById(courseRowId);
    String? cardItemId;
    if (row != null) {
      final items = study.parseCourseString(row.raw).nodes.last.items;
      if (items.isNotEmpty) cardItemId = items.last.id;
    }

    final current = await entriesOf(profileId);
    final entry = KnowledgeCapture(
      id: _nextId('card', ts, {for (final e in current) e.id}),
      kind: CaptureKind.card,
      text: clean,
      highlight: focusWord?.trim().isEmpty ?? true ? null : focusWord!.trim(),
      workId: workId,
      workTitle: workTitle.trim().isEmpty ? 'Reading' : workTitle.trim(),
      segmentIdx: segmentIdx,
      topic: _resolveTopic(topic, workTitle),
      cardItemId: cardItemId,
      createdAtMs: ts,
    );
    await _insertEntry(profileId, entry);
    return entry;
  }

  /// Flags an open question from reading for your Steward ("Ask Steward").
  Future<KnowledgeCapture> captureQuestion({
    required int profileId,
    required String passage,
    required String workTitle,
    String? question,
    String? highlight,
    int? workId,
    int? segmentIdx,
    String? topic,
    int? nowMs,
  }) async {
    final cleanPassage = passage.trim();
    final cleanFocus = highlight?.trim() ?? '';
    final cleanQuestion = (question?.trim().isNotEmpty ?? false)
        ? question!.trim()
        : (cleanFocus.isNotEmpty
            ? 'Explain “$cleanFocus” in this context.'
            : 'Unpack the key claim in this passage.');
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final current = await entriesOf(profileId);
    final entry = KnowledgeCapture(
      id: _nextId('ask', ts, {for (final e in current) e.id}),
      kind: CaptureKind.question,
      text: cleanPassage,
      highlight: cleanFocus.isEmpty ? null : cleanFocus,
      question: cleanQuestion,
      workId: workId,
      workTitle: workTitle.trim().isEmpty ? 'Reading' : workTitle.trim(),
      segmentIdx: segmentIdx,
      topic: _resolveTopic(topic, workTitle),
      createdAtMs: ts,
    );
    await _insertEntry(profileId, entry);
    return entry;
  }

  /// Marks an "Ask Steward" question resolved or open again.
  Future<void> setQuestionResolved(
      int profileId, String id, bool resolved) async {
    await (db.update(db.knowledgeCaptures)
          ..where((k) => k.profileId.equals(profileId) & k.id.equals(id)))
        .write(KnowledgeCapturesCompanion(resolved: Value(resolved)));
  }

  /// Deletes a notebook entry by id.
  Future<void> removeEntry(int profileId, String id) async {
    await (db.delete(db.knowledgeCaptures)
          ..where((k) => k.profileId.equals(profileId) & k.id.equals(id)))
        .go();
  }

  /// Aggregates highlights, notes, open questions, and mastered concepts
  /// across every book and course for [profileId], grouped by topic.
  Future<KnowledgeNotebookSnapshot> loadSnapshot(
    int profileId, {
    required int todayEpochDay,
  }) async {
    final entries = await entriesOf(profileId);
    final words = await db.ledgerDao.wordsOf(profileId);
    final audioCaptures = await db.capturesDao.capturesOfProfile(profileId);
    final courseRows = await db.studyDao.coursesOf(profileId);

    final masteredConcepts = <MasteredConceptSummary>[];
    for (final row in courseRows) {
      study.Course course;
      try {
        course = study.parseCourseString(row.raw);
      } on FormatException {
        continue;
      }
      final cards = await db.studyDao.loadCards(row.id);
      final progressMap = {
        for (final e in cards.entries) e.key: e.value.progress,
      };
      final topic = course.subject.trim().isNotEmpty
          ? course.subject.trim()
          : course.title;
      for (final node in course.nodes) {
        if (node.items.isEmpty) continue;
        final prog = study.nodeProgress(node, progressMap, todayEpochDay);
        if (prog.mastered == 0) continue;
        var stabilitySum = 0.0;
        var stabilityCount = 0;
        for (final it in node.items) {
          final c = cards[it.id];
          if (c?.fsrs != null && c!.fsrs!.stability > 0) {
            stabilitySum += c.fsrs!.stability;
            stabilityCount++;
          } else if (c?.classic != null && c!.classic!.intervalDays > 0) {
            stabilitySum += c.classic!.intervalDays.toDouble();
            stabilityCount++;
          }
        }
        masteredConcepts.add(
          MasteredConceptSummary(
            courseId: course.id,
            courseTitle: course.title,
            topic: topic,
            nodeId: node.id,
            nodeTitle: node.title,
            summary: node.summary,
            masteredItems: prog.mastered,
            totalItems: prog.total,
            averageStabilityDays:
                stabilityCount == 0 ? 0 : stabilitySum / stabilityCount,
          ),
        );
      }
    }

    final topicNames = <String>{
      for (final e in entries) e.topic,
      for (final m in masteredConcepts) m.topic,
    }.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    final groups = <TopicKnowledgeGroup>[
      for (final topic in topicNames)
        TopicKnowledgeGroup(
          topic: topic,
          notes: entries
              .where((e) => e.topic == topic && e.kind == CaptureKind.note)
              .toList(),
          cards: entries
              .where((e) => e.topic == topic && e.kind == CaptureKind.card)
              .toList(),
          questions: entries
              .where((e) => e.topic == topic && e.kind == CaptureKind.question)
              .toList(),
          masteredConcepts:
              masteredConcepts.where((m) => m.topic == topic).toList(),
        ),
    ];

    return KnowledgeNotebookSnapshot(
      entries: entries,
      masteredConcepts: masteredConcepts,
      byTopic: groups,
      ledgerWordCount: words.length,
      audioCaptureCount: audioCaptures.length,
    );
  }

  static String _resolveTopic(String? topic, String workTitle) {
    final t = topic?.trim() ?? '';
    if (t.isNotEmpty) return t;
    final w = workTitle.trim();
    return w.isEmpty ? 'General' : w;
  }
}
