// lib/features/habits/data/award_service.dart
import 'package:clock/clock.dart';
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/data/awards_dao.dart';
import 'package:furrow/features/habits/data/habits_repository.dart';
import 'package:furrow/features/habits/domain/habit_entry.dart';
import 'package:furrow/features/habits/domain/habit_enums.dart';
import 'package:furrow/features/habits/domain/habit_logic.dart';
import 'package:furrow/shared/extensions/datetime_ext.dart';

/// Evaluates the six v1 awards with hardcoded checks (no general criterion
/// engine) and earns permanently any newly met. Returns the awards earned
/// by this call so the shell can play the gentle confetti.
class AwardService {
  AwardService(this._repo, this._awards);
  final HabitsRepository _repo;
  final AwardsDao _awards;

  /// [now] is injectable for tests; production callers omit it.
  Future<List<HabitBadge>> recheck({DateTime? now}) async {
    final unearned =
        (await _awards.getAll()).where((a) => a.earnedAt == null).toList();
    if (unearned.isEmpty) return const [];

    final habits = await _repo.activeHabitsOnce();
    final marks = await _repo.allMarksOnce();
    List<HabitEntry> marksOf(Habit h) =>
        marks.where((m) => m.habitId == h.id).toList();
    final today = now ?? clock.now();

    final newly = <HabitBadge>[];
    for (final a in unearned) {
      if (_met(a, habits, marksOf, today)) {
        await _awards.earn(a.id, clock.now().millisecondsSinceEpoch);
        newly.add(a);
      }
    }
    return newly;
  }

  bool _met(HabitBadge a, List<Habit> habits,
      List<HabitEntry> Function(Habit) marksOf, DateTime today) {
    switch (a.id) {
      case 'first_mark':
        return habits.any((h) => completedDayKeys(h, marksOf(h)).isNotEmpty);
      case 'chain_7':
        return habits.any((h) => bestStreak(h, marksOf(h)) >= 7);
      case 'chain_30':
        return habits.any((h) => bestStreak(h, marksOf(h)) >= 30);
      case 'count_target_7':
        return habits.any((h) =>
            Cadence.fromName(h.cadence) == Cadence.count &&
            bestStreak(h, marksOf(h)) >= 7);
      case 'duration_25h':
        return habits.any((h) =>
            Cadence.fromName(h.cadence) == Cadence.duration &&
            marksOf(h)
                    .whereType<DurationSessionEntry>()
                    .fold<int>(0, (s, e) => s + e.session.durationSecs) >=
                a.threshold);
      case 'clean_week':
        return _cleanWeek(habits, marksOf, today);
      default:
        return false;
    }
  }

  /// A past calendar week (Mon..Sun, fully elapsed) in which every active habit
  /// satisfied its schedule. Scans the last 8 weeks.
  bool _cleanWeek(List<Habit> habits,
      List<HabitEntry> Function(Habit) marksOf, DateTime today) {
    if (habits.isEmpty) return false;
    // Calendar arithmetic (DateTime(y, m, d +/- n)), never Duration math:
    // walking weeks back from a just-after-midnight `now` with
    // Duration(days: 7 * w) slides to 23:xx of the previous day across a
    // DST transition and scans the wrong Mon..Sun window.
    final thisMonday = today.startOfWeek;
    for (var w = 1; w <= 8; w++) {
      final monday =
          DateTime(thisMonday.year, thisMonday.month, thisMonday.day - 7 * w);
      var allMet = true;
      var anyScheduled = false;
      for (final h in habits) {
        // Skip a habit that didn't exist for the whole week. Compare
        // date-only: `monday` is midnight, so an instant-level isAfter would
        // disqualify a habit created ON that Monday (e.g. at 14:00) forever.
        final createdDay =
            DateTime.fromMillisecondsSinceEpoch(h.createdAt).dateOnly;
        if (createdDay.isAfter(monday)) {
          allMet = false;
          break;
        }
        final schedule = ScheduleType.fromName(h.scheduleType);
        if (schedule == ScheduleType.weeklyCount) {
          anyScheduled = true;
          if (!isWeekMet(h, marksOf(h), monday)) {
            allMet = false;
            break;
          }
        } else {
          final done = completedDayKeys(h, marksOf(h));
          for (var d = 0; d < 7; d++) {
            final day = DateTime(monday.year, monday.month, monday.day + d);
            if (!isScheduledOn(h, day)) continue;
            anyScheduled = true;
            if (!done.contains(day.toDateDay())) {
              allMet = false;
              break;
            }
          }
          if (!allMet) break;
        }
      }
      if (allMet && anyScheduled) return true;
    }
    return false;
  }
}
