import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sundial/core/storage/app_database.dart';
import 'package:sundial/features/sessions/domain/session_scope.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  group('AppDatabase', () {
    test('opens without error', () async {
      await db.customSelect('SELECT 1').get();
    });

    test('sessions table exists and is empty', () async {
      final rows = await db.select(db.sessions).get();
      expect(rows, isEmpty);
    });

    test('badges table is seeded with milestones', () async {
      final rows = await db.select(db.badges).get();
      expect(rows, isNotEmpty);
      expect(rows.map((b) => b.thresholdHours), containsAll([10, 50, 100, 1000]));
      expect(rows.every((b) => b.earnedAt == null), isTrue);
    });

    test('user_prefs table exists and is empty', () async {
      final rows = await db.select(db.userPrefs).get();
      expect(rows, isEmpty);
    });

    test('enables PRAGMA foreign_keys and rejects dangling session profileId',
        () async {
      final fkRow =
          await db.customSelect('PRAGMA foreign_keys').getSingle();
      expect(fkRow.read<int>('foreign_keys'), 1);

      await expectLater(
        () => db.into(db.sessions).insert(SessionsCompanion.insert(
              id: 'bad-fk',
              startTime: 0,
              endTime: 3600000,
              durationSecs: 3600,
              dateDay: '2026-04-01',
              profileId: const Value('does-not-exist'),
              scope: const Value(SessionScope.profile),
              createdAt: 0,
              updatedAt: 0,
            )),
        throwsA(isA<Object>()),
      );
    });
  });
}
