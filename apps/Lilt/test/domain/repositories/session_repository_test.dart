import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/domain/models/name.dart';
import 'package:lilt/domain/models/name_session.dart';
import 'package:lilt/services/database/database.dart';
import 'package:lilt/domain/models/ranking.dart';
import 'package:lilt/domain/repositories/names_repository.dart';
import 'package:lilt/domain/repositories/session_repository.dart';

List<Name> _catalog(List<String> ids) => [
      for (final id in ids)
        Name(
          id: id,
          display: id.split('-').first,
          gender: Name.genderFromCode(id.split('-').last),
        ),
    ];

void main() {
  late AppDatabase db;
  late NamesRepository namesRepo;
  late SessionRepository repo;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    namesRepo = NamesRepository(
      db.namesDao,
      initialCatalog: _catalog(['eliot-m', 'james-m', 'henry-m']),
    );
    repo = SessionRepository(db.sessionDao, db.eloMatchesDao, namesRepo);
  });

  tearDown(() => db.close());

  test('createPartnerSession shares Partner A RankingRound and pool', () async {
    final a = await repo.createSession(
      participantLabel: 'Partner A',
      poolIds: ['eliot-m', 'james-m', 'henry-m'],
      genderFilter: 'm',
      poolSize: 3,
    );
    final b = await repo.createPartnerSession(a.id);

    expect(b.participantLabel, 'Partner B');
    expect(b.roundId, a.roundId);
    expect(b.poolIds, a.poolIds);
    expect(b.genderFilter, 'm');
    expect(b.poolSize, 3);

    final pair = await repo.getCoupleForRound(a.roundId);
    expect(pair, isNotNull);
    expect(pair!.$1.id, a.id);
    expect(pair.$2.id, b.id);
  });

  test('createPartnerSession throws for an unknown Partner A', () async {
    expect(() => repo.createPartnerSession('missing'), throwsStateError);
  });

  test('createPartnerSession refuses a third participant on an existing couple round',
      () async {
    final a = await repo.createSession(
      participantLabel: 'Partner A',
      poolIds: ['eliot-m', 'james-m'],
      genderFilter: 'm',
      poolSize: 2,
    );
    await repo.createPartnerSession(a.id);
    expect(() => repo.createPartnerSession(a.id), throwsStateError);
  });

  test('createSession persists and returns a NameSession with a roundId',
      () async {
    final session = await repo.createSession(
      poolIds: ['eliot-m', 'james-m'],
      genderFilter: 'm',
      poolSize: 2,
    );
    expect(session.id, isNotEmpty);
    expect(session.roundId, isNotEmpty);
    expect(session.poolIds, ['eliot-m', 'james-m']);
    expect(session.isComplete, isFalse);
    expect(session.resultsLocked, isTrue);
  });

  test('buildEngine starts with no history and correct items', () async {
    final session = await repo.createSession(
      poolIds: ['eliot-m', 'james-m'],
      genderFilter: 'm',
      poolSize: 2,
    );
    final engine = await repo.buildEngine(session.id);
    expect(engine.rankings.map((i) => i.id).toSet(), {'eliot-m', 'james-m'});
    expect(engine.isConverged, isFalse);
  });

  test('recordMatch persists and engine reflects the outcome', () async {
    final session = await repo.createSession(
      poolIds: ['eliot-m', 'james-m'],
      genderFilter: 'm',
      poolSize: 2,
    );
    await repo.recordMatch(
      sessionId: session.id,
      idA: 'eliot-m',
      idB: 'james-m',
      outcome: ComparisonOutcome.aWins,
    );
    final ranking = await repo.ranking(session.id);
    expect(ranking.ranked.first.id, 'eliot-m');
    expect(ranking.rankOf('james-m'), 2);
  });

  test('undoLastMatch removes the most recent match', () async {
    final session = await repo.createSession(
      poolIds: ['eliot-m', 'james-m'],
      genderFilter: 'm',
      poolSize: 2,
    );
    await repo.recordMatch(
      sessionId: session.id,
      idA: 'eliot-m',
      idB: 'james-m',
      outcome: ComparisonOutcome.aWins,
    );
    await repo.undoLastMatch(session.id);
    final ranking = await repo.ranking(session.id);
    expect(ranking.ranked.first.rating, 1200.0);
    expect(ranking.ranked.last.rating, 1200.0);
  });

  test('markComplete flips isComplete on the session row', () async {
    final session = await repo.createSession(
      poolIds: ['eliot-m', 'james-m'],
      genderFilter: 'm',
      poolSize: 2,
    );
    await repo.markComplete(session.id);
    final updated = await repo.getSession(session.id);
    expect(updated!.isComplete, isTrue);
  });

  test('getNonSkipMatchCount excludes skips', () async {
    final session = await repo.createSession(
      poolIds: ['eliot-m', 'james-m', 'henry-m'],
      genderFilter: 'm',
      poolSize: 3,
    );
    await repo.recordMatch(
        sessionId: session.id,
        idA: 'eliot-m',
        idB: 'james-m',
        outcome: ComparisonOutcome.aWins);
    await repo.recordMatch(
        sessionId: session.id,
        idA: 'eliot-m',
        idB: 'henry-m',
        outcome: ComparisonOutcome.skip);
    expect(await repo.getNonSkipMatchCount(session.id), 1);
  });

  group('couple overlap math and validation', () {
    test('coupleRanking throws for a solo round', () async {
      final solo = await repo.createSession(
        poolIds: ['eliot-m', 'james-m'],
        genderFilter: 'm',
        poolSize: 2,
      );
      await repo.markComplete(solo.id);
      await expectLater(
        () => repo.coupleRanking(solo.roundId),
        throwsStateError,
      );
    });

    test(
        'computeCoupleOverlap uses each partner ranking length as its own '
        'denominator when lengths differ', () {
      // Partner A has 2 names, Partner B has 5 names.
      // Previously using rankingsA.length (=2) for both gave scoreB = 2 - 4 = -2
      // for rankB = 4, producing negative/corrupt harmonic means.
      final rankingsA = const [
        RankedName(id: 'eliot-m', rating: 1300, winChance: 0.7),
        RankedName(id: 'james-m', rating: 1100, winChance: 0.3),
      ];
      final rankingsB = const [
        RankedName(id: 'n1', rating: 1500, winChance: 0.9),
        RankedName(id: 'n2', rating: 1400, winChance: 0.8),
        RankedName(id: 'n3', rating: 1300, winChance: 0.6),
        RankedName(id: 'eliot-m', rating: 1200, winChance: 0.5), // rankB = 3
        RankedName(id: 'james-m', rating: 1000, winChance: 0.2), // rankB = 4
      ];

      final matches =
          SessionRepository.computeCoupleOverlap(rankingsA, rankingsB);
      expect(matches, hasLength(2));

      // eliot-m: scoreA = (2 - 0) / 2 = 1.0, scoreB = (5 - 3) / 5 = 0.4
      // hm = 2 * 1.0 * 0.4 / 1.4 = 0.8 / 1.4
      final eliot = matches.firstWhere((m) => m.nameId == 'eliot-m');
      expect(eliot.rankA, 0);
      expect(eliot.rankB, 3);
      expect(eliot.harmonicMean, closeTo((2 * 1.0 * 0.4) / 1.4, 1e-9));

      // james-m: scoreA = (2 - 1) / 2 = 0.5, scoreB = (5 - 4) / 5 = 0.2
      // hm = 2 * 0.5 * 0.2 / 0.7 = 0.2 / 0.7
      final james = matches.firstWhere((m) => m.nameId == 'james-m');
      expect(james.rankA, 1);
      expect(james.rankB, 4);
      expect(james.harmonicMean, closeTo((2 * 0.5 * 0.2) / 0.7, 1e-9));
      expect(james.harmonicMean, greaterThan(0));
      expect(matches.first.nameId, 'eliot-m');
    });
  });

  group('reactive streams', () {
    test('watchAllSessions and watchClearedSessions emit automatically on mutations',
        () async {
      final liveEvents = <List<NameSession>>[];
      final clearedEvents = <List<NameSession>>[];
      final liveGotOne = Completer<void>();
      final clearedGotOne = Completer<void>();

      final subLive = repo.watchAllSessions().listen((list) {
        liveEvents.add(list);
        if (list.length == 1 && !liveGotOne.isCompleted) {
          liveGotOne.complete();
        }
      });
      final subCleared = repo.watchClearedSessions().listen((list) {
        clearedEvents.add(list);
        if (list.length == 1 && !clearedGotOne.isCompleted) {
          clearedGotOne.complete();
        }
      });
      addTearDown(() async {
        await subLive.cancel();
        await subCleared.cancel();
      });

      await repo.createSession(
          poolIds: ['eliot-m', 'james-m'], genderFilter: 'm', poolSize: 2);
      await liveGotOne.future.timeout(const Duration(seconds: 2));

      await repo.clearAllSessions();
      await clearedGotOne.future.timeout(const Duration(seconds: 2));
      expect(clearedEvents.last, hasLength(1));
    });
  });

  group('soft delete', () {
    Future<List<String>> seedThree() async {
      final done = await repo.createSession(
          poolIds: ['eliot-m', 'james-m'], genderFilter: 'm', poolSize: 2);
      await repo.recordMatch(
          sessionId: done.id,
          idA: 'eliot-m',
          idB: 'james-m',
          outcome: ComparisonOutcome.aWins);
      await repo.markComplete(done.id);
      final a = await repo.createSession(
          participantLabel: 'Partner A',
          poolIds: ['eliot-m', 'henry-m'],
          genderFilter: 'm',
          poolSize: 2);
      final b = await repo.createPartnerSession(a.id);
      return [done.id, a.id, b.id];
    }

    test('clearAllSessions hides every session, finished or not', () async {
      final ids = await seedThree();
      final cleared = await repo.clearAllSessions();
      expect(cleared.toSet(), ids.toSet());
      expect(await repo.getAllSessions(), isEmpty);
      for (final id in ids) {
        expect(await repo.getSession(id), isNull,
            reason: 'a cleared session is gone to every screen and guard');
      }
      expect((await repo.clearedSessions()).map((s) => s.id).toSet(),
          ids.toSet());
    });

    test('restoreSessions brings sessions back with their history', () async {
      final ids = await seedThree();
      await repo.clearAllSessions();
      await repo.restoreSessions(ids);
      expect((await repo.getAllSessions()).map((s) => s.id).toSet(),
          ids.toSet());
      expect(await repo.clearedSessions(), isEmpty);
      final engine = await repo.buildEngine(ids.first);
      expect(engine.history, hasLength(1));
    });

    test('deleteForever removes only cleared rounds, cascading to sessions and matches',
        () async {
      final ids = await seedThree();
      await repo.clearAllSessions();
      final keep = await repo.createSession(
          poolIds: ['eliot-m', 'james-m'], genderFilter: 'm', poolSize: 2);
      await repo.deleteClearedForever();
      expect(await repo.clearedSessions(), isEmpty);
      expect((await repo.getAllSessions()).single.id, keep.id);
      expect(await db.eloMatchesDao.getMatchesForSession(ids.first), isEmpty);
    });
  });

  group('ranking', () {
    test('an untouched pool puts every name at an even chance', () async {
      final session = await repo.createSession(
          poolIds: ['eliot-m', 'james-m', 'henry-m'],
          genderFilter: 'm',
          poolSize: 3);
      final r = await repo.ranking(session.id);
      expect(r.ranked.map((n) => n.winChance), everyElement(closeTo(0.5, 1e-9)));
      expect(r.next, isNotNull);
    });

    test('a winner is above even and a loser below, in order', () async {
      final session = await repo.createSession(
          poolIds: ['eliot-m', 'james-m', 'henry-m'],
          genderFilter: 'm',
          poolSize: 3);
      for (final (a, b) in [
        ('eliot-m', 'james-m'),
        ('eliot-m', 'henry-m'),
        ('james-m', 'henry-m'),
      ]) {
        await repo.recordMatch(
            sessionId: session.id,
            idA: a,
            idB: b,
            outcome: ComparisonOutcome.aWins);
      }
      final r = await repo.ranking(session.id);
      expect(r.ranked.map((n) => n.id), ['eliot-m', 'james-m', 'henry-m']);
      expect(r.ranked.first.winChance, greaterThan(0.5));
      expect(r.ranked.last.winChance, lessThan(0.5));
      expect(r.ranked.last.winChance, greaterThan(0),
          reason: 'last place is not drawn as zero');
    });
  });

  test('methodology names each disagreement by method name', () async {
    final session = await repo.createSession(
        poolIds: ['eliot-m', 'james-m', 'henry-m'],
        genderFilter: 'm',
        poolSize: 3);
    await repo.recordMatch(
        sessionId: session.id,
        idA: 'eliot-m',
        idB: 'james-m',
        outcome: ComparisonOutcome.aWins);
    final m = await repo.methodology(session.id);
    expect(m.kendallTau, inInclusiveRange(-1, 1));
    for (final d in m.disagreements) {
      expect(d.rankByMethod.keys, everyElement(isNot(contains('AlgorithmId'))));
    }
  });
}
