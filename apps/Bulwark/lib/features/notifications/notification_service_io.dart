import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'package:bulwark/features/adoption/domain/notification_planner.dart';
import 'package:bulwark/features/notifications/next_instance.dart';
import 'package:bulwark/features/notifications/notification_service.dart';

/// Android: schedules the planner's reminders as repeating daily local
/// notifications via flutter_local_notifications.
///
/// Scheduling uses [AndroidScheduleMode.inexactAllowWhileIdle] deliberately — we
/// do NOT request SCHEDULE_EXACT_ALARM, keeping the permission footprint as
/// small as the no-INTERNET ethos. A habit nudge landing a few minutes late is
/// fine; a wall of exact-alarm permissions is not.
class AndroidNotificationService implements NotificationService {
  AndroidNotificationService(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;
  bool _ready = false;

  static const timezoneChannel = MethodChannel('com.openhearth.bulwark/timezone');

  static const _channelId = 'bulwark_reminders';
  static const _channelName = 'Reminders';
  static const _channelDescription =
      'Gentle daily nudges for your habits and check-in.';

  static const NotificationDetails _details = NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDescription,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    ),
  );

  @override
  Future<void> init() async {
    if (_ready) return;
    tzdata.initializeTimeZones();
    tz.setLocalLocation(await resolveLocalLocation());

    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _plugin.initialize(settings: settings);

    await _android?.createNotificationChannel(const AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: _channelDescription,
      importance: Importance.defaultImportance,
    ));
    _ready = true;
  }

  @override
  Future<bool> requestPermission() async {
    await init();
    return await _android?.requestNotificationsPermission() ?? false;
  }

  @override
  Future<void> reschedule(List<PlannedNotification> notifications) async {
    await init();
    await _plugin.cancelAll();
    // Index-based ids are collision-free because we cancelAll first, and the
    // plan is never longer than NotificationPlanner.maxPerDay.
    for (final (i, n) in notifications.indexed) {
      await _plugin.zonedSchedule(
        id: i,
        scheduledDate: _nextInstanceOfMinute(n.minutesSinceMidnight),
        notificationDetails: _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        title: n.title,
        body: n.body,
        matchDateTimeComponents: DateTimeComponents.time, // repeat daily
      );
    }
  }

  @override
  Future<void> cancelAll() async {
    await init();
    await _plugin.cancelAll();
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  tz.TZDateTime _nextInstanceOfMinute(int minutesSinceMidnight) =>
      nextInstanceOfMinute(
          tz.local, tz.TZDateTime.now(tz.local), minutesSinceMidnight);

  /// Resolve the device's real IANA timezone ID via the Android platform
  /// channel (`java.util.TimeZone.getDefault().id`) so repeating daily
  /// notifications honor DST rules accurately. Falls back cleanly to UTC if
  /// the channel is unavailable or returns an unrecognized zone ID.
  @visibleForTesting
  static Future<tz.Location> resolveLocalLocation() async {
    try {
      final zoneId =
          await timezoneChannel.invokeMethod<String>('getLocalTimezone');
      if (zoneId != null && zoneId.isNotEmpty) {
        return tz.getLocation(zoneId);
      }
    } on Object {
      // MissingPluginException, PlatformException, or LocationNotFoundException.
    }
    return tz.getLocation('UTC');
  }
}

NotificationService createNotificationService() =>
    AndroidNotificationService(FlutterLocalNotificationsPlugin());
