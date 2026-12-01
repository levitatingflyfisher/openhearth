// lib/features/habits/domain/habit_logic.dart
//
// Pure functions over Habit + its entries. No DB, no widgets, easy to unit test.
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/domain/habit_entry.dart';
import 'package:furrow/features/habits/domain/habit_enums.dart';
import 'package:furrow/shared/extensions/datetime_ext.dart';

/// Effective weekly target (in completed days per Mon..Sun week) for a
/// `weeklyCount` habit. Defaults to 1 if unset or non-positive.
int effectiveWeeklyTarget(Habit h) {
  final target = h.weeklyTarget ?? 1;
  return target < 1 ? 1 : target;
}

/// Whether a habit is expected on [day] given its schedule.
/// For `weeklyCount`, any day of the week is eligible for logging progress
/// toward the week's target; week-grained streaks and progress are handled
/// separately by [weekProgress], [isWeekMet], [currentStreak], and [bestStreak].
bool isScheduledOn(Habit h, DateTime day) {
  switch (ScheduleType.fromName(h.scheduleType)) {
    case ScheduleType.daily:
    case ScheduleType.weeklyCount:
      return true;
    case ScheduleType.specificDays:
      return h.weekdayMask.includesWeekday(day.weekday);
  }
}

/// The day's accumulated value for a habit from that day's entries.
/// Binary/count: the single [DailyMarkEntry]'s value; duration: SUM of
/// [DurationSessionEntry] seconds.
int dayValue(Habit h, Iterable<HabitEntry> dayEntries) {
  final cadence = Cadence.fromName(h.cadence);
  final mine = dayEntries.where((e) => e.habitId == h.id);
  if (cadence == Cadence.duration) {
    return mine
        .whereType<DurationSessionEntry>()
        .fold(0, (sum, e) => sum + e.session.durationSecs);
  }
  final daily = mine.whereType<DailyMarkEntry>();
  return daily.isEmpty ? 0 : daily.first.mark.value;
}

/// Whether [value] meets the habit's target (binary target is 1).
bool isMet(Habit h, int value) => value >= h.targetValue;

/// How far [day] has progressed toward the habit's daily target, in `[0, 1]`.
/// This drives the cell's partial fill, so a single tap (a +1 count, a logged
/// minute) is acknowledged immediately instead of staying blank until the
/// whole target lands.
double dayProgress(Habit h, Iterable<HabitEntry> entries, DateTime day) {
  final key = day.toDateDay();
  final value = dayValue(h, entries.where((e) => e.dateDay == key));
  if (h.targetValue <= 0) return value > 0 ? 1.0 : 0.0;
  return (value / h.targetValue).clamp(0.0, 1.0);
}

/// The set of `yyyy-MM-dd` day-keys on which the habit was completed, derived
/// uniformly from `dayValue >= habit.targetValue` across all three cadences.
Set<String> completedDayKeys(Habit h, Iterable<HabitEntry> entries) {
  final cadence = Cadence.fromName(h.cadence);
  final perDay = <String, int>{};
  for (final e in entries) {
    if (e.habitId != h.id) continue;
    if (cadence == Cadence.duration) {
      if (e is DurationSessionEntry) {
        perDay[e.dateDay] = (perDay[e.dateDay] ?? 0) + e.session.durationSecs;
      }
    } else {
      if (e is DailyMarkEntry) {
        perDay[e.dateDay] = e.mark.value;
      }
    }
  }
  return {
    for (final entry in perDay.entries)
      if (isMet(h, entry.value)) entry.key,
  };
}

/// Number of completed days for [h] within the Mon..Sun calendar week
/// containing [day].
int weekCompletedCount(Habit h, Iterable<HabitEntry> entries, DateTime day) {
  final done = completedDayKeys(h, entries);
  final monday = day.startOfWeek;
  var count = 0;
  for (var d = 0; d < 7; d++) {
    final current = DateTime(monday.year, monday.month, monday.day + d);
    if (done.contains(current.toDateDay())) count++;
  }
  return count;
}

/// Progress in `[0, 1]` toward the Mon..Sun calendar week containing [day].
/// For `weeklyCount`, this is `completedDaysInWeek / effectiveWeeklyTarget`.
/// For `daily` and `specificDays`, this is completed scheduled days divided by
/// total scheduled days in that week.
double weekProgress(Habit h, Iterable<HabitEntry> entries, DateTime day) {
  final schedule = ScheduleType.fromName(h.scheduleType);
  if (schedule == ScheduleType.weeklyCount) {
    final completed = weekCompletedCount(h, entries, day);
    return (completed / effectiveWeeklyTarget(h)).clamp(0.0, 1.0);
  }
  final done = completedDayKeys(h, entries);
  final monday = day.startOfWeek;
  var scheduled = 0;
  var completed = 0;
  for (var d = 0; d < 7; d++) {
    final current = DateTime(monday.year, monday.month, monday.day + d);
    if (!isScheduledOn(h, current)) continue;
    scheduled++;
    if (done.contains(current.toDateDay())) completed++;
  }
  if (scheduled == 0) return 0.0;
  return (completed / scheduled).clamp(0.0, 1.0);
}

/// Whether [h] satisfied its schedule for the Mon..Sun calendar week
/// containing [day].
bool isWeekMet(Habit h, Iterable<HabitEntry> entries, DateTime day) {
  final schedule = ScheduleType.fromName(h.scheduleType);
  if (schedule == ScheduleType.weeklyCount) {
    return weekCompletedCount(h, entries, day) >= effectiveWeeklyTarget(h);
  }
  final done = completedDayKeys(h, entries);
  final monday = day.startOfWeek;
  var anyScheduled = false;
  for (var d = 0; d < 7; d++) {
    final current = DateTime(monday.year, monday.month, monday.day + d);
    if (!isScheduledOn(h, current)) continue;
    anyScheduled = true;
    if (!done.contains(current.toDateDay())) return false;
  }
  return anyScheduled;
}

Set<String> _metWeekMondays(Habit h, Set<String> done) {
  final countsByMonday = <String, int>{};
  for (final key in done) {
    final mondayKey = DateTime.parse(key).startOfWeek.toDateDay();
    countsByMonday[mondayKey] = (countsByMonday[mondayKey] ?? 0) + 1;
  }
  final target = effectiveWeeklyTarget(h);
  return {
    for (final entry in countsByMonday.entries)
      if (entry.value >= target) entry.key,
  };
}

// Streaks respect the schedule:
// - For daily and specificDays: a scheduled day left undone breaks a run; an
//   unscheduled day is neutral; a completion on an unscheduled day still
//   counts.
// - For weeklyCount: streaks are week-grained (consecutive Mon..Sun calendar
//   weeks meeting effectiveWeeklyTarget). The current week is pending while in
//   progress (not a miss), just like today is pending for daily schedules.
//
// Walk the calendar, not elapsed time: DateTime(y, m, d - 1) always lands on
// the previous calendar day, where subtract(Duration(days: 1)) is 24 elapsed
// hours and lands on 23:00 two days back across a DST spring-forward.

/// The current run ending today (or yesterday while today is still pending)
/// for daily/specificDays, or consecutive met weeks ending this week (or last
/// week while this week is still pending) for weeklyCount.
int currentStreak(Habit h, Iterable<HabitEntry> entries, DateTime today) {
  final done = completedDayKeys(h, entries);
  if (done.isEmpty) return 0;

  if (ScheduleType.fromName(h.scheduleType) == ScheduleType.weeklyCount) {
    final metWeeks = _metWeekMondays(h, done);
    if (metWeeks.isEmpty) return 0;
    var cursor = today.startOfWeek;
    if (!metWeeks.contains(cursor.toDateDay())) {
      cursor = DateTime(cursor.year, cursor.month, cursor.day - 7);
    }
    var streak = 0;
    while (metWeeks.contains(cursor.toDateDay())) {
      streak++;
      cursor = DateTime(cursor.year, cursor.month, cursor.day - 7);
    }
    return streak;
  }

  // The walk stops before the earliest completion: nothing earlier can add
  // to the run, and a schedule with no days would otherwise never break.
  final earliest = (done.toList()..sort()).first;
  var cursor = DateTime(today.year, today.month, today.day);
  // Today not yet done? It is pending, not missed.
  if (!done.contains(cursor.toDateDay())) {
    cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
  }
  var streak = 0;
  while (cursor.toDateDay().compareTo(earliest) >= 0) {
    if (done.contains(cursor.toDateDay())) {
      streak++;
    } else if (isScheduledOn(h, cursor)) {
      break;
    }
    cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
  }
  return streak;
}

/// The longest run ever, by the same rule as [currentStreak].
int bestStreak(Habit h, Iterable<HabitEntry> entries) {
  final done = completedDayKeys(h, entries);
  if (done.isEmpty) return 0;

  if (ScheduleType.fromName(h.scheduleType) == ScheduleType.weeklyCount) {
    final mondays = _metWeekMondays(h, done).toList()..sort();
    if (mondays.isEmpty) return 0;
    var best = 0;
    var run = 0;
    DateTime? prev;
    for (final key in mondays) {
      final cur = DateTime.parse(key);
      run = (prev != null && daysBetweenDates(prev, cur) == 7) ? run + 1 : 1;
      if (run > best) best = run;
      prev = cur;
    }
    return best;
  }

  final keys = done.toList()..sort();
  final last = DateTime.parse(keys.last);
  var cursor = DateTime.parse(keys.first);
  var best = 0;
  var run = 0;
  while (!cursor.isAfter(last)) {
    if (done.contains(cursor.toDateDay())) {
      run++;
      if (run > best) best = run;
    } else if (isScheduledOn(h, cursor)) {
      run = 0;
    }
    cursor = DateTime(cursor.year, cursor.month, cursor.day + 1);
  }
  return best;
}

/// Total number of completed days for a habit (Stats consistency, no %).
int completedDayCount(Habit h, Iterable<HabitEntry> entries) =>
    completedDayKeys(h, entries).length;
