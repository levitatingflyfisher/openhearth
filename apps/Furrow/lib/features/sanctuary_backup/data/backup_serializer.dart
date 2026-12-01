import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../../core/storage/app_database.dart' hide UserPrefs;
import '../../habits/domain/habit_enums.dart';

/// Serializes all Furrow user data to/from a JSON [Uint8List] for encrypted
/// backup via `sanctuary_backup_ui`.
///
/// Works directly off the [AppDatabase] handle the caller passes in (the app's
/// existing `appDatabaseProvider` singleton, never a second connection).
class FurrowBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  final AppDatabase _db;

  const FurrowBackupSerializer(this._db);

  static const _appId = 'furrow';
  static const _legacyWaitingKey = 'franklin_waiting';
  static const _legacyFocusPrefix = 'focus_virtue_';

  /// Reads every user-data table and returns the JSON payload as bytes.
  ///
  /// The shape keeps Furrow's envelope keys (`app`, `schemaVersion`,
  /// `exportedAt`, `createdAt`, top-level `tables`). `schemaVersion` matches
  /// the database's current version so older builds refuse newer schemas while
  /// this build still restores legacy v1 and v2 backups.
  @override
  Future<Uint8List> dumpAll() async {
    final allHabits = await _db.select(_db.habits).get();
    final allDailyMarks = await _db.select(_db.dailyMarks).get();
    final allDurationSessions = await _db.select(_db.durationSessions).get();
    final allBadges = await _db.select(_db.habitBadges).get();
    final allFocusOverrides = await _db.select(_db.virtueFocusOverrides).get();
    final allPrefs = await _db.select(_db.userPrefs).get();

    final stamp = clock.now().toUtc().toIso8601String();
    final payload = <String, dynamic>{
      'app': _appId,
      'schemaVersion': _db.schemaVersion,
      'exportedAt': stamp,
      'createdAt': stamp,
      'tables': {
        'habits': allHabits.map((r) => r.toJson()).toList(),
        'dailyMarks': allDailyMarks.map((r) => r.toJson()).toList(),
        'durationSessions': allDurationSessions.map((r) => r.toJson()).toList(),
        'habitBadges': allBadges.map((r) => r.toJson()).toList(),
        'virtueFocusOverrides':
            allFocusOverrides.map((r) => r.toJson()).toList(),
        'userPrefs': allPrefs.map((r) => r.toJson()).toList(),
      },
    };

    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }

  /// Dry-run parse behind preview-before-restore and export verify-by-read-back:
  /// validates identically to [restoreAll] (wrong app, future schema, missing
  /// tables) and reports row counts without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    _requireTables(_unwrap(plaintext).payload);
    return BackupEnvelope.describe(plaintext);
  }

  /// Shared tables gate used by both [describeBackup] and [restoreAll].
  static Map<String, dynamic> _requireTables(Map<String, Object?> payload) {
    final tables = payload['tables'];
    if (tables is! Map<String, dynamic>) {
      throw const FormatException('Missing tables in backup payload');
    }
    return tables;
  }

  UnwrappedBackup _unwrap(Uint8List data) => BackupEnvelope.unwrap(
        data,
        expectedAppId: _appId,
        currentSchemaVersion: _db.schemaVersion,
      );

  /// Restores all user data from a JSON [Uint8List] previously created by
  /// [dumpAll], including legacy v1 and v2 backups.
  ///
  /// Runs in a single transaction: a bad row or FK failure aborts the whole
  /// restore, leaving the prior state untouched.
  @override
  Future<void> restoreAll(Uint8List data) async {
    final tables = _requireTables(_unwrap(data).payload);

    await _db.transaction(() async {
      // Wipe in reverse FK order. Deleting Habits triggers ON DELETE CASCADE
      // on marks/sessions and ON DELETE SET NULL on HabitBadges.habitId.
      await _db.delete(_db.dailyMarks).go();
      await _db.delete(_db.durationSessions).go();
      await _db.delete(_db.virtueFocusOverrides).go();
      await _db.delete(_db.habits).go();
      await _db.delete(_db.userPrefs).go();

      // Lift legacy v1/v2 domain keys out of UserPrefs into their v3 homes.
      final legacyWaiting = <String>{};
      final legacyFocusOverrides = <String, String>{};
      final prefsRows = <UserPrefsCompanion>[];
      for (final row in _jsonList(tables, 'userPrefs')) {
        final key = row['key'] as String;
        final value = row['value'] as String;
        if (key == _legacyWaitingKey) {
          for (final k in value.split(',')) {
            if (k.isNotEmpty) legacyWaiting.add(k);
          }
          continue;
        }
        if (key.startsWith(_legacyFocusPrefix) &&
            key.length > _legacyFocusPrefix.length) {
          legacyFocusOverrides[key.substring(_legacyFocusPrefix.length)] =
              value;
          continue;
        }
        prefsRows.add(UserPrefsCompanion.insert(key: key, value: value));
      }

      // Habits (v3 lifecycleState, or legacy archived + franklin_waiting).
      final cadenceByHabitId = <String, String>{};
      final habitsRows = <HabitsCompanion>[];
      for (final row in _jsonList(tables, 'habits')) {
        final id = row['id'] as String;
        final cadence = row['cadence'] as String;
        cadenceByHabitId[id] = cadence;
        final virtueKey = row['virtueKey'] as String?;
        final rawLifecycle = row['lifecycleState'] as String?;
        final String lifecycle;
        if (rawLifecycle != null) {
          lifecycle = HabitLifecycleState.fromName(rawLifecycle).name;
        } else {
          final archived = row['archived'] as bool? ?? false;
          if (!archived) {
            lifecycle = HabitLifecycleState.active.name;
          } else if (virtueKey != null && legacyWaiting.contains(virtueKey)) {
            lifecycle = HabitLifecycleState.waiting.name;
          } else {
            lifecycle = HabitLifecycleState.resting.name;
          }
        }
        habitsRows.add(HabitsCompanion.insert(
          id: id,
          name: row['name'] as String,
          cadence: cadence,
          scheduleType: Value(row['scheduleType'] as String? ?? 'daily'),
          targetValue: Value(row['targetValue'] as int? ?? 1),
          unit: Value(row['unit'] as String?),
          weekdayMask: Value(row['weekdayMask'] as int? ?? 127),
          weeklyTarget: Value(row['weeklyTarget'] as int?),
          icon: Value(row['icon'] as String?),
          colorValue: Value(row['colorValue'] as int? ?? 0xFFB07A2E),
          virtueKey: Value(virtueKey),
          lifecycleState: Value(lifecycle),
          deletedAt: Value(row['deletedAt'] as int?),
          sortOrder: Value(row['sortOrder'] as int? ?? 0),
          createdAt: row['createdAt'] as int,
          updatedAt: row['updatedAt'] as int,
        ));
      }

      // v3 dailyMarks and durationSessions.
      final dailyMarkRows = <DailyMarksCompanion>[
        for (final row in _jsonList(tables, 'dailyMarks'))
          DailyMarksCompanion.insert(
            habitId: row['habitId'] as String,
            dateDay: row['dateDay'] as String,
            value: Value(row['value'] as int? ?? 0),
            createdAt: row['createdAt'] as int,
            updatedAt: row['updatedAt'] as int,
          ),
      ];

      final durationSessionRows = <DurationSessionsCompanion>[
        for (final row in _jsonList(tables, 'durationSessions'))
          DurationSessionsCompanion.insert(
            id: row['id'] as String,
            habitId: row['habitId'] as String,
            dateDay: row['dateDay'] as String,
            startTime: Value(row['startTime'] as int?),
            endTime: Value(row['endTime'] as int?),
            durationSecs: row['durationSecs'] as int,
            notes: Value(row['notes'] as String?),
            createdAt: row['createdAt'] as int,
            updatedAt: row['updatedAt'] as int,
          ),
      ];

      // Legacy v1/v2 habitMarks compatibility: split into DailyMarks and
      // DurationSessions. Orphan habitIds are preserved here so SQLite's FK
      // check fails closed and rolls back the transaction on corrupt backups.
      final legacyDailyByKey = <(String, String), DailyMarksCompanion>{};
      for (final row in _jsonList(tables, 'habitMarks')) {
        final habitId = row['habitId'] as String;
        final dateDay = row['dateDay'] as String;
        final cadence = cadenceByHabitId[habitId];
        final durationSecs = row['durationSecs'] as int?;
        final isDuration =
            cadence == Cadence.duration.name || durationSecs != null;
        if (isDuration) {
          durationSessionRows.add(DurationSessionsCompanion.insert(
            id: row['id'] as String,
            habitId: habitId,
            dateDay: dateDay,
            startTime: Value(row['startTime'] as int?),
            endTime: Value(row['endTime'] as int?),
            durationSecs: durationSecs ?? (row['value'] as int? ?? 0),
            notes: Value(row['notes'] as String?),
            createdAt: row['createdAt'] as int,
            updatedAt: row['updatedAt'] as int,
          ));
        } else {
          final rawValue = row['value'] as int? ?? 0;
          final completed = row['completed'] as bool? ?? false;
          final normalizedValue =
              (cadence == Cadence.binary.name && completed && rawValue == 0)
                  ? 1
                  : rawValue;
          legacyDailyByKey[(habitId, dateDay)] = DailyMarksCompanion.insert(
            habitId: habitId,
            dateDay: dateDay,
            value: Value(normalizedValue),
            createdAt: row['createdAt'] as int,
            updatedAt: row['updatedAt'] as int,
          );
        }
      }
      dailyMarkRows.addAll(legacyDailyByKey.values);

      // VirtueFocusOverrides (v3 table plus any lifted legacy keys).
      final focusByWeek = <String, String>{...legacyFocusOverrides};
      for (final row in _jsonList(tables, 'virtueFocusOverrides')) {
        focusByWeek[row['weekMonday'] as String] = row['virtueKey'] as String;
      }
      final focusOverrideRows = [
        for (final entry in focusByWeek.entries)
          VirtueFocusOverridesCompanion.insert(
            weekMonday: entry.key,
            virtueKey: entry.value,
          ),
      ];

      // HabitBadges is a fixed, code-defined catalog (`_seedAwards` in
      // AppDatabase): never delete/reinsert it. Reset earned status and
      // habitId, then re-apply earned entries matched by id.
      await _db.update(_db.habitBadges).write(
            const HabitBadgesCompanion(
              earnedAt: Value(null),
              habitId: Value(null),
            ),
          );

      final earnedBadges = <(String, int, String?)>[];
      for (final row in _jsonList(tables, 'habitBadges')) {
        final earnedAt = row['earnedAt'] as int?;
        if (earnedAt == null) continue;
        earnedBadges.add((
          row['id'] as String,
          earnedAt,
          row['habitId'] as String?,
        ));
      }

      await _db.batch((b) {
        if (habitsRows.isNotEmpty) b.insertAll(_db.habits, habitsRows);
        if (dailyMarkRows.isNotEmpty) {
          b.insertAll(_db.dailyMarks, dailyMarkRows);
        }
        if (durationSessionRows.isNotEmpty) {
          b.insertAll(_db.durationSessions, durationSessionRows);
        }
        if (focusOverrideRows.isNotEmpty) {
          b.insertAll(_db.virtueFocusOverrides, focusOverrideRows);
        }
        for (final (badgeId, earnedAt, habitId) in earnedBadges) {
          b.update(
            _db.habitBadges,
            HabitBadgesCompanion(
              earnedAt: Value(earnedAt),
              habitId: Value(habitId),
            ),
            where: (t) => t.id.equals(badgeId),
          );
        }
        if (prefsRows.isNotEmpty) b.insertAll(_db.userPrefs, prefsRows);
      });
    });
  }

  List<Map<String, dynamic>> _jsonList(
    Map<String, dynamic> tables,
    String key,
  ) {
    final list = tables[key] as List<dynamic>?;
    if (list == null) return const [];
    return list.cast<Map<String, dynamic>>();
  }
}
