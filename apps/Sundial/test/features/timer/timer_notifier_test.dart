import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sundial/core/providers/core_providers.dart';
import 'package:sundial/core/storage/app_database.dart';
import 'package:sundial/features/timer/data/active_timer_store.dart';
import 'package:sundial/features/timer/domain/timer_state.dart';
import 'package:sundial/features/timer/presentation/timer_notifier.dart';
import 'package:fpdart/fpdart.dart';
import 'package:sundial/core/error/failures.dart';
import 'package:sundial/features/sessions/domain/sessions_repository.dart';

/// A sessions repo whose writes always fail — to prove a failed save is
/// surfaced, not silently treated as success.
class _FailingSessionsRepo implements SessionsRepository {
  @override
  Future<Either<StorageFailure, Unit>> saveSession(Session s) async =>
      const Left(StorageFailure('disk full'));
  // The home-widget refresh reads today's total after every write; without
  // this the fake threw NoSuchMethodError into the test log.
  @override
  Stream<int> watchSecondsForDay(String dateDay) => Stream.value(0);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

ProviderContainer makeContainer({Map<String, Object> prefsValues = const {}}) {
  SharedPreferences.setMockInitialValues(prefsValues);
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWith((_) {
        final db = AppDatabase(NativeDatabase.memory());
        return db;
      }),
      sharedPreferencesProvider.overrideWith(
        (ref) => throw UnimplementedError('call makeContainer with async prefs'),
      ),
    ],
  );
}

void main() {
  group('TimerNotifier', () {
    test('initial state is idle', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      expect(container.read(timerProvider), isA<TimerIdle>());
    });

    test('start transitions idle → running', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      await container.read(timerProvider.notifier).start();
      expect(container.read(timerProvider), isA<TimerRunning>());
    });

    test('auto-stop persists the elapsed session (not lost on app kill)',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => db),
      ]);
      addTearDown(container.dispose);

      final notifier = container.read(timerProvider.notifier);
      await notifier.start();
      await notifier.autoStopAndSave();

      expect(container.read(timerProvider), isA<TimerIdle>());
      final rows = await db.select(db.sessions).get();
      expect(rows, hasLength(1),
          reason: 'auto-stop must persist the session, not keep it only in memory');
    });

    test('undoing a discard never clobbers a timer started since', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider
            .overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      final notifier = container.read(timerProvider.notifier);
      await notifier.start();
      final draft = await notifier.buildDraftSession();
      notifier.discard();
      await notifier.start();
      notifier.restoreDiscarded(draft);
      expect(container.read(timerProvider), isA<TimerRunning>());

      await notifier.pause();
      notifier.discard();
      notifier.restoreDiscarded(draft);
      expect(container.read(timerProvider), isA<TimerStopped>());
    });

    test('confirmSession surfaces a failed write and keeps the session',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
        sessionsRepositoryProvider.overrideWith((_) => _FailingSessionsRepo()),
      ]);
      addTearDown(container.dispose);

      final notifier = container.read(timerProvider.notifier);
      await notifier.start();
      await notifier.buildDraftSession();
      final stopped = container.read(timerProvider);
      expect(stopped, isA<TimerStopped>());

      final result =
          await notifier.confirmSession((stopped as TimerStopped).session);

      expect(result.isLeft(), isTrue,
          reason: 'a failed write must surface, not be treated as success');
      expect(container.read(timerProvider), isA<TimerStopped>(),
          reason: 'the session must stay recoverable, not be cleared to Idle');
    });

    test('pause transitions running → paused', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      await container.read(timerProvider.notifier).start();
      await container.read(timerProvider.notifier).pause();
      expect(container.read(timerProvider), isA<TimerPaused>());
    });

    test('resume transitions paused → running', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      await container.read(timerProvider.notifier).start();
      await container.read(timerProvider.notifier).pause();
      await container.read(timerProvider.notifier).resume();
      expect(container.read(timerProvider), isA<TimerRunning>());
    });

    test('stop transitions running → stopped with draft session', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      await container.read(timerProvider.notifier).start();
      await container.read(timerProvider.notifier).buildDraftSession();
      expect(container.read(timerProvider), isA<TimerStopped>());
    });

    test('cold resume reconstructs running state from SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({
        'timer_start_ms': DateTime.now()
            .subtract(const Duration(minutes: 30))
            .millisecondsSinceEpoch,
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      final state = container.read(timerProvider);
      expect(state, isA<TimerRunning>());
      final elapsed = container.read(timerProvider.notifier).elapsed;
      expect(elapsed.inMinutes, closeTo(30, 1));
    });
  });

  group('TimerNotifier authoritative store & native transitions', () {
    test(
        'duplicate native stopped event for the same revision saves exactly '
        'one session', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => db),
      ]);
      addTearDown(container.dispose);

      final notifier = container.read(timerProvider.notifier);
      await notifier.start();

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final stoppedJson = ActiveTimerRecord(
        status: ActiveTimerStatus.stopped,
        profileId: kEveryoneProfileId,
        startedAtMs: nowMs - 900000,
        pausedAtMs: null,
        stoppedAtMs: nowMs,
        accumulatedSecs: 900,
        revision: 2,
      ).toJsonString();

      await Future.wait([
        notifier.onNativeStateEvent(stoppedJson),
        notifier.onNativeStateEvent(stoppedJson),
      ]);

      final rows = await db.select(db.sessions).get();
      expect(rows, hasLength(1),
          reason: 'duplicate delivery of the same stop revision must not double-save');
      expect(rows.single.durationSecs, 900);
      expect(rows.single.endTime, nowMs);
    });

    test(
        'lockscreen stop persisted hours ago logs exact pre-stop duration on '
        'cold reopen (never post-stop hours)', () async {
      final sixHoursAgo = DateTime.now()
          .subtract(const Duration(hours: 6))
          .millisecondsSinceEpoch;
      final stoppedAt = sixHoursAgo + const Duration(minutes: 45).inMilliseconds;
      final stoppedRecord = ActiveTimerRecord(
        status: ActiveTimerStatus.stopped,
        profileId: 'default',
        startedAtMs: sixHoursAgo,
        pausedAtMs: null,
        stoppedAtMs: stoppedAt,
        accumulatedSecs: 45 * 60,
        revision: 4,
      );
      SharedPreferences.setMockInitialValues({
        ActiveTimerStore.stateKey: stoppedRecord.toJsonString(),
      });
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => db),
      ]);
      addTearDown(container.dispose);

      container.read(timerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 200));

      final rows = await db.select(db.sessions).get();
      expect(rows, hasLength(1));
      expect(rows.single.startTime, sixHoursAgo);
      expect(rows.single.endTime, stoppedAt);
      expect(rows.single.durationSecs, 45 * 60);
      expect(ActiveTimerStore(prefs).read().status, ActiveTimerStatus.idle);
    });

    test('native pause and resume events adopt exact canonical native timestamps',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => db),
      ]);
      addTearDown(container.dispose);

      final notifier = container.read(timerProvider.notifier);
      await notifier.start();

      final nativePause = ActiveTimerRecord(
        status: ActiveTimerStatus.paused,
        profileId: kEveryoneProfileId,
        startedAtMs: 1700000000000,
        pausedAtMs: 1700000420000,
        stoppedAtMs: null,
        accumulatedSecs: 420,
        revision: 2,
      );
      await notifier.onNativeStateEvent(nativePause.toJsonString());
      final paused = container.read(timerProvider) as TimerPaused;
      expect(paused.accumulated.inSeconds, 420);

      final nativeResume = ActiveTimerRecord(
        status: ActiveTimerStatus.running,
        profileId: kEveryoneProfileId,
        startedAtMs: 1700001000000,
        pausedAtMs: null,
        stoppedAtMs: null,
        accumulatedSecs: 420,
        revision: 3,
      );
      await notifier.onNativeStateEvent(nativeResume.toJsonString());
      final running = container.read(timerProvider) as TimerRunning;
      expect(running.startTime.millisecondsSinceEpoch, 1700001000000);
      expect(running.accumulated.inSeconds, 420);
    });

    test('a second start/stop cycle persists a new session cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => db),
      ]);
      addTearDown(container.dispose);

      final notifier = container.read(timerProvider.notifier);
      await notifier.start();
      final first = (await notifier.stopAndSave())
          .getOrElse((f) => fail('save failed: $f'));
      await notifier.start();
      final second = (await notifier.stopAndSave())
          .getOrElse((f) => fail('save failed: $f'));

      expect(second.id, isNot(first.id));
      final rows = await db.select(db.sessions).get();
      expect(rows, hasLength(2));
    });
  });

  // Lockscreen pause flow hardening — Item 5 of the 2026-04-09 plan.
  // The native foreground service writes Dart's timer state directly to
  // SharedPreferences when the user taps Pause / Resume / Stop on the
  // notification, so cold-start reconstruction must honor those writes.
  group('TimerNotifier cold-start Paused reconciliation', () {
    test(
        'cold start with paused state (startKey=null, accKey>0) '
        'reconstructs as TimerPaused', () async {
      // Service-side pause flow: startKey removed, accKey set to the snapshot
      // at the moment the notification action fired.
      SharedPreferences.setMockInitialValues({
        'timer_paused_accumulated_secs': 150,
        'timer_profile_id': 'default',
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      final state = container.read(timerProvider);
      expect(state, isA<TimerPaused>(),
          reason: 'a paused snapshot in prefs must survive cold start — '
              'otherwise the user loses the state they saw on the lockscreen');
      final paused = state as TimerPaused;
      expect(paused.accumulated.inSeconds, 150);
      expect(paused.profileId, 'default');
    });

    test(
        'cold start with no state (both keys unset) reconstructs as Idle',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      expect(container.read(timerProvider), isA<TimerIdle>());
    });

    test(
        'cold start with accKey=0 (never-started) reconstructs as Idle, '
        'not Paused', () async {
      // Defensive: a zero accKey should not be interpreted as a paused state.
      SharedPreferences.setMockInitialValues({
        'timer_paused_accumulated_secs': 0,
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      expect(container.read(timerProvider), isA<TimerIdle>());
    });

    test(
        'cold start with both startKey set AND accKey set reconstructs '
        'as Running (startKey wins)', () async {
      // Dart's resume() writes startKey=now while keeping accKey as the
      // base. This must reconstruct as Running with accumulated from accKey.
      final thirtyMinAgo = DateTime.now()
          .subtract(const Duration(minutes: 5))
          .millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'timer_start_ms': thirtyMinAgo,
        'timer_paused_accumulated_secs': 600, // 10 min prior pause
        'timer_profile_id': 'default',
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appDatabaseProvider.overrideWith((_) => AppDatabase(NativeDatabase.memory())),
      ]);
      addTearDown(container.dispose);

      final state = container.read(timerProvider);
      expect(state, isA<TimerRunning>());
      // 5 min running + 10 min prior pause = ~15 min elapsed
      final elapsed = container.read(timerProvider.notifier).elapsed;
      expect(elapsed.inMinutes, closeTo(15, 1));
    });
  });
}
