// Presentation-layer wiring for the adoption feature: the state repositories
// built over the shared drift database, reactive calendar-day / week-start
// providers, and Drift `.watch()` stream read models watched by screens.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:bulwark/core/providers/core_providers.dart';
import 'package:bulwark/core/providers/retry_policy.dart';
import 'package:bulwark/features/adoption/data/checkin_repository.dart';
import 'package:bulwark/features/adoption/data/habit_state_repository.dart';
import 'package:bulwark/features/adoption/data/profile_repository.dart';
import 'package:bulwark/features/adoption/data/pulse_repository.dart';
import 'package:bulwark/features/adoption/data/shopping_repository.dart';
import 'package:bulwark/features/adoption/domain/checkin.dart';
import 'package:bulwark/features/adoption/domain/enums.dart';
import 'package:bulwark/features/adoption/domain/graduation_detector.dart';
import 'package:bulwark/features/adoption/domain/habit_state.dart';
import 'package:bulwark/features/adoption/domain/profile.dart';
import 'package:bulwark/features/adoption/domain/pulse.dart';
import 'package:bulwark/features/adoption/domain/shopping_state.dart';
import 'package:bulwark/features/adoption/domain/weak_trigger.dart';
import 'package:bulwark/features/library/data/content_loader.dart';
import 'package:bulwark/features/library/domain/content_library.dart';
import 'package:bulwark/features/library/domain/intervention.dart';
import 'package:bulwark/shared/extensions/datetime_ext.dart';

part 'providers.g.dart';

/// Pairs a habit's persisted [state] with its shipped [intervention] content,
/// so a screen has both in hand. Named for its first user (the Today list) but
/// reused for any state+content pairing: queued, graduated, or active.
/// Immutable.
class ActiveHabit {
  final HabitState state;
  final Intervention intervention;

  const ActiveHabit({required this.state, required this.intervention});

  String get interventionId => intervention.id;
}

// ─── Reactive clock, calendar-day, and ISO-week boundary ────────────────────

/// Clock source for calendar-day and ISO-week rollovers. Defaults to
/// [DateTime.now]; tests override this to step time across midnight or a week
/// boundary deterministically.
@Riverpod(keepAlive: true)
DateTime Function() nowClock(Ref ref) => DateTime.now;

/// Reactive local calendar day (`DateTime(year, month, day)`).
///
/// Arms a one-shot timer for the next local midnight and checks on app resume
/// (for when the device slept across midnight). Read models that depend on
/// today's date (`todaysCheckins`, `graduationEligible`, `weakTriggerIds`) or
/// the current ISO week (`currentWeekStart` -> `pulseDue`) watch this provider
/// so they refresh automatically across midnight and week rollovers.
@Riverpod(keepAlive: true)
class CurrentDay extends _$CurrentDay {
  Timer? _midnightTimer;
  _AppResumeObserver? _observer;

  @override
  DateTime build() {
    final now = ref.watch(nowClockProvider)();
    _attachResumeObserver();
    _armMidnight(now);
    ref.onDispose(_cleanup);
    return now.dateOnly;
  }

  /// Re-reads the clock and emits the new local calendar day if it changed,
  /// then re-arms the midnight timer.
  void refresh() {
    final now = ref.read(nowClockProvider)();
    final today = now.dateOnly;
    if (today != state) {
      state = today;
    }
    _armMidnight(now);
  }

  void _attachResumeObserver() {
    try {
      final binding = WidgetsBinding.instance;
      _observer = _AppResumeObserver(refresh);
      binding.addObserver(_observer!);
    } on StateError {
      // Pure Dart tests without a Flutter binding still get timer rollover.
    }
  }

  void _armMidnight(DateTime now) {
    _midnightTimer?.cancel();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1);
    final delay = nextMidnight.difference(now);
    _midnightTimer = Timer(
      delay > Duration.zero ? delay : const Duration(seconds: 1),
      refresh,
    );
  }

  void _cleanup() {
    _midnightTimer?.cancel();
    _midnightTimer = null;
    final observer = _observer;
    _observer = null;
    if (observer != null) {
      try {
        WidgetsBinding.instance.removeObserver(observer);
      } on StateError {
        // Binding already torn down.
      }
    }
  }
}

class _AppResumeObserver with WidgetsBindingObserver {
  _AppResumeObserver(this._onResumed);
  final VoidCallback _onResumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onResumed();
    }
  }
}

/// Reactive ISO-week Monday (`DateTime(year, month, monday)`), derived from
/// [currentDayProvider]. Mid-week midnight ticks produce the same Monday and
/// do not spuriously rebuild weekly read models; Sunday-to-Monday rollover
/// emits the new week start immediately.
@Riverpod(keepAlive: true)
DateTime currentWeekStart(Ref ref) => ref.watch(currentDayProvider).startOfWeek;

// ─── Repositories over the shared drift database ────────────────────────────

@riverpod
HabitStateRepository habitStateRepository(Ref ref) =>
    HabitStateRepository(ref.watch(appDatabaseProvider));

@riverpod
CheckinRepository checkinRepository(Ref ref) =>
    CheckinRepository(ref.watch(appDatabaseProvider));

@riverpod
PulseRepository pulseRepository(Ref ref) =>
    PulseRepository(ref.watch(appDatabaseProvider));

@riverpod
ShoppingRepository shoppingRepository(Ref ref) =>
    ShoppingRepository(ref.watch(appDatabaseProvider));

@riverpod
ProfileRepository profileRepository(Ref ref) =>
    ProfileRepository(ref.watch(appDatabaseProvider));

// ─── Stream combiner helper ─────────────────────────────────────────────────

/// Combines two streams, subscribing to [secondFactory] only after [first]
/// emits its initial value so a failed disk read on [first] surfaces
/// immediately without issuing a second query.
Stream<R> _combineLatest2<A, B, R>(
  Stream<A> first,
  Stream<B> Function() secondFactory,
  R Function(A a, B b) combine,
) {
  late StreamController<R> controller;
  StreamSubscription<A>? subA;
  StreamSubscription<B>? subB;
  A? latestA;
  B? latestB;
  var hasA = false;
  var hasB = false;

  void emitIfReady() {
    if (hasA && hasB && !controller.isClosed) {
      controller.add(combine(latestA as A, latestB as B));
    }
  }

  controller = StreamController<R>(
    onListen: () {
      subA = first.listen(
        (a) {
          final isFirst = !hasA;
          latestA = a;
          hasA = true;
          if (isFirst) {
            try {
              subB = secondFactory().listen(
                (b) {
                  latestB = b;
                  hasB = true;
                  emitIfReady();
                },
                onError: (Object e, StackTrace st) {
                  if (!controller.isClosed) controller.addError(e, st);
                },
              );
            } on Object catch (e, st) {
              if (!controller.isClosed) controller.addError(e, st);
            }
          } else {
            emitIfReady();
          }
        },
        onError: (Object e, StackTrace st) {
          if (!controller.isClosed) controller.addError(e, st);
        },
      );
    },
    onCancel: () async {
      await subA?.cancel();
      await subB?.cancel();
    },
  );
  return controller.stream;
}

/// Runs [build] once [contentLibraryProvider] has loaded, without awaiting
/// `.future`, so disposing a dependent [StreamProvider] mid-load never raises
/// a Riverpod disposal [StateError].
Stream<T> _withContentLibrary<T>(
  Ref ref,
  Stream<T> Function(ContentLibrary library) build,
) {
  final libraryAsync = ref.watch(contentLibraryProvider);
  return libraryAsync.when(
    data: build,
    error: Stream<T>.error,
    loading: () => StreamController<T>().stream,
  );
}

List<ActiveHabit> _joinActiveHabits(
  List<HabitState> states,
  ContentLibrary library,
) {
  final habits = <ActiveHabit>[];
  for (final s in states) {
    final intervention = library.byIdOrNull(s.interventionId);
    if (intervention != null) {
      habits.add(ActiveHabit(state: s, intervention: intervention));
    }
  }
  habits.sort((a, b) {
    final at = a.state.activatedAt ?? a.state.createdAt;
    final bt = b.state.activatedAt ?? b.state.createdAt;
    final byTime = at.compareTo(bt);
    return byTime != 0 ? byTime : a.interventionId.compareTo(b.interventionId);
  });
  return habits;
}

// ─── Derived reactive read models ───────────────────────────────────────────

/// The single onboarding [Profile], or null when no row exists yet (a fresh,
/// un-onboarded install). Streams directly from Drift so profile writes,
/// erases, and restores propagate automatically to the router and screens.
@Riverpod(retry: noAutoRetry)
Stream<Profile?> profile(Ref ref) =>
    ref.watch(profileRepositoryProvider).watch();

/// Active habits joined to their shipped content, ordered by activation then id
/// so the Today list is stable. A missing content id (a retired intervention a
/// stale row still references) is skipped rather than crashing.
@Riverpod(retry: noAutoRetry)
Stream<List<ActiveHabit>> activeHabits(Ref ref) => _withContentLibrary(
      ref,
      (library) => ref
          .watch(habitStateRepositoryProvider)
          .watchActiveStates()
          .map((states) => _joinActiveHabits(states, library)),
    );

/// Today's check-ins (date-only), the Check-in screen's prefill source.
/// Watches [currentDayProvider] so midnight rollover refreshes automatically.
@Riverpod(retry: noAutoRetry)
Stream<List<Checkin>> todaysCheckins(Ref ref) {
  final today = ref.watch(currentDayProvider);
  return ref
      .watch(checkinRepositoryProvider)
      .watchSince(today)
      .map((since) => since.where((c) => c.date == today).toList());
}

/// Graduated habits still owed a maintenance pulse this ISO week: the rows the
/// Check-in screen surfaces as solid/shaky. Watches [currentWeekStartProvider]
/// so an ISO-week rollover brings graduated habits back automatically.
@Riverpod(retry: noAutoRetry)
Stream<List<ActiveHabit>> pulseDue(Ref ref) {
  final weekStart = ref.watch(currentWeekStartProvider);
  final habitRepo = ref.watch(habitStateRepositoryProvider);
  final pulseRepo = ref.watch(pulseRepositoryProvider);
  return _withContentLibrary(
    ref,
    (library) => _combineLatest2(
      habitRepo.watchByStatus(HabitStatus.graduated),
      pulseRepo.watchAll,
      (states, pulses) {
        final loggedThisWeek = pulses
            .where((p) => p.weekStart == weekStart)
            .map((p) => p.interventionId)
            .toSet();

        final due = <ActiveHabit>[];
        for (final s in states) {
          if (loggedThisWeek.contains(s.interventionId)) continue;
          final intervention = library.byIdOrNull(s.interventionId);
          if (intervention != null) {
            due.add(ActiveHabit(state: s, intervention: intervention));
          }
        }
        due.sort((a, b) => a.interventionId.compareTo(b.interventionId));
        return due;
      },
    ),
  );
}

/// Queued habits joined to their shipped content, in queue order (position, then
/// id for stability). A queued row referencing missing content is skipped.
@Riverpod(retry: noAutoRetry)
Stream<List<ActiveHabit>> queuedHabits(Ref ref) => _withContentLibrary(
      ref,
      (library) => ref
          .watch(habitStateRepositoryProvider)
          .watchByStatus(HabitStatus.queued)
          .map((states) {
        final habits = <ActiveHabit>[];
        for (final s in states) {
          final intervention = library.byIdOrNull(s.interventionId);
          if (intervention != null) {
            habits.add(ActiveHabit(state: s, intervention: intervention));
          }
        }
        habits.sort((a, b) {
          const unranked = 1 << 30;
          final byPos = (a.state.queuePosition ?? unranked)
              .compareTo(b.state.queuePosition ?? unranked);
          return byPos != 0
              ? byPos
              : a.interventionId.compareTo(b.interventionId);
        });
        return habits;
      }),
    );

/// Set-aside (paused) habits joined to their content, alphabetical by id. The
/// Queue screen lists them so a habit set aside is never lost once its Undo
/// offer has gone.
@Riverpod(retry: noAutoRetry)
Stream<List<ActiveHabit>> pausedHabits(Ref ref) => _withContentLibrary(
      ref,
      (library) => ref
          .watch(habitStateRepositoryProvider)
          .watchByStatus(HabitStatus.paused)
          .map((states) {
        final sorted = [...states]
          ..sort((a, b) => a.interventionId.compareTo(b.interventionId));
        return [
          for (final s in sorted)
            if (library.byIdOrNull(s.interventionId) case final i?)
              ActiveHabit(state: s, intervention: i),
        ];
      }),
    );

/// Graduated habits joined to their shipped content, oldest-graduated first so
/// the wall lays stones in the order they were set. A missing content id is
/// skipped.
@Riverpod(retry: noAutoRetry)
Stream<List<ActiveHabit>> graduatedHabits(Ref ref) => _withContentLibrary(
      ref,
      (library) => ref
          .watch(habitStateRepositoryProvider)
          .watchByStatus(HabitStatus.graduated)
          .map((states) {
        final habits = <ActiveHabit>[];
        for (final s in states) {
          final intervention = library.byIdOrNull(s.interventionId);
          if (intervention != null) {
            habits.add(ActiveHabit(state: s, intervention: intervention));
          }
        }
        habits.sort((a, b) {
          final at = a.state.graduatedAt ?? a.state.createdAt;
          final bt = b.state.graduatedAt ?? b.state.createdAt;
          final byTime = at.compareTo(bt);
          return byTime != 0
              ? byTime
              : a.interventionId.compareTo(b.interventionId);
        });
        return habits;
      }),
    );

/// Every persisted habit state keyed by interventionId: the Detail screen's
/// lookup for whether an intervention is already queued/active/graduated.
@Riverpod(retry: noAutoRetry)
Stream<Map<String, HabitState>> habitStatesById(Ref ref) => ref
    .watch(habitStateRepositoryProvider)
    .watchAll()
    .map((states) => {for (final s in states) s.interventionId: s});

/// Purchase state keyed by interventionId: the Shopping screen's checkbox
/// source.
@Riverpod(retry: noAutoRetry)
Stream<Map<String, ShoppingState>> shoppingStates(Ref ref) => ref
    .watch(shoppingRepositoryProvider)
    .watchAll()
    .map((states) => {for (final s in states) s.interventionId: s});

/// All check-ins ever recorded: the Progress screen's weekly-adherence input.
@Riverpod(retry: noAutoRetry)
Stream<List<Checkin>> allCheckins(Ref ref) =>
    ref.watch(checkinRepositoryProvider).watchAll();

/// All weekly pulses ever recorded: the erosion check's input on Progress.
@Riverpod(retry: noAutoRetry)
Stream<List<Pulse>> allPulses(Ref ref) =>
    ref.watch(pulseRepositoryProvider).watchAll();

/// Active habits the [GraduationDetector] judges automatic (>=21 days active,
/// >=80% "did" over the trailing window). Recomputes reactively when habits,
/// check-ins, or the local calendar day change.
@Riverpod(retry: noAutoRetry)
Stream<List<ActiveHabit>> graduationEligible(Ref ref) {
  final today = ref.watch(currentDayProvider);
  final habitRepo = ref.watch(habitStateRepositoryProvider);
  final checkinRepo = ref.watch(checkinRepositoryProvider);
  return _withContentLibrary(
    ref,
    (library) => _combineLatest2(
      habitRepo.watchActiveStates(),
      checkinRepo.watchAll,
      (states, checkins) {
        final active = _joinActiveHabits(states, library);
        final byHabit = <String, List<Checkin>>{};
        for (final c in checkins) {
          byHabit.putIfAbsent(c.interventionId, () => []).add(c);
        }
        const detector = GraduationDetector();
        return active
            .where((h) => detector.detect(
                  h.state,
                  byHabit[h.interventionId] ?? const [],
                  now: today,
                ))
            .toList();
      },
    ),
  );
}

/// Active habits whose moment is not working ([WeakTriggerCheck]: a run of
/// "Forgot" in the last two weeks), minus any whose offer was answered after
/// those forgets (`HabitState.forgotNudgeAckAt`). Recomputes reactively when
/// habits, check-ins, or the local calendar day change.
@Riverpod(retry: noAutoRetry)
Stream<Set<String>> weakTriggerIds(Ref ref) {
  final today = ref.watch(currentDayProvider);
  final habitRepo = ref.watch(habitStateRepositoryProvider);
  final checkinRepo = ref.watch(checkinRepositoryProvider);
  return _withContentLibrary(
    ref,
    (library) => _combineLatest2(
      habitRepo.watchActiveStates(),
      checkinRepo.watchAll,
      (states, checkins) {
        final active = _joinActiveHabits(states, library);
        final acks = <String, DateTime>{
          for (final h in active)
            if (h.state.forgotNudgeAckAt != null)
              h.interventionId: h.state.forgotNudgeAckAt!,
        };
        final weak = const WeakTriggerCheck()
            .weakIds(checkins, now: today, since: acks);
        return {
          for (final h in active)
            if (canHaveWeakTrigger(h.state) && weak.contains(h.interventionId))
              h.interventionId,
        };
      },
    ),
  );
}
