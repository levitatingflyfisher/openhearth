import 'dart:io';

import 'package:drift/drift.dart'
    show OpeningDetails, QueryExecutor, QueryExecutorUser, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/data/awards_dao.dart';
import 'package:furrow/features/habits/data/focus_override_store.dart';
import 'package:furrow/features/habits/data/habit_marks_dao.dart';
import 'package:furrow/features/habits/data/habits_dao.dart';
import 'package:furrow/features/habits/data/habits_repository.dart';
import 'package:furrow/features/habits/domain/habit_entry.dart';
import 'package:furrow/features/habits/domain/habit_enums.dart';
import 'package:furrow/features/settings/data/local_settings_repository.dart';

void main() {
  group('v3 schema constraints (Findings #16, #17, #18)', () {
    late AppDatabase db;
    late HabitsRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = HabitsRepository(HabitsDao(db), HabitMarksDao(db));
    });
    tearDown(() => db.close());

    test('DailyMarks enforces composite PK (habitId, dateDay) and drops completed',
        () async {
      final id = await repo.createHabit(name: 'Walk', cadence: Cadence.binary);
      await db.into(db.dailyMarks).insert(DailyMarksCompanion.insert(
            habitId: id,
            dateDay: '2026-07-01',
            value: const Value(1),
            createdAt: 1,
            updatedAt: 1,
          ));

      // Inserting a second row for the same (habitId, dateDay) must fail at DB level.
      await expectLater(
        db.into(db.dailyMarks).insert(DailyMarksCompanion.insert(
              habitId: id,
              dateDay: '2026-07-01',
              value: const Value(1),
              createdAt: 2,
              updatedAt: 2,
            )),
        throwsA(anything),
      );

      final cols = (await db.customSelect('PRAGMA table_info(daily_marks)').get())
          .map((r) => r.read<String>('name'))
          .toSet();
      expect(cols, isNot(contains('completed')));
      expect(cols, containsAll(['habit_id', 'date_day', 'value']));
    });

    test('DurationSessions allows multiple sessions per day and drops completed/value',
        () async {
      final id = await repo.createHabit(
        name: 'Read',
        cadence: Cadence.duration,
        targetValue: 1800,
      );
      final h = (await repo.getHabit(id))!;
      await repo.addDurationSession(
        h,
        '2026-07-01',
        startMillis: 1000,
        endMillis: 1900,
        durationSecs: 900,
        notes: 'morning',
      );
      await repo.addDurationSession(
        h,
        '2026-07-01',
        startMillis: 5000,
        endMillis: 6000,
        durationSecs: 1000,
        notes: 'evening',
      );

      final sessions = await db.select(db.durationSessions).get();
      expect(sessions, hasLength(2));

      final cols =
          (await db.customSelect('PRAGMA table_info(duration_sessions)').get())
              .map((r) => r.read<String>('name'))
              .toSet();
      expect(cols, isNot(contains('completed')));
      expect(cols, isNot(contains('value')));
      expect(
        cols,
        containsAll(['id', 'habit_id', 'date_day', 'start_time', 'end_time', 'duration_secs', 'notes']),
      );
    });

    test('FocusOverrideStore uses VirtueFocusOverrides table, never UserPrefs',
        () async {
      final store = FocusOverrideStore(db);
      await store.setOverride(DateTime(2026, 7, 27), 'order');

      expect(await db.select(db.userPrefs).get(), isEmpty);
      final rows = await db.select(db.virtueFocusOverrides).get();
      expect(rows, hasLength(1));
      expect(rows.single.weekMonday, '2026-07-27');
      expect(rows.single.virtueKey, 'order');
    });

    test(
        'deleteHabitForever cascades DailyMarks/DurationSessions and nulls HabitBadges.habitId',
        () async {
      final binId =
          await repo.createHabit(name: 'Walk', cadence: Cadence.binary);
      final durId = await repo.createHabit(
        name: 'Read',
        cadence: Cadence.duration,
        targetValue: 1200,
      );
      final bin = (await repo.getHabit(binId))!;
      final dur = (await repo.getHabit(durId))!;

      await repo.setBinary(bin, '2026-07-01', true);
      await repo.addDurationSession(
        dur,
        '2026-07-01',
        startMillis: 0,
        endMillis: 600000,
        durationSecs: 600,
      );

      // Attach a badge directly to binId to exercise ON DELETE SET NULL.
      await (db.update(db.habitBadges)
            ..where((b) => b.id.equals('first_mark')))
          .write(HabitBadgesCompanion(
        habitId: Value(binId),
        earnedAt: const Value(999),
      ));

      final marksStream = repo.watchAllMarks();
      expect(await marksStream.first, hasLength(2));

      await repo.deleteHabitForever(binId);

      // Binary habit + daily mark are gone; badge stays earned with habitId NULL.
      expect(await repo.getHabit(binId), isNull);
      expect(await db.select(db.dailyMarks).get(), isEmpty);
      final badge = await AwardsDao(db).getById('first_mark');
      expect(badge, isNotNull);
      expect(badge!.habitId, isNull,
          reason: 'ON DELETE SET NULL must detach badge without FK failure');
      expect(badge.earnedAt, 999,
          reason: 'earned awards are never revoked on habit deletion');

      // Delete duration habit: duration sessions cascade away too.
      await repo.deleteHabitForever(durId);
      expect(await db.select(db.durationSessions).get(), isEmpty);
      expect(await repo.watchAllMarks().first, isEmpty);
    });
  });

  test('migration v2 -> v3 preserves data, lifts prefs, splits marks, and wires FK cascades',
      () async {
    final dir = Directory(
        '${Directory.systemTemp.path}/furrow_mig_v3_${DateTime.now().microsecondsSinceEpoch}');
    await dir.create(recursive: true);
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/v2.sqlite');

    final v2 = NativeDatabase(file, setup: (raw) {
      raw.execute('CREATE TABLE "habits" ("id" TEXT NOT NULL, "name" TEXT '
          'NOT NULL, "cadence" TEXT NOT NULL, "schedule_type" TEXT NOT NULL '
          "DEFAULT 'daily', \"target_value\" INTEGER NOT NULL DEFAULT 1, "
          '"unit" TEXT NULL, "weekday_mask" INTEGER NOT NULL DEFAULT 127, '
          '"weekly_target" INTEGER NULL, "icon" TEXT NULL, "color_value" '
          'INTEGER NOT NULL DEFAULT 4289755694, "virtue_key" TEXT NULL, '
          '"archived" INTEGER NOT NULL DEFAULT 0 CHECK ("archived" IN (0, 1)), '
          '"deleted_at" INTEGER NULL, "sort_order" INTEGER NOT NULL DEFAULT 0, '
          '"created_at" INTEGER NOT NULL, "updated_at" INTEGER NOT NULL, '
          'PRIMARY KEY ("id"))');
      raw.execute('CREATE TABLE "habit_marks" ("id" TEXT NOT NULL, '
          '"habit_id" TEXT NOT NULL REFERENCES habits (id), "date_day" TEXT '
          'NOT NULL, "value" INTEGER NOT NULL DEFAULT 0, "completed" INTEGER '
          'NOT NULL DEFAULT 0 CHECK ("completed" IN (0, 1)), "start_time" '
          'INTEGER NULL, "end_time" INTEGER NULL, "duration_secs" INTEGER '
          'NULL, "notes" TEXT NULL, "created_at" INTEGER NOT NULL, '
          '"updated_at" INTEGER NOT NULL, PRIMARY KEY ("id"))');
      raw.execute('CREATE TABLE "habit_badges" ("id" TEXT NOT NULL, "kind" '
          'TEXT NOT NULL, "threshold" INTEGER NOT NULL DEFAULT 0, "habit_id" '
          'TEXT NULL REFERENCES habits (id), "earned_at" INTEGER NULL, '
          'PRIMARY KEY ("id"))');
      raw.execute('CREATE TABLE "user_prefs" ("key" TEXT NOT NULL, "value" '
          'TEXT NOT NULL, PRIMARY KEY ("key"))');

      // Seed habits covering active, waiting virtue, resting virtue, and duration.
      raw.execute("INSERT INTO habits (id, name, cadence, virtue_key, archived, created_at, updated_at) "
          "VALUES ('h-temp', 'Temperance', 'binary', 'temperance', 0, 1, 1)");
      raw.execute("INSERT INTO habits (id, name, cadence, virtue_key, archived, created_at, updated_at) "
          "VALUES ('h-sil', 'Silence', 'binary', 'silence', 1, 1, 1)");
      raw.execute("INSERT INTO habits (id, name, cadence, virtue_key, archived, created_at, updated_at) "
          "VALUES ('h-ord', 'Order', 'binary', 'order', 1, 1, 1)");
      raw.execute("INSERT INTO habits (id, name, cadence, target_value, archived, created_at, updated_at) "
          "VALUES ('h-water', 'Water', 'count', 8, 0, 1, 1)");
      raw.execute("INSERT INTO habits (id, name, cadence, target_value, archived, created_at, updated_at) "
          "VALUES ('h-read', 'Read', 'duration', 1800, 0, 1, 1)");

      // Legacy marks:
      // 1) Binary with completed=1 and default value=0 (must normalize to value=1)
      raw.execute("INSERT INTO habit_marks (id, habit_id, date_day, value, completed, created_at, updated_at) "
          "VALUES ('m-bin', 'h-temp', '2026-07-01', 0, 1, 10, 10)");
      // 2) Duplicate count rows on same (habit_id, date_day) from old race; latest wins
      raw.execute("INSERT INTO habit_marks (id, habit_id, date_day, value, completed, created_at, updated_at) "
          "VALUES ('m-cnt-1', 'h-water', '2026-07-01', 3, 0, 10, 10)");
      raw.execute("INSERT INTO habit_marks (id, habit_id, date_day, value, completed, created_at, updated_at) "
          "VALUES ('m-cnt-2', 'h-water', '2026-07-01', 6, 0, 10, 20)");
      // 3) Two duration sessions on the same day
      raw.execute("INSERT INTO habit_marks (id, habit_id, date_day, value, completed, start_time, end_time, duration_secs, notes, created_at, updated_at) "
          "VALUES ('m-dur-1', 'h-read', '2026-07-01', 600, 0, 100, 700, 600, 'am', 10, 10)");
      raw.execute("INSERT INTO habit_marks (id, habit_id, date_day, value, completed, start_time, end_time, duration_secs, notes, created_at, updated_at) "
          "VALUES ('m-dur-2', 'h-read', '2026-07-01', 1200, 0, 800, 2000, 1200, 'pm', 20, 20)");

      // Legacy badge pointing at h-temp (to verify ON DELETE SET NULL after migration)
      raw.execute("INSERT INTO habit_badges (id, kind, threshold, habit_id, earned_at) "
          "VALUES ('first_mark', 'firstMark', 0, 'h-temp', 555)");

      // Legacy user_prefs with franklin_waiting, focus_virtue_*, and theme_mode (no onboarded)
      raw.execute("INSERT INTO user_prefs (key, value) VALUES ('franklin_waiting', 'silence')");
      raw.execute("INSERT INTO user_prefs (key, value) VALUES ('focus_virtue_2026-07-27', 'humility')");
      raw.execute("INSERT INTO user_prefs (key, value) VALUES ('theme_mode', 'dark')");
      raw.execute('PRAGMA user_version = 2');
    });
    await v2.ensureOpen(_V2User());
    await v2.close();

    final migrated = AppDatabase(NativeDatabase(file));
    addTearDown(migrated.close);
    final repo = HabitsRepository(HabitsDao(migrated), HabitMarksDao(migrated));

    // 1. Habits lifecycleState migrated accurately.
    expect((await repo.getHabit('h-temp'))!.lifecycle, HabitLifecycleState.active);
    expect((await repo.getHabit('h-sil'))!.lifecycle, HabitLifecycleState.waiting);
    expect((await repo.getHabit('h-ord'))!.lifecycle, HabitLifecycleState.resting);

    // 2. Focus override moved out of UserPrefs into VirtueFocusOverrides.
    expect(
      await FocusOverrideStore(migrated).overrideFor(DateTime(2026, 7, 27)),
      'humility',
    );
    final prefMap = {
      for (final p in await migrated.select(migrated.userPrefs).get())
        p.key: p.value,
    };
    expect(prefMap.containsKey('franklin_waiting'), isFalse);
    expect(prefMap.keys.any((k) => k.startsWith('focus_virtue_')), isFalse);
    expect(prefMap['theme_mode'], 'dark');
    expect(await LocalSettingsRepository(migrated).isOnboarded(), isTrue,
        reason: 'upgraded installs with existing data stay onboarded');

    // 3. habit_marks dropped and split into daily_marks + duration_sessions.
    final legacyTable = await migrated
        .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='habit_marks'")
        .get();
    expect(legacyTable, isEmpty);

    final daily = await migrated.select(migrated.dailyMarks).get();
    expect(daily, hasLength(2));
    final binMark = daily.firstWhere((m) => m.habitId == 'h-temp');
    expect(binMark.value, 1,
        reason: 'legacy binary completed=1 normalizes value to 1');
    final cntMark = daily.firstWhere((m) => m.habitId == 'h-water');
    expect(cntMark.value, 6,
        reason: 'duplicate legacy count rows deduplicate to latest updated_at');

    final sessions = await migrated.select(migrated.durationSessions).get();
    expect(sessions, hasLength(2));
    expect(sessions.map((s) => s.durationSecs).toSet(), {600, 1200});

    // 4. Foreign-key constraints exist on the migrated tables.
    expect(await migrated.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    final dmFks =
        await migrated.customSelect('PRAGMA foreign_key_list(daily_marks)').get();
    expect(dmFks.single.read<String>('on_delete'), 'CASCADE');
    final dsFks = await migrated
        .customSelect('PRAGMA foreign_key_list(duration_sessions)')
        .get();
    expect(dsFks.single.read<String>('on_delete'), 'CASCADE');
    final hbFks = await migrated
        .customSelect('PRAGMA foreign_key_list(habit_badges)')
        .get();
    expect(hbFks.single.read<String>('on_delete'), 'SET NULL');

    // 5. Deleting a migrated habit with a badge + mark succeeds cleanly via FKs.
    await repo.deleteHabitForever('h-temp');
    expect(await repo.getHabit('h-temp'), isNull);
    final remainingDaily = await migrated.select(migrated.dailyMarks).get();
    expect(remainingDaily.map((m) => m.habitId), ['h-water']);
    final badge = await AwardsDao(migrated).getById('first_mark');
    expect(badge!.habitId, isNull);
    expect(badge.earnedAt, 555);

    // Also verify deleting duration habit cascades its sessions.
    await repo.deleteHabitForever('h-read');
    expect(await migrated.select(migrated.durationSessions).get(), isEmpty);
    expect(await repo.allMarksOnce(), hasLength(1));
    expect((await repo.allMarksOnce()).single, isA<DailyMarkEntry>());
  });
}

class _V2User implements QueryExecutorUser {
  @override
  int get schemaVersion => 2;
  @override
  Future<void> beforeOpen(QueryExecutor executor, OpeningDetails details) async {}
}
