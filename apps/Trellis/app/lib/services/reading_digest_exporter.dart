/// Local-first Reading-to-Steward Intelligence Bridge (Domovoi).
///
/// Builds a compact, token-efficient Reading & Mastery Digest directly from
/// Trellis's local SQLite database without ever touching the network:
///   1. Domovoi JSONL event stream (`trellis_reading_digest.jsonl`)
///      carrying `act: "trellis:digest:<date>"` and `src: "trellis"`.
///   2. Human/LLM Markdown Brief (`trellis_reading_brief.md`) strictly capped
///      under 800 tokens for local Steward or Domovoi ingestion.
library;

import 'dart:convert';

import 'package:study_core/study_core.dart' as study;

import '../db/database.dart';
import '../features/intake/paste_intake.dart' show epochDayUtcNow;
import '../features/study/knowledge_notebook_store.dart';

/// DeviceSettings key toggling automatic Steward digest readiness.
const String stewardDigestEnabledKey = 'steward_digest_enabled';

/// Default export file names.
const String kDigestJsonlFileName = 'trellis_reading_digest.jsonl';
const String kDigestMarkdownFileName = 'trellis_reading_brief.md';

/// Active book, article, podcast, or course included in a digest.
class DigestWork {
  const DigestWork({
    required this.title,
    required this.kind,
    required this.progressPct,
    this.topic,
  });

  final String title;
  final String kind;
  final int progressPct;
  final String? topic;

  Map<String, Object?> toJson() => {
    'title': title,
    'kind': kind,
    'progress_pct': progressPct,
    if (topic != null && topic!.isNotEmpty) 'topic': topic,
  };
}

/// Recent captured highlight, note, or kept word with source attribution.
class DigestHighlight {
  const DigestHighlight({
    required this.text,
    required this.source,
    required this.kind,
    this.topic,
  });

  final String text;
  final String source;
  final String kind;
  final String? topic;

  Map<String, Object?> toJson() => {
    'text': text,
    'source': source,
    'kind': kind,
    if (topic != null && topic!.isNotEmpty) 'topic': topic,
  };
}

/// Mastered concept summary emitted for Steward context.
class DigestConcept {
  const DigestConcept({
    required this.title,
    required this.courseTitle,
    required this.topic,
    required this.stabilityDays,
  });

  final String title;
  final String courseTitle;
  final String topic;
  final int stabilityDays;

  Map<String, Object?> toJson() => {
    'title': title,
    'course': courseTitle,
    'topic': topic,
    'stability_days': stabilityDays,
  };
}

/// Open question flagged via "Ask Steward" while reading.
class DigestQuestion {
  const DigestQuestion({
    required this.id,
    required this.question,
    required this.passage,
    required this.source,
    required this.topic,
    required this.createdAtIso,
  });

  final String id;
  final String question;
  final String passage;
  final String source;
  final String topic;
  final String createdAtIso;

  Map<String, Object?> toJson() => {
    'id': id,
    'question': question,
    'passage': passage,
    'source': source,
    'topic': topic,
    'created_at': createdAtIso,
  };
}

/// Complete local-first reading and mastery digest for one date.
class ReadingDigest {
  const ReadingDigest({
    required this.dateIso,
    required this.generatedAtIso,
    required this.profileName,
    required this.activeWorks,
    required this.recentHighlights,
    required this.masteredConcepts,
    required this.stewardQuestions,
  });

  final String dateIso;
  final String generatedAtIso;
  final String profileName;
  final List<DigestWork> activeWorks;
  final List<DigestHighlight> recentHighlights;
  final List<DigestConcept> masteredConcepts;
  final List<DigestQuestion> stewardQuestions;

  bool get isEmpty =>
      activeWorks.isEmpty &&
      recentHighlights.isEmpty &&
      masteredConcepts.isEmpty &&
      stewardQuestions.isEmpty;
}

/// Local-first exporter connecting Trellis reading activity to Domovoi.
class ReadingDigestExporter {
  const ReadingDigestExporter(this.db);

  final AppDatabase db;

  /// Reads whether the Steward Reading Digest toggle is enabled on this device.
  static Future<bool> isEnabled(AppDatabase db) async =>
      await db.deviceSettingsDao.read(stewardDigestEnabledKey) == 'on';

  /// Writes the Steward Reading Digest toggle to local device settings.
  static Future<void> setEnabled(AppDatabase db, bool enabled) =>
      db.deviceSettingsDao.write(stewardDigestEnabledKey, enabled ? 'on' : 'off');

  /// Conservative token estimator (roughly 1 token per 3.6 chars / 0.75 words).
  static int estimateTokens(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    final words = trimmed.split(RegExp(r'\s+')).length;
    final byChars = (trimmed.length / 3.6).ceil();
    final byWords = (words * 1.35).ceil();
    return byChars > byWords ? byChars : byWords;
  }

  /// Collects active books/courses, recent highlights, mastered concepts, and
  /// open Steward questions for [profile] purely from local SQLite tables.
  Future<ReadingDigest> buildDigest(
    Profile profile, {
    DateTime? now,
    int maxWorks = 6,
    int maxHighlights = 8,
    int maxConcepts = 8,
    int maxQuestions = 8,
  }) async {
    final clock = (now ?? DateTime.now()).toUtc();
    final dateIso = _formatDate(clock);
    final generatedAtIso = clock.toIso8601String();
    final todayEpochDay = now == null
        ? epochDayUtcNow()
        : clock.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

    final store = KnowledgeNotebookStore(db);
    final snapshot = await store.loadSnapshot(
      profile.id,
      todayEpochDay: todayEpochDay,
    );

    // 1. Active reading works and courses.
    final activeWorks = <DigestWork>[];
    final works = await db.spineDao.worksOf(profile.id);
    final workTitles = {for (final w in works) w.id: w.title};
    final keptWorks = works
        .where((w) => w.kind != keptCopyKind && w.finishedEpochDay == null)
        .toList()
      ..sort((a, b) => b.firstSeenEpochDay.compareTo(a.firstSeenEpochDay));

    for (final w in keptWorks.take(maxWorks)) {
      final segs = await db.spineDao.segmentsOf(w.id);
      final pos = await db.spineDao.position(
        profileId: profile.id,
        workId: w.id,
      );
      final pct = segs.isEmpty || pos == null
          ? 0
          : (((pos.segmentIdx + 1) / segs.length) * 100).round().clamp(0, 100);
      activeWorks.add(
        DigestWork(
          title: w.title,
          kind: w.kind,
          progressPct: pct,
        ),
      );
    }

    final courseRows = await db.studyDao.coursesOf(profile.id);
    for (final row in courseRows) {
      if (activeWorks.length >= maxWorks + 3) break;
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
      var total = 0;
      var mastered = 0;
      for (final n in course.nodes) {
        final p = study.nodeProgress(n, progressMap, todayEpochDay);
        total += p.total;
        mastered += p.mastered;
      }
      final pct = total == 0 ? 0 : ((mastered / total) * 100).round();
      activeWorks.add(
        DigestWork(
          title: course.title,
          kind: 'course',
          progressPct: pct,
          topic: course.subject.isNotEmpty ? course.subject : null,
        ),
      );
    }

    // 2. Recent highlights (notebook notes/cards, audio captures, ledger words).
    final highlights = <DigestHighlight>[];
    for (final entry in snapshot.entries) {
      if (entry.kind == CaptureKind.question) continue;
      if (highlights.length >= maxHighlights) break;
      highlights.add(
        DigestHighlight(
          text: _trimSnippet(entry.text, 180),
          source: entry.workTitle,
          kind: entry.kind.name,
          topic: entry.topic,
        ),
      );
    }

    if (highlights.length < maxHighlights) {
      final words = await db.ledgerDao.wordsOf(profile.id);
      for (final w in words) {
        if (highlights.length >= maxHighlights) break;
        highlights.add(
          DigestHighlight(
            text: w.word,
            source: w.sourceWorkId == null
                ? 'Word ledger'
                : (workTitles[w.sourceWorkId] ?? 'Word ledger'),
            kind: 'word',
          ),
        );
      }
    }

    // 3. Mastered concepts.
    final concepts = [
      for (final m in snapshot.masteredConcepts.take(maxConcepts))
        DigestConcept(
          title: m.nodeTitle,
          courseTitle: m.courseTitle,
          topic: m.topic,
          stabilityDays: m.averageStabilityDays.round(),
        ),
    ];

    // 4. Open "Ask Steward" questions.
    final questions = [
      for (final q in snapshot.openQuestions.take(maxQuestions))
        DigestQuestion(
          id: q.id,
          question: q.question ?? 'Explain this passage.',
          passage: _trimSnippet(q.text, 200),
          source: q.workTitle,
          topic: q.topic,
          createdAtIso: DateTime.fromMillisecondsSinceEpoch(
            q.createdAtMs,
            isUtc: true,
          ).toIso8601String(),
        ),
    ];

    return ReadingDigest(
      dateIso: dateIso,
      generatedAtIso: generatedAtIso,
      profileName: profile.name,
      activeWorks: activeWorks,
      recentHighlights: highlights,
      masteredConcepts: concepts,
      stewardQuestions: questions,
    );
  }

  /// Renders the Domovoi JSONL event stream (`trellis_reading_digest.jsonl`).
  ///
  /// Line 1 is the day's summary digest event (`act: "trellis:digest:<date>"`,
  /// `src: "trellis"`). Any open "Ask Steward" questions follow as individual
  /// Domovoi-compatible event lines so your Steward can index and resolve each one.
  static String toJsonl(ReadingDigest digest) {
    final lines = <String>[];
    final summaryText = _compactDigestLine(digest);
    final digestEvent = <String, Object?>{
      'act': 'trellis:digest:${digest.dateIso}',
      'src': 'trellis',
      'ts': digest.generatedAtIso,
      'kind': 'digest',
      'profile': digest.profileName,
      'active_works': [for (final w in digest.activeWorks) w.toJson()],
      'recent_highlights': [
        for (final h in digest.recentHighlights) h.toJson(),
      ],
      'mastered_concepts': [
        for (final c in digest.masteredConcepts) c.toJson(),
      ],
      'steward_questions': [
        for (final q in digest.stewardQuestions) q.toJson(),
      ],
      'text': summaryText,
    };
    lines.add(json.encode(digestEvent));

    for (final q in digest.stewardQuestions) {
      final qEvent = <String, Object?>{
        'act': 'trellis:question:${digest.dateIso}:${q.id}',
        'src': 'trellis',
        'ts': q.createdAtIso,
        'kind': 'question',
        'project': q.topic,
        'source': q.source,
        'text': '[Ask Steward | ${q.source}] ${q.question} (Passage: ${q.passage})',
      };
      lines.add(json.encode(qEvent));
    }

    return '${lines.join('\n')}\n';
  }

  /// Renders a compact Human/LLM Markdown Brief (`trellis_reading_brief.md`)
  /// strictly bounded under [maxTokens] (default 800 tokens).
  static String toMarkdownBrief(ReadingDigest digest, {int maxTokens = 800}) {
    final sections = <String>[
      '# Trellis Reading Brief (${digest.dateIso})',
      'Reader: ${digest.profileName} | Local-first Steward digest',
    ];

    if (digest.isEmpty) {
      sections.add(
        '\nNo reading activity, highlights, or open questions recorded yet.',
      );
      return '${sections.join('\n')}\n';
    }

    if (digest.stewardQuestions.isNotEmpty) {
      final buf = StringBuffer('\n## Ask Steward (Open Questions)\n');
      for (final q in digest.stewardQuestions) {
        buf.writeln(
          '- **${q.source} (${q.topic}):** ${q.question} '
          '[_${_trimSnippet(q.passage, 110)}_]',
        );
      }
      sections.add(buf.toString().trimRight());
    }

    if (digest.activeWorks.isNotEmpty) {
      final buf = StringBuffer('\n## Active Reading & Courses\n');
      for (final w in digest.activeWorks) {
        final topicPart = w.topic == null ? '' : ', ${w.topic}';
        buf.writeln('- **${w.title}** (${w.kind}$topicPart): ${w.progressPct}%');
      }
      sections.add(buf.toString().trimRight());
    }

    if (digest.recentHighlights.isNotEmpty) {
      final buf = StringBuffer('\n## Recent Highlights & Notes\n');
      for (final h in digest.recentHighlights) {
        buf.writeln('- [${h.source}] ${_trimSnippet(h.text, 130)}');
      }
      sections.add(buf.toString().trimRight());
    }

    if (digest.masteredConcepts.isNotEmpty) {
      final buf = StringBuffer('\n## Newly Mastered Concepts\n');
      for (final c in digest.masteredConcepts) {
        final stab = c.stabilityDays > 0 ? ', ${c.stabilityDays}d stability' : '';
        buf.writeln('- **${c.title}** (${c.courseTitle}$stab)');
      }
      sections.add(buf.toString().trimRight());
    }

    final raw = '${sections.join('\n')}\n';
    if (estimateTokens(raw) < maxTokens) return raw;

    // Trim gracefully line by line so the brief strictly stays under maxTokens.
    final lines = raw.trimRight().split('\n');
    const footer = '\n_(Trimmed to stay under token budget.)_\n';
    final kept = <String>[];
    for (final line in lines) {
      final candidate = '${[...kept, line].join('\n')}$footer';
      if (estimateTokens(candidate) >= maxTokens) break;
      kept.add(line);
    }
    return '${kept.join('\n')}$footer';
  }

  static String _compactDigestLine(ReadingDigest d) {
    final parts = <String>[
      'Trellis reading digest (${d.dateIso}) for ${d.profileName}:',
      '${d.activeWorks.length} active works,',
      '${d.recentHighlights.length} highlights,',
      '${d.masteredConcepts.length} mastered concepts,',
      '${d.stewardQuestions.length} open Steward questions.',
    ];
    return parts.join(' ');
  }

  static String _formatDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String _trimSnippet(String text, int maxChars) {
    final clean = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars - 3).trimRight()}...';
  }
}
