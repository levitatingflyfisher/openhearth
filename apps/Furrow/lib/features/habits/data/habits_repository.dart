// lib/features/habits/data/habits_repository.dart
import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/data/habits_dao.dart';
import 'package:furrow/features/habits/data/habit_marks_dao.dart';
import 'package:furrow/features/habits/domain/habit_entry.dart';
import 'package:furrow/features/habits/domain/habit_enums.dart';
import 'package:furrow/features/habits/domain/franklin_virtues.dart';

/// CRUD for habits + per-cadence marking logic.
/// Binary/count persist one row per `(habitId, dateDay)` in [DailyMarks];
/// duration appends session rows to [DurationSessions].
class HabitsRepository {
  HabitsRepository(this._habits, this._marks);
  final HabitsDao _habits;
  final HabitMarksDao _marks;
  static const _uuid = Uuid();

  // Habits

  Stream<List<Habit>> watchActive() => _habits.watchActive();
  Stream<List<Habit>> watchArchived() => _habits.watchArchived();
  Stream<List<Habit>> watchAll() => _habits.watchAll();
  Stream<List<Habit>> watchRemoved() => _habits.watchRemoved();
  Future<List<Habit>> activeHabitsOnce() => _habits.getActive();
  Future<List<HabitEntry>> allMarksOnce() => _marks.getAllEntries();
  Stream<Habit?> watchHabit(String id) => _habits.watchById(id);
  Future<Habit?> getHabit(String id) => _habits.getById(id);
  Future<void> reorder(List<String> ids) => _habits.reorder(ids);

  /// Sets an explicit lifecycle state (`active`, `waiting`, `resting`).
  Future<void> setLifecycleState(String id, HabitLifecycleState state) =>
      _habits.setLifecycleState(id, state);

  /// Rests or wakes a habit by hand. A Franklin virtue still waiting for its
  /// week leaves `waiting` here (`resting` or `active`): what the household
  /// chose stands, and the weekly rotation will never override it.
  Future<void> setArchived(String id, bool v) => _habits.setLifecycleState(
        id,
        v ? HabitLifecycleState.resting : HabitLifecycleState.active,
      );

  Future<String> createHabit({
    required String name,
    required Cadence cadence,
    int targetValue = 1,
    String? unit,
    ScheduleType scheduleType = ScheduleType.daily,
    int weekdayMask = kDailyMask,
    int? weeklyTarget,
    String? icon,
    int colorValue = 0xFFB07A2E,
    String? virtueKey,
    HabitLifecycleState lifecycleState = HabitLifecycleState.active,
  }) async {
    final now = clock.now().millisecondsSinceEpoch;
    final id = _uuid.v4();
    final order = await _habits.nextSortOrder();
    await _habits.upsert(HabitsCompanion.insert(
      id: id,
      name: name,
      cadence: cadence.name,
      scheduleType: Value(scheduleType.name),
      targetValue: Value(targetValue),
      unit: Value(unit),
      weekdayMask: Value(weekdayMask),
      weeklyTarget: Value(weeklyTarget),
      icon: Value(icon),
      colorValue: Value(colorValue),
      virtueKey: Value(virtueKey),
      lifecycleState: Value(lifecycleState.name),
      sortOrder: Value(order),
      createdAt: now,
      updatedAt: now,
    ));
    return id;
  }

  Future<void> updateHabit(
    Habit h, {
    String? name,
    int? targetValue,
    String? unit,
    ScheduleType? scheduleType,
    int? weekdayMask,
    int? weeklyTarget,
    String? icon,
    int? colorValue,
  }) async {
    await _habits.upsert(HabitsCompanion(
      id: Value(h.id),
      name: Value(name ?? h.name),
      cadence: Value(h.cadence),
      scheduleType: Value(scheduleType?.name ?? h.scheduleType),
      targetValue: Value(targetValue ?? h.targetValue),
      unit: Value(unit ?? h.unit),
      weekdayMask: Value(weekdayMask ?? h.weekdayMask),
      weeklyTarget: Value(weeklyTarget ?? h.weeklyTarget),
      icon: Value(icon ?? h.icon),
      colorValue: Value(colorValue ?? h.colorValue),
      virtueKey: Value(h.virtueKey),
      lifecycleState: Value(h.lifecycleState),
      deletedAt: Value(h.deletedAt),
      sortOrder: Value(h.sortOrder),
      createdAt: Value(h.createdAt),
      updatedAt: Value(clock.now().millisecondsSinceEpoch),
    ));
  }

  /// Removes a habit softly: it leaves every list but keeps its marks, and
  /// [restoreHabit] brings it back whole (the Undo bar, then Settings'
  /// Recently removed list).
  Future<void> removeHabit(String id) =>
      _habits.setDeletedAt(id, clock.now().millisecondsSinceEpoch);

  Future<void> restoreHabit(String id) => _habits.setDeletedAt(id, null);

  /// Deletes a habit and all its marks/sessions for good inside a single
  /// transaction: SQLite ON DELETE CASCADE removes daily marks and duration
  /// sessions, and ON DELETE SET NULL detaches any referencing badge.
  Future<void> deleteHabitForever(String id) {
    final db = _habits.attachedDatabase;
    return db.transaction(() async {
      await _habits.deleteById(id);
      // Notify Drift stream queries for tables modified by SQLite FK actions.
      db.markTablesUpdated({
        db.dailyMarks,
        db.durationSessions,
        db.habitBadges,
      });
    });
  }

  /// Seeds Franklin's thirteen virtues as binary/daily habits, idempotent on
  /// virtueKey across every habit the household has: an active, waiting, or
  /// resting virtue is left as it is, and a removed one is brought back rather
  /// than planted a second time. Returns what it did.
  ///
  /// Franklin worked one virtue a week: a newly planted [focusKey] (this
  /// week's virtue) starts `active`, and every other newly planted virtue
  /// starts `waiting` for its week. The weekly rotation wakes each in turn
  /// ([promoteFocusVirtue]).
  Future<SeedResult> seedFranklinVirtues({required String focusKey}) async {
    final existing = await _habits.getAllIncludingRemoved();
    final byKey = <String, Habit>{};
    for (final h in existing) {
      final k = h.virtueKey;
      if (k != null) byKey.putIfAbsent(k, () => h);
    }
    var order = await _habits.nextSortOrder();
    final now = clock.now().millisecondsSinceEpoch;
    var planted = 0, restored = 0, resting = 0, active = 0;
    var focusPlanted = false;
    for (final v in kFranklinVirtues) {
      final h = byKey[v.key];
      if (h == null) {
        final isFocus = v.key == focusKey;
        await _habits.upsert(HabitsCompanion.insert(
          id: _uuid.v4(),
          name: v.name,
          cadence: Cadence.binary.name,
          virtueKey: Value(v.key),
          lifecycleState: Value(
            isFocus
                ? HabitLifecycleState.active.name
                : HabitLifecycleState.waiting.name,
          ),
          sortOrder: Value(order++),
          createdAt: now,
          updatedAt: now,
        ));
        if (isFocus) focusPlanted = true;
        planted++;
      } else if (h.deletedAt != null) {
        await restoreHabit(h.id);
        restored++;
      } else if (h.isNotActive) {
        resting++;
      } else {
        active++;
      }
    }
    final focusName =
        kFranklinVirtues.where((v) => v.key == focusKey).firstOrNull?.name;
    return SeedResult(
      planted: planted,
      restored: restored,
      resting: resting,
      alreadyActive: active,
      waiting: planted - (focusPlanted ? 1 : 0),
      focusName: focusPlanted ? focusName : null,
    );
  }

  /// The weekly rotation: wakes [focusKey]'s virtue if its lifecycle state is
  /// `waiting`. Last week's virtue stays `active` (nothing earned is taken
  /// away). A virtue rested or woken by hand (`resting` / `active`), or
  /// removed, is left alone. Returns whether it woke one.
  Future<bool> promoteFocusVirtue(String focusKey) async {
    final rows = await _habits.getAllIncludingRemoved();
    final h = rows.where((h) => h.virtueKey == focusKey).firstOrNull;
    if (h == null || h.deletedAt != null || !h.isWaiting) return false;
    await _habits.setLifecycleState(h.id, HabitLifecycleState.active);
    return true;
  }

  // Marks and sessions

  Stream<List<HabitEntry>> watchMarksForDay(String dateDay) =>
      _marks.watchEntriesForDay(dateDay);
  Stream<List<HabitEntry>> watchMarksForHabit(String habitId) =>
      _marks.watchEntriesForHabit(habitId);
  Stream<List<HabitEntry>> watchAllMarks() => _marks.watchAllEntries();
  Stream<int> watchSecondsForHabitDay(String habitId, String dateDay) =>
      _marks.watchSecondsForHabitDay(habitId, dateDay);

  /// Binary: set done/undone for the day (upserted on composite PK `(habitId, dateDay)`).
  Future<void> setBinary(Habit h, String dateDay, bool done) async {
    await _marks.transaction(() async {
      final existing = await _marks.getDailyMark(h.id, dateDay);
      final now = clock.now().millisecondsSinceEpoch;
      await _marks.upsertDailyMark(DailyMarksCompanion.insert(
        habitId: h.id,
        dateDay: dateDay,
        value: Value(done ? 1 : 0),
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
      ));
    });
  }

  /// Count: change the day's running value by [delta], clamped to `[0, 2^30]`.
  /// Returns the new value. Completion is always derived via `value >= targetValue`.
  Future<int> adjustCount(Habit h, String dateDay, int delta) {
    return _marks.transaction(() async {
      final existing = await _marks.getDailyMark(h.id, dateDay);
      final now = clock.now().millisecondsSinceEpoch;
      final current = existing?.value ?? 0;
      final next = (current + delta).clamp(0, 1 << 30);
      await _marks.upsertDailyMark(DailyMarksCompanion.insert(
        habitId: h.id,
        dateDay: dateDay,
        value: Value(next),
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
      ));
      return next;
    });
  }

  /// Duration: append a logged session (many per day). Day completion is
  /// derived from the SUM of the day's sessions against `habit.targetValue`.
  Future<void> addDurationSession(
    Habit h,
    String dateDay, {
    required int startMillis,
    required int endMillis,
    required int durationSecs,
    String? notes,
  }) async {
    final now = clock.now().millisecondsSinceEpoch;
    await _marks.insertSession(DurationSessionsCompanion.insert(
      id: _uuid.v4(),
      habitId: h.id,
      dateDay: dateDay,
      startTime: Value(startMillis),
      endTime: Value(endMillis),
      durationSecs: durationSecs,
      notes: Value(notes),
      createdAt: now,
      updatedAt: now,
    ));
  }

  /// Deletes a single entry (a daily mark or a duration session).
  Future<void> deleteEntry(HabitEntry entry) => switch (entry) {
        DailyMarkEntry(:final mark) =>
          _marks.deleteDailyMark(mark.habitId, mark.dateDay),
        DurationSessionEntry(:final session) =>
          _marks.deleteSessionById(session.id),
      };

  /// Puts deleted entries back (the detail screen's Undo). A daily mark whose
  /// day has been re-marked since is skipped rather than overwritten; duration
  /// sessions always go back.
  Future<void> restoreMarks(Habit h, List<HabitEntry> entries) =>
      _marks.transaction(() async {
        for (final entry in entries) {
          switch (entry) {
            case DailyMarkEntry(:final mark):
              if (await _marks.getDailyMark(mark.habitId, mark.dateDay) ==
                  null) {
                await _marks.insertDailyMarkRow(mark);
              }
            case DurationSessionEntry(:final session):
              await _marks.insertSessionRow(session);
          }
        }
      });

  /// Clear a habit's whole history, keeping the habit.
  Future<void> clearMarks(String habitId) => _marks.transaction(() async {
        await _marks.deleteDailyForHabit(habitId);
        await _marks.deleteSessionsForHabit(habitId);
      });
}
