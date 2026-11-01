import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_core/study_core.dart' as study;
import 'package:trellis/db/database.dart';
import 'package:trellis/features/backup/backup_gateway.dart';
import 'package:trellis/features/reader/dictionary_sheet.dart';
import 'package:trellis/features/reader/reader_screen.dart';
import 'package:trellis/features/settings/settings_screen.dart';
import 'package:trellis/features/study/daily_review_screen.dart';
import 'package:trellis/features/study/knowledge_notebook_screen.dart';
import 'package:trellis/features/study/knowledge_notebook_store.dart';
import 'package:trellis/features/study/recall_choice.dart';
import 'package:trellis/services/reading_digest_exporter.dart';

class _RecordingGateway implements BackupGateway {
  String? savedName;
  Uint8List? savedBytes;

  @override
  Future<Uint8List?> pickBytes() async => null;

  @override
  Future<String?> pickText() async => null;

  @override
  Future<bool> saveBytes(String suggestedName, Uint8List bytes) async {
    savedName = suggestedName;
    savedBytes = bytes;
    return true;
  }
}

void main() {
  late AppDatabase db;
  late Profile profile;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final id = await db.profilesDao.create('Ada');
    profile = (await db.profilesDao.all()).firstWhere((p) => p.id == id);
  });

  tearDown(() => db.close());

  group('3-Choice Recall mapping onto FSRS', () {
    test('Forgot / Fuzzy / Got It map to Again / Hard / Good with ordered stability', () {
      expect(RecallChoice.forgot.toGrade(), study.Grade.again);
      expect(RecallChoice.fuzzy.toGrade(), study.Grade.hard);
      expect(RecallChoice.gotIt.toGrade(), study.Grade.good);

      const today = 20400;
      final init = study.FsrsCardState.initial('item:1', today);
      final forgot = study.scheduleFsrs(init, RecallChoice.forgot.toGrade(), today);
      final fuzzy = study.scheduleFsrs(init, RecallChoice.fuzzy.toGrade(), today);
      final gotIt = study.scheduleFsrs(init, RecallChoice.gotIt.toGrade(), today);

      expect(forgot.stability, lessThan(fuzzy.stability));
      expect(fuzzy.stability, lessThan(gotIt.stability));
      expect(forgot.lapses, 1);
      expect(fuzzy.lapses, 0);
      expect(gotIt.lapses, 0);
      expect(dailyFocusSubtitle(5), contains('5 ideas worth keeping today'));
    });

    test('smartClozeDraft hides focus word or picks strongest content word', () {
      expect(
        smartClozeDraft('The Kalman filter fuses noisy observations.', focusWord: 'Kalman'),
        'The {{c1::Kalman}} filter fuses noisy observations.',
      );
      final auto = smartClozeDraft('Entropy measures irreducible uncertainty.');
      expect(auto, contains('{{c1::'));
      expect(auto, contains('}}'));
    });
  });

  group('5-Minute Focus DailyReviewScreen', () {
    testWidgets(
      'shows 3-choice recall bar (Forgot / Fuzzy / Got It), Why This Matters '
      'source snippet, and Fuzzy grades through FSRS Hard',
      (tester) async {
        final workId = await db.spineDao.insertWork(
          profileId: profile.id,
          kind: 'book',
          title: 'Portuguese Essays',
          persistence: 'kept',
          firstSeenEpochDay: 100,
          lang: 'en',
        );
        await db.spineDao.insertSegments(workId, const [
          (idx: 0, kind: 'prose', text: 'Opening thought.'),
          (idx: 1, kind: 'prose', text: 'Saudade names a tender longing for what lingers.'),
        ]);
        final wordId = await db.ledgerDao.add(
          profileId: profile.id,
          word: 'saudade',
          sourceWorkId: workId,
          nowMs: 1,
        );

        await tester.pumpWidget(MaterialApp(
          home: DailyReviewScreen(db: db, profileId: profile.id),
        ));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('review-soon')), findsOneWidget);
        expect(find.byKey(const Key('review-fuzzy')), findsOneWidget);
        expect(find.byKey(const Key('review-eventually')), findsOneWidget);
        expect(find.text('Forgot'), findsOneWidget);
        expect(find.text('Fuzzy'), findsOneWidget);
        expect(find.text('Got It'), findsOneWidget);

        expect(find.byKey(const Key('why-this-matters')), findsOneWidget);
        expect(find.textContaining('tender longing'), findsOneWidget);
        expect(find.byKey(const Key('jump-back-passage')), findsOneWidget);

        await tester.tap(find.byKey(const Key('review-fuzzy')));
        await tester.pumpAndSettle();

        final card = await db.dailyReviewDao.cardOf(
          profileId: profile.id,
          sourceType: 'ledger',
          sourceId: wordId,
        );
        expect(card, isNotNull);
        expect(card!.fsrs!.reps, 1);
        expect(card.fsrs!.lapses, 0);
        expect(
          card.fsrs!.stability,
          closeTo(study.fsrsInitialStability(study.Grade.hard), 1e-9),
        );
      },
    );

    testWidgets('1-tap Jump Back to Passage opens the source work in ReaderScreen', (tester) async {
      final workId = await db.spineDao.insertWork(
        profileId: profile.id,
        kind: 'book',
        title: 'Optics Notes',
        persistence: 'kept',
        firstSeenEpochDay: 100,
        lang: 'en',
      );
      await db.spineDao.insertSegments(workId, const [
        (idx: 0, kind: 'prose', text: 'Refraction bends light at glass boundaries.'),
      ]);
      await db.ledgerDao.add(
        profileId: profile.id,
        word: 'refraction',
        sourceWorkId: workId,
        nowMs: 1,
      );

      await tester.pumpWidget(MaterialApp(
        home: DailyReviewScreen(db: db, profileId: profile.id),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('jump-back-passage')));
      await tester.pumpAndSettle();

      expect(find.byType(ReaderScreen), findsOneWidget);
    });
  });

  group('1-Tap Reading Capture & Knowledge Notebook', () {
    testWidgets(
      'definition sheet offers 1-tap Keep note, 1-tap card, and Ask Steward '
      'with >= 48dp touch targets',
      (tester) async {
        var noted = false;
        var quickCarded = false;
        String? askedQuestion;

        await tester.pumpWidget(MaterialApp(
          home: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDefinitionSheet(
                context,
                word: 'aliasing',
                sentenceContext: 'Undersampling causes aliasing in discrete signals.',
                lookupDefinition: (_) async => 'Distortion from sampling too slowly.',
                onKeep: () async {},
                onKeepNote: () async => noted = true,
                onQuickCard: () async => quickCarded = true,
                onAskSteward: (q) async => askedQuestion = q,
              ),
              child: const Text('open'),
            ),
          ),
        ));

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('definition-sheet-context')), findsOneWidget);
        expect(tester.getSize(find.byKey(const Key('definition-sheet-keep-note'))).height,
            greaterThanOrEqualTo(48));
        expect(tester.getSize(find.byKey(const Key('definition-sheet-quick-card'))).height,
            greaterThanOrEqualTo(48));
        expect(tester.getSize(find.byKey(const Key('definition-sheet-ask-steward'))).height,
            greaterThanOrEqualTo(48));

        await tester.tap(find.byKey(const Key('definition-sheet-keep-note')));
        await tester.pumpAndSettle();
        expect(noted, isTrue);

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('definition-sheet-quick-card')));
        await tester.pumpAndSettle();
        expect(quickCarded, isTrue);

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('definition-sheet-ask-steward')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('steward-question-input')),
          'How do anti-aliasing filters work?',
        );
        await tester.tap(find.byKey(const Key('steward-question-submit')));
        await tester.pumpAndSettle();
        expect(askedQuestion, 'How do anti-aliasing filters work?');
      },
    );

    testWidgets(
      'KnowledgeNotebookScreen aggregates notes, 1-tap cards, mastered '
      'concepts, and Ask Steward questions by topic and exports digest',
      (tester) async {
        final store = KnowledgeNotebookStore(db);
        final note = await store.captureNote(
          profileId: profile.id,
          text: 'A monotonic semilattice guarantees convergence without locks.',
          workTitle: 'CRDT Handbook',
          topic: 'Distributed Systems',
          nowMs: 1000,
        );
        await store.captureQuickCard(
          profileId: profile.id,
          sentence: 'FSRS tracks memory stability and difficulty separately.',
          focusWord: 'stability',
          workTitle: 'Memory Notes',
          topic: 'Learning Science',
          nowMs: 2000,
        );
        final q = await store.captureQuestion(
          profileId: profile.id,
          passage: 'Causal broadcast delays delivery until dependencies arrive.',
          question: 'When does causal order beat wall-clock timestamps?',
          workTitle: 'CRDT Handbook',
          topic: 'Distributed Systems',
          nowMs: 3000,
        );

        // Seed a mastered course concept.
        final rawCourse = json.encode({
          'schemaVersion': '1.0',
          'id': 'crdt-101',
          'title': 'CRDT Essentials',
          'subject': 'Distributed Systems',
          'nodes': [
            {
              'id': 'sec',
              'title': 'Strong Eventual Consistency',
              'intake': 'Nodes receiving the same updates converge.',
              'items': [
                {
                  'id': 'sec-1',
                  'type': 'cloze',
                  'rung': 1,
                  'text': 'CRDTs ensure {{c1::convergence}}.',
                  'answers': {'c1': 'convergence'},
                },
              ],
            },
          ],
        });
        final courseRowId = await db.studyDao.importCourse(
          profileId: profile.id,
          raw: rawCourse,
          nowMs: 4000,
        );
        final today = DateTime.now().toUtc().millisecondsSinceEpoch ~/
            Duration.millisecondsPerDay;
        await db.studyDao.recordGradeFsrs(
          courseRowId: courseRowId,
          before: study.FsrsCardState.initial('sec-1', today),
          after: study.FsrsCardState(
            itemId: 'sec-1',
            stability: 12.0,
            difficulty: 4.2,
            dueEpochDay: today + 12,
            reps: 2,
            lapses: 0,
            lastReviewEpochDay: today,
          ),
          grade: study.Grade.good,
          tsMs: 5000,
        );

        final gateway = _RecordingGateway();
        await tester.pumpWidget(MaterialApp(
          home: KnowledgeNotebookScreen(
            db: db,
            profile: profile,
            gateway: gateway,
          ),
        ));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('notebook-topic-Distributed Systems')), findsOneWidget);
        expect(find.text('When does causal order beat wall-clock timestamps?'), findsOneWidget);

        // 1-tap promote note into recall card.
        final listScrollable = find.byType(Scrollable).last;
        final makeCardBtn = find.byKey(Key('notebook-make-card-${note.id}'));
        await tester.scrollUntilVisible(
          makeCardBtn,
          200,
          scrollable: listScrollable,
        );
        await tester.tap(makeCardBtn);
        await tester.pumpAndSettle();
        final myCards = await db.studyDao.courseRowOf(profile.id, 'my-cards');
        expect(myCards, isNotNull);

        // Scroll to verify mastered concept and second topic section are rendered.
        await tester.scrollUntilVisible(
          find.text('Strong Eventual Consistency'),
          200,
          scrollable: listScrollable,
        );
        expect(find.text('Strong Eventual Consistency'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const Key('notebook-topic-Learning Science')),
          200,
          scrollable: listScrollable,
        );
        expect(find.byKey(const Key('notebook-topic-Learning Science')), findsOneWidget);

        // Filter to Ask Steward and resolve the question.
        await tester.tap(find.byKey(const Key('notebook-filter-questions')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('notebook-resolve-${q.id}')));
        await tester.pumpAndSettle();
        expect(find.textContaining('resolved'), findsOneWidget);

        // Open Steward brief sheet and export JSONL.
        await tester.tap(find.byKey(const Key('notebook-export-digest')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('reading-digest-sheet')), findsOneWidget);
        await tester.tap(find.text('Domovoi JSONL'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('digest-export-btn')));
        await tester.pumpAndSettle();
        expect(gateway.savedName, kDigestJsonlFileName);
        expect(utf8.decode(gateway.savedBytes!), contains('"src":"trellis"'));
      },
    );

    testWidgets('SettingsScreen exposes Steward reading digest toggle and export door', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: SettingsScreen(
          db: db,
          profile: profile,
          onSwitchProfile: () {},
        ),
      ));
      await tester.pumpAndSettle();

      final toggle = find.byKey(const Key('steward-digest-toggle'));
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(await ReadingDigestExporter.isEnabled(db), isTrue);

      final exportDoor = find.byKey(const Key('export-reading-digest'));
      await tester.ensureVisible(exportDoor);
      await tester.pumpAndSettle();
      await tester.tap(exportDoor);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reading-digest-sheet')), findsOneWidget);
    });
  });
}
