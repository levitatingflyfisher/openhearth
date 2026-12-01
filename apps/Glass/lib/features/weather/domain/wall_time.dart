// lib/features/weather/domain/wall_time.dart
import 'package:flutter/foundation.dart';

/// A zone-free civil calendar date (year, month, day) at a weather location.
///
/// Unlike [DateTime], a [WallDate] carries no timezone or UTC offset, cannot
/// be shifted with `.toLocal()`, and cannot be compared against a real clock
/// instant.
@immutable
class WallDate implements Comparable<WallDate> {
  const WallDate(this.year, this.month, this.day);

  final int year;
  final int month;
  final int day;

  static final _pattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

  static const _shortWeekdays = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  /// Parses an ISO-8601 date (`YYYY-MM-DD`) without consulting the device zone.
  factory WallDate.parse(String input) {
    final m = _pattern.firstMatch(input);
    if (m == null) {
      throw FormatException('Invalid WallDate: $input');
    }
    final year = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final day = int.parse(m.group(3)!);
    if (month < 1 || month > 12 || day < 1 || day > 31) {
      throw FormatException('Out-of-range WallDate: $input');
    }
    final check = DateTime.utc(year, month, day);
    if (check.year != year || check.month != month || check.day != day) {
      throw FormatException('Non-existent calendar date: $input');
    }
    return WallDate(year, month, day);
  }

  /// ISO-8601 day of week (Monday = 1 through Sunday = 7), matching [DateTime].
  int get weekday => DateTime.utc(year, month, day).weekday;

  /// Short English weekday abbreviation (`Mon`, `Tue`, ..., `Sun`).
  String get shortWeekday => _shortWeekdays[weekday - 1];

  /// Returns a [WallDate] shifted by [days] civil calendar days.
  WallDate addDays(int days) {
    final d = DateTime.utc(year, month, day + days);
    return WallDate(d.year, d.month, d.day);
  }

  /// Combines this calendar date with a wall-clock [hour] and [minute].
  WallDateTime at(int hour, [int minute = 0]) =>
      WallDateTime(year, month, day, hour, minute);

  bool isBefore(WallDate other) => compareTo(other) < 0;
  bool isAfter(WallDate other) => compareTo(other) > 0;

  @override
  int compareTo(WallDate other) {
    if (year != other.year) return year.compareTo(other.year);
    if (month != other.month) return month.compareTo(other.month);
    return day.compareTo(other.day);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WallDate &&
          year == other.year &&
          month == other.month &&
          day == other.day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';
}

/// A zone-free civil wall-clock timestamp (year, month, day, hour, minute) at
/// a weather location, matching Open-Meteo's `timezone=auto` values.
///
/// Unlike [DateTime], a [WallDateTime] is never a UTC or device-local instant:
/// it cannot be `.toLocal()`-shifted by the device's DST rules or accidentally
/// compared with a real instant such as `Forecast.fetchedAt`.
@immutable
class WallDateTime implements Comparable<WallDateTime> {
  const WallDateTime(
    this.year,
    this.month,
    this.day, [
    this.hour = 0,
    this.minute = 0,
  ]);

  final int year;
  final int month;
  final int day;
  final int hour;
  final int minute;

  static final _pattern = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::\d{2}(?:\.\d+)?)?)?$',
  );

  /// Parses an Open-Meteo zone-free wall-clock string (`YYYY-MM-DDTHH:MM`,
  /// `YYYY-MM-DDTHH:MM:SS`, or date-only `YYYY-MM-DD`) directly into civil
  /// fields without touching the device's timezone.
  ///
  /// Throws [FormatException] if [input] carries an offset (`Z`, `+HH:MM`,
  /// `-HH:MM`) or represents an invalid date or time.
  factory WallDateTime.parse(String input) {
    final m = _pattern.firstMatch(input);
    if (m == null) {
      throw FormatException('Invalid WallDateTime: $input');
    }
    final year = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final day = int.parse(m.group(3)!);
    final hour = m.group(4) == null ? 0 : int.parse(m.group(4)!);
    final minute = m.group(5) == null ? 0 : int.parse(m.group(5)!);
    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59) {
      throw FormatException('Out-of-range WallDateTime: $input');
    }
    final check = DateTime.utc(year, month, day);
    if (check.year != year || check.month != month || check.day != day) {
      throw FormatException('Non-existent calendar date: $input');
    }
    return WallDateTime(year, month, day, hour, minute);
  }

  /// Projects a real clock instant [instant] into the civil wall clock of a
  /// place whose UTC offset is [utcOffsetSeconds].
  factory WallDateTime.fromInstant(
    DateTime instant, {
    required int utcOffsetSeconds,
  }) {
    final shifted = instant.toUtc().add(Duration(seconds: utcOffsetSeconds));
    return WallDateTime(
      shifted.year,
      shifted.month,
      shifted.day,
      shifted.hour,
      shifted.minute,
    );
  }

  /// The calendar date portion of this wall timestamp.
  WallDate get date => WallDate(year, month, day);

  /// This wall timestamp truncated to the start of its hour (`minute == 0`).
  WallDateTime get startOfHour => WallDateTime(year, month, day, hour);

  /// Returns a [WallDateTime] advanced by [hours] civil wall hours.
  WallDateTime addHours(int hours) {
    final d = DateTime.utc(year, month, day, hour + hours, minute);
    return WallDateTime(d.year, d.month, d.day, d.hour, d.minute);
  }

  /// Short 12-hour label (e.g. `12am`, `1am`, ..., `12pm`, `1pm`, ..., `11pm`).
  String get shortHourLabel {
    final h12 = hour % 12 == 0 ? 12 : hour % 12;
    final suffix = hour < 12 ? 'am' : 'pm';
    return '$h12$suffix';
  }

  bool isBefore(WallDateTime other) => compareTo(other) < 0;
  bool isAfter(WallDateTime other) => compareTo(other) > 0;

  @override
  int compareTo(WallDateTime other) {
    if (year != other.year) return year.compareTo(other.year);
    if (month != other.month) return month.compareTo(other.month);
    if (day != other.day) return day.compareTo(other.day);
    if (hour != other.hour) return hour.compareTo(other.hour);
    return minute.compareTo(other.minute);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WallDateTime &&
          year == other.year &&
          month == other.month &&
          day == other.day &&
          hour == other.hour &&
          minute == other.minute;

  @override
  int get hashCode => Object.hash(year, month, day, hour, minute);

  @override
  String toString() =>
      '${date.toString()}T'
      '${hour.toString().padLeft(2, '0')}:'
      '${minute.toString().padLeft(2, '0')}';
}
