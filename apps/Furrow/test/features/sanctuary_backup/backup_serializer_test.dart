import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:furrow/core/storage/app_database.dart' hide UserPrefs;
import 'package:furrow/features/habits/domain/habit_enums.dart';
import 'package:furrow/features/sanctuary_backup/data/backup_serializer.dart';

void main() {
  late AppDatabase db;
  late FurrowBackupSerializer serializer;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    serializer = FurrowBackupSerializer(db);
  });

  tearDown(() => db.close());

  Future<void> seedHabit({
    String id = 'habit-1',
    String name = 'Temperance',
    String cadence = 'binary',
    String? virtueKey = 'temperance',
    HabitLifecycleState lifecycle = HabitLifecycleState.active,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.into(db.habits).insert(
          HabitsCompanion.insert(
            id: id,
            name: name,
            cadence: cadence,
            virtueKey: Value(virtueKey),
            lifecycleState: Value(lifecycle.name),
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  Future<void> seedDailyMark({
    String habitId = 'habit-1',
    String dateDay = '2026-07-01',
    int value = 1,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.into(db.dailyMarks).insert(
          DailyMarksCompanion.insert(
            habitId: habitId,
            dateDay: dateDay,
            value: Value(value),
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  Future<void> seedDurationSession({
    String id = 'session-1',
    String habitId = 'habit-dur',
    String dateDay = '2026-07-01',
    int durationSecs = 900,
    String? notes,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.into(db.durationSessions).insert(
          DurationSessionsCompanion.insert(
            id: id,
            habitId: habitId,
            dateDay: dateDay,
            startTime: Value(now - durationSecs * 1000),
            endTime: Value(now),
            durationSecs: durationSecs,
            notes: Value(notes),
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  group('dumpAll', () {
    test('envelope carries app id and the drift schema version', () async {
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      expect(json['app'], 'furrow');
      expect(json['schemaVersion'], db.schemaVersion);
      expect(json['tables'], isA<Map<String, dynamic>>());
    });

    test(
        'WIRE-COMPAT: keeps every legacy key AND additively stamps createdAt',
        () async {
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      expect(json['app'], 'furrow');
      expect(json['schemaVersion'], isA<int>());
      expect(json['exportedAt'], isA<String>());
      expect(json['tables'], isA<Map<String, dynamic>>());

      expect(json['createdAt'], isA<String>());
      expect(json['createdAt'], json['exportedAt']);
      expect(DateTime.parse(json['createdAt'] as String).isUtc, isTrue);
    });

    test(
        'captures habits, dailyMarks, durationSessions, badges, focusOverrides, and prefs',
        () async {
      await seedHabit();
      await seedHabit(
        id: 'habit-dur',
        name: 'Read',
        cadence: 'duration',
        virtueKey: null,
      );
      await seedDailyMark();
      await seedDurationSession(notes: 'evening chapter');
      await db.into(db.virtueFocusOverrides).insert(
            VirtueFocusOverridesCompanion.insert(
              weekMonday: '2026-07-27',
              virtueKey: 'order',
            ),
          );
      await db.into(db.userPrefs).insert(
            UserPrefsCompanion.insert(key: 'theme', value: 'dark'),
          );

      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final tables = json['tables'] as Map<String, dynamic>;

      expect((tables['habits'] as List).length, 2);
      expect((tables['dailyMarks'] as List).length, 1);
      expect((tables['durationSessions'] as List).length, 1);
      expect((tables['habitBadges'] as List).length, 6);
      expect((tables['virtueFocusOverrides'] as List).length, 1);
      expect((tables['userPrefs'] as List).length, 1);
    });
  });

  group('restoreAll round trip', () {
    test(
        'restores habits, dailyMarks, durationSessions, focusOverrides, and prefs verbatim',
        () async {
      await seedHabit(lifecycle: HabitLifecycleState.waiting);
      await seedHabit(
        id: 'habit-dur',
        name: 'Read',
        cadence: 'duration',
        virtueKey: null,
      );
      await seedDailyMark(value: 1);
      await seedDurationSession(durationSecs: 1200, notes: 'felt calm today');
      await db.into(db.virtueFocusOverrides).insert(
            VirtueFocusOverridesCompanion.insert(
              weekMonday: '2026-07-27',
              virtueKey: 'humility',
            ),
          );
      await db.into(db.userPrefs).insert(
            UserPrefsCompanion.insert(key: 'theme', value: 'dark'),
          );

      final blob = await serializer.dumpAll();

      // Simulate a fresh device: wipe everything, then restore.
      await db.delete(db.dailyMarks).go();
      await db.delete(db.durationSessions).go();
      await db.delete(db.virtueFocusOverrides).go();
      await db.delete(db.habits).go();
      await db.delete(db.userPrefs).go();

      await serializer.restoreAll(blob);

      final habits = await db.select(db.habits).get();
      final daily = await db.select(db.dailyMarks).get();
      final sessions = await db.select(db.durationSessions).get();
      final overrides = await db.select(db.virtueFocusOverrides).get();
      final prefs = await db.select(db.userPrefs).get();

      expect(habits, hasLength(2));
      final temp = habits.firstWhere((h) => h.id == 'habit-1');
      expect(temp.virtueKey, 'temperance');
      expect(temp.lifecycleState, 'waiting');
      expect(daily, hasLength(1));
      expect(daily.single.value, 1);
      expect(sessions, hasLength(1));
      expect(sessions.single.durationSecs, 1200);
      expect(sessions.single.notes, 'felt calm today');
      expect(overrides, hasLength(1));
      expect(overrides.single.weekMonday, '2026-07-27');
      expect(overrides.single.virtueKey, 'humility');
      expect(prefs, hasLength(1));
      expect(prefs.single.value, 'dark');
    });

    test('is destructive-replace: pre-existing rows not in the backup are gone',
        () async {
      await seedHabit(id: 'habit-old', name: 'Old habit');
      final blob = await serializer.dumpAll();

      await seedHabit(id: 'habit-new', name: 'New habit');

      await serializer.restoreAll(blob);

      final habits = await db.select(db.habits).get();
      expect(habits.map((h) => h.id), ['habit-old']);
    });

    test('badge catalog is reset then re-applied by id, not deleted', () async {
      await (db.update(db.habitBadges)
            ..where((t) => t.id.equals('first_mark')))
          .write(const HabitBadgesCompanion(earnedAt: Value(1000)));
      final blob = await serializer.dumpAll();

      await (db.update(db.habitBadges)
            ..where((t) => t.id.equals('first_mark')))
          .write(const HabitBadgesCompanion(earnedAt: Value(null)));

      await serializer.restoreAll(blob);

      final badges = await db.select(db.habitBadges).get();
      expect(badges, hasLength(6));
      final firstMark = badges.firstWhere((b) => b.id == 'first_mark');
      expect(firstMark.earnedAt, 1000);
      expect(
        badges
            .where((b) => b.id != 'first_mark')
            .every((b) => b.earnedAt == null),
        isTrue,
      );
    });

    test('runs in a single transaction: a bad row aborts with nothing changed',
        () async {
      await seedHabit(id: 'habit-keep', name: 'Kept habit');

      final bad = jsonEncode({
        'app': 'furrow',
        'schemaVersion': db.schemaVersion,
        'tables': {
          'habits': [],
          'dailyMarks': [
            {
              'habitId': 'no-such-habit',
              'dateDay': '2026-07-01',
              'value': 1,
              'createdAt': 1,
              'updatedAt': 1,
            },
          ],
          'durationSessions': [],
          'habitBadges': [],
          'virtueFocusOverrides': [],
          'userPrefs': [],
        },
      });

      await expectLater(
        serializer.restoreAll(Uint8List.fromList(utf8.encode(bad))),
        throwsA(anything),
      );

      final habits = await db.select(db.habits).get();
      expect(habits.map((h) => h.id), ['habit-keep']);
    });
  });

  group('restoreAll legacy v1/v2 compatibility and envelope rejection', () {
    test('throws on a payload from a different app', () async {
      final other = jsonEncode({
        'app': 'lullaby',
        'schemaVersion': 1,
        'tables': {
          'habits': [],
          'habitMarks': [],
          'habitBadges': [],
          'userPrefs': [],
        },
      });

      await expectLater(
        serializer.restoreAll(Uint8List.fromList(utf8.encode(other))),
        throwsFormatException,
      );
    });

    test('throws on a missing app field', () async {
      final noApp = jsonEncode({
        'schemaVersion': 1,
        'tables': {
          'habits': [],
          'habitMarks': [],
          'habitBadges': [],
          'userPrefs': [],
        },
      });

      await expectLater(
        serializer.restoreAll(Uint8List.fromList(utf8.encode(noApp))),
        throwsFormatException,
      );
    });

    test('WIRE-COMPAT: a legacy v1 blob (no createdAt, no payload) restores',
        () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final legacy = jsonEncode({
        'app': 'furrow',
        'schemaVersion': 1,
        'exportedAt': '2026-07-01T00:00:00.000Z',
        'tables': {
          'habits': [
            {
              'id': 'legacy-habit',
              'name': 'Silence',
              'cadence': 'binary',
              'createdAt': now,
              'updatedAt': now,
            },
          ],
          'habitMarks': <Object>[],
          'habitBadges': <Object>[],
          'userPrefs': [
            {'key': 'theme', 'value': 'dark'},
          ],
        },
      });

      await serializer.restoreAll(Uint8List.fromList(utf8.encode(legacy)));

      final habits = await db.select(db.habits).get();
      expect(habits.map((h) => h.id), ['legacy-habit']);
      final prefs = await db.select(db.userPrefs).get();
      expect(prefs.single.value, 'dark');
    });

    test(
        'legacy v2 backup lifts franklin_waiting, focus_virtue_*, and splits habitMarks',
        () async {
      final legacy = jsonEncode({
        'app': 'furrow',
        'schemaVersion': 2,
        'exportedAt': '2026-07-01T00:00:00.000Z',
        'tables': {
          'habits': [
            {
              'id': 'v-temp',
              'name': 'Temperance',
              'cadence': 'binary',
              'virtueKey': 'temperance',
              'archived': false,
              'createdAt': 10,
              'updatedAt': 10,
            },
            {
              'id': 'v-sil',
              'name': 'Silence',
              'cadence': 'binary',
              'virtueKey': 'silence',
              'archived': true,
              'createdAt': 10,
              'updatedAt': 10,
            },
            {
              'id': 'v-ord',
              'name': 'Order',
              'cadence': 'binary',
              'virtueKey': 'order',
              'archived': true,
              'createdAt': 10,
              'updatedAt': 10,
            },
            {
              'id': 'h-read',
              'name': 'Read',
              'cadence': 'duration',
              'targetValue': 1200,
              'archived': false,
              'createdAt': 10,
              'updatedAt': 10,
            },
          ],
          'habitMarks': [
            // Legacy binary mark with completed=true and default value=0.
            {
              'id': 'm1',
              'habitId': 'v-temp',
              'dateDay': '2026-07-01',
              'value': 0,
              'completed': true,
              'createdAt': 100,
              'updatedAt': 100,
            },
            // Legacy duration mark.
            {
              'id': 'm2',
              'habitId': 'h-read',
              'dateDay': '2026-07-01',
              'value': 600,
              'completed': false,
              'startTime': 1000,
              'endTime': 1600,
              'durationSecs': 600,
              'notes': 'ch 1',
              'createdAt': 200,
              'updatedAt': 200,
            },
          ],
          'habitBadges': <Object>[],
          'userPrefs': [
            {'key': 'onboarded', 'value': 'true'},
            {'key': 'franklin_waiting', 'value': 'silence'},
            {'key': 'focus_virtue_2026-07-27', 'value': 'humility'},
          ],
        },
      });

      await serializer.restoreAll(Uint8List.fromList(utf8.encode(legacy)));

      final habits = {
        for (final h in await db.select(db.habits).get()) h.id: h,
      };
      expect(habits['v-temp']!.lifecycleState, 'active');
      expect(habits['v-sil']!.lifecycleState, 'waiting');
      expect(habits['v-ord']!.lifecycleState, 'resting');

      final daily = await db.select(db.dailyMarks).get();
      expect(daily, hasLength(1));
      expect(daily.single.habitId, 'v-temp');
      expect(daily.single.value, 1,
          reason: 'legacy binary completed=true normalizes value to 1');

      final sessions = await db.select(db.durationSessions).get();
      expect(sessions, hasLength(1));
      expect(sessions.single.habitId, 'h-read');
      expect(sessions.single.durationSecs, 600);
      expect(sessions.single.notes, 'ch 1');

      final overrides = await db.select(db.virtueFocusOverrides).get();
      expect(overrides, hasLength(1));
      expect(overrides.single.weekMonday, '2026-07-27');
      expect(overrides.single.virtueKey, 'humility');

      // Legacy domain keys were stripped out of UserPrefs.
      final prefKeys =
          (await db.select(db.userPrefs).get()).map((p) => p.key).toSet();
      expect(prefKeys, {'onboarded'});
    });

    test('throws BackupSchemaException on a future schema version', () async {
      final future = jsonEncode({
        'app': 'furrow',
        'schemaVersion': db.schemaVersion + 1,
        'tables': {
          'habits': [],
          'dailyMarks': [],
          'durationSessions': [],
          'habitBadges': [],
          'virtueFocusOverrides': [],
          'userPrefs': [],
        },
      });

      await expectLater(
        serializer.restoreAll(Uint8List.fromList(utf8.encode(future))),
        throwsA(isA<BackupSchemaException>()),
      );
    });
  });

  group('describeBackup (PreviewableBackupSerializer)', () {
    test('the serializer advertises the preview interface', () {
      expect(serializer, isA<PreviewableBackupSerializer>());
    });

    test('reports table counts and the createdAt stamp without writing',
        () async {
      await seedHabit();
      await seedHabit(
        id: 'habit-dur',
        name: 'Read',
        cadence: 'duration',
        virtueKey: null,
      );
      await seedDailyMark();
      await seedDurationSession();
      final blob = await serializer.dumpAll();

      // Mutate after the dump; describe must not touch the database.
      await seedHabit(id: 'habit-2', name: 'Order');

      final manifest = await serializer.describeBackup(blob);

      expect(manifest.appId, 'furrow');
      expect(manifest.schemaVersion, db.schemaVersion);
      expect(manifest.createdAt, isNotNull);
      expect(manifest.tableCounts['habits'], 2);
      expect(manifest.tableCounts['dailyMarks'], 1);
      expect(manifest.tableCounts['durationSessions'], 1);

      final habits = await db.select(db.habits).get();
      expect(habits, hasLength(3), reason: 'describe must never write');
    });

    test('shares restoreAll\'s gate: rejects a different app', () async {
      final other = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'lullaby',
        'schemaVersion': 1,
        'tables': <String, Object>{},
      })));
      await expectLater(
          serializer.describeBackup(other), throwsFormatException);
    });

    test('shares restoreAll\'s gate: rejects a missing tables map', () async {
      final noTables = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'furrow',
        'schemaVersion': db.schemaVersion,
      })));
      await expectLater(
          serializer.describeBackup(noTables), throwsFormatException);
    });

    test('shares restoreAll\'s gate: rejects a future schema', () async {
      final future = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'furrow',
        'schemaVersion': db.schemaVersion + 1,
        'tables': <String, Object>{},
      })));
      await expectLater(serializer.describeBackup(future),
          throwsA(isA<BackupSchemaException>()));
    });
  });
}
