import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lullaby/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:lullaby/features/sync/data/household_sync.dart';
import 'package:lullaby/features/sync/data/lullaby_records.dart';
import 'package:lullaby/features/sync/data/record_projection.dart';
import 'package:lullaby/features/sync/data/record_writer.dart';
import 'package:lullaby/features/sync/data/sync_settings_store.dart';
import 'package:lullaby/services/database/database.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

import '../../../test_setup.dart';

class _RecordingSyncWriter extends DirectRecordWriter {
  _RecordingSyncWriter(super.projection);

  final puts = <(String, String, Map<String, Object?>)>[];
  final deletes = <(String, String)>[];
  final notes = <(String?, String, String, DateTime, String?)>[];

  @override
  Future<void> send(
      RecordTable table, String id, Map<String, Object?> fields) {
    puts.add((table.name, id, fields));
    return super.send(table, id, fields);
  }

  @override
  Future<void> delete(RecordTable table, String id) {
    deletes.add((table.name, id));
    return super.delete(table, id);
  }

  @override
  Future<void> addHandoffNote({
    String? id,
    required String babyId,
    required String text,
    required DateTime at,
    String? author,
  }) {
    notes.add((id, babyId, text, at, author));
    return super.addHandoffNote(
      id: id,
      babyId: babyId,
      text: text,
      at: at,
      author: author,
    );
  }
}

void main() {
  ensureSqlite3();

  late AppDatabase db;
  late LullabyBackupSerializer serializer;

  final now = DateTime(2026, 4, 10);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    serializer = LullabyBackupSerializer(db);
  });

  tearDown(() => db.close());

  Future<void> seedData() async {
    await db.into(db.babies).insert(BabiesCompanion.insert(
          id: 'b1',
          name: 'Alice',
          dateOfBirth: DateTime(2025, 6, 1),
          gender: const Value('female'),
          createdAt: now,
          modifiedAt: now,
        ));

    await db.into(db.feedingLogs).insert(FeedingLogsCompanion.insert(
          id: 'f1',
          babyId: 'b1',
          type: 'breast',
          startTime: now,
          side: const Value('left'),
          durationMinutes: const Value(15),
          createdAt: now,
          modifiedAt: now,
        ));

    await db.into(db.sleepLogs).insert(SleepLogsCompanion.insert(
          id: 's1',
          babyId: 'b1',
          startTime: now,
          type: 'nap',
          location: const Value('crib'),
          createdAt: now,
          modifiedAt: now,
        ));

    await db.into(db.diaperLogs).insert(DiaperLogsCompanion.insert(
          id: 'd1',
          babyId: 'b1',
          time: now,
          type: 'wet',
          createdAt: now,
          modifiedAt: now,
        ));

    await db.into(db.growthRecords).insert(GrowthRecordsCompanion.insert(
          id: 'g1',
          babyId: 'b1',
          measuredAt: now,
          weightKg: const Value(7.5),
          heightCm: const Value(65.0),
          createdAt: now,
          modifiedAt: now,
        ));

    await db.into(db.medicineLogs).insert(MedicineLogsCompanion.insert(
          id: 'm1',
          babyId: 'b1',
          medicineName: 'Tylenol',
          dosage: const Value(2.5),
          dosageUnit: const Value('mL'),
          administeredAt: now,
          createdAt: now,
          modifiedAt: now,
        ));

    await db.into(db.vaccineRecords).insert(VaccineRecordsCompanion.insert(
          id: 'v1',
          babyId: 'b1',
          vaccineName: 'DTaP',
          doseNumber: const Value(1),
          administeredDate: Value(now),
          createdAt: now,
          modifiedAt: now,
        ));
  }

  group('BackupSerializer', () {
    test('dumpAll includes schemaVersion and all tables', () async {
      await seedData();
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      expect(json['schemaVersion'], equals(db.schemaVersion));
      expect(json['exportedAt'], isNotNull);

      final tables = json['tables'] as Map<String, dynamic>;
      expect(tables['babies'], hasLength(1));
      expect(tables['feedingLogs'], hasLength(1));
      expect(tables['sleepLogs'], hasLength(1));
      expect(tables['diaperLogs'], hasLength(1));
      expect(tables['growthRecords'], hasLength(1));
      expect(tables['medicineLogs'], hasLength(1));
      expect(tables['vaccineRecords'], hasLength(1));

      // Spot-check baby data round-trips through JSON
      final baby = tables['babies'][0] as Map<String, dynamic>;
      expect(baby['name'], equals('Alice'));
      expect(baby['gender'], equals('female'));
    });

    test('dumpAll on empty DB produces valid payload with zero rows', () async {
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      expect(json['schemaVersion'], equals(db.schemaVersion));
      final tables = json['tables'] as Map<String, dynamic>;
      for (final entry in tables.entries) {
        expect(entry.value, isEmpty, reason: '${entry.key} should be empty');
      }
    });

    test('restoreAll round-trips all data', () async {
      await seedData();
      final bytes = await serializer.dumpAll();

      // Wipe and restore into same DB
      await serializer.restoreAll(bytes);

      // Verify all data survived
      final babies = await db.select(db.babies).get();
      expect(babies, hasLength(1));
      expect(babies.first.name, equals('Alice'));
      expect(babies.first.gender, equals('female'));

      final feedings = await db.select(db.feedingLogs).get();
      expect(feedings, hasLength(1));
      expect(feedings.first.type, equals('breast'));
      expect(feedings.first.side, equals('left'));
      expect(feedings.first.durationMinutes, equals(15));

      final sleeps = await db.select(db.sleepLogs).get();
      expect(sleeps, hasLength(1));
      expect(sleeps.first.type, equals('nap'));
      expect(sleeps.first.location, equals('crib'));

      final diapers = await db.select(db.diaperLogs).get();
      expect(diapers, hasLength(1));
      expect(diapers.first.type, equals('wet'));

      final growth = await db.select(db.growthRecords).get();
      expect(growth, hasLength(1));
      expect(growth.first.weightKg, equals(7.5));
      expect(growth.first.heightCm, equals(65.0));

      final meds = await db.select(db.medicineLogs).get();
      expect(meds, hasLength(1));
      expect(meds.first.medicineName, equals('Tylenol'));
      expect(meds.first.dosage, equals(2.5));

      final vaccines = await db.select(db.vaccineRecords).get();
      expect(vaccines, hasLength(1));
      expect(vaccines.first.vaccineName, equals('DTaP'));
      expect(vaccines.first.doseNumber, equals(1));
    });

    test('restoreAll wipes existing data before inserting', () async {
      // Seed initial data
      await seedData();

      // Create a dump with different data
      final db2 = AppDatabase.forTesting(NativeDatabase.memory());
      final serializer2 = LullabyBackupSerializer(db2);
      await db2.into(db2.babies).insert(BabiesCompanion.insert(
            id: 'b2',
            name: 'Bob',
            dateOfBirth: DateTime(2025, 1, 1),
            createdAt: now,
            modifiedAt: now,
          ));
      final otherDump = await serializer2.dumpAll();
      await db2.close();

      // Restore over existing data
      await serializer.restoreAll(otherDump);

      final babies = await db.select(db.babies).get();
      expect(babies, hasLength(1));
      expect(babies.first.name, equals('Bob'));

      // Old data should be gone
      final feedings = await db.select(db.feedingLogs).get();
      expect(feedings, isEmpty);
    });

    // LB-2: restoring a backup while sync is enabled writes deletes, puts, and
    // handoff notes through RecordWriter instead of throwing.
    test('restoreAll succeeds cleanly when sync is enabled via syncWriter',
        () async {
      await seedData();
      // Add an extra baby + closed feeding + handoff note in another DB dump.
      final db2 = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db2.close);
      await db2.into(db2.babies).insert(BabiesCompanion.insert(
            id: 'b2',
            name: 'Bob',
            dateOfBirth: DateTime(2025, 2, 1),
            photoPath: const Value('/photos/bob.png'),
            isActive: const Value(true),
            createdAt: now,
            modifiedAt: now,
          ));
      await db2.into(db2.feedingLogs).insert(FeedingLogsCompanion.insert(
            id: 'f2',
            babyId: 'b2',
            type: 'breast',
            startTime: now,
            endTime: Value(now.add(const Duration(minutes: 20))),
            durationMinutes: const Value(99), // stale; stripped on closed interval
            createdAt: now,
            modifiedAt: now,
          ));
      await db2.into(db2.handoffNotes).insert(HandoffNotesCompanion.insert(
            id: 'note-uuid-1',
            babyId: 'b2',
            body: 'Sleeps well after bath',
            author: const Value('Jordan'),
            writtenAt: now,
          ));
      final dump = await LullabyBackupSerializer(db2).dumpAll();

      final writer = _RecordingSyncWriter(RecordProjection(db));
      final syncing =
          LullabyBackupSerializer(db, syncWriter: () async => writer);
      await syncing.restoreAll(dump);

      // Existing records absent from backup were deleted children-before-parents.
      final deletedTables = writer.deletes.map((e) => e.$1).toList();
      expect(deletedTables, contains('feeding_logs'));
      expect(deletedTables.last, 'babies');

      // Restored rows went through RecordWriter.put and stripped closed duration.
      final feedingPut =
          writer.puts.firstWhere((e) => e.$1 == 'feeding_logs' && e.$2 == 'f2');
      expect(feedingPut.$3.containsKey('duration_minutes'), isFalse);

      // Handoff note preserved its stable UUID and author.
      expect(writer.notes, hasLength(1));
      expect(writer.notes.single.$1, 'note-uuid-1');
      expect(writer.notes.single.$5, 'Jordan');

      // Local DB matches restored backup, including device-local baby columns.
      final babies = await db.select(db.babies).get();
      expect(babies.single.id, 'b2');
      expect(babies.single.photoPath, '/photos/bob.png');
      expect(babies.single.isActive, isTrue);
      final notes = await db.select(db.handoffNotes).get();
      expect(notes.single.id, 'note-uuid-1');
    });

    test('restoreAll succeeds cleanly when HouseholdSync is on in needsWords gap',
        () async {
      await seedData();
      final db2 = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db2.close);
      await db2.into(db2.babies).insert(BabiesCompanion.insert(
            id: 'b2',
            name: 'Clara',
            dateOfBirth: DateTime(2025, 3, 1),
            createdAt: now,
            modifiedAt: now,
          ));
      final dump = await LullabyBackupSerializer(db2).dumpAll();

      // Simulate sync enabled with a household log present, but words missing.
      final storage = InMemorySecretStorage();
      await SyncSettingsStore(storage)
          .write(const SyncSettings(on: true, label: 'Mei'));
      await db.customStatement(
          'CREATE TABLE hearth_records (key BLOB PRIMARY KEY, value BLOB)');
      await db.customStatement(
          "INSERT INTO hearth_records VALUES (x'01', x'02')");
      final sync = HouseholdSync(
        db: db,
        settingsStore: SyncSettingsStore(storage),
        readWords: () async => null,
        deriveSeed: (_) => throw StateError('not called'),
        signer: () => throw StateError('not called'),
        initBridge: () async {},
        forgetWords: () async {},
      );
      addTearDown(sync.close);

      final syncing = LullabyBackupSerializer(db, sync: sync);
      await syncing.restoreAll(dump);

      expect((await db.select(db.babies).get()).single.name, 'Clara');
      // Removed rows were recorded in Drift's sync_gap_deletes table for replay.
      final gaps = await sync.projection.gapDeletes();
      expect(gaps.map((g) => g.$2), containsAll(['b1', 'f1', 's1']));
    });

    test('restoreAll rejects future schema version', () async {
      final payload = jsonEncode({
        'schemaVersion': 999,
        'exportedAt': DateTime.now().toIso8601String(),
        'tables': {
          'babies': <dynamic>[],
          'feedingLogs': <dynamic>[],
          'sleepLogs': <dynamic>[],
          'diaperLogs': <dynamic>[],
          'growthRecords': <dynamic>[],
          'medicineLogs': <dynamic>[],
          'vaccineRecords': <dynamic>[],
        },
      });
      final bytes = Uint8List.fromList(utf8.encode(payload));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<BackupSchemaException>()),
      );
    });

    test('restoreAll rejects missing schemaVersion', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'tables': <String, dynamic>{},
      })));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('restoreAll rejects missing tables key', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'schemaVersion': 3,
      })));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    // The night handoff's notes are records like any other: a backup keeps
    // them, and a restore brings them back with their author and time.
    test('handoff notes are backed up and restored', () async {
      await seedData();
      await db.into(db.handoffNotes).insert(HandoffNotesCompanion.insert(
            id: 'n1',
            babyId: 'b1',
            body: 'Fed at 2, should sleep till 5',
            author: const Value('Phone 2'),
            writtenAt: DateTime(2026, 4, 10, 2, 5),
          ));
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      expect((json['tables'] as Map)['handoffNotes'], hasLength(1));

      await db.delete(db.handoffNotes).go();
      await serializer.restoreAll(bytes);
      final notes = await db.select(db.handoffNotes).get();
      expect(notes, hasLength(1));
      expect(notes.single.id, 'n1');
      expect(notes.single.babyId, 'b1');
      expect(notes.single.body, 'Fed at 2, should sleep till 5');
      expect(notes.single.author, 'Phone 2');
      expect(notes.single.writtenAt, DateTime(2026, 4, 10, 2, 5));
    });

    test('a restore replaces the notes too, even from a backup that had none', () async {
      await db.into(db.handoffNotes).insert(HandoffNotesCompanion.insert(
            id: 'n0', babyId: 'b1', body: 'old', writtenAt: now));
      final payload = jsonEncode({
        'schemaVersion': db.schemaVersion,
        'exportedAt': DateTime.now().toIso8601String(),
        'tables': {'babies': <dynamic>[]},
      });
      await serializer.restoreAll(Uint8List.fromList(utf8.encode(payload)));
      expect(await db.select(db.handoffNotes).get(), isEmpty);
    });

    test('restoreAll handles missing table gracefully (old backup)', () async {
      // A v2 backup might not have medicineLogs/vaccineRecords
      final payload = jsonEncode({
        'schemaVersion': 2,
        'exportedAt': DateTime.now().toIso8601String(),
        'tables': {
          'babies': <dynamic>[],
          'feedingLogs': <dynamic>[],
          'sleepLogs': <dynamic>[],
          'diaperLogs': <dynamic>[],
          'growthRecords': <dynamic>[],
          // medicineLogs and vaccineRecords intentionally absent
        },
      });
      final bytes = Uint8List.fromList(utf8.encode(payload));

      // Should not throw — missing tables just mean zero rows
      await serializer.restoreAll(bytes);

      final meds = await db.select(db.medicineLogs).get();
      expect(meds, isEmpty);
    });
  });

  group('v2 retention-spec envelope (additive, old readers unaffected)', () {
    test(
        'dumpAll KEEPS the legacy shape (schemaVersion/exportedAt/tables at '
        'top level) and ADDS app + createdAt', () async {
      await seedData();
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      // Legacy keys old shipped readers depend on — MUST stay top-level.
      expect(json['schemaVersion'], db.schemaVersion);
      expect(json['exportedAt'], isA<String>());
      expect(json['tables'], isA<Map<String, dynamic>>());
      // New additive keys (ignored by old readers, used by v2 preview).
      expect(json['app'], 'lullaby');
      expect(DateTime.parse(json['createdAt'] as String).isUtc, isTrue);
    });

    test('a LEGACY backup with NO app key still restores', () async {
      await seedData();
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      json.remove('app');
      json.remove('createdAt'); // exactly what shipped Lullaby wrote
      final legacy = Uint8List.fromList(utf8.encode(jsonEncode(json)));

      // restoreAll wipes-and-replaces itself; a legacy envelope must drive
      // that full path successfully.
      await serializer.restoreAll(legacy);
      expect(await db.select(db.babies).get(), hasLength(1));
      expect(await db.select(db.feedingLogs).get(), hasLength(1));
    });

    test('a backup carrying a DIFFERENT app id now rejects (new protection)',
        () async {
      final foreign = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'furrow',
        'schemaVersion': 1,
        'tables': <String, Object?>{},
      })));
      expect(() => serializer.restoreAll(foreign),
          throwsA(isA<FormatException>()));
    });

    test(
        'describeBackup dry-run parses: counts rows, rejects future schema, '
        'never writes', () async {
      await seedData();
      final bytes = await serializer.dumpAll();

      expect(serializer, isA<PreviewableBackupSerializer>());
      final manifest = await serializer.describeBackup(bytes);
      expect(manifest.appId, 'lullaby');
      expect(manifest.tableCounts['babies'], 1);
      expect(manifest.tableCounts['feedingLogs'], 1);
      expect(manifest.createdAt, isNotNull);

      final tooNew = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lullaby',
        'schemaVersion': 99,
        'tables': <String, Object?>{},
      })));
      expect(() => serializer.describeBackup(tooNew),
          throwsA(isA<BackupSchemaException>()));

      // REVIEW FIX: describe must reject payloads restoreAll would reject —
      // including a missing/non-map tables key.
      final noTables = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lullaby',
        'schemaVersion': db.schemaVersion,
        'exportedAt': '2026-06-01T10:00:00.000Z',
      })));
      expect(() => serializer.describeBackup(noTables),
          throwsA(isA<FormatException>()));

      expect(await db.select(db.babies).get(), hasLength(1),
          reason: 'describe must never write');
    });
  });
}
