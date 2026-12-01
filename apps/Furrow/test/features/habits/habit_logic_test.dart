import 'package:flutter_test/flutter_test.dart';
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/domain/habit_entry.dart';
import 'package:furrow/features/habits/domain/habit_enums.dart';
import 'package:furrow/features/habits/domain/habit_logic.dart';
import 'package:furrow/shared/extensions/datetime_ext.dart';

Habit _habit({
  String id = 'h',
  Cadence cadence = Cadence.binary,
  int target = 1,
  ScheduleType schedule = ScheduleType.daily,
  int weekdayMask = kDailyMask,
  int? weeklyTarget,
}) =>
    Habit(
      id: id,
      name: 'Test',
      cadence: cadence.name,
      scheduleType: schedule.name,
      targetValue: target,
      weekdayMask: weekdayMask,
      weeklyTarget: weeklyTarget,
      colorValue: 0xFFB07A2E,
      lifecycleState: HabitLifecycleState.active.name,
      sortOrder: 0,
      createdAt: 0,
      updatedAt: 0,
    );

HabitEntry _daily({
  required String day,
  int value = 1,
  String habitId = 'h',
}) =>
    DailyMarkEntry(DailyMark(
      habitId: habitId,
      dateDay: day,
      value: value,
      createdAt: 0,
      updatedAt: 0,
    ));

HabitEntry _session({
  required String day,
  required int durationSecs,
  String? id,
  String habitId = 'h',
}) =>
    DurationSessionEntry(DurationSession(
      id: id ?? '$habitId-$day-$durationSecs',
      habitId: habitId,
      dateDay: day,
      durationSecs: durationSecs,
      createdAt: 0,
      updatedAt: 0,
    ));

void main() {
  final today = DateTime(2026, 6, 25); // a Thursday
  String day(int ago) =>
      DateTime(today.year, today.month, today.day - ago).toDateDay();

  group('currentStreak (binary, daily)', () {
    test('counts consecutive completed days ending today', () {
      final marks = [_daily(day: day(0)), _daily(day: day(1)), _daily(day: day(2))];
      expect(currentStreak(_habit(), marks, today), 3);
    });

    test('stays alive up to yesterday when today is still pending', () {
      final marks = [_daily(day: day(1)), _daily(day: day(2))];
      expect(currentStreak(_habit(), marks, today), 2);
    });

    test('resets on a gap', () {
      final marks = [_daily(day: day(0)), _daily(day: day(3)), _daily(day: day(4))];
      expect(currentStreak(_habit(), marks, today), 1);
    });

    test('is zero with no completed marks', () {
      expect(currentStreak(_habit(), const [], today), 0);
      expect(
        currentStreak(_habit(), [_daily(day: day(0), value: 0)], today),
        0,
      );
    });
  });

  group('bestStreak', () {
    test('finds the longest run regardless of recency', () {
      final marks = [
        _daily(day: day(10)), _daily(day: day(9)), _daily(day: day(8)),
        _daily(day: day(7)), // a 4-run
        _daily(day: day(1)), _daily(day: day(0)), // a 2-run
      ];
      expect(bestStreak(_habit(), marks), 4);
    });
  });

  group('DST safety (calendar-day walking)', () {
    final mondayAfter = DateTime(2026, 3, 9);

    test('a streak walk across a spring-forward boundary stays unbroken', () {
      final marks = [
        _daily(day: '2026-03-06'),
        _daily(day: '2026-03-07'),
        _daily(day: '2026-03-08'), // the transition day itself
        _daily(day: '2026-03-09'),
      ];
      expect(currentStreak(_habit(), marks, mondayAfter), 4);
    });

    test('a real gap on the transition day still breaks the streak', () {
      final marks = [
        _daily(day: '2026-03-07'),
        _daily(day: '2026-03-09'),
      ];
      expect(currentStreak(_habit(), marks, mondayAfter), 1);
    });

    test('bestStreak counts a run spanning the transition', () {
      final marks = [
        _daily(day: '2026-03-06'),
        _daily(day: '2026-03-07'),
        _daily(day: '2026-03-08'),
        _daily(day: '2026-03-09'),
      ];
      expect(bestStreak(_habit(), marks), 4);
    });
  });

  group('duration completion is derived per day from summed seconds', () {
    test('two sessions summing past target complete the day', () {
      final h = _habit(cadence: Cadence.duration, target: 1800); // 30 min
      final marks = [
        _session(day: day(0), durationSecs: 1000, id: 's1'),
        _session(day: day(0), durationSecs: 900, id: 's2'), // 1900 >= 1800
      ];
      expect(completedDayKeys(h, marks), {day(0)});
      expect(currentStreak(h, marks, today), 1);
    });

    test('a day short of target does not count', () {
      final h = _habit(cadence: Cadence.duration, target: 1800);
      final marks = [_session(day: day(0), durationSecs: 600)];
      expect(completedDayKeys(h, marks), isEmpty);
    });
  });

  group('dayProgress (partial-fill feedback on cells)', () {
    test('binary is 0 or 1', () {
      expect(dayProgress(_habit(), [_daily(day: day(0))], today), 1.0);
      expect(dayProgress(_habit(), [_daily(day: day(0), value: 0)], today), 0.0);
      expect(dayProgress(_habit(), const [], today), 0.0);
    });

    test('count is the fraction of the daily target', () {
      final h = _habit(cadence: Cadence.count, target: 8);
      final marks = [_daily(day: day(0), value: 3)];
      expect(dayProgress(h, marks, today), closeTo(3 / 8, 1e-9));
    });

    test('count clamps over-target to 1', () {
      final h = _habit(cadence: Cadence.count, target: 8);
      final marks = [_daily(day: day(0), value: 10)];
      expect(dayProgress(h, marks, today), 1.0);
    });

    test("duration sums the day's sessions against the target", () {
      final h = _habit(cadence: Cadence.duration, target: 1800); // 30 min
      final marks = [
        _session(day: day(0), durationSecs: 600, id: 's1'),
        _session(day: day(0), durationSecs: 300, id: 's2'), // 900 / 1800
      ];
      expect(dayProgress(h, marks, today), closeTo(900 / 1800, 1e-9));
    });

    test('only counts marks on the asked-for day', () {
      final h = _habit(cadence: Cadence.count, target: 4);
      final marks = [_daily(day: day(1), value: 4)];
      expect(dayProgress(h, marks, today), 0.0); // nothing logged today
    });
  });

  group('isScheduledOn', () {
    test('daily is always scheduled', () {
      expect(isScheduledOn(_habit(), today), isTrue);
    });

    test('specificDays respects the weekday mask', () {
      // today is Thursday (weekday 4 -> bit3). Mask with only Monday (bit0).
      final monOnly =
          _habit(schedule: ScheduleType.specificDays, weekdayMask: 1 << 0);
      expect(isScheduledOn(monOnly, today), isFalse);
      final thuOnly =
          _habit(schedule: ScheduleType.specificDays, weekdayMask: 1 << 3);
      expect(isScheduledOn(thuOnly, today), isTrue);
    });
  });

  group('uniform derivation from dayValue >= targetValue across cadences', () {
    test('raising the target un-completes days that no longer reach it', () {
      final marks = [_daily(day: day(0), value: 3)];
      final h = _habit(cadence: Cadence.count, target: 5);
      expect(completedDayKeys(h, marks), isEmpty);
      expect(currentStreak(h, marks, today), 0);
      expect(completedDayCount(h, marks), 0);
    });

    test('lowering the target completes days that now reach it', () {
      final marks = [_daily(day: day(0), value: 2)];
      final h = _habit(cadence: Cadence.count, target: 2);
      expect(completedDayKeys(h, marks), {day(0)});
      expect(currentStreak(h, marks, today), 1);
    });

    test('binary completion is derived strictly from value >= targetValue', () {
      final h = _habit(cadence: Cadence.binary, target: 1);
      expect(completedDayKeys(h, [_daily(day: day(0), value: 1)]), {day(0)});
      expect(completedDayKeys(h, [_daily(day: day(0), value: 0)]), isEmpty);
    });
  });

  group('weeklyCount week-grained progress and streak semantics', () {
    // Anchor on a Thursday (2026-06-25); Monday of this week is 2026-06-22.
    final h = _habit(
      schedule: ScheduleType.weeklyCount,
      weeklyTarget: 3,
    );

    test('weekProgress and isWeekMet track distinct completed days in Mon..Sun',
        () {
      final marks = [
        _daily(day: '2026-06-22'), // Mon
        _daily(day: '2026-06-24'), // Wed
      ];
      expect(weekCompletedCount(h, marks, today), 2);
      expect(weekProgress(h, marks, today), closeTo(2 / 3, 1e-9));
      expect(isWeekMet(h, marks, today), isFalse);

      final metMarks = [...marks, _daily(day: '2026-06-25')]; // Thu
      expect(weekCompletedCount(h, metMarks, today), 3);
      expect(weekProgress(h, metMarks, today), 1.0);
      expect(isWeekMet(h, metMarks, today), isTrue);
    });

    test('uncompleted days inside a met week do not break the streak', () {
      // Week 1 (Jun 8..14): Mon, Wed, Fri (3/3)
      // Week 2 (Jun 15..21): Tue, Thu, Sat (3/3)
      // Week 3 (Jun 22..28, current): Mon, Tue, Thu (3/3)
      final marks = [
        _daily(day: '2026-06-08'),
        _daily(day: '2026-06-10'),
        _daily(day: '2026-06-12'),
        _daily(day: '2026-06-16'),
        _daily(day: '2026-06-18'),
        _daily(day: '2026-06-20'),
        _daily(day: '2026-06-22'),
        _daily(day: '2026-06-23'),
        _daily(day: '2026-06-25'),
      ];
      expect(currentStreak(h, marks, today), 3);
      expect(bestStreak(h, marks), 3);
    });

    test('current week in progress stays pending without breaking streak', () {
      // Week 1 (Jun 8..14) and Week 2 (Jun 15..21) met; Week 3 has 1/3 so far.
      final marks = [
        _daily(day: '2026-06-08'),
        _daily(day: '2026-06-10'),
        _daily(day: '2026-06-12'),
        _daily(day: '2026-06-15'),
        _daily(day: '2026-06-17'),
        _daily(day: '2026-06-19'),
        _daily(day: '2026-06-22'), // only 1 so far this week
      ];
      expect(currentStreak(h, marks, today), 2);
      expect(bestStreak(h, marks), 2);
    });

    test('a missed week resets currentStreak while bestStreak keeps the peak',
        () {
      // Week 1 (Jun 1..7) met, Week 2 (Jun 8..14) met -> 2-week run.
      // Week 3 (Jun 15..21) missed (only 2/3).
      // Week 4 (Jun 22..28) met -> 1-week current run.
      final marks = [
        _daily(day: '2026-06-01'),
        _daily(day: '2026-06-03'),
        _daily(day: '2026-06-05'),
        _daily(day: '2026-06-08'),
        _daily(day: '2026-06-10'),
        _daily(day: '2026-06-12'),
        _daily(day: '2026-06-15'),
        _daily(day: '2026-06-17'), // only 2 of 3
        _daily(day: '2026-06-22'),
        _daily(day: '2026-06-24'),
        _daily(day: '2026-06-25'),
      ];
      expect(currentStreak(h, marks, today), 1);
      expect(bestStreak(h, marks), 2);
    });

    test('weeklyCount streak is DST-safe across spring-forward weeks', () {
      final w = _habit(schedule: ScheduleType.weeklyCount, weeklyTarget: 2);
      // Week 1: Mar 2..8 (contains US spring-forward Mar 8)
      // Week 2: Mar 9..15
      final marks = [
        _daily(day: '2026-03-02'),
        _daily(day: '2026-03-08'),
        _daily(day: '2026-03-09'),
        _daily(day: '2026-03-11'),
      ];
      expect(currentStreak(w, marks, DateTime(2026, 3, 12)), 2);
      expect(bestStreak(w, marks), 2);
    });
  });
}
