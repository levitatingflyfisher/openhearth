// lib/core/storage/app_database.dart
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:furrow/features/habits/domain/habit_enums.dart';

part 'app_database.drift.dart';

// Tables

/// A habit the household is cultivating. Three cadences share one table:
/// `binary` (a daily tick), `count` (reach N per day), `duration` (log time).
class Habits extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get cadence => text()(); // 'binary' | 'count' | 'duration'
  TextColumn get scheduleType =>
      text().withDefault(const Constant('daily'))(); // 'daily'|'specificDays'|'weeklyCount'
  IntColumn get targetValue => integer().withDefault(const Constant(1))();
  // binary=1; count=N (e.g. 8 glasses); duration=SECONDS (1800 = 30 min)
  TextColumn get unit => text().nullable()(); // count label: 'glasses','pages'
  IntColumn get weekdayMask =>
      integer().withDefault(const Constant(127))(); // Mon=bit0..Sun=bit6; daily=127
  IntColumn get weeklyTarget => integer().nullable()(); // weeklyCount target days/week
  TextColumn get icon => text().nullable()(); // icon key
  IntColumn get colorValue =>
      integer().withDefault(const Constant(0xFFB07A2E))(); // furrow500
  TextColumn get virtueKey => text().nullable()(); // 'temperance'... null for user habits
  // Lifecycle state (schema v3): 'active' (shown on Today/Garden),
  // 'waiting' (Franklin virtue waiting for its rotation week), or
  // 'resting' (rested deliberately by the household).
  TextColumn get lifecycleState =>
      text().withDefault(const Constant('active'))();
  // Soft delete (schema v2). Removing a habit sets this; every normal query
  // filters it out, Settings' Recently removed list reads it, Restore clears
  // it, and Delete forever is the one hard delete. Marks are kept untouched
  // while a habit is removed, so Restore brings its whole history back.
  IntColumn get deletedAt => integer().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Daily aggregate mark for binary and count habits. Enforces one row per
/// (habitId, dateDay) via composite primary key; completion is derived
/// uniformly from `value >= habit.targetValue`.
class DailyMarks extends Table {
  TextColumn get habitId =>
      text().references(Habits, #id, onDelete: KeyAction.cascade)();
  TextColumn get dateDay => text()(); // 'yyyy-MM-dd' LOCAL
  IntColumn get value => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {habitId, dateDay};
}

/// Append-only logged sessions for duration habits (many per habit/day).
/// Day completion is derived uniformly from `SUM(durationSecs) >= habit.targetValue`.
class DurationSessions extends Table {
  TextColumn get id => text()();
  TextColumn get habitId =>
      text().references(Habits, #id, onDelete: KeyAction.cascade)();
  TextColumn get dateDay => text()(); // 'yyyy-MM-dd' LOCAL
  IntColumn get startTime => integer().nullable()();
  IntColumn get endTime => integer().nullable()();
  IntColumn get durationSecs => integer()();
  TextColumn get notes => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Earned-once awards. `earnedAt` null = unearned; once set it is permanent
/// (never revoked). `habitId` null = a global award.
class HabitBadges extends Table {
  TextColumn get id => text()(); // 'first_mark','chain_7'...
  TextColumn get kind => text()(); // BadgeKind name
  IntColumn get threshold => integer().withDefault(const Constant(0))();
  TextColumn get habitId => text()
      .nullable()
      .references(Habits, #id, onDelete: KeyAction.setNull)();
  IntColumn get earnedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Per-week focus-virtue overrides chosen on Today, keyed by the week's
/// local Monday date (`yyyy-MM-dd`).
class VirtueFocusOverrides extends Table {
  TextColumn get weekMonday => text()(); // 'yyyy-MM-dd' Monday LOCAL
  TextColumn get virtueKey => text()();

  @override
  Set<Column> get primaryKey => {weekMonday};
}

/// Simple key-value store for shell preferences (theme, time format, onboarded).
class UserPrefs extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

// Database

@DriftDatabase(tables: [
  Habits,
  DailyMarks,
  DurationSessions,
  HabitBadges,
  VirtueFocusOverrides,
  UserPrefs,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
      : super(executor ??
            driftDatabase(
              name: 'furrow',
              // Web needs to know where the sqlite3 WASM engine + drift worker
              // live (both shipped in web/); without this drift_flutter throws
              // "the `web` parameter needs to be set" at startup.
              web: DriftWebOptions(
                sqlite3Wasm: Uri.parse('sqlite3.wasm'),
                driftWorker: Uri.parse('drift_worker.js'),
              ),
            ));

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _seedAwards();
          await _createIndexes();
        },
        onUpgrade: (m, from, to) async {
          // v2: soft delete for habits (a nullable column; existing rows
          // read as live).
          if (from < 2) await m.addColumn(habits, habits.deletedAt);
          // v3: explicit habit lifecycleState, VirtueFocusOverrides table,
          // split DailyMarks + DurationSessions tables, and ON DELETE FK
          // actions on marks, sessions, and badges.
          if (from < 3) await _upgradeV2ToV3(m);
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  Future<void> _createIndexes() async {
    await customStatement(
        'CREATE INDEX IF NOT EXISTS ix_daily_marks_day ON daily_marks(date_day)');
    await customStatement(
        'CREATE INDEX IF NOT EXISTS ix_duration_sessions_habit_day '
        'ON duration_sessions(habit_id, date_day)');
    await customStatement(
        'CREATE INDEX IF NOT EXISTS ix_duration_sessions_day '
        'ON duration_sessions(date_day)');
  }

  Future<void> _upgradeV2ToV3(Migrator m) async {
    const legacyWaitingKey = 'franklin_waiting';
    const legacyFocusPrefix = 'focus_virtue_';

    // 1. Read legacy UserPrefs rows before rewriting tables.
    final oldPrefs = await customSelect('SELECT key, value FROM user_prefs').get();
    final waitingKeys = <String>{};
    final focusOverrides = <String, String>{};
    var hasOnboarded = false;
    for (final row in oldPrefs) {
      final k = row.read<String>('key');
      final v = row.read<String>('value');
      if (k == 'onboarded' && v == 'true') {
        hasOnboarded = true;
      } else if (k == legacyWaitingKey) {
        for (final key in v.split(',')) {
          if (key.isNotEmpty) waitingKeys.add(key);
        }
      } else if (k.startsWith(legacyFocusPrefix) &&
          k.length > legacyFocusPrefix.length) {
        focusOverrides[k.substring(legacyFocusPrefix.length)] = v;
      }
    }

    final oldHabits = await customSelect('SELECT * FROM habits').get();
    final oldMarks = await customSelect(
            'SELECT * FROM habit_marks ORDER BY updated_at ASC, rowid ASC')
        .get();
    final oldBadges = await customSelect('SELECT * FROM habit_badges').get();

    // 2. Create VirtueFocusOverrides and migrate focus_virtue_* keys.
    await m.createTable(virtueFocusOverrides);
    if (focusOverrides.isNotEmpty) {
      await batch((b) {
        for (final entry in focusOverrides.entries) {
          b.insert(
            virtueFocusOverrides,
            VirtueFocusOverridesCompanion.insert(
              weekMonday: entry.key,
              virtueKey: entry.value,
            ),
            mode: InsertMode.insertOrReplace,
          );
        }
      });
    }

    // Remove migrated domain keys from UserPrefs; preserve onboarded state for
    // upgraded installations that already had prefs or habits.
    await customStatement(
      "DELETE FROM user_prefs WHERE key = '$legacyWaitingKey' "
      "OR key LIKE '$legacyFocusPrefix%'",
    );
    if (!hasOnboarded && (oldPrefs.isNotEmpty || oldHabits.isNotEmpty)) {
      await customStatement(
        "INSERT OR IGNORE INTO user_prefs (key, value) VALUES ('onboarded', 'true')",
      );
    }

    // 3. Recreate habits and habit_badges with v3 columns and FK actions, and
    // create daily_marks and duration_sessions.
    await customStatement('ALTER TABLE habits RENAME TO _habits_v2');
    await customStatement('ALTER TABLE habit_badges RENAME TO _habit_badges_v2');

    await m.createTable(habits);
    await m.createTable(dailyMarks);
    await m.createTable(durationSessions);
    await m.createTable(habitBadges);

    // 4. Copy habits, lifting archived + franklin_waiting into lifecycleState.
    final cadenceByHabitId = <String, String>{};
    await batch((b) {
      for (final row in oldHabits) {
        final id = row.read<String>('id');
        final cadence = row.read<String>('cadence');
        cadenceByHabitId[id] = cadence;
        final archived = row.read<int>('archived') != 0;
        final virtueKey = row.readNullable<String>('virtue_key');
        final lifecycle = !archived
            ? HabitLifecycleState.active.name
            : (virtueKey != null && waitingKeys.contains(virtueKey)
                ? HabitLifecycleState.waiting.name
                : HabitLifecycleState.resting.name);
        b.insert(
          habits,
          HabitsCompanion.insert(
            id: id,
            name: row.read<String>('name'),
            cadence: cadence,
            scheduleType: Value(row.read<String>('schedule_type')),
            targetValue: Value(row.read<int>('target_value')),
            unit: Value(row.readNullable<String>('unit')),
            weekdayMask: Value(row.read<int>('weekday_mask')),
            weeklyTarget: Value(row.readNullable<int>('weekly_target')),
            icon: Value(row.readNullable<String>('icon')),
            colorValue: Value(row.read<int>('color_value')),
            virtueKey: Value(virtueKey),
            lifecycleState: Value(lifecycle),
            deletedAt: Value(row.readNullable<int>('deleted_at')),
            sortOrder: Value(row.read<int>('sort_order')),
            createdAt: row.read<int>('created_at'),
            updatedAt: row.read<int>('updated_at'),
          ),
        );
      }
    });

    // 5. Split legacy habit_marks into daily_marks and duration_sessions.
    final dailyByKey = <(String, String), DailyMarksCompanion>{};
    final sessions = <DurationSessionsCompanion>[];
    for (final row in oldMarks) {
      final habitId = row.read<String>('habit_id');
      final cadence = cadenceByHabitId[habitId];
      if (cadence == null) continue; // skip dangling legacy row
      final dateDay = row.read<String>('date_day');
      final durationSecs = row.readNullable<int>('duration_secs');
      final isDuration =
          cadence == Cadence.duration.name || durationSecs != null;
      if (isDuration) {
        sessions.add(DurationSessionsCompanion.insert(
          id: row.read<String>('id'),
          habitId: habitId,
          dateDay: dateDay,
          startTime: Value(row.readNullable<int>('start_time')),
          endTime: Value(row.readNullable<int>('end_time')),
          durationSecs: durationSecs ?? row.read<int>('value'),
          notes: Value(row.readNullable<String>('notes')),
          createdAt: row.read<int>('created_at'),
          updatedAt: row.read<int>('updated_at'),
        ));
      } else {
        final rawValue = row.read<int>('value');
        final completed = row.read<int>('completed') != 0;
        final normalizedValue =
            (cadence == Cadence.binary.name && completed && rawValue == 0)
                ? 1
                : rawValue;
        dailyByKey[(habitId, dateDay)] = DailyMarksCompanion.insert(
          habitId: habitId,
          dateDay: dateDay,
          value: Value(normalizedValue),
          createdAt: row.read<int>('created_at'),
          updatedAt: row.read<int>('updated_at'),
        );
      }
    }

    await batch((b) {
      if (dailyByKey.isNotEmpty) {
        b.insertAll(dailyMarks, dailyByKey.values.toList());
      }
      if (sessions.isNotEmpty) {
        b.insertAll(durationSessions, sessions);
      }
      for (final row in oldBadges) {
        final rawHabitId = row.readNullable<String>('habit_id');
        final validHabitId =
            rawHabitId != null && cadenceByHabitId.containsKey(rawHabitId)
                ? rawHabitId
                : null;
        b.insert(
          habitBadges,
          HabitBadgesCompanion.insert(
            id: row.read<String>('id'),
            kind: row.read<String>('kind'),
            threshold: Value(row.read<int>('threshold')),
            habitId: Value(validHabitId),
            earnedAt: Value(row.readNullable<int>('earned_at')),
          ),
        );
      }
    });

    // 6. Drop legacy tables and create v3 indexes.
    await customStatement('DROP INDEX IF EXISTS ix_marks_habit_day');
    await customStatement('DROP TABLE habit_marks');
    await customStatement('DROP TABLE _habit_badges_v2');
    await customStatement('DROP TABLE _habits_v2');
    await _createIndexes();
  }

  /// The six v1 awards, seeded unearned. Checks are hardcoded (no general
  /// criterion engine in v1); see AwardService.
  Future<void> _seedAwards() async {
    const seeds = <(String, String, int)>[
      ('first_mark', 'firstMark', 0),
      ('chain_7', 'chainDays', 7),
      ('chain_30', 'chainDays', 30),
      ('clean_week', 'cleanWeek', 0),
      ('count_target_7', 'countTarget', 7),
      ('duration_25h', 'durationTotal', 90000), // 25h in seconds
    ];
    for (final (id, kind, threshold) in seeds) {
      await into(habitBadges).insert(
        HabitBadgesCompanion.insert(
          id: id,
          kind: kind,
          threshold: Value(threshold),
        ),
      );
    }
  }
}
