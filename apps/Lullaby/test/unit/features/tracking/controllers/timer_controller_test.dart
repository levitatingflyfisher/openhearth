import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lullaby/core/errors/result.dart';
import 'package:lullaby/core/providers/repository_providers.dart';
import 'package:lullaby/features/babies/domain/entities/baby.dart';
import 'package:lullaby/features/settings/presentation/controllers/active_baby_controller.dart';
import 'package:lullaby/features/tracking/domain/entities/feeding_log.dart';
import 'package:lullaby/features/tracking/domain/entities/sleep_log.dart';
import 'package:lullaby/features/tracking/domain/repositories/feeding_repository.dart';
import 'package:lullaby/features/tracking/domain/repositories/sleep_repository.dart';
import 'package:lullaby/features/tracking/presentation/controllers/timer_controller.dart';

class _StreamSleepRepo implements SleepRepository {
  _StreamSleepRepo(this._stream);
  final Stream<SleepLogEntity?> _stream;

  @override
  Stream<SleepLogEntity?> watchActiveSleep(String babyId) => _stream;

  @override
  Future<Result<SleepLogEntity?>> getActiveSleep(String babyId) async =>
      const Success(null);

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StreamFeedingRepo implements FeedingRepository {
  _StreamFeedingRepo(this._stream);
  final Stream<FeedingLogEntity?> _stream;

  @override
  Stream<FeedingLogEntity?> watchActiveBreastFeeding(String babyId) => _stream;

  @override
  Future<Result<FeedingLogEntity?>> getActiveBreastFeeding(
          String babyId) async =>
      const Success(null);

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final now = DateTime.now();
  final baby = BabyEntity(
    id: 'b1',
    name: 'Test',
    dateOfBirth: DateTime(2024, 1, 1),
    isActive: true,
    createdAt: now,
    modifiedAt: now,
  );

  ProviderContainer makeContainer({
    Stream<BabyEntity?>? activeBaby,
    Stream<SleepLogEntity?>? activeSleep,
    Stream<FeedingLogEntity?>? activeFeed,
    Stream<DateTime>? ticks,
  }) =>
      ProviderContainer(overrides: [
        activeBabyProvider.overrideWith((ref) => activeBaby ?? Stream.value(baby)),
        sleepRepositoryProvider.overrideWithValue(
            _StreamSleepRepo(activeSleep ?? Stream.value(null))),
        feedingRepositoryProvider.overrideWithValue(
            _StreamFeedingRepo(activeFeed ?? Stream.value(null))),
        if (ticks != null) timerTickProvider.overrideWith((ref) => ticks),
      ]);

  group('activeTimersProvider (reactive Drift watch streams)', () {
    test('yields empty list when there is no active baby', () async {
      final container = makeContainer(activeBaby: Stream.value(null));
      addTearDown(container.dispose);
      final sub = container.listen(activeTimersProvider, (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();
      expect(container.read(activeTimersProvider), isEmpty);
    });

    test('yields empty list when nothing is active', () async {
      final container = makeContainer();
      addTearDown(container.dispose);
      final sub = container.listen(activeTimersProvider, (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();
      expect(container.read(activeTimersProvider), isEmpty);
    });

    test('derives active sleep log as timer', () async {
      final container = makeContainer(
        activeSleep: Stream.value(SleepLogEntity(
          id: 'sleep1',
          babyId: baby.id,
          startTime: now.subtract(const Duration(minutes: 10)),
          type: SleepType.nap,
          createdAt: now,
          modifiedAt: now,
        )),
      );
      addTearDown(container.dispose);
      final sub = container.listen(activeTimersProvider, (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();

      final timers = container.read(activeTimersProvider);
      expect(timers, hasLength(1));
      expect(timers.first.type, TimerType.sleep);
      expect(timers.first.logId, 'sleep1');
      expect(timers.first.label, 'Nap');
    });

    test('derives active breast feed as timer', () async {
      final container = makeContainer(
        activeFeed: Stream.value(FeedingLogEntity(
          id: 'feed1',
          babyId: baby.id,
          type: FeedingType.breast,
          startTime: now.subtract(const Duration(minutes: 5)),
          side: BreastSide.left,
          createdAt: now,
          modifiedAt: now,
        )),
      );
      addTearDown(container.dispose);
      final sub = container.listen(activeTimersProvider, (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();

      final timers = container.read(activeTimersProvider);
      expect(timers, hasLength(1));
      expect(timers.first.type, TimerType.feeding);
      expect(timers.first.logId, 'feed1');
      expect(timers.first.label, 'Breast (left)');
    });

    test('derives both active timers when both streams emit', () async {
      final container = makeContainer(
        activeSleep: Stream.value(SleepLogEntity(
          id: 'sleep1',
          babyId: baby.id,
          startTime: now,
          type: SleepType.night,
          createdAt: now,
          modifiedAt: now,
        )),
        activeFeed: Stream.value(FeedingLogEntity(
          id: 'feed1',
          babyId: baby.id,
          type: FeedingType.breast,
          startTime: now,
          side: BreastSide.right,
          createdAt: now,
          modifiedAt: now,
        )),
      );
      addTearDown(container.dispose);
      final sub = container.listen(activeTimersProvider, (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();

      final timers = container.read(activeTimersProvider);
      expect(timers, hasLength(2));
      expect(timers.map((t) => t.logId), containsAll(['sleep1', 'feed1']));
    });

    test('reacts live when sessions start, close, or are deleted', () async {
      final sleepStream = StreamController<SleepLogEntity?>.broadcast();
      final feedStream = StreamController<FeedingLogEntity?>.broadcast();
      addTearDown(sleepStream.close);
      addTearDown(feedStream.close);

      final container = makeContainer(
        activeSleep: sleepStream.stream,
        activeFeed: feedStream.stream,
      );
      addTearDown(container.dispose);
      final sub = container.listen(activeTimersProvider, (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();

      expect(container.read(activeTimersProvider), isEmpty);

      sleepStream.add(SleepLogEntity(
        id: 'sleep-live',
        babyId: baby.id,
        startTime: now,
        type: SleepType.nap,
        createdAt: now,
        modifiedAt: now,
      ));
      await pumpEventQueue();
      expect(container.read(activeTimersProvider).map((t) => t.logId),
          ['sleep-live']);

      // Closing or deleting the log emits null -> timer disappears immediately.
      sleepStream.add(null);
      await pumpEventQueue();
      expect(container.read(activeTimersProvider), isEmpty);
    });

    test('updates elapsed duration on timerTickProvider ticks', () async {
      final start = DateTime(2026, 6, 15, 10, 0, 0);
      final tickStream = StreamController<DateTime>.broadcast();
      addTearDown(tickStream.close);

      final container = makeContainer(
        activeFeed: Stream.value(FeedingLogEntity(
          id: 'feed-tick',
          babyId: baby.id,
          type: FeedingType.breast,
          startTime: start,
          side: BreastSide.both,
          createdAt: start,
          modifiedAt: start,
        )),
        ticks: tickStream.stream,
      );
      addTearDown(container.dispose);
      final sub = container.listen(activeTimersProvider, (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();

      tickStream.add(start.add(const Duration(seconds: 42)));
      await pumpEventQueue();
      expect(container.read(activeTimersProvider).single.elapsed,
          const Duration(seconds: 42));

      tickStream.add(start.add(const Duration(minutes: 2, seconds: 5)));
      await pumpEventQueue();
      expect(container.read(activeTimersProvider).single.elapsed,
          const Duration(minutes: 2, seconds: 5));
    });
  });

  group('ActiveTimer', () {
    test('tick updates elapsed duration', () {
      final timer = ActiveTimer(
        id: 't1',
        type: TimerType.feeding,
        startTime: DateTime.now().subtract(const Duration(seconds: 5)),
        label: 'Test',
        elapsed: Duration.zero,
      );

      final ticked = timer.tick();
      expect(ticked.elapsed.inSeconds, greaterThanOrEqualTo(4));
    });

    test('equality works', () {
      final t = DateTime(2025, 6, 15, 10, 0);
      final a = ActiveTimer(
        id: 't1',
        type: TimerType.feeding,
        startTime: t,
        label: 'Test',
        elapsed: const Duration(seconds: 5),
      );
      final b = ActiveTimer(
        id: 't1',
        type: TimerType.feeding,
        startTime: t,
        label: 'Test',
        elapsed: const Duration(seconds: 5),
      );
      expect(a, equals(b));
    });
  });
}
