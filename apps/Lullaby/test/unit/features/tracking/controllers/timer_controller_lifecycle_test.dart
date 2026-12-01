// Active timers are derived purely from reactive Drift watch streams: switching
// babies, applying household sync changes, deleting an open log, or restoring
// a backup updates activeTimersProvider immediately with zero imperative cache.
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_sync/hearth_sync.dart';
import 'package:lullaby/core/providers/database_provider.dart';
import 'package:lullaby/core/providers/sync_providers.dart';
import 'package:lullaby/features/settings/presentation/controllers/active_baby_controller.dart';
import 'package:lullaby/features/sync/data/record_projection.dart';
import 'package:lullaby/features/sync/data/record_writer.dart';
import 'package:lullaby/features/tracking/presentation/controllers/timer_controller.dart';
import 'package:lullaby/services/database/database.dart';

import '../../../../test_setup.dart';

void main() {
  ensureSqlite3();

  late AppDatabase db;
  late ProviderContainer container;

  final now = DateTime.now();
  int secs(DateTime dt) => dt.millisecondsSinceEpoch ~/ 1000;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      recordWriterProvider
          .overrideWithValue(DirectRecordWriter(RecordProjection(db))),
    ]);
    await db.into(db.babies).insert(BabiesCompanion.insert(
          id: 'b1',
          name: 'Nora',
          dateOfBirth: DateTime(2025, 1, 1),
          isActive: const Value(true),
          createdAt: now,
          modifiedAt: now,
        ));
    await db.into(db.babies).insert(BabiesCompanion.insert(
          id: 'b2',
          name: 'Leo',
          dateOfBirth: DateTime(2025, 6, 1),
          isActive: const Value(false),
          createdAt: now,
          modifiedAt: now,
        ));
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> settle() async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('switching babies immediately switches active timers to the new baby',
      () async {
    final babySub = container.listen(activeBabyProvider, (_, _) {});
    final timerSub = container.listen(activeTimersProvider, (_, _) {});
    addTearDown(babySub.close);
    addTearDown(timerSub.close);
    await settle();

    await db.into(db.sleepLogs).insert(SleepLogsCompanion.insert(
          id: 'sleep-b2',
          babyId: 'b2',
          startTime: now.subtract(const Duration(minutes: 10)),
          type: 'nap',
          createdAt: now,
          modifiedAt: now,
        ));
    await settle();
    expect(container.read(activeTimersProvider), isEmpty);

    await db.babyDao.setActiveBaby('b2');
    await settle();
    expect(container.read(activeTimersProvider).map((t) => t.logId),
        ['sleep-b2']);
  });

  test('household sync projection starts and stops timers reactively',
      () async {
    final babySub = container.listen(activeBabyProvider, (_, _) {});
    final timerSub = container.listen(activeTimersProvider, (_, _) {});
    addTearDown(babySub.close);
    addTearDown(timerSub.close);
    await settle();

    final projection = RecordProjection(db);
    expect(container.read(activeTimersProvider), isEmpty);

    // Partner starts a breast feed on another phone and sync projects it.
    await db.transaction(() => projection.apply(Changes(rows: [
          RowUpdate('feeding_logs', 'sync-feed-1', true, {
            'baby_id': 'b1',
            'type': 'breast',
            'start_time': secs(now.subtract(const Duration(minutes: 3))),
            'end_time': null,
            'side': 'right',
            'created_at': secs(now),
            'modified_at': secs(now),
          }),
        ])));
    await settle();

    var timers = container.read(activeTimersProvider);
    expect(timers, hasLength(1));
    expect(timers.single.type, TimerType.feeding);
    expect(timers.single.logId, 'sync-feed-1');
    expect(timers.single.label, 'Breast (right)');

    // Partner stops the feed on their phone -> timer disappears immediately.
    await db.transaction(() => projection.apply(Changes(rows: [
          RowUpdate('feeding_logs', 'sync-feed-1', true, {
            'end_time': secs(now),
            'modified_at': secs(now),
          }),
        ])));
    await settle();
    expect(container.read(activeTimersProvider), isEmpty);
  });

  test('deleting an open log removes its timer immediately without ghosts',
      () async {
    final babySub = container.listen(activeBabyProvider, (_, _) {});
    final timerSub = container.listen(activeTimersProvider, (_, _) {});
    addTearDown(babySub.close);
    addTearDown(timerSub.close);
    await settle();

    await db.into(db.sleepLogs).insert(SleepLogsCompanion.insert(
          id: 'sleep-del',
          babyId: 'b1',
          startTime: now.subtract(const Duration(minutes: 8)),
          type: 'nap',
          createdAt: now,
          modifiedAt: now,
        ));
    await settle();
    expect(container.read(activeTimersProvider).map((t) => t.logId),
        ['sleep-del']);

    await db.sleepDao.deleteSleep('sleep-del');
    await settle();
    expect(container.read(activeTimersProvider), isEmpty);
  });
}
