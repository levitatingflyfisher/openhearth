// lib/features/timer/presentation/timer_notifier.dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fpdart/fpdart.dart';
import 'package:home_widget/home_widget.dart';
import 'package:intl/intl.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:sundial/core/error/failures.dart';
import 'package:sundial/core/providers/core_providers.dart';
import 'package:sundial/core/storage/app_database.dart';
import 'package:sundial/features/sessions/domain/session_invariants.dart';
import 'package:sundial/features/sessions/domain/session_scope.dart';
import 'package:sundial/features/timer/data/active_timer_store.dart';
import 'package:sundial/features/timer/data/timer_notification_service.dart';
import 'package:sundial/features/timer/domain/timer_state.dart';
import 'package:sundial/shared/extensions/duration_ext.dart';
import 'package:uuid/uuid.dart';

part 'timer_notifier.g.dart';

// keepAlive: the timer belongs to the app, not to whichever screen shows it.
// Auto-dispose dropped an unsaved draft (held only in memory) the moment the
// Timer tab was left.
@Riverpod(keepAlive: true)
class TimerNotifier extends _$TimerNotifier {
  Timer? _ticker;
  int _tickCount = 0;
  int _lastConsumedStopRevision = -1;

  /// An unsaved draft (TimerStopped), as Session JSON, so a restart offers
  /// it back instead of losing it. Written when a draft is built or an
  /// Undo restores one; removed when it is saved or discarded.
  static const _draftKey = 'timer_unsaved_draft';
  static final _dayFmt = DateFormat('yyyy-MM-dd');

  ActiveTimerStore get _store =>
      ActiveTimerStore(ref.read(sharedPreferencesProvider));

  int get _durationMs {
    final prefs = ref.read(userPrefsProvider).value;
    return (prefs?.autoStopThresholdHours ?? 2) * 3600 * 1000;
  }

  @override
  TimerState build() {
    ref.onDispose(() => _ticker?.cancel());
    return _reconstructFromStore();
  }

  TimerState _reconstructFromStore() {
    final prefs = ref.read(sharedPreferencesProvider);
    final draft = _readDraft(prefs.getString(_draftKey));
    if (draft != null) return TimerStopped(session: draft);

    final record = _store.read();
    switch (record.status) {
      case ActiveTimerStatus.idle:
        return const TimerIdle();
      case ActiveTimerStatus.paused:
        if (record.accumulatedSecs <= 0) return const TimerIdle();
        unawaited(showTimerPaused(
          record.profileId,
          Duration(seconds: record.accumulatedSecs),
          durationMs: _durationMs,
        ));
        return TimerPaused(
          accumulated: Duration(seconds: record.accumulatedSecs),
          profileId: record.profileId,
        );
      case ActiveTimerStatus.running:
        final startedAtMs = record.startedAtMs;
        if (startedAtMs == null) return const TimerIdle();
        final startTime = DateTime.fromMillisecondsSinceEpoch(startedAtMs);
        final acc = Duration(seconds: record.accumulatedSecs);
        _startTicker();
        unawaited(showTimerRunning(
          profileId: record.profileId,
          startTime: startTime,
          accumulated: acc,
          durationMs: _durationMs,
        ));
        return TimerRunning(
          startTime: startTime,
          accumulated: acc,
          profileId: record.profileId,
        );
      case ActiveTimerStatus.stopped:
        // Lockscreen Stop ran while Flutter was dead. Convert using the exact
        // persisted stoppedAtMs and accumulatedSecs rather than DateTime.now().
        Future.microtask(() => _consumeStoppedRecord(record));
        return const TimerIdle();
    }
  }

  /// Reloads SharedPreferences once (e.g. on AppLifecycleListener.onResume)
  /// and reconciles Dart state with the authoritative [ActiveTimerStore].
  Future<void> reconcileFromStore() async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.reload();
    final record = _store.read();
    await _applyAuthoritativeRecord(record);
  }

  /// Handles a pushed canonical [ActiveTimerRecord] JSON event emitted by
  /// Android's `TimerForegroundService` via `TimerChannelBridge`.
  Future<void> onNativeStateEvent(String rawJson) async {
    final record = ActiveTimerRecord.tryParse(rawJson);
    if (record == null) return;
    await _applyAuthoritativeRecord(record);
  }

  Future<void> _applyAuthoritativeRecord(ActiveTimerRecord record) async {
    switch (record.status) {
      case ActiveTimerStatus.running:
        final startedAtMs = record.startedAtMs;
        if (startedAtMs == null) return;
        state = TimerRunning(
          startTime: DateTime.fromMillisecondsSinceEpoch(startedAtMs),
          accumulated: Duration(seconds: record.accumulatedSecs),
          profileId: record.profileId,
        );
        _startTicker();
      case ActiveTimerStatus.paused:
        _ticker?.cancel();
        state = TimerPaused(
          accumulated: Duration(seconds: record.accumulatedSecs),
          profileId: record.profileId,
        );
      case ActiveTimerStatus.stopped:
        await _consumeStoppedRecord(record);
      case ActiveTimerStatus.idle:
        // Preserve any active unsaved draft waiting in TimerStopped.
        if (state is TimerRunning || state is TimerPaused) {
          _ticker?.cancel();
          state = const TimerIdle();
        }
    }
  }

  Future<Either<StorageFailure, Session>?> _consumeStoppedRecord(
    ActiveTimerRecord record,
  ) async {
    if (record.revision <= _lastConsumedStopRevision && record.revision > 0) {
      return null;
    }
    _lastConsumedStopRevision = record.revision;
    _ticker?.cancel();
    state = const TimerIdle();

    // Clear the authoritative active record before writing to SQLite so a
    // subsequent resume/event never re-consumes the same stopped run.
    await _store.clear(revision: record.revision + 1);

    final stoppedAtMs =
        record.stoppedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    final durationSecs = clampSessionDurationSecs(record.accumulatedSecs);
    final startAtMs =
        record.startedAtMs ?? (stoppedAtMs - durationSecs * 1000);
    final startDate = DateTime.fromMillisecondsSinceEpoch(startAtMs);

    final session = _buildSession(
      profileId: record.profileId,
      startTimeMs: startAtMs,
      endTimeMs: stoppedAtMs,
      durationSecs: durationSecs,
      dateDay: _dayFmt.format(startDate),
      nowMs: stoppedAtMs,
    );
    return _persistCompletedSession(session, dismissNotification: false);
  }

  /// UI-only 1-second ticker while running (no SharedPreferences polling).
  void _startTicker() {
    _ticker?.cancel();
    _tickCount = 0;
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      final current = state;
      if (current is! TimerRunning) {
        _ticker?.cancel();
        return;
      }
      state = TimerRunning(
        startTime: current.startTime,
        accumulated: current.accumulated,
        profileId: current.profileId,
      );
      _tickCount++;
      if (_tickCount % 60 == 0) {
        unawaited(_updateHomeWidget());
      }
    });
  }

  Future<void> start() async {
    if (state is! TimerIdle) return;
    final profileId = ref.read(activeProfileIdProvider);
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final currentRev = _store.read().revision;
    await _store.write(ActiveTimerRecord(
      status: ActiveTimerStatus.running,
      profileId: profileId,
      startedAtMs: nowMs,
      pausedAtMs: null,
      stoppedAtMs: null,
      accumulatedSecs: 0,
      revision: currentRev + 1,
    ));
    state = TimerRunning(
      startTime: now,
      accumulated: Duration.zero,
      profileId: profileId,
    );
    _startTicker();
    unawaited(showTimerRunning(
      profileId: profileId,
      startTime: now,
      durationMs: _durationMs,
    ));
    unawaited(_updateHomeWidget());
  }

  Future<void> pause() async {
    final current = state;
    if (current is! TimerRunning) return;
    _ticker?.cancel();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final elapsed = _computeElapsed(current, nowMs: nowMs);
    final currentRev = _store.read().revision;
    await _store.write(ActiveTimerRecord(
      status: ActiveTimerStatus.paused,
      profileId: current.profileId,
      startedAtMs: current.startTime.millisecondsSinceEpoch,
      pausedAtMs: nowMs,
      stoppedAtMs: null,
      accumulatedSecs: elapsed.inSeconds,
      revision: currentRev + 1,
    ));
    state = TimerPaused(accumulated: elapsed, profileId: current.profileId);
    unawaited(
        showTimerPaused(current.profileId, elapsed, durationMs: _durationMs));
  }

  Future<void> resume() async {
    final current = state;
    if (current is! TimerPaused) return;
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final currentRev = _store.read().revision;
    await _store.write(ActiveTimerRecord(
      status: ActiveTimerStatus.running,
      profileId: current.profileId,
      startedAtMs: nowMs,
      pausedAtMs: null,
      stoppedAtMs: null,
      accumulatedSecs: current.accumulated.inSeconds,
      revision: currentRev + 1,
    ));
    state = TimerRunning(
      startTime: now,
      accumulated: current.accumulated,
      profileId: current.profileId,
    );
    _startTicker();
    unawaited(showTimerRunning(
      profileId: current.profileId,
      startTime: now,
      accumulated: current.accumulated,
      durationMs: _durationMs,
    ));
  }

  Future<Session> buildDraftSession() async {
    final current = state;
    if (current is! TimerRunning && current is! TimerPaused) {
      throw StateError('Cannot build draft session in state: $current');
    }

    _ticker?.cancel();
    await _store.clear();

    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final Duration elapsed;
    final DateTime startTime;
    final String profileId;

    if (current is TimerRunning) {
      elapsed = _computeElapsed(current, nowMs: nowMs);
      startTime = current.startTime;
      profileId = current.profileId;
    } else {
      final paused = current as TimerPaused;
      elapsed = paused.accumulated;
      startTime = now.subtract(elapsed);
      profileId = paused.profileId;
    }

    final session = _buildSession(
      profileId: profileId,
      startTimeMs: startTime.millisecondsSinceEpoch,
      endTimeMs: nowMs,
      durationSecs: clampSessionDurationSecs(elapsed.inSeconds),
      dateDay: _dayFmt.format(startTime),
      nowMs: nowMs,
    );

    await _persistDraft(session);
    state = TimerStopped(session: session);
    return session;
  }

  Future<Either<StorageFailure, Unit>> confirmSession(Session session) async {
    final repo = ref.read(sessionsRepositoryProvider);
    final result = await repo.saveSession(session);
    if (result.isLeft()) return result;

    final newBadges =
        await ref.read(badgesRepositoryProvider).checkAndAwardMilestones();
    if (newBadges.isNotEmpty) {
      ref.read(newlyEarnedBadgesProvider.notifier).show(newBadges);
    }
    final notifProfileId = session.profileId ?? kEveryoneProfileId;
    await _persistDraft(null);
    state = const TimerIdle();
    unawaited(_updateHomeWidget());
    unawaited(dismissTimerNotification(notifProfileId));
    return result;
  }

  Future<void> autoStopAndSave() async {
    final current = state;
    if (current is! TimerRunning && current is! TimerPaused) return;
    final draft = await buildDraftSession();
    await confirmSession(draft);
  }

  /// Ends the active timer and saves the session. On storage failure, keeps
  /// the session as an unsaved draft (`TimerStopped`) so the user can retry,
  /// edit, or discard it.
  Future<Either<StorageFailure, Session>> stopAndSave() async {
    final current = state;
    if (current is! TimerRunning && current is! TimerPaused) {
      throw StateError('Cannot stop in state: $current');
    }

    _ticker?.cancel();
    state = const TimerIdle();
    await _store.clear();

    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final Duration elapsed;
    final DateTime startTime;
    final String profileId;

    if (current is TimerRunning) {
      elapsed = _computeElapsed(current, nowMs: nowMs);
      startTime = current.startTime;
      profileId = current.profileId;
    } else {
      final paused = current as TimerPaused;
      elapsed = paused.accumulated;
      startTime = now.subtract(elapsed);
      profileId = paused.profileId;
    }

    final session = _buildSession(
      profileId: profileId,
      startTimeMs: startTime.millisecondsSinceEpoch,
      endTimeMs: nowMs,
      durationSecs: clampSessionDurationSecs(elapsed.inSeconds),
      dateDay: _dayFmt.format(startTime),
      nowMs: nowMs,
    );
    return _persistCompletedSession(
      session,
      dismissNotification: true,
      notifProfileId: profileId,
    );
  }

  Future<Either<StorageFailure, Session>> _persistCompletedSession(
    Session session, {
    required bool dismissNotification,
    String? notifProfileId,
  }) async {
    final repo = ref.read(sessionsRepositoryProvider);
    final saved = await repo.saveSession(session);
    final targetProfile = notifProfileId ?? session.profileId ?? 'default';

    if (saved.isLeft()) {
      await _persistDraft(session);
      if (state is TimerIdle) state = TimerStopped(session: session);
      if (dismissNotification) {
        unawaited(dismissTimerNotification(targetProfile));
      }
      return saved.map((_) => session);
    }

    final newBadges =
        await ref.read(badgesRepositoryProvider).checkAndAwardMilestones();
    if (newBadges.isNotEmpty) {
      ref.read(newlyEarnedBadgesProvider.notifier).show(newBadges);
    }
    unawaited(_updateHomeWidget());
    if (dismissNotification) {
      unawaited(dismissTimerNotification(targetProfile));
    }
    return Right(session);
  }

  Session _buildSession({
    required String profileId,
    required int startTimeMs,
    required int endTimeMs,
    required int durationSecs,
    required String dateDay,
    required int nowMs,
  }) {
    final isHousehold = profileId == kEveryoneProfileId;
    return Session(
      id: const Uuid().v4(),
      startTime: startTimeMs,
      endTime: endTimeMs,
      durationSecs: durationSecs,
      notes: null,
      dateDay: dateDay,
      profileId: isHousehold ? null : profileId,
      scope: isHousehold ? SessionScope.household : SessionScope.profile,
      locationLabel: null,
      lat: null,
      lng: null,
      createdAt: nowMs,
      updatedAt: nowMs,
    );
  }

  Future<void> refreshWidget(String dateDay) => _updateHomeWidget();

  Future<void> _updateHomeWidget() async {
    try {
      final today = _dayFmt.format(DateTime.now());
      var secs = await ref
          .read(sessionsRepositoryProvider)
          .watchSecondsForDay(today)
          .first;
      if (state is TimerRunning) {
        secs += elapsed.inSeconds;
      } else if (state case TimerPaused(:final accumulated)) {
        secs += accumulated.inSeconds;
      }
      await HomeWidget.saveWidgetData<String>(
          'today_hours', Duration(seconds: secs).toHoursLabel());
      await HomeWidget.updateWidget(
        androidName: 'SundialWidgetProvider',
        qualifiedAndroidName: 'com.openhearth.sundial.SundialWidgetProvider',
      );
    } catch (e) {
      debugPrint('[Widget] update failed: $e');
    }
  }

  void discard() {
    final profileId = switch (state) {
      TimerRunning(:final profileId) => profileId,
      TimerPaused(:final profileId) => profileId,
      TimerStopped(:final session) => session.profileId ?? kEveryoneProfileId,
      _ => 'default',
    };
    _ticker?.cancel();
    unawaited(_store.clear());
    unawaited(_persistDraft(null));
    state = const TimerIdle();
    unawaited(dismissTimerNotification(profileId));
  }

  /// Ends the timer and saves nothing, for a destructive backup restore.
  Future<void> forget() async {
    _ticker?.cancel();
    final profileId = switch (state) {
      TimerRunning(:final profileId) => profileId,
      TimerPaused(:final profileId) => profileId,
      TimerStopped(:final session) => session.profileId ?? kEveryoneProfileId,
      TimerIdle() => null,
    };
    state = const TimerIdle();
    await _store.clear();
    await _persistDraft(null);
    if (profileId != null) await dismissTimerNotification(profileId);
  }

  void restoreDiscarded(Session session) {
    if (state is! TimerIdle) return;
    unawaited(_persistDraft(session));
    state = TimerStopped(session: session);
  }

  Session? _readDraft(String? json) {
    if (json == null) return null;
    try {
      final map = Map<String, dynamic>.from(jsonDecode(json) as Map);
      // Upgrade pre-v4 drafts that lacked an explicit `scope` field.
      if (!map.containsKey('scope')) {
        final rawProfile = map['profileId'] as String?;
        if (rawProfile == null || rawProfile == kEveryoneProfileId) {
          map['profileId'] = null;
          map['scope'] = SessionScope.household;
        } else {
          map['scope'] = SessionScope.profile;
        }
      }
      return Session.fromJson(map);
    } catch (e) {
      debugPrint('[Timer] unreadable saved draft dropped: $e');
      return null;
    }
  }

  Future<void> _persistDraft(Session? session) {
    final prefs = ref.read(sharedPreferencesProvider);
    return session == null
        ? prefs.remove(_draftKey)
        : prefs.setString(_draftKey, jsonEncode(session.toJson()));
  }

  Duration get elapsed => switch (state) {
        TimerRunning(:final startTime, :final accumulated, profileId: _) =>
          _computeElapsed(TimerRunning(
            startTime: startTime,
            accumulated: accumulated,
          )),
        TimerPaused(:final accumulated, profileId: _) => accumulated,
        _ => Duration.zero,
      };

  Duration _computeElapsed(TimerRunning r, {int? nowMs}) {
    final endMs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final segSecs = (endMs - r.startTime.millisecondsSinceEpoch) ~/ 1000;
    final total = (segSecs > 0 ? segSecs : 0) + r.accumulated.inSeconds;
    return Duration(seconds: total);
  }
}
