import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'notification_id.dart';

/// Native (mobile/desktop) notification backend over
/// `flutter_local_notifications`. This file is only compiled on platforms that
/// have `dart:io` — the web build uses `local_notification_service_web.dart`
/// instead, because the plugin transitively pulls `dart:io`/`dart:ffi` in via
/// its Linux backend and would break `flutter build web`.
class LocalNotificationService {
  LocalNotificationService([FlutterLocalNotificationsPlugin? plugin])
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;

  /// The phone can schedule the check-in reminders (given permission).
  bool get canScheduleReminders => true;

  final _selections = StreamController<String>.broadcast();

  /// Emits the payload of a notification the user tapped while the app was
  /// running. Listen from the app root to deep-link via [routeForNotificationPayload].
  Stream<String> get selections => _selections.stream;

  Future<void> init() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: android);
    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload;
        if (payload != null && payload.isNotEmpty) _selections.add(payload);
      },
    );
    _initialized = true;
  }

  /// If the app was cold-started by tapping a notification, returns that
  /// notification's payload (for the router's initial deep-link); else null.
  Future<String?> initialLaunchPayload() async {
    try {
      final details = await _plugin.getNotificationAppLaunchDetails();
      if (details?.didNotificationLaunchApp ?? false) {
        return details!.notificationResponse?.payload;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> requestPermissions() async {
    final android =
        _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return false;
    return await android.requestNotificationsPermission() ?? false;
  }

  /// Convert a wall-clock local [DateTime] into an absolute UTC-anchored
  /// [tz.TZDateTime]. We route through UTC deliberately so we don't depend
  /// on `tz.setLocalLocation` (which requires an IANA zone name from a
  /// platform call) — the absolute instant is what the notification system
  /// actually schedules against, and the OS renders it in the user's
  /// current local time.
  tz.TZDateTime _absolute(DateTime when) =>
      tz.TZDateTime.from(when.toUtc(), tz.UTC);

  Future<void> scheduleRepoll({
    required int id,
    required String caseId,
    required DateTime when,
  }) async {
    // Generic title/body only — a case title is the user's private decision
    // question and must never surface on the lockscreen or in OS notification
    // history. The tap routes by caseId via the payload, not the text.
    await _plugin.zonedSchedule(
      id: id,
      title: 'Time to check in',
      body: 'One of your open decisions is ready for you to weigh in again.',
      scheduledDate: _absolute(when),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'reckon_repoll',
          'Weigh-in reminders',
          channelDescription: 'Gentle reminders to weigh in on your open decisions',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
        ),
      ),
      // Inexact mode doesn't require the "Alarms & reminders" special
      // permission on Android 12+/14+ and never throws SecurityException.
      // Reminders may drift by ~15 min; acceptable for a decision journal.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: 'repoll:$caseId',
    );
  }

  Future<void> scheduleResolutionCheckIn({
    required int id,
    required String caseId,
    required DateTime when,
  }) async {
    // Generic title/body — never the case question or the chosen option (both
    // are sensitive). The tap routes by caseId via the payload.
    await _plugin.zonedSchedule(
      id: id,
      title: 'How did it turn out?',
      body: 'A decision you made is ready for a follow-up.',
      scheduledDate: _absolute(when),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'reckon_resolution',
          'Resolution check-ins',
          channelDescription: 'One follow-up after you decide',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: 'resolution:$caseId',
    );
  }

  /// Cancel every notification scheduled for [caseId]. Uses the same
  /// [notificationIdFor] id-space the schedulers use, plus the dedicated
  /// resolution-checkin slot, so cancels line up with what was scheduled.
  /// [repollSlotCount] must match the number of repoll slots that were
  /// originally scheduled for this case.
  Future<void> cancelCaseNotifications(
    String caseId, {
    required int repollSlotCount,
  }) async {
    for (var i = 0; i < repollSlotCount; i++) {
      await _plugin.cancel(id: notificationIdFor(caseId, i));
    }
    await _plugin.cancel(id: notificationIdFor(caseId, resolutionSlot));
  }
}
