// lib/features/habits/domain/habit_entry.dart
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/domain/habit_enums.dart';

/// A persisted entry for a habit: either a [DailyMarkEntry] (composite PK
/// `(habitId, dateDay)` for binary/count habits) or a [DurationSessionEntry]
/// (append-only session log for duration habits).
sealed class HabitEntry {
  const HabitEntry();

  String get habitId;
  String get dateDay;

  /// Numeric contribution for the day (binary 0/1, count n, or session seconds).
  int get value;

  int get createdAt;
  int get updatedAt;
}

final class DailyMarkEntry extends HabitEntry {
  const DailyMarkEntry(this.mark);

  final DailyMark mark;

  @override
  String get habitId => mark.habitId;

  @override
  String get dateDay => mark.dateDay;

  @override
  int get value => mark.value;

  @override
  int get createdAt => mark.createdAt;

  @override
  int get updatedAt => mark.updatedAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is DailyMarkEntry && other.mark == mark);

  @override
  int get hashCode => mark.hashCode;
}

final class DurationSessionEntry extends HabitEntry {
  const DurationSessionEntry(this.session);

  final DurationSession session;

  @override
  String get habitId => session.habitId;

  @override
  String get dateDay => session.dateDay;

  @override
  int get value => session.durationSecs;

  @override
  int get createdAt => session.createdAt;

  @override
  int get updatedAt => session.updatedAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is DurationSessionEntry && other.session == session);

  @override
  int get hashCode => session.hashCode;
}

/// Convenience helpers for reading a [Habit]'s lifecycle state.
extension HabitLifecycleX on Habit {
  HabitLifecycleState get lifecycle =>
      HabitLifecycleState.fromName(lifecycleState);

  bool get isActive => lifecycle == HabitLifecycleState.active;
  bool get isWaiting => lifecycle == HabitLifecycleState.waiting;
  bool get isResting => lifecycle == HabitLifecycleState.resting;
  bool get isNotActive => lifecycle != HabitLifecycleState.active;
}
