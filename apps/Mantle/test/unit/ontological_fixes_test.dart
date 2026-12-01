import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:elo_engine/elo_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mantle/core/db/database.dart';
import 'package:mantle/features/content/domain/domain.dart';
import 'package:mantle/features/ranking/data/unfinished_round.dart';
import 'package:mantle/features/ranking/domain/round_service.dart';
import 'package:mantle/features/ranking/domain/session_builder.dart';
import 'package:mantle/features/reveal/domain/reveal.dart';
import 'package:mantle/features/reveal/domain/throughline_namer.dart';
import 'package:mantle/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:mantle/features/tutor/content/data/menswear_repository.dart';

void main() {
  late MantleDatabase db;

  setUp(() {
    db = MantleDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async => db.close());

  group('Finding #13: explicit curriculum discriminator & shared RoundService',
      () {
    test('Rounds, Charters, ReadProgress, and SpotProgress isolate curricula',
        () async {
      final t1 = DateTime(2026, 6, 1, 10, 0, 0);
      final t2 = DateTime(2026, 6, 1, 10, 0, 5);

      await db.roundsDao.create(
        id: 'r-canon',
        deckVersion: 1,
        curriculum: kCurriculumHouseholdCanon,
        createdAt: t1,
      );
      await db.roundsDao.create(
        id: 'r-menswear',
        deckVersion: 1,
        curriculum: kCurriculumMenswearTutor,
        createdAt: t2,
      );

      final canonRounds =
          await db.roundsDao.forCurriculum(kCurriculumHouseholdCanon);
      final menswearRounds =
          await db.roundsDao.forCurriculum(kCurriculumMenswearTutor);
      expect(canonRounds.map((r) => r.id), ['r-canon']);
      expect(menswearRounds.map((r) => r.id), ['r-menswear']);

      // Same itemId / questionId can coexist across curricula without collision.
      await db.readProgressDao.markRead(
        'm1',
        'shared-id',
        knewIt: true,
        curriculum: kCurriculumHouseholdCanon,
      );
      await db.readProgressDao.markRead(
        'm1',
        'shared-id',
        knewIt: false,
        curriculum: kCurriculumMenswearTutor,
      );
      final canonReads = await db.readProgressDao.progressForMember(
        'm1',
        curriculum: kCurriculumHouseholdCanon,
      );
      final menswearReads = await db.readProgressDao.progressForMember(
        'm1',
        curriculum: kCurriculumMenswearTutor,
      );
      expect(canonReads.single.knewIt, isTrue);
      expect(menswearReads.single.knewIt, isFalse);

      await db.spotProgressDao.recordAttempt(
        'm1',
        'q-shared',
        correct: true,
        curriculum: kCurriculumHouseholdCanon,
      );
      await db.spotProgressDao.recordAttempt(
        'm1',
        'q-shared',
        correct: false,
        curriculum: kCurriculumMenswearTutor,
      );
      final canonSpot = await db.spotProgressDao.progressForMember(
        'm1',
        curriculum: kCurriculumHouseholdCanon,
      );
      final menswearSpot = await db.spotProgressDao.progressForMember(
        'm1',
        curriculum: kCurriculumMenswearTutor,
      );
      expect(canonSpot.single.correctCount, 1);
      expect(menswearSpot.single.correctCount, 0);

      // Newer menswear charter does not shadow latest household canon charter.
      final canonCharter = await db.chartersDao.createFromReveal(
        'r-canon',
        const [
          RevealItem(
            id: 'img-1',
            domain: 'architecture',
            combinedScore: 1,
            agreement: 1,
          ),
        ],
        const [],
        const [NamedThroughline(key: 'interval', spineCount: 1)],
        createdAt: t1,
      );
      final menswearCharter = await db.chartersDao.upsertMenswearCharter(
        roundId: 'r-menswear',
        spine: const [
          RevealItem(
            id: 'oxford-shirt',
            domain: kMenswearDomainKey,
            combinedScore: 1,
            agreement: 1,
          ),
        ],
        contested: const [],
        throughlinePoles: const ['structured', 'classic'],
        createdAt: t2,
      );

      expect((await db.chartersDao.latest())?.id, canonCharter.id);
      expect(
        (await db.chartersDao.latest(curriculum: kCurriculumMenswearTutor))?.id,
        menswearCharter.id,
      );
      expect(menswearCharter.curriculum, kCurriculumMenswearTutor);

      // Re-upserting for the same round updates in place without duplicating.
      final updated = await db.chartersDao.upsertMenswearCharter(
        roundId: 'r-menswear',
        spine: const [
          RevealItem(
            id: 'peacoat',
            domain: kMenswearDomainKey,
            combinedScore: 2,
            agreement: 1,
          ),
        ],
        contested: const [],
        throughlinePoles: const ['structured'],
      );
      expect(updated.id, menswearCharter.id);
      expect(jsonDecode(updated.spineItemIds), ['peacoat']);
    });

    test('findUnfinishedRound ignores menswear_tutor rounds via curriculum',
        () async {
      final now = DateTime(2026, 6, 1, 12, 0);
      await db.roundsDao.create(
        id: 'r-menswear',
        deckVersion: 1,
        curriculum: kCurriculumMenswearTutor,
        createdAt: now,
      );
      await db.sessionsDao.create(
        id: 's-mw',
        roundId: 'r-menswear',
        memberId: 'm1',
        domain: kMenswearDomainKey,
        createdAt: now,
      );
      await db.matchesDao.record(
        sessionId: 's-mw',
        idA: 'hoodie',
        idB: 'peacoat',
        outcome: 'aWins',
        decidedAt: now,
      );

      expect(await findUnfinishedRound(db), isNull);
    });

    test('RoundService supports custom targetDecisions (shared engine)', () {
      final rs = RoundService(
        ['a', 'b', 'c', 'd', 'e', 'f'],
        targetDecisions: 24,
      );
      expect(rs.targetDecisions, 24);
      for (var i = 0; i < 12; i++) {
        final p = rs.nextPair()!;
        rs.recordDecision(p.itemA.id, p.itemB.id, MatchOutcome.aWins);
      }
      expect(rs.decisionCount, 12);
      expect(rs.isComplete, isFalse);

      for (var i = 0; i < 12; i++) {
        final p = rs.nextPair()!;
        rs.recordDecision(p.itemA.id, p.itemB.id, MatchOutcome.bWins);
      }
      expect(rs.decisionCount, 24);
      expect(rs.isComplete, isTrue);
    });
  });

  group('Finding #14: monotonic sequence ordering & deterministic Elo replay',
      () {
    test(
        'same-second picks preserve exact sequence across DAOs, resume, and backup restore',
        () async {
      final sameSecond = DateTime(2026, 6, 1, 14, 30, 0);
      await db.membersDao.add(
        id: 'm1',
        label: 'Alice',
        color: 1,
        createdAt: sameSecond,
      );
      await db.roundsDao.create(
        id: 'r1',
        deckVersion: 1,
        curriculum: kCurriculumHouseholdCanon,
        createdAt: sameSecond,
      );
      for (final d in Domain.values) {
        await db.sessionsDao.create(
          id: 's-${d.name}',
          roundId: 'r1',
          memberId: 'm1',
          domain: d.name,
          createdAt: sameSecond,
        );
      }

      // Deliberately choose non-sorted random IDs and identical decidedAt
      // timestamps where match ordering changes final Elo ratings.
      final picks = [
        ('z-match-1', 'a', 'b', 'aWins'),
        ('a-match-2', 'b', 'c', 'aWins'),
        ('m-match-3', 'a', 'c', 'bWins'),
        ('b-match-4', 'a', 'b', 'bWins'),
        ('k-match-5', 'c', 'a', 'aWins'),
      ];
      for (final (id, a, b, out) in picks) {
        await db.matchesDao.record(
          id: id,
          sessionId: 's-architecture',
          idA: a,
          idB: b,
          outcome: out,
          decidedAt: sameSecond,
        );
      }

      final raw = await db.matchesDao.rawForSession('s-architecture');
      expect(raw.map((r) => r.sequence).toList(), [1, 2, 3, 4, 5]);
      expect(raw.map((r) => r.id).toList(), [
        'z-match-1',
        'a-match-2',
        'm-match-3',
        'b-match-4',
        'k-match-5',
      ]);

      final beforeSession = await db.matchesDao.forSession('s-architecture');
      final beforeRound =
          (await db.matchesDao.forRound(['s-architecture']))['s-architecture']!;
      final beforeRatings = SessionBuilder.buildSession(
        itemIds: const ['a', 'b', 'c'],
        matches: beforeSession,
        sessionId: 's-architecture',
        participantId: 'm1',
      );

      final unfinished = await findUnfinishedRound(db);
      expect(unfinished, isNotNull);
      expect(
        unfinished!.matches['s-architecture']!.map((m) => m.sequence).toList(),
        [1, 2, 3, 4, 5],
      );

      // Dump, shuffle backup JSON list order to simulate non-rowid order,
      // and restore into a brand-new DB.
      final serializer = MantleBackupSerializer(db);
      final dump = await serializer.dumpAll();
      final decoded = jsonDecode(utf8.decode(dump)) as Map<String, dynamic>;
      final tables = (decoded['payload'] as Map<String, dynamic>)['tables']
          as Map<String, dynamic>;
      final dumpedMatches =
          (tables['rankingMatches'] as List).cast<Map<String, dynamic>>();
      expect(dumpedMatches.map((m) => m['sequence']).toList(), [1, 2, 3, 4, 5]);
      // Reverse list order in backup payload to verify sequence drives sort.
      tables['rankingMatches'] = dumpedMatches.reversed.toList();
      final shuffledBytes = Uint8List.fromList(utf8.encode(jsonEncode(decoded)));

      final db2 = MantleDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db2.close);
      await MantleBackupSerializer(db2).restoreAll(shuffledBytes);

      final afterSession = await db2.matchesDao.forSession('s-architecture');
      final afterRatings = SessionBuilder.buildSession(
        itemIds: const ['a', 'b', 'c'],
        matches: afterSession,
        sessionId: 's-architecture',
        participantId: 'm1',
      );

      expect(beforeRound.length, 5);
      expect(
        {for (final i in afterRatings.items) i.id: i.rating},
        {for (final i in beforeRatings.items) i.id: i.rating},
      );
    });

    test('v2 database migrates to v3 with sequence backfill and curriculum',
        () async {
      final upgraded = MantleDatabase.forTesting(NativeDatabase.memory(
        setup: (raw) {
          raw.execute('''
            CREATE TABLE members (
              id TEXT NOT NULL PRIMARY KEY,
              label TEXT NOT NULL,
              color INTEGER NOT NULL,
              created_at INTEGER NOT NULL,
              deleted_at INTEGER
            );
          ''');
          raw.execute('''
            CREATE TABLE rounds (
              id TEXT NOT NULL PRIMARY KEY,
              deck_version INTEGER NOT NULL,
              created_at INTEGER NOT NULL
            );
          ''');
          raw.execute('''
            CREATE TABLE ranking_sessions (
              id TEXT NOT NULL PRIMARY KEY,
              round_id TEXT NOT NULL,
              member_id TEXT NOT NULL,
              domain TEXT NOT NULL,
              is_complete INTEGER NOT NULL DEFAULT 0,
              results_locked INTEGER NOT NULL DEFAULT 1,
              created_at INTEGER NOT NULL
            );
          ''');
          raw.execute('''
            CREATE TABLE ranking_matches (
              id TEXT NOT NULL PRIMARY KEY,
              session_id TEXT NOT NULL,
              id_a TEXT NOT NULL,
              id_b TEXT NOT NULL,
              outcome TEXT NOT NULL,
              decided_at INTEGER NOT NULL
            );
          ''');
          raw.execute('''
            CREATE TABLE charters (
              id TEXT NOT NULL PRIMARY KEY,
              round_id TEXT NOT NULL,
              house_name TEXT NOT NULL DEFAULT '',
              motto TEXT NOT NULL DEFAULT '',
              created_at INTEGER NOT NULL,
              spine_item_ids TEXT NOT NULL,
              throughlines TEXT NOT NULL,
              contested_item_ids TEXT NOT NULL,
              body_overrides TEXT NOT NULL DEFAULT '{}'
            );
          ''');
          raw.execute('''
            CREATE TABLE spot_progress (
              member_id TEXT NOT NULL,
              question_id TEXT NOT NULL,
              seen_count INTEGER NOT NULL DEFAULT 0,
              correct_count INTEGER NOT NULL DEFAULT 0,
              PRIMARY KEY (member_id, question_id)
            );
          ''');
          raw.execute('''
            CREATE TABLE read_progress (
              member_id TEXT NOT NULL,
              item_id TEXT NOT NULL,
              knew_it INTEGER NOT NULL,
              PRIMARY KEY (member_id, item_id)
            );
          ''');
          raw.execute('''
            CREATE TABLE discovered_throughlines (
              member_id TEXT NOT NULL,
              throughline_id TEXT NOT NULL,
              first_seen_at INTEGER NOT NULL,
              PRIMARY KEY (member_id, throughline_id)
            );
          ''');
          raw.execute(
              "INSERT INTO rounds VALUES ('r-mw', 1, 1767225600), ('r-canon', 1, 1767225601);");
          raw.execute(
              "INSERT INTO ranking_sessions VALUES ('s-mw', 'r-mw', 'm1', 'menswear', 0, 1, 1767225600);");
          // Same-second matches inserted in order m-first then m-second.
          raw.execute(
              "INSERT INTO ranking_matches VALUES ('m-first', 's-mw', 'a', 'b', 'aWins', 1767225600);");
          raw.execute(
              "INSERT INTO ranking_matches VALUES ('m-second', 's-mw', 'b', 'c', 'bWins', 1767225600);");
          raw.execute(
              "INSERT INTO spot_progress VALUES ('m1', 'ms-spot-henley-polo', 1, 1), ('m1', 'spot-t01', 2, 1);");
          raw.execute('PRAGMA user_version = 2;');
        },
      ));
      addTearDown(upgraded.close);

      final rounds = await upgraded.select(upgraded.rounds).get();
      final byId = {for (final r in rounds) r.id: r};
      expect(byId['r-mw']!.curriculum, kCurriculumMenswearTutor);
      expect(byId['r-canon']!.curriculum, kCurriculumHouseholdCanon);

      final matches = await upgraded.matchesDao.rawForSession('s-mw');
      expect(matches.map((m) => (m.id, m.sequence)).toList(), [
        ('m-first', 1),
        ('m-second', 2),
      ]);

      final mwSpot = await upgraded.spotProgressDao.progressForMember(
        'm1',
        curriculum: kCurriculumMenswearTutor,
      );
      final canonSpot = await upgraded.spotProgressDao.progressForMember(
        'm1',
        curriculum: kCurriculumHouseholdCanon,
      );
      expect(mwSpot.single.questionId, 'ms-spot-henley-polo');
      expect(canonSpot.single.questionId, 'spot-t01');
    });
  });

  group('Finding #15: PRAGMA foreign_keys, cascades, deleteForever, defensive position',
      () {
    test('PRAGMA foreign_keys is enabled and enforces FKs + cascades',
        () async {
      final fkOn = await db
          .customSelect('PRAGMA foreign_keys')
          .map((r) => r.read<int>('foreign_keys'))
          .getSingle();
      expect(fkOn, 1);

      // Inserting a session for a nonexistent round fails with FK violation.
      await expectLater(
        () => db.sessionsDao.create(
          id: 's-orphan',
          roundId: 'no-such-round',
          memberId: 'm1',
          domain: 'architecture',
          createdAt: DateTime(2026),
        ),
        throwsA(anything),
      );

      // Deleting a Round cascades to RankingSessions, RankingMatches, Charters.
      await db.roundsDao.create(
        id: 'r1',
        deckVersion: 1,
        createdAt: DateTime(2026),
      );
      await db.sessionsDao.create(
        id: 's1',
        roundId: 'r1',
        memberId: 'm1',
        domain: 'architecture',
        createdAt: DateTime(2026),
      );
      await db.matchesDao.record(
        sessionId: 's1',
        idA: 'a',
        idB: 'b',
        outcome: 'aWins',
      );
      await db.chartersDao.createFromReveal(
        'r1',
        const [],
        const [],
        const [],
      );

      await (db.delete(db.rounds)..where((t) => t.id.equals('r1'))).go();
      expect(await db.select(db.rankingSessions).get(), isEmpty);
      expect(await db.select(db.rankingMatches).get(), isEmpty);
      expect(await db.select(db.charters).get(), isEmpty);
    });

    test('MembersDao.deleteForever cleans all member-owned rows without orphans',
        () async {
      final now = DateTime(2026, 6, 1);
      await db.membersDao.add(id: 'm1', label: 'Alice', color: 1, createdAt: now);
      await db.membersDao.add(id: 'm2', label: 'Bob', color: 2, createdAt: now);
      await db.roundsDao.create(id: 'r1', deckVersion: 1, createdAt: now);
      await db.sessionsDao.create(
        id: 's1',
        roundId: 'r1',
        memberId: 'm1',
        domain: 'architecture',
        createdAt: now,
      );
      await db.sessionsDao.create(
        id: 's2',
        roundId: 'r1',
        memberId: 'm2',
        domain: 'architecture',
        createdAt: now,
      );
      await db.matchesDao.record(
          sessionId: 's1', idA: 'a', idB: 'b', outcome: 'aWins');
      await db.matchesDao.record(
          sessionId: 's2', idA: 'a', idB: 'b', outcome: 'bWins');
      await db.readProgressDao.markRead('m1', 'i1', knewIt: true);
      await db.readProgressDao.markRead('m2', 'i1', knewIt: false);
      await db.spotProgressDao.recordAttempt('m1', 'q1', correct: true);
      await db.spotProgressDao.recordAttempt('m2', 'q1', correct: false);
      await db.discoveredThroughlinesDao.markSeen('m1', 'interval');
      await db.discoveredThroughlinesDao.markSeen('m2', 'interval');

      // Active member: deleteForever must be a no-op and leave all rows intact.
      await db.membersDao.deleteForever('m1');
      expect(await db.select(db.rankingSessions).get(), hasLength(2));
      expect(await db.select(db.rankingMatches).get(), hasLength(2));

      // Soft-delete m1, then deleteForever: all m1 rows vanish, m2 rows remain.
      await db.membersDao.remove('m1');
      await db.membersDao.deleteForever('m1');

      expect((await db.select(db.members).get()).map((m) => m.id), ['m2']);
      expect(
          (await db.select(db.rankingSessions).get()).map((s) => s.memberId),
          ['m2']);
      expect(
          (await db.select(db.rankingMatches).get()).map((m) => m.sessionId),
          ['s2']);
      expect(
          (await db.select(db.readProgress).get()).map((r) => r.memberId),
          ['m2']);
      expect(
          (await db.select(db.spotProgress).get()).map((s) => s.memberId),
          ['m2']);
      expect(
        (await db.select(db.discoveredThroughlines).get())
            .map((d) => d.memberId),
        ['m2'],
      );
    });

    test('findUnfinishedRound skips half-initialized rounds missing domain sessions',
        () async {
      final now = DateTime(2026, 6, 1);
      await db.roundsDao.create(id: 'r-partial', deckVersion: 1, createdAt: now);
      // Only 1 of 3 domain sessions exists.
      await db.sessionsDao.create(
        id: 's-only-arch',
        roundId: 'r-partial',
        memberId: 'm1',
        domain: 'architecture',
        createdAt: now,
      );
      await db.matchesDao.record(
        sessionId: 's-only-arch',
        idA: 'a',
        idB: 'b',
        outcome: 'aWins',
      );

      expect(await findUnfinishedRound(db), isNull);
    });
  });
}
