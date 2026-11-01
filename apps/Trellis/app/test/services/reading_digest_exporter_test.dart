import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_core/study_core.dart' as study;
import 'package:trellis/db/database.dart';
import 'package:trellis/features/study/knowledge_notebook_store.dart';
import 'package:trellis/services/reading_digest_exporter.dart';

void main() {
  late AppDatabase db;
  late Profile profile;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final id = await db.profilesDao.create('Ada');
    profile = (await db.profilesDao.all()).firstWhere((p) => p.id == id);
  });

  tearDown(() => db.close());

  String sampleCourseJson() => json.encode({
    'schemaVersion': '1.0',
    'id': 'signals-101',
    'title': 'Signals & Systems',
    'subject': 'Engineering',
    'nodes': [
      {
        'id': 'nyquist',
        'title': 'Nyquist Sampling',
        'summary': 'Sample at twice the highest frequency.',
        'intake': 'A bandlimited signal is reconstructed without aliasing.',
        'items': [
          {
            'id': 'nyq-1',
            'type': 'cloze',
            'rung': 1,
            'text': 'Sample at {{c1::twice}} the bandwidth.',
            'answers': {'c1': 'twice'},
          },
        ],
      },
    ],
  });

  test('isEnabled defaults false and persists toggle changes locally', () async {
    expect(await ReadingDigestExporter.isEnabled(db), isFalse);
    await ReadingDigestExporter.setEnabled(db, true);
    expect(await ReadingDigestExporter.isEnabled(db), isTrue);
    await ReadingDigestExporter.setEnabled(db, false);
    expect(await ReadingDigestExporter.isEnabled(db), isFalse);
  });

  test(
    'buildDigest and toJsonl emit valid Domovoi JSONL events with '
    'active works, highlights, mastered concepts, and Ask Steward questions',
    () async {
      final workId = await db.spineDao.insertWork(
        profileId: profile.id,
        kind: 'book',
        title: 'The Sovereign Household',
        persistence: 'kept',
        firstSeenEpochDay: 20400,
        lang: 'en',
      );
      await db.spineDao.insertSegments(workId, const [
        (idx: 0, kind: 'prose', text: 'First chapter context.'),
        (idx: 1, kind: 'prose', text: 'Local-first tools keep family memory intact.'),
      ]);
      await db.spineDao.savePosition(
        profileId: profile.id,
        workId: workId,
        segmentIdx: 0,
        wordIdx: 2,
        lastModality: 'read',
        readAtMs: 1000,
      );

      final notebook = KnowledgeNotebookStore(db);
      await notebook.captureNote(
        profileId: profile.id,
        text: 'Local-first tools keep family memory intact.',
        workId: workId,
        workTitle: 'The Sovereign Household',
        segmentIdx: 1,
        topic: 'Householding',
        nowMs: 2000,
      );
      await notebook.captureQuestion(
        profileId: profile.id,
        passage: 'Local-first tools keep family memory intact.',
        question: 'How does Domovoi compact multi-year reading logs?',
        workId: workId,
        workTitle: 'The Sovereign Household',
        segmentIdx: 1,
        topic: 'Householding',
        nowMs: 3000,
      );

      final courseRowId = await db.studyDao.importCourse(
        profileId: profile.id,
        raw: sampleCourseJson(),
        nowMs: 4000,
      );
      final fixedNow = DateTime.utc(2026, 11, 24, 9, 30);
      final todayEpoch =
          fixedNow.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
      final masteredFsrs = study.FsrsCardState(
        itemId: 'nyq-1',
        stability: 14.0,
        difficulty: 4.5,
        dueEpochDay: todayEpoch + 14,
        reps: 3,
        lapses: 0,
        lastReviewEpochDay: todayEpoch,
      );
      await db.studyDao.recordGradeFsrs(
        courseRowId: courseRowId,
        before: study.FsrsCardState.initial('nyq-1', todayEpoch),
        after: masteredFsrs,
        grade: study.Grade.good,
        tsMs: 5000,
      );

      final digest = await ReadingDigestExporter(db).buildDigest(
        profile,
        now: fixedNow,
      );
      expect(digest.dateIso, '2026-11-24');
      expect(digest.activeWorks.map((w) => w.title), contains('The Sovereign Household'));
      expect(digest.recentHighlights, hasLength(1));
      expect(digest.masteredConcepts.map((c) => c.title), contains('Nyquist Sampling'));
      expect(digest.stewardQuestions, hasLength(1));

      final jsonl = ReadingDigestExporter.toJsonl(digest);
      final lines = jsonl.trim().split('\n');
      expect(lines, hasLength(2), reason: 'digest line + 1 Ask Steward line');

      final first = json.decode(lines[0]) as Map<String, dynamic>;
      expect(first['act'], 'trellis:digest:2026-11-24');
      expect(first['src'], 'trellis');
      expect(first['kind'], 'digest');
      expect((first['active_works'] as List).length, greaterThanOrEqualTo(2));
      expect((first['mastered_concepts'] as List).length, 1);
      expect((first['steward_questions'] as List).length, 1);

      final second = json.decode(lines[1]) as Map<String, dynamic>;
      expect(second['act'], startsWith('trellis:question:2026-11-24:'));
      expect(second['src'], 'trellis');
      expect(second['kind'], 'question');
      expect(second['text'], contains('How does Domovoi compact multi-year reading logs?'));

      final brief = ReadingDigestExporter.toMarkdownBrief(digest);
      expect(brief, contains('# Trellis Reading Brief (2026-11-24)'));
      expect(brief, contains('## Ask Steward (Open Questions)'));
      expect(brief, contains('Nyquist Sampling'));
      expect(brief, isNot(contains('\u2014')));
      expect(ReadingDigestExporter.estimateTokens(brief), lessThan(800));
    },
  );

  test('toMarkdownBrief strictly stays under 800 tokens even under heavy input', () {
    final manyHighlights = [
      for (var i = 0; i < 40; i++)
        DigestHighlight(
          text: 'Highlight number $i with substantial domain detail about '
              'local-first architecture, CRDT convergence, and spaced recall.',
          source: 'Reference Book $i',
          kind: 'note',
        ),
    ];
    final manyQuestions = [
      for (var i = 0; i < 20; i++)
        DigestQuestion(
          id: 'q-$i',
          question: 'Why does constraint $i hold under offline partition?',
          passage: 'Passage $i discussing partition tolerance and causal order.',
          source: 'Systems Monograph $i',
          topic: 'Distributed Systems',
          createdAtIso: '2026-11-24T08:00:00.000Z',
        ),
    ];
    final heavy = ReadingDigest(
      dateIso: '2026-11-24',
      generatedAtIso: '2026-11-24T09:00:00.000Z',
      profileName: 'Ada',
      activeWorks: const [
        DigestWork(title: 'Designing Data-Intensive Applications', kind: 'book', progressPct: 62),
      ],
      recentHighlights: manyHighlights,
      masteredConcepts: const [
        DigestConcept(
          title: 'Strong Eventual Consistency',
          courseTitle: 'CRDT Primer',
          topic: 'Distributed Systems',
          stabilityDays: 21,
        ),
      ],
      stewardQuestions: manyQuestions,
    );

    final brief = ReadingDigestExporter.toMarkdownBrief(heavy);
    expect(ReadingDigestExporter.estimateTokens(brief), lessThan(800));
    expect(brief, contains('Trimmed to stay under token budget'));
  });
}
