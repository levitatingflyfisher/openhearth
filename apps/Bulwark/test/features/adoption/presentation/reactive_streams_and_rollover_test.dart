import 'package:bulwark/core/storage/app_database.dart' hide UserPrefs;
import 'package:bulwark/features/adoption/data/checkin_repository.dart';
import 'package:bulwark/features/adoption/data/habit_state_repository.dart';
import 'package:bulwark/features/adoption/data/profile_repository.dart';
import 'package:bulwark/features/adoption/data/pulse_repository.dart';
import 'package:bulwark/features/adoption/data/shopping_repository.dart';
import 'package:bulwark/features/adoption/domain/checkin.dart';
import 'package:bulwark/features/adoption/domain/enums.dart';
import 'package:bulwark/features/adoption/domain/habit_state.dart';
import 'package:bulwark/features/adoption/domain/profile.dart';
import 'package:bulwark/features/adoption/domain/pulse.dart';
import 'package:bulwark/features/adoption/presentation/providers.dart';
import 'package:bulwark/shared/extensions/datetime_ext.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/adoption_harness.dart';

const _profile = Profile(
  wakeMinutes: 7 * 60,
  bedMinutes: 22 * 60,
  goal: Goal.general,
  pace: Pace.moderate,
  onboarded: true,
);

/// Pumps microtasks/event-loop turns so Drift's reactive `.watch()` streams
/// deliver table-change notifications to listening Riverpod providers.
Future<void> _settleStreams() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late AppDatabase db;

  setUp(() => db = memoryDatabase());
  tearDown(() => db.close());

  test(
      'direct repository writes update all reactive StreamProviders with zero '
      'manual invalidation', () async {
    var clock = DateTime(2026, 7, 13, 10, 0);
    final container = ProviderContainer(
      overrides: [
        ...adoptionOverrides(db: db),
        nowClockProvider.overrideWithValue(() => clock),
      ],
    );
    addTearDown(container.dispose);

    // Subscribe to every read model so Riverpod 3 keeps all Drift streams live.
    container.listen(profileProvider, (_, _) {});
    container.listen(activeHabitsProvider, (_, _) {});
    container.listen(queuedHabitsProvider, (_, _) {});
    container.listen(pausedHabitsProvider, (_, _) {});
    container.listen(graduatedHabitsProvider, (_, _) {});
    container.listen(habitStatesByIdProvider, (_, _) {});
    container.listen(todaysCheckinsProvider, (_, _) {});
    container.listen(allCheckinsProvider, (_, _) {});
    container.listen(allPulsesProvider, (_, _) {});
    container.listen(pulseDueProvider, (_, _) {});
    container.listen(shoppingStatesProvider, (_, _) {});
    container.listen(graduationEligibleProvider, (_, _) {});
    container.listen(weakTriggerIdsProvider, (_, _) {});

    // Warm every read model while the database is empty.
    expect(await container.read(profileProvider.future), isNull);
    expect(await container.read(activeHabitsProvider.future), isEmpty);
    expect(await container.read(queuedHabitsProvider.future), isEmpty);
    expect(await container.read(pausedHabitsProvider.future), isEmpty);
    expect(await container.read(graduatedHabitsProvider.future), isEmpty);
    expect(await container.read(habitStatesByIdProvider.future), isEmpty);
    expect(await container.read(todaysCheckinsProvider.future), isEmpty);
    expect(await container.read(allCheckinsProvider.future), isEmpty);
    expect(await container.read(allPulsesProvider.future), isEmpty);
    expect(await container.read(pulseDueProvider.future), isEmpty);
    expect(await container.read(shoppingStatesProvider.future), isEmpty);
    expect(await container.read(graduationEligibleProvider.future), isEmpty);
    expect(await container.read(weakTriggerIdsProvider.future), isEmpty);

    // Perform direct DB writes with NO container.invalidate(...) calls.
    await ProfileRepository(db).save(_profile);
    final habitRepo = HabitStateRepository(db);
    await habitRepo.upsert(HabitState(
      interventionId: 'sleep-window',
      status: HabitStatus.active,
      activatedAt: DateTime(2026, 6, 1),
      createdAt: DateTime(2026, 6, 1),
    ));
    await habitRepo.upsert(HabitState(
      interventionId: 'eat-protein',
      status: HabitStatus.queued,
      queuePosition: 0,
      createdAt: DateTime(2026, 6, 1),
    ));
    await habitRepo.upsert(HabitState(
      interventionId: 'box-breathing',
      status: HabitStatus.graduated,
      activatedAt: DateTime(2026, 5, 1),
      graduatedAt: DateTime(2026, 6, 1),
      createdAt: DateTime(2026, 5, 1),
    ));
    final checkinRepo = CheckinRepository(db);
    for (var i = 0; i < 8; i++) {
      await checkinRepo.upsert(Checkin(
        interventionId: 'sleep-window',
        date: DateTime(2026, 7, 13 - i),
        result: CheckinResult.did,
      ));
    }
    await ShoppingRepository(db).setPurchased('sleep-window', purchased: true);
    await _settleStreams();

    expect(await container.read(profileProvider.future), _profile);
    expect(
      (await container.read(activeHabitsProvider.future))
          .map((h) => h.interventionId),
      ['sleep-window'],
    );
    expect(
      (await container.read(queuedHabitsProvider.future))
          .map((h) => h.interventionId),
      ['eat-protein'],
    );
    expect(
      (await container.read(graduatedHabitsProvider.future))
          .map((h) => h.interventionId),
      ['box-breathing'],
    );
    expect(
      (await container.read(habitStatesByIdProvider.future)).keys,
      containsAll(['sleep-window', 'eat-protein', 'box-breathing']),
    );
    expect(await container.read(todaysCheckinsProvider.future), hasLength(1));
    expect(await container.read(allCheckinsProvider.future), hasLength(8));
    expect(
      (await container.read(pulseDueProvider.future))
          .map((h) => h.interventionId),
      ['box-breathing'],
    );
    expect(
      (await container.read(shoppingStatesProvider.future))['sleep-window']
          ?.purchased,
      isTrue,
    );
    expect(
      (await container.read(graduationEligibleProvider.future))
          .map((h) => h.interventionId),
      ['sleep-window'],
    );

    // Logging a pulse drops box-breathing from pulseDue reactively.
    await PulseRepository(db).upsert(Pulse(
      interventionId: 'box-breathing',
      weekStart: clock.startOfWeek,
      result: PulseResult.solid,
    ));
    await _settleStreams();
    expect(await container.read(allPulsesProvider.future), hasLength(1));
    expect(await container.read(pulseDueProvider.future), isEmpty);

    // Updating forgotNudgeAckAt on HabitStates clears weakTriggerIds reactively.
    await habitRepo.upsert(HabitState(
      interventionId: 'eat-protein',
      status: HabitStatus.active,
      activatedAt: DateTime(2026, 7, 1),
      createdAt: DateTime(2026, 7, 1),
    ));
    for (var i = 1; i <= 3; i++) {
      await checkinRepo.upsert(Checkin(
        interventionId: 'eat-protein',
        date: DateTime(2026, 7, 13 - i),
        result: CheckinResult.forgot,
      ));
    }
    await _settleStreams();
    expect(
      await container.read(weakTriggerIdsProvider.future),
      contains('eat-protein'),
    );

    await habitRepo.setForgotNudgeAckAt('eat-protein', clock);
    await _settleStreams();
    expect(
      await container.read(weakTriggerIdsProvider.future),
      isNot(contains('eat-protein')),
    );
  });

  testWidgets(
      'midnight rollover timer refreshes todaysCheckins, graduationEligible, '
      'and weakTriggerIds automatically', (tester) async {
    // Monday 2026-07-13, 23:59 (one minute before Tuesday midnight).
    var clock = DateTime(2026, 7, 13, 23, 59);

    await tester.runAsync(() async {
      // sleep-window: activated 20 days before July 13 (June 23) -> becomes
      // 21 days active at midnight on July 14.
      await HabitStateRepository(db).upsert(HabitState(
        interventionId: 'sleep-window',
        status: HabitStatus.active,
        activatedAt: DateTime(2026, 6, 23),
        createdAt: DateTime(2026, 6, 23),
      ));
      // 8 "did" check-ins ending on July 13 (today).
      for (var i = 0; i < 8; i++) {
        await CheckinRepository(db).upsert(Checkin(
          interventionId: 'sleep-window',
          date: DateTime(2026, 7, 13 - i),
          result: CheckinResult.did,
        ));
      }
      // eat-protein: 3 "forgot" check-ins with oldest on June 29 (14 days
      // before July 13). On July 14 June 29 falls outside the 14-day window,
      // dropping eat-protein out of weakTriggerIds.
      await HabitStateRepository(db).upsert(HabitState(
        interventionId: 'eat-protein',
        status: HabitStatus.active,
        activatedAt: DateTime(2026, 6, 1),
        createdAt: DateTime(2026, 6, 1),
      ));
      for (final d in [
        DateTime(2026, 6, 29),
        DateTime(2026, 7, 10),
        DateTime(2026, 7, 11),
      ]) {
        await CheckinRepository(db).upsert(Checkin(
          interventionId: 'eat-protein',
          date: d,
          result: CheckinResult.forgot,
        ));
      }
    });

    late List<Checkin> todays;
    late List<ActiveHabit> eligible;
    late Set<String> weak;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ...adoptionOverrides(db: db),
        nowClockProvider.overrideWithValue(() => clock),
      ],
      child: Consumer(builder: (context, ref, _) {
        todays = ref.watch(todaysCheckinsProvider).value ?? const [];
        eligible = ref.watch(graduationEligibleProvider).value ?? const [];
        weak = ref.watch(weakTriggerIdsProvider).value ?? const {};
        return const SizedBox.shrink();
      }),
    ));
    await tester.runAsync(_settleStreams);
    await tester.pump();

    expect(todays.map((c) => c.interventionId), ['sleep-window']);
    expect(eligible, isEmpty, reason: 'day 20 is one day short of 21');
    expect(weak, {'eat-protein'});

    // Cross midnight into Tuesday 2026-07-14 and let the midnight timer fire.
    clock = DateTime(2026, 7, 14, 0, 1);
    await tester.pump(const Duration(minutes: 2));
    await tester.runAsync(_settleStreams);
    await tester.pump();

    expect(todays, isEmpty, reason: 'no check-ins logged on Tuesday yet');
    expect(
      eligible.map((h) => h.interventionId),
      ['sleep-window'],
      reason: 'now 21 days active after midnight rollover',
    );
    expect(
      weak,
      isEmpty,
      reason: 'June 29 forget aged out of the 14-day window on July 14',
    );
  });

  testWidgets(
      'ISO-week rollover (Sunday -> Monday) on app resume refreshes pulseDue',
      (tester) async {
    // Sunday 2026-07-19, 23:59 (week of Monday 2026-07-13).
    var clock = DateTime(2026, 7, 19, 23, 59);

    await tester.runAsync(() async {
      await HabitStateRepository(db).upsert(HabitState(
        interventionId: 'box-breathing',
        status: HabitStatus.graduated,
        activatedAt: DateTime(2026, 5, 1),
        graduatedAt: DateTime(2026, 6, 1),
        createdAt: DateTime(2026, 5, 1),
      ));
      await PulseRepository(db).upsert(Pulse(
        interventionId: 'box-breathing',
        weekStart: DateTime(2026, 7, 13),
        result: PulseResult.solid,
      ));
    });

    late List<ActiveHabit> due;
    late DateTime weekStart;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ...adoptionOverrides(db: db),
        nowClockProvider.overrideWithValue(() => clock),
      ],
      child: Consumer(builder: (context, ref, _) {
        weekStart = ref.watch(currentWeekStartProvider);
        due = ref.watch(pulseDueProvider).value ?? const [];
        return const SizedBox.shrink();
      }),
    ));
    await tester.runAsync(_settleStreams);
    await tester.pump();

    expect(weekStart, DateTime(2026, 7, 13));
    expect(due, isEmpty, reason: 'already pulsed during week of July 13');

    // App returns from background on Monday 2026-07-20 (new ISO week).
    clock = DateTime(2026, 7, 20, 8, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.runAsync(_settleStreams);
    await tester.pump();

    expect(weekStart, DateTime(2026, 7, 20));
    expect(
      due.map((h) => h.interventionId),
      ['box-breathing'],
      reason: 'graduated habit is owed a fresh pulse in the new ISO week',
    );
  });
}
