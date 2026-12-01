// Write-side habit transitions shared by the Detail, Queue, Home, and Progress
// screens. Each persists a HabitState change; Drift `.watch()` streams update
// every read model automatically without manual invalidation. Advisory only:
// no gate is enforced here; screens decide when to call. A transition changes
// only the fields it owns and carries every other persisted field forward
// untouched (the row upsert overwrites all columns, so an omitted field would
// silently reset to its default).
//
// Every transition returns the row it replaced (null when the habit had
// none), so a screen can offer Undo through [restoreHabitState].
//
// The work runs on [HabitActions], which lives as long as the app, not on the
// calling widget's WidgetRef. A transition often removes the widget that
// asked for it (graduation takes the card off Today, a new moment takes the
// nudge away), and an Undo is tapped long after; a disposed widget's ref
// throws. The top-level functions only look the service up, synchronously.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bulwark/features/adoption/domain/enums.dart';
import 'package:bulwark/features/adoption/domain/habit_state.dart';
import 'package:bulwark/features/adoption/presentation/providers.dart';
import 'package:bulwark/features/library/domain/enums.dart' show Anchor;
import 'package:bulwark/features/notifications/notification_providers.dart';

/// The app-lived habit write service. Not autoDispose, so its [Ref] stays
/// valid for as long as the app runs.
final habitActionsProvider = Provider<HabitActions>(HabitActions.new);

/// Activates [interventionId] now: status -> active, `activatedAt` = now, and
/// it leaves the queue (`queuePosition` cleared). Every other field
/// (`triggerAnchorOverride`, `forgotNudgeAckAt`, `graduatedAt`, `createdAt`)
/// is carried forward from the existing row.
Future<HabitState?> activateHabit(WidgetRef ref, String interventionId) =>
    ref.read(habitActionsProvider).activate(interventionId);

/// Appends [interventionId] to the end of the queue. Re-queuing an
/// already-queued item rewrites it at a fresh tail position. Carries the
/// existing per-habit fields forward untouched.
Future<HabitState?> queueHabit(WidgetRef ref, String interventionId) =>
    ref.read(habitActionsProvider).queue(interventionId);

/// Graduates [interventionId]: status -> graduated, `graduatedAt` = now. Never
/// automatic: a screen calls this only after the user confirms. Every other
/// field (`activatedAt`, `triggerAnchorOverride`, `forgotNudgeAckAt`,
/// `createdAt`) is preserved.
Future<HabitState?> graduateHabit(WidgetRef ref, String interventionId) =>
    ref.read(habitActionsProvider).graduate(interventionId);

/// Sets [interventionId] aside: status -> paused. It leaves Today and the
/// check-in, keeps every field (activation date, anchor override, nudge ack),
/// and is one Activate away from active again. Nothing about it is deleted.
Future<HabitState?> setAsideHabit(WidgetRef ref, String interventionId) =>
    ref.read(habitActionsProvider).setAside(interventionId);

/// Hangs [interventionId] off a different moment ([anchor]; null restores
/// the content's own). Status and every other field are kept. Answers given
/// before now no longer count toward the "keeps forgetting" offer, and the
/// day's reminders are re-planned for the new moment.
Future<HabitState?> setTriggerAnchor(
        WidgetRef ref, String interventionId, Anchor? anchor) =>
    ref.read(habitActionsProvider).setTriggerAnchor(interventionId, anchor);

/// Waves off the "keeps forgetting" offer for [interventionId]: only forgets
/// after today can bring it back.
Future<void> ackForgotNudge(WidgetRef ref, String interventionId) =>
    ref.read(habitActionsProvider).ackForgotNudge(interventionId);

/// Undo for any transition above: writes [prior] back exactly, or removes
/// the row when the habit had none before. For an Undo bar, capture
/// `ref.read(habitActionsProvider)` when the change is made and call its
/// [HabitActions.restore] from the bar, so no widget's ref is needed later.
Future<void> restoreHabitState(
        WidgetRef ref, String interventionId, HabitState? prior) =>
    ref.read(habitActionsProvider).restore(interventionId, prior);

class HabitActions {
  HabitActions(this._ref);
  final Ref _ref;

  Future<HabitState?> activate(String interventionId) async {
    final repo = _ref.read(habitStateRepositoryProvider);
    final existing = await repo.byInterventionId(interventionId);
    final now = _ref.read(nowClockProvider)();
    await repo.upsert(HabitState(
      interventionId: interventionId,
      status: HabitStatus.active,
      activatedAt: now,
      queuePosition: null,
      graduatedAt: existing?.graduatedAt,
      triggerAnchorOverride: existing?.triggerAnchorOverride,
      forgotNudgeAckAt: existing?.forgotNudgeAckAt,
      createdAt: existing?.createdAt ?? now,
    ));
    await _replanReminders();
    return existing;
  }

  Future<HabitState?> queue(String interventionId) async {
    final repo = _ref.read(habitStateRepositoryProvider);
    final existing = await repo.byInterventionId(interventionId);
    final queued = await repo.byStatus(HabitStatus.queued);
    final maxPos = queued.fold<int>(-1,
        (m, s) => (s.queuePosition ?? -1) > m ? (s.queuePosition ?? -1) : m);
    final now = _ref.read(nowClockProvider)();
    await repo.upsert(HabitState(
      interventionId: interventionId,
      status: HabitStatus.queued,
      queuePosition: maxPos + 1,
      activatedAt: existing?.activatedAt,
      graduatedAt: existing?.graduatedAt,
      triggerAnchorOverride: existing?.triggerAnchorOverride,
      forgotNudgeAckAt: existing?.forgotNudgeAckAt,
      createdAt: existing?.createdAt ?? now,
    ));
    await _replanReminders();
    return existing;
  }

  Future<HabitState?> graduate(String interventionId) async {
    final repo = _ref.read(habitStateRepositoryProvider);
    final existing = await repo.byInterventionId(interventionId);
    final now = _ref.read(nowClockProvider)();
    await repo.upsert(HabitState(
      interventionId: interventionId,
      status: HabitStatus.graduated,
      graduatedAt: now,
      activatedAt: existing?.activatedAt,
      queuePosition: null,
      triggerAnchorOverride: existing?.triggerAnchorOverride,
      forgotNudgeAckAt: existing?.forgotNudgeAckAt,
      createdAt: existing?.createdAt ?? now,
    ));
    await _replanReminders();
    return existing;
  }

  Future<HabitState?> setAside(String interventionId) async {
    final repo = _ref.read(habitStateRepositoryProvider);
    final existing = await repo.byInterventionId(interventionId);
    if (existing == null) return null;
    await repo.upsert(HabitState(
      interventionId: interventionId,
      status: HabitStatus.paused,
      activatedAt: existing.activatedAt,
      queuePosition: null,
      graduatedAt: existing.graduatedAt,
      triggerAnchorOverride: existing.triggerAnchorOverride,
      forgotNudgeAckAt: existing.forgotNudgeAckAt,
      createdAt: existing.createdAt,
    ));
    await _replanReminders();
    return existing;
  }

  Future<HabitState?> setTriggerAnchor(
      String interventionId, Anchor? anchor) async {
    final repo = _ref.read(habitStateRepositoryProvider);
    final existing = await repo.byInterventionId(interventionId);
    if (existing == null) return null;
    final now = _ref.read(nowClockProvider)();
    await repo.upsert(HabitState(
      interventionId: interventionId,
      status: existing.status,
      queuePosition: existing.queuePosition,
      activatedAt: existing.activatedAt,
      graduatedAt: existing.graduatedAt,
      triggerAnchorOverride: anchor?.name,
      forgotNudgeAckAt: now,
      createdAt: existing.createdAt,
    ));
    await _replanReminders();
    return existing;
  }

  Future<void> ackForgotNudge(String interventionId) async {
    await _ref
        .read(habitStateRepositoryProvider)
        .setForgotNudgeAckAt(interventionId, _ref.read(nowClockProvider)());
  }

  Future<void> restore(String interventionId, HabitState? prior) async {
    final repo = _ref.read(habitStateRepositoryProvider);
    if (prior == null) {
      await repo.delete(interventionId);
    } else {
      await repo.upsert(prior);
    }
    await _replanReminders();
  }

  /// Re-plans the day's reminders: only active habits get one, so every
  /// transition changes the plan (a set-aside or graduated habit stops
  /// reminding; an activated one starts).
  Future<void> _replanReminders() => rescheduleNotificationsFrom(_ref.read);
}
