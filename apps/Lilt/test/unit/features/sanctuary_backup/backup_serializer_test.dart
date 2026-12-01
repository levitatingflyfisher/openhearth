import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/domain/repositories/names_repository.dart';
import 'package:lilt/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:lilt/services/database/database.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

void main() {
  late AppDatabase db;
  late LiltBackupSerializer serializer;

  final now = DateTime(2026, 7, 12);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    serializer = LiltBackupSerializer(db);
  });

  tearDown(() => db.close());

  /// Seeds a custom name, a ranking round + session + match, and shortlist
  /// entries referencing a bundled catalog name, a custom name, and a retired
  /// catalog ID.
  Future<void> seedData() async {
    await db.into(db.customNames).insert(CustomNamesCompanion.insert(
          id: 'zephyr-m',
          display: 'Zephyr',
          gender: 'm',
          variants: '[]',
        ));

    await db.into(db.rankingRounds).insert(RankingRoundsCompanion.insert(
          id: 'r1',
          poolIds: '["eliot-m","zephyr-m"]',
          genderFilter: 'm',
          poolSize: 2,
          resultsLocked: const Value(false),
          createdAt: now,
        ));

    await db.into(db.sessions).insert(SessionsCompanion.insert(
          id: 's1',
          roundId: 'r1',
          isComplete: const Value(true),
          createdAt: now,
          completedAt: Value(now),
        ));

    await db.into(db.eloMatchRows).insert(EloMatchRowsCompanion.insert(
          sessionId: 's1',
          nameIdA: 'eliot-m',
          nameIdB: 'zephyr-m',
          outcome: 'aWins',
          matchedAt: now,
        ));

    await db.into(db.shortlistEntries).insert(ShortlistEntriesCompanion.insert(
          id: 'sh-catalog',
          nameId: 'eliot-m',
          note: const Value('catalog name pick'),
          addedAt: now,
        ));
    await db.into(db.shortlistEntries).insert(ShortlistEntriesCompanion.insert(
          id: 'sh-custom',
          nameId: 'zephyr-m',
          addedAt: now,
        ));
  }

  group('BackupSerializer', () {
    test('dumpAll carries app + schemaVersion + createdAt envelope', () async {
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      expect(json['app'], equals('lilt'));
      expect(json['schemaVersion'], equals(db.schemaVersion));
      expect(json['exportedAt'], isNotNull);
      expect(json['createdAt'], isNotNull);
      expect(DateTime.parse(json['createdAt'] as String), isA<DateTime>());
      expect(json['tables'], isA<Map<String, dynamic>>());
    });

    test('dumpAll includes customNames, rankingRounds, sessions, matches, and shortlist',
        () async {
      await seedData();
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final tables = json['tables'] as Map<String, dynamic>;

      final names = (tables['customNames'] as List).cast<Map<String, dynamic>>();
      expect(names, hasLength(1));
      expect(names.single['id'], equals('zephyr-m'));
      expect(tables['rankingRounds'], hasLength(1));
      expect(tables['sessions'], hasLength(1));
      expect(tables['eloMatchRows'], hasLength(1));
      expect(tables['shortlistEntries'], hasLength(2));
    });

    test(
        'restoreAll onto a fresh DB restores bundled-ID and retired-ID '
        'shortlist entries without FK failure and never suppresses catalog load',
        () async {
      await seedData();
      await db.into(db.shortlistEntries).insert(ShortlistEntriesCompanion.insert(
            id: 'sh-retired',
            nameId: 'retired-name-f',
            note: const Value('from older version'),
            addedAt: now,
          ));
      final bytes = await serializer.dumpAll();

      // Fresh install DB before ensureLoaded() has ever run.
      final freshDb = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(freshDb.close);
      await LiltBackupSerializer(freshDb).restoreAll(bytes);

      // Bundled catalog still loads cleanly after restore!
      final namesRepo = NamesRepository(
        freshDb.namesDao,
        loadAsset: () async => jsonEncode({
          'version': 1,
          'names': [
            {
              'id': 'eliot-m',
              'display': 'Eliot',
              'gender': 'm',
              'variants': <String>[],
            },
          ],
        }),
      );
      expect(await namesRepo.isLoaded(), isFalse);
      await namesRepo.ensureLoaded();
      expect(await namesRepo.isLoaded(), isTrue);

      final allNames = await namesRepo.getAll();
      expect(allNames.map((n) => n.id).toSet(), {'eliot-m', 'zephyr-m'});

      final shortlist = await freshDb.select(freshDb.shortlistEntries).get();
      expect(
        shortlist.map((s) => s.nameId).toSet(),
        {'eliot-m', 'zephyr-m', 'retired-name-f'},
      );
    });

    test('restoreAll round-trips session peeking-prevention state exactly',
        () async {
      await seedData();
      final bytes = await serializer.dumpAll();

      await serializer.restoreAll(bytes);

      final rounds = await db.select(db.rankingRounds).get();
      expect(rounds, hasLength(1));
      expect(rounds.single.resultsLocked, isFalse);
      final sessions = await db.select(db.sessions).get();
      expect(sessions, hasLength(1));
      expect(sessions.single.isComplete, isTrue);
      expect(sessions.single.roundId, 'r1');
    });

    test('restoreAll round-trips a couple RankingRound with both partners',
        () async {
      await db.into(db.rankingRounds).insert(RankingRoundsCompanion.insert(
            id: 'r-couple',
            poolIds: '["eliot-m","zephyr-m"]',
            genderFilter: 'm',
            poolSize: 2,
            createdAt: now,
          ));
      for (final (id, label) in [('pa', 'Partner A'), ('pb', 'Partner B')]) {
        await db.into(db.sessions).insert(SessionsCompanion.insert(
              id: id,
              roundId: 'r-couple',
              participantLabel: Value(label),
              createdAt: now,
            ));
      }
      final bytes = await serializer.dumpAll();

      await serializer.restoreAll(bytes);

      final sessions = await db.select(db.sessions).get();
      expect(
        {for (final s in sessions) s.id: s.roundId},
        {'pa': 'r-couple', 'pb': 'r-couple'},
      );
    });

    test('restoreAll keeps cleared rounds cleared', () async {
      final cleared = DateTime.utc(2026, 9, 27, 12);
      await db.into(db.rankingRounds).insert(RankingRoundsCompanion.insert(
            id: 'r-gone',
            poolIds: '[]',
            genderFilter: 'all',
            poolSize: 0,
            createdAt: now,
            deletedAt: Value(cleared),
          ));
      await db.into(db.sessions).insert(SessionsCompanion.insert(
            id: 'gone',
            roundId: 'r-gone',
            createdAt: now,
          ));
      final bytes = await serializer.dumpAll();

      await serializer.restoreAll(bytes);

      final round = (await db.select(db.rankingRounds).get()).single;
      expect(round.deletedAt?.toUtc(), cleared,
          reason: 'a restore must not resurrect a round the person cleared');
    });

    test('restoreAll preserves match sequence for sequential Elo replay',
        () async {
      await db.into(db.rankingRounds).insert(RankingRoundsCompanion.insert(
            id: 'r-seq',
            poolIds: '["a-m","b-m","c-m"]',
            genderFilter: 'm',
            poolSize: 3,
            createdAt: now,
          ));
      await db.into(db.sessions).insert(SessionsCompanion.insert(
            id: 's-seq',
            roundId: 'r-seq',
            createdAt: now,
          ));
      await db.into(db.eloMatchRows).insert(EloMatchRowsCompanion.insert(
            sessionId: 's-seq',
            nameIdA: 'c-m',
            nameIdB: 'a-m',
            outcome: 'aWins',
            matchedAt: now,
          ));
      await db.into(db.eloMatchRows).insert(EloMatchRowsCompanion.insert(
            sessionId: 's-seq',
            nameIdA: 'a-m',
            nameIdB: 'b-m',
            outcome: 'bWins',
            matchedAt: now,
          ));
      await db.into(db.eloMatchRows).insert(EloMatchRowsCompanion.insert(
            sessionId: 's-seq',
            nameIdA: 'b-m',
            nameIdB: 'c-m',
            outcome: 'tie',
            matchedAt: now,
          ));

      final before = await (db.select(db.eloMatchRows)
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();
      final beforeSeq =
          before.map((m) => (m.nameIdA, m.nameIdB, m.outcome)).toList();

      final bytes = await serializer.dumpAll();
      await serializer.restoreAll(bytes);

      final after = await (db.select(db.eloMatchRows)
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();
      final afterSeq =
          after.map((m) => (m.nameIdA, m.nameIdB, m.outcome)).toList();

      expect(afterSeq, equals(beforeSeq));
    });

    test('restoreAll wipes existing custom/session data before inserting',
        () async {
      await seedData();

      final db2 = AppDatabase.forTesting(NativeDatabase.memory());
      final serializer2 = LiltBackupSerializer(db2);
      await db2.into(db2.customNames).insert(CustomNamesCompanion.insert(
            id: 'mara-f',
            display: 'Mara',
            gender: 'f',
            variants: '[]',
          ));
      final otherDump = await serializer2.dumpAll();
      await db2.close();

      await serializer.restoreAll(otherDump);

      final names = await db.select(db.customNames).get();
      expect(names.map((n) => n.id).toSet(), {'mara-f'});
      expect(await db.select(db.rankingRounds).get(), isEmpty);
      expect(await db.select(db.sessions).get(), isEmpty);
    });

    test('restoreAll rejects a backup from a different app', () async {
      final payload = jsonEncode({
        'app': 'lullaby',
        'schemaVersion': 1,
        'exportedAt': now.toIso8601String(),
        'tables': <String, dynamic>{},
      });
      final bytes = Uint8List.fromList(utf8.encode(payload));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('restoreAll rejects a future schema version', () async {
      final payload = jsonEncode({
        'app': 'lilt',
        'schemaVersion': 999,
        'exportedAt': now.toIso8601String(),
        'tables': <String, dynamic>{},
      });
      final bytes = Uint8List.fromList(utf8.encode(payload));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<BackupSchemaException>()),
      );
    });

    test('restoreAll rejects missing schemaVersion', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lilt',
        'tables': <String, dynamic>{},
      })));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('restoreAll rejects missing tables key', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lilt',
        'schemaVersion': 1,
      })));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('a rejected restore never touches existing data (fail closed)',
        () async {
      await seedData();

      final badPayload = jsonEncode({
        'app': 'lilt',
        'schemaVersion': 999,
        'tables': <String, dynamic>{},
      });
      final bytes = Uint8List.fromList(utf8.encode(badPayload));

      await expectLater(
        () => serializer.restoreAll(bytes),
        throwsA(isA<BackupSchemaException>()),
      );

      expect(await db.select(db.sessions).get(), hasLength(1));
    });

    test('a restore that fails after the wipe rolls back and keeps the data',
        () async {
      await seedData();

      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lilt',
        'schemaVersion': db.schemaVersion,
        'tables': {
          'customNames': <dynamic>[],
          'rankingRounds': [
            {'id': 'r-bad', 'poolIds': 7},
          ],
          'sessions': <dynamic>[],
          'eloMatchRows': <dynamic>[],
          'shortlistEntries': <dynamic>[],
        },
      })));

      await expectLater(() => serializer.restoreAll(bytes), throwsA(anything));

      expect(await db.select(db.rankingRounds).get(), hasLength(1));
      expect(await db.select(db.sessions).get(), hasLength(1));
      expect(await db.select(db.eloMatchRows).get(), hasLength(1));
      expect(await db.select(db.shortlistEntries).get(), hasLength(2));
      expect((await db.select(db.customNames).get()).single.id, 'zephyr-m');
    });

    test(
        'WIRE-COMPAT: a legacy v1/v3 backup (nameEntries + sessions with '
        'partnerSessionId, no rankingRounds) restores cleanly into v4',
        () async {
      final legacy = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lilt',
        'schemaVersion': 3,
        'exportedAt': now.toUtc().toIso8601String(),
        'tables': {
          'nameEntries': [
            {
              'id': 'zephyr-m',
              'display': 'Zephyr',
              'gender': 'm',
              'variants': '[]',
              'isCustom': true,
            },
          ],
          'sessions': [
            {
              'id': 'pa',
              'participantLabel': 'Partner A',
              'poolIds': '["eliot-m","zephyr-m"]',
              'genderFilter': 'm',
              'poolSize': 2,
              'isComplete': true,
              'resultsLocked': true,
              'createdAt': now.millisecondsSinceEpoch,
              'completedAt': now.millisecondsSinceEpoch,
              'partnerSessionId': 'pb',
              'deletedAt': null,
            },
            {
              'id': 'pb',
              'participantLabel': 'Partner B',
              'poolIds': '["eliot-m","zephyr-m"]',
              'genderFilter': 'm',
              'poolSize': 2,
              'isComplete': true,
              'resultsLocked': true,
              'createdAt': now.millisecondsSinceEpoch + 1000,
              'completedAt': now.millisecondsSinceEpoch + 2000,
              'partnerSessionId': 'pa',
              'deletedAt': null,
            },
          ],
          'eloMatchRows': <dynamic>[],
          'shortlistEntries': [
            {
              'id': 'sh1',
              'nameId': 'eliot-m',
              'note': 'bundled',
              'addedAt': now.millisecondsSinceEpoch,
            },
          ],
        },
      })));

      await serializer.restoreAll(legacy);

      final names = await db.select(db.customNames).get();
      expect(names.single.id, equals('zephyr-m'));

      final rounds = await db.select(db.rankingRounds).get();
      expect(rounds, hasLength(1));
      final sessions = await db.select(db.sessions).get();
      expect(sessions, hasLength(2));
      expect(sessions[0].roundId, equals(sessions[1].roundId));
      expect(sessions[0].roundId, equals(rounds.single.id));
    });
  });

  group('PreviewableBackupSerializer', () {
    test('describeBackup reports counts + metadata for a real dump', () async {
      await seedData();
      final bytes = await serializer.dumpAll();

      final manifest = await serializer.describeBackup(bytes);

      expect(manifest.appId, equals('lilt'));
      expect(manifest.schemaVersion, equals(db.schemaVersion));
      expect(manifest.createdAt, isNotNull);
      expect(manifest.tableCounts['customNames'], equals(1));
      expect(manifest.tableCounts['rankingRounds'], equals(1));
      expect(manifest.tableCounts['sessions'], equals(1));
      expect(manifest.tableCounts['eloMatchRows'], equals(1));
      expect(manifest.tableCounts['shortlistEntries'], equals(2));
    });

    test('describeBackup shares restoreAll gate: rejects a wrong app', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lullaby',
        'schemaVersion': 1,
        'tables': <String, dynamic>{},
      })));

      expect(
        () => serializer.describeBackup(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('describeBackup shares restoreAll gate: rejects a future schema',
        () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lilt',
        'schemaVersion': 999,
        'tables': <String, dynamic>{},
      })));

      expect(
        () => serializer.describeBackup(bytes),
        throwsA(isA<BackupSchemaException>()),
      );
    });

    test('describeBackup shares restoreAll gate: rejects missing tables',
        () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lilt',
        'schemaVersion': 1,
      })));

      expect(
        () => serializer.describeBackup(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('describeBackup never writes', () async {
      await seedData();
      final before = (await db.select(db.customNames).get()).length;

      await serializer.describeBackup(await serializer.dumpAll());

      final after = (await db.select(db.customNames).get()).length;
      expect(after, equals(before));
    });
  });
}
