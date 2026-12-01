import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_sync/hearth_sync.dart';
import 'package:lullaby/core/errors/result.dart';
import 'package:lullaby/core/providers/database_provider.dart';
import 'package:lullaby/core/providers/sync_providers.dart';
import 'package:lullaby/features/babies/data/repositories/baby_repository_impl.dart';
import 'package:lullaby/features/babies/domain/entities/baby.dart';
import 'package:lullaby/features/export/export_service.dart';
import 'package:lullaby/features/home_widget/presentation/controllers/home_widget_controller.dart';
import 'package:lullaby/features/sync/data/lullaby_records.dart';
import 'package:lullaby/features/sync/data/record_projection.dart';
import 'package:lullaby/features/sync/data/record_writer.dart';
import 'package:lullaby/features/tracking/data/repositories/feeding_repository_impl.dart';
import 'package:lullaby/features/tracking/data/repositories/sleep_repository_impl.dart';
import 'package:lullaby/features/tracking/domain/entities/feeding_log.dart';
import 'package:lullaby/features/tracking/domain/entities/sleep_log.dart';
import 'package:lullaby/services/database/database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../test_setup.dart';

class _CapturingWriter extends DirectRecordWriter {
  _CapturingWriter(super.projection);

  final sent = <(String, String, Map<String, Object?>)>[];

  @override
  Future<void> send(
      RecordTable table, String id, Map<String, Object?> fields) {
    sent.add((table.name, id, fields));
    return super.send(table, id, fields);
  }
}

void main() {
  ensureSqlite3();
  TestWidgetsFlutterBinding.ensureInitialized();

  final t0 = DateTime(2026, 10, 1, 8, 0);
  int secs(DateTime dt) => dt.millisecondsSinceEpoch ~/ 1000;

  group('LB-1: HomeWidgetController reads open sessions directly from repositories',
      () {
    final savedWidgetData = <String, Object?>{};
    late AppDatabase db;
    late ProviderContainer container;

    setUp(() async {
      savedWidgetData.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('home_widget'),
              (call) async {
        if (call.method == 'saveWidgetData') {
          final args = call.arguments as Map;
          savedWidgetData[args['id'] as String] = args['data'];
        }
        return true;
      });
      db = AppDatabase.forTesting(NativeDatabase.memory());
      container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        recordWriterProvider
            .overrideWithValue(DirectRecordWriter(RecordProjection(db))),
      ]);
      await db.into(db.babies).insert(BabiesCompanion.insert(
            id: 'b1',
            name: 'Nora',
            dateOfBirth: DateTime(2026, 1, 1),
            isActive: const Value(true),
            createdAt: t0,
            modifiedAt: t0,
          ));
    });

    tearDown(() async {
      container.dispose();
      await db.close();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('home_widget'), null);
    });

    test('reflects open sleep and open breast feed directly from Drift',
        () async {
      final ctrl = container.read(homeWidgetControllerProvider);

      // Initially no active timer.
      await ctrl.triggerUpdate();
      expect(savedWidgetData['lullaby.active_timer_type'], isNull);

      // Insert open sleep directly into Drift (simulating sync projection).
      await db.into(db.sleepLogs).insert(SleepLogsCompanion.insert(
            id: 's1',
            babyId: 'b1',
            startTime: t0,
            type: 'nap',
            createdAt: t0,
            modifiedAt: t0,
          ));
      await ctrl.triggerUpdate();
      expect(savedWidgetData['lullaby.active_timer_type'], 'sleep');
      expect(savedWidgetData['lullaby.active_timer_start'],
          t0.toUtc().toIso8601String());

      // Insert open breast feed directly; feeding takes priority over sleep.
      final feedStart = t0.add(const Duration(minutes: 5));
      await db.into(db.feedingLogs).insert(FeedingLogsCompanion.insert(
            id: 'f1',
            babyId: 'b1',
            type: 'breast',
            startTime: feedStart,
            side: const Value('left'),
            createdAt: t0,
            modifiedAt: t0,
          ));
      await ctrl.triggerUpdate();
      expect(savedWidgetData['lullaby.active_timer_type'], 'feeding');
      expect(savedWidgetData['lullaby.active_timer_start'],
          feedStart.toUtc().toIso8601String());

      // Close both in Drift -> widget clears active timer immediately.
      await (db.update(db.feedingLogs)..where((f) => f.id.equals('f1')))
          .write(FeedingLogsCompanion(endTime: Value(t0.add(const Duration(minutes: 20)))));
      await (db.update(db.sleepLogs)..where((s) => s.id.equals('s1')))
          .write(SleepLogsCompanion(endTime: Value(t0.add(const Duration(minutes: 30)))));
      await ctrl.triggerUpdate();
      expect(savedWidgetData['lullaby.active_timer_type'], isNull);
    });
  });

  group('LB-2: Drift-managed sync tables, migration v5->v6, and stable HandoffNotes UUIDs',
      () {
    test('sync_parked_rows and sync_gap_deletes are registered in Drift schema',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final tableNames = db.allTables.map((t) => t.actualTableName).toSet();
      expect(tableNames, containsAll(['sync_parked_rows', 'sync_gap_deletes']));

      // Tables exist immediately after open without lazy raw DDL.
      final rows = await db
          .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('sync_parked_rows', 'sync_gap_deletes')")
          .get();
      expect(rows.map((r) => r.read<String>('name')).toSet(),
          {'sync_parked_rows', 'sync_gap_deletes'});
    });

    test('v5 to v6 migration succeeds when shadow tables already exist',
        () async {
      final raw = sqlite.sqlite3.openInMemory();
      // Construct a schema v5 database that already had lazily-created sync
      // shadow tables and an existing handoff_notes row without log_entry_id.
      raw.execute('PRAGMA user_version = 5');
      raw.execute('''
        CREATE TABLE babies (
          id TEXT NOT NULL PRIMARY KEY,
          name TEXT NOT NULL,
          date_of_birth INTEGER NOT NULL,
          gender TEXT,
          photo_path TEXT,
          is_active INTEGER NOT NULL DEFAULT 1,
          created_at INTEGER NOT NULL,
          modified_at INTEGER NOT NULL
        );
        CREATE TABLE feeding_logs (
          id TEXT NOT NULL PRIMARY KEY,
          baby_id TEXT NOT NULL REFERENCES babies(id),
          type TEXT NOT NULL,
          start_time INTEGER NOT NULL,
          end_time INTEGER,
          duration_minutes INTEGER,
          side TEXT,
          amount_ml REAL,
          amount_oz REAL,
          notes TEXT,
          created_at INTEGER NOT NULL,
          modified_at INTEGER NOT NULL
        );
        CREATE TABLE sleep_logs (
          id TEXT NOT NULL PRIMARY KEY,
          baby_id TEXT NOT NULL REFERENCES babies(id),
          start_time INTEGER NOT NULL,
          end_time INTEGER,
          duration_minutes INTEGER,
          type TEXT NOT NULL,
          location TEXT,
          notes TEXT,
          created_at INTEGER NOT NULL,
          modified_at INTEGER NOT NULL
        );
        CREATE TABLE diaper_logs (
          id TEXT NOT NULL PRIMARY KEY,
          baby_id TEXT NOT NULL REFERENCES babies(id),
          time INTEGER NOT NULL,
          type TEXT NOT NULL,
          color TEXT,
          notes TEXT,
          created_at INTEGER NOT NULL,
          modified_at INTEGER NOT NULL
        );
        CREATE TABLE growth_records (
          id TEXT NOT NULL PRIMARY KEY,
          baby_id TEXT NOT NULL REFERENCES babies(id),
          measured_at INTEGER NOT NULL,
          weight_kg REAL,
          height_cm REAL,
          head_circumference_cm REAL,
          notes TEXT,
          created_at INTEGER NOT NULL,
          modified_at INTEGER NOT NULL
        );
        CREATE TABLE medicine_logs (
          id TEXT NOT NULL PRIMARY KEY,
          baby_id TEXT NOT NULL REFERENCES babies(id),
          medicine_name TEXT NOT NULL,
          dosage REAL,
          dosage_unit TEXT,
          administered_at INTEGER NOT NULL,
          notes TEXT,
          created_at INTEGER NOT NULL,
          modified_at INTEGER NOT NULL
        );
        CREATE TABLE vaccine_records (
          id TEXT NOT NULL PRIMARY KEY,
          baby_id TEXT NOT NULL REFERENCES babies(id),
          vaccine_name TEXT NOT NULL,
          dose_number INTEGER,
          scheduled_date INTEGER,
          administered_date INTEGER,
          provider TEXT,
          notes TEXT,
          created_at INTEGER NOT NULL,
          modified_at INTEGER NOT NULL
        );
        CREATE TABLE handoff_notes (
          id TEXT NOT NULL PRIMARY KEY,
          baby_id TEXT NOT NULL,
          body TEXT NOT NULL,
          author TEXT,
          written_at INTEGER NOT NULL
        );
        CREATE TABLE sync_parked_rows (
          tbl TEXT NOT NULL,
          id TEXT NOT NULL,
          baby_id TEXT,
          fields TEXT NOT NULL,
          PRIMARY KEY (tbl, id)
        );
        CREATE TABLE sync_gap_deletes (
          tbl TEXT NOT NULL,
          id TEXT NOT NULL,
          PRIMARY KEY (tbl, id)
        );
      ''');
      raw.execute(
        "INSERT INTO handoff_notes (id, baby_id, body, author, written_at) "
        "VALUES ('local-uuid-1', 'b1', 'Fed at 2am', 'Mei', ?)",
        [secs(t0)],
      );
      raw.execute(
        "INSERT INTO sync_gap_deletes (tbl, id) VALUES ('feeding_logs', 'old-f1')",
      );

      final db = AppDatabase.forTesting(NativeDatabase.opened(raw));
      addTearDown(db.close);

      // Migration v5 -> v6 runs on first query without error.
      final notes = await db.select(db.handoffNotes).get();
      expect(notes, hasLength(1));
      expect(notes.single.id, 'local-uuid-1');
      expect(notes.single.logEntryId, isNull);

      final gaps = await RecordProjection(db).gapDeletes();
      expect(gaps, [(feedingSpec, 'old-f1')]);
    });

    test('HandoffNotes keeps stable UUID identity across stream projection and removal',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final projection = RecordProjection(db);
      final opBytes = Uint8List.fromList(List.filled(32, 7));

      // Stream payload carries a client-generated UUID.
      const noteUuid = '550e8400-e29b-41d4-a716-446655440000';
      await db.transaction(() => projection.apply(Changes(streams: [
            StreamUpdate(
              stream: handoffStream,
              id: opBytes,
              millis: t0.millisecondsSinceEpoch,
              counter: 0,
              device: Uint8List(32),
              record: jsonEncode({
                'id': noteUuid,
                'baby': 'b1',
                'text': 'Slept through',
                'by': 'Mei',
                'at': secs(t0),
              }),
              present: true,
            ),
          ])));

      var notes = await db.select(db.handoffNotes).get();
      expect(notes, hasLength(1));
      expect(notes.single.id, noteUuid);
      expect(notes.single.logEntryId, hex(opBytes));

      // Removing the stream entry (e.g. author forgotten) deletes by logEntryId.
      await db.transaction(() => projection.apply(Changes(streams: [
            StreamUpdate(
              stream: handoffStream,
              id: opBytes,
              millis: t0.millisecondsSinceEpoch,
              counter: 0,
              device: Uint8List(32),
              record: null,
              present: false,
            ),
          ])));

      notes = await db.select(db.handoffNotes).get();
      expect(notes, isEmpty);
    });
  });

  group('LB-3: Authoritative (startTime, endTime) without syncing duration_minutes on closed intervals',
      () {
    late AppDatabase db;
    late _CapturingWriter writer;
    late FeedingRepositoryImpl feedingRepo;
    late SleepRepositoryImpl sleepRepo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      writer = _CapturingWriter(RecordProjection(db));
      feedingRepo = FeedingRepositoryImpl(db.feedingDao, writer);
      sleepRepo = SleepRepositoryImpl(db.sleepDao, writer);

      await BabyRepositoryImpl(db.babyDao, writer).createBaby(BabyEntity(
        id: 'b1',
        name: 'Nora',
        dateOfBirth: DateTime(2026, 1, 1),
        createdAt: t0,
        modifiedAt: t0,
      ));
      writer.sent.clear();
    });

    tearDown(() => db.close());

    test('closing or editing a closed FeedingLog never sends duration_minutes',
        () async {
      final open = FeedingLogEntity(
        id: 'f1',
        babyId: 'b1',
        type: FeedingType.breast,
        startTime: t0,
        side: BreastSide.left,
        createdAt: t0,
        modifiedAt: t0,
      );
      await feedingRepo.createFeeding(open);
      writer.sent.clear();

      // Close the feed with a mismatched durationMinutes -> must NOT be sent.
      final closed = open.copyWith(
        endTime: () => t0.add(const Duration(minutes: 18)),
        durationMinutes: () => 99,
        modifiedAt: t0.add(const Duration(minutes: 18)),
      );
      await feedingRepo.updateFeeding(closed);

      expect(writer.sent, hasLength(1));
      expect(writer.sent.single.$3.containsKey('duration_minutes'), isFalse);
      expect(writer.sent.single.$3['end_time'],
          secs(t0.add(const Duration(minutes: 18))));

      final loaded =
          ((await feedingRepo.getAllForBaby('b1')) as Success<List<FeedingLogEntity>>)
              .value
              .single;
      expect(loaded.computedDuration, const Duration(minutes: 18));
      expect(loaded.durationMinutes, isNull);
    });

    test('creating a closed SleepLog omits duration_minutes from CRDT fields',
        () async {
      final closed = SleepLogEntity(
        id: 's1',
        babyId: 'b1',
        startTime: t0,
        endTime: t0.add(const Duration(minutes: 45)),
        durationMinutes: 10, // stale value must not be synced
        type: SleepType.nap,
        createdAt: t0,
        modifiedAt: t0,
      );
      await sleepRepo.createSleep(closed);

      expect(writer.sent, hasLength(1));
      expect(writer.sent.single.$3.containsKey('duration_minutes'), isFalse);

      final loaded =
          ((await sleepRepo.getAllForBaby('b1')) as Success<List<SleepLogEntity>>)
              .value
              .single;
      expect(loaded.computedDuration, const Duration(minutes: 45));
    });

    test('legacy duration-only record (endTime == null) still preserves duration_minutes',
        () async {
      final legacy = SleepLogEntity(
        id: 's-legacy',
        babyId: 'b1',
        startTime: t0,
        durationMinutes: 50,
        type: SleepType.nap,
        createdAt: t0,
        modifiedAt: t0,
      );
      await sleepRepo.createSleep(legacy);

      expect(writer.sent.single.$3['duration_minutes'], 50);
      final loaded =
          ((await sleepRepo.getAllForBaby('b1')) as Success<List<SleepLogEntity>>)
              .value
              .single;
      expect(loaded.computedDuration, const Duration(minutes: 50));
    });

    test('ExportService.generateRawCsv uses authoritative startTime..endTime',
        () {
      const exportService = ExportService();
      final csv = exportService.generateRawCsv(
        feedings: [
          FeedingLogEntity(
            id: 'f1',
            babyId: 'b1',
            type: FeedingType.breast,
            startTime: t0,
            endTime: t0.add(const Duration(minutes: 22)),
            durationMinutes: 5, // stale
            side: BreastSide.left,
            createdAt: t0,
            modifiedAt: t0,
          ),
        ],
        sleeps: [
          SleepLogEntity(
            id: 's1',
            babyId: 'b1',
            startTime: t0,
            endTime: t0.add(const Duration(minutes: 65)),
            durationMinutes: 12, // stale
            type: SleepType.nap,
            createdAt: t0,
            modifiedAt: t0,
          ),
        ],
        diapers: const [],
        growthRecords: const [],
        medicines: const [],
        vaccines: const [],
      );

      expect(csv, contains('breast 22min left'));
      expect(csv, isNot(contains('breast 5min')));
      expect(csv, contains('nap 65min'));
      expect(csv, isNot(contains('nap 12min')));
    });
  });
}
