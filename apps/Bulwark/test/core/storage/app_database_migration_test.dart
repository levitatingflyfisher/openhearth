import 'dart:io';

import 'package:bulwark/core/storage/app_database.dart' hide UserPrefs;
import 'package:bulwark/features/adoption/data/habit_state_repository.dart';
import 'package:bulwark/features/adoption/domain/enums.dart';
import 'package:bulwark/features/settings/data/local_settings_repository.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhearth_design/openhearth_design.dart';

/// Creates a genuine v2 SQLite database file matching Bulwark's schema v2
/// (with `reminder_enabled` on `habit_states`, without `forgot_nudge_ack_at`,
/// and with legacy `forgot_nudge:<id>` keys stored in `user_prefs`), then
/// opens [AppDatabase] (v3) on it to verify the migration end to end.
void main() {
  late Directory tempDir;
  late File dbFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bulwark_mig_v2_v3_');
    dbFile = File('${tempDir.path}/bulwark.sqlite');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
      'v2 -> v3 migration moves forgot_nudge:* from UserPrefs to '
      'HabitStates.forgotNudgeAckAt, drops reminder_enabled, and preserves '
      'shell UserPrefs', () async {
    // Seed a raw v2 database using NativeDatabase directly.
    final createdEpoch =
        DateTime(2026, 2, 1, 9, 0).millisecondsSinceEpoch ~/ 1000;
    final activatedEpoch =
        DateTime(2026, 2, 2, 7, 0).millisecondsSinceEpoch ~/ 1000;
    final ackIso = DateTime(2026, 3, 4, 20, 0).toIso8601String();

    final rawDb = NativeDatabase(dbFile, setup: (sqliteDb) {
      sqliteDb.execute('''
        CREATE TABLE user_prefs (
          key TEXT NOT NULL PRIMARY KEY,
          value TEXT NOT NULL
        );
      ''');
      sqliteDb.execute('''
        CREATE TABLE habit_states (
          id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
          intervention_id TEXT NOT NULL UNIQUE,
          status INTEGER NOT NULL,
          queue_position INTEGER NULL,
          activated_at INTEGER NULL,
          graduated_at INTEGER NULL,
          trigger_anchor_override TEXT NULL,
          reminder_enabled INTEGER NOT NULL DEFAULT 0 CHECK (reminder_enabled IN (0, 1)),
          created_at INTEGER NOT NULL
        );
      ''');
      sqliteDb.execute('''
        CREATE TABLE checkins (
          id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
          intervention_id TEXT NOT NULL,
          date INTEGER NOT NULL,
          result INTEGER NOT NULL,
          note TEXT NULL,
          UNIQUE (intervention_id, date)
        );
      ''');
      sqliteDb.execute('''
        CREATE TABLE pulses (
          id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
          intervention_id TEXT NOT NULL,
          week_start INTEGER NOT NULL,
          result INTEGER NOT NULL,
          UNIQUE (intervention_id, week_start)
        );
      ''');
      sqliteDb.execute('''
        CREATE TABLE shopping_states (
          intervention_id TEXT NOT NULL PRIMARY KEY,
          purchased INTEGER NOT NULL DEFAULT 0 CHECK (purchased IN (0, 1)),
          purchased_at INTEGER NULL
        );
      ''');
      sqliteDb.execute('''
        CREATE TABLE profiles (
          id INTEGER NOT NULL PRIMARY KEY DEFAULT 1,
          wake_minutes INTEGER NOT NULL,
          bed_minutes INTEGER NOT NULL,
          breakfast_minutes INTEGER NULL,
          lunch_minutes INTEGER NULL,
          dinner_minutes INTEGER NULL,
          goal TEXT NOT NULL,
          pace INTEGER NOT NULL,
          check_in_minutes INTEGER NULL,
          evidence_threshold INTEGER NOT NULL DEFAULT 0,
          onboarded INTEGER NOT NULL DEFAULT 0 CHECK (onboarded IN (0, 1)),
          new_parent_mode INTEGER NOT NULL DEFAULT 0 CHECK (new_parent_mode IN (0, 1))
        );
      ''');
      sqliteDb.execute(
        'INSERT INTO habit_states (intervention_id, status, activated_at, trigger_anchor_override, reminder_enabled, created_at) '
        'VALUES (?, ?, ?, ?, ?, ?)',
        [
          'sleep-window',
          HabitStatus.active.index,
          activatedEpoch,
          'bed',
          1,
          createdEpoch,
        ],
      );
      sqliteDb.execute(
        'INSERT INTO habit_states (intervention_id, status, created_at) VALUES (?, ?, ?)',
        ['eat-protein', HabitStatus.queued.index, createdEpoch],
      );
      sqliteDb.execute(
        'INSERT INTO user_prefs (key, value) VALUES (?, ?)',
        ['forgot_nudge:sleep-window', ackIso],
      );
      // Orphaned forgot_nudge key (no matching habit row) should also be cleaned up.
      sqliteDb.execute(
        'INSERT INTO user_prefs (key, value) VALUES (?, ?)',
        ['forgot_nudge:retired-habit', ackIso],
      );
      // Shell preferences must survive migration untouched.
      sqliteDb.execute(
        'INSERT INTO user_prefs (key, value) VALUES (?, ?)',
        ['theme_mode', 'dark'],
      );
      sqliteDb.execute(
        'INSERT INTO user_prefs (key, value) VALUES (?, ?)',
        ['reminders', 'on'],
      );
      sqliteDb.execute('PRAGMA user_version = 2;');
    });

    final db = AppDatabase(
      DatabaseConnection(rawDb, closeStreamsSynchronously: true),
    );
    addTearDown(db.close);

    // Trigger database open & v2 -> v3 migration.
    final sleep =
        await HabitStateRepository(db).byInterventionId('sleep-window');
    final protein =
        await HabitStateRepository(db).byInterventionId('eat-protein');

    expect(sleep, isNotNull);
    expect(sleep!.status, HabitStatus.active);
    expect(sleep.triggerAnchorOverride, 'bed');
    expect(sleep.activatedAt, DateTime(2026, 2, 2, 7, 0));
    expect(sleep.createdAt, DateTime(2026, 2, 1, 9, 0));
    expect(sleep.forgotNudgeAckAt, DateTime(2026, 3, 4, 20, 0));

    expect(protein, isNotNull);
    expect(protein!.forgotNudgeAckAt, isNull);

    // Schema check: reminder_enabled gone, forgot_nudge_ack_at present.
    final cols = await db.customSelect('PRAGMA table_info(habit_states)').get();
    final colNames = cols.map((r) => r.read<String>('name')).toSet();
    expect(colNames, contains('forgot_nudge_ack_at'));
    expect(colNames, isNot(contains('reminder_enabled')));

    // All forgot_nudge:* rows deleted from user_prefs, shell prefs preserved.
    final allPrefs = await db.select(db.userPrefs).get();
    expect(
      allPrefs.where((p) => p.key.startsWith('forgot_nudge:')),
      isEmpty,
    );
    final prefs = await LocalSettingsRepository(db).getUserPrefs();
    expect(prefs.themeMode, OhThemeModePreference.dark);
    expect(prefs.remindersEnabled, isTrue);

    // eraseUserData clears HabitStates (including forgotNudgeAckAt) while
    // keeping shell UserPrefs intact.
    await db.eraseUserData();
    expect(await HabitStateRepository(db).getAll(), isEmpty);
    final prefsAfterErase = await LocalSettingsRepository(db).getUserPrefs();
    expect(prefsAfterErase.themeMode, OhThemeModePreference.dark);
    expect(prefsAfterErase.remindersEnabled, isTrue);
  });
}
