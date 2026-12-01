// lib/features/timer/data/timer_notification_service.dart
import 'package:flutter/services.dart';

const _channel = MethodChannel('com.openhearth.sundial/media_session');
const _eventsChannel = EventChannel('com.openhearth.sundial/timer_events');

/// MethodChannel for host-to-Dart warm `launchSource` updates and Dart-to-host
/// notification rendering commands.
MethodChannel get mediaSessionChannel => _channel;

/// EventChannel streaming canonical [ActiveTimerRecord] JSON updates whenever
/// Android lockscreen notification controls mutate [ActiveTimerStore].
EventChannel get timerEventsChannel => _eventsChannel;

/// Pulls any buffered cold-start `launch_source` extra from MainActivity after
/// Dart has installed its MethodChannel handler, preventing the early
/// `configureFlutterEngine` dispatch race.
Future<String?> consumePendingLaunchSource() async {
  try {
    return await _channel.invokeMethod<String>('consumeLaunchSource');
  } catch (_) {
    return null;
  }
}

/// Call once from main() before runApp.
Future<void> initTimerNotifications() async {
  try {
    await _channel.invokeMethod<void>('requestPermission');
  } catch (_) {}
}

Future<void> showTimerRunning({
  required String profileId,
  required DateTime startTime,
  Duration accumulated = Duration.zero,
  int durationMs = 7200000,
}) async {
  try {
    await _channel.invokeMethod<void>('showRunning', {
      'profileId': profileId,
      'startTimeMs': startTime.millisecondsSinceEpoch,
      'accumulatedMs': accumulated.inMilliseconds,
      'durationMs': durationMs,
    });
  } catch (_) {}
}

Future<void> showTimerPaused(String profileId, Duration accumulated,
    {int durationMs = 7200000}) async {
  try {
    await _channel.invokeMethod<void>('showPaused', {
      'profileId': profileId,
      'accumulatedSecs': accumulated.inSeconds,
      'durationMs': durationMs,
    });
  } catch (_) {}
}

Future<void> dismissTimerNotification(String profileId) async {
  try {
    await _channel.invokeMethod<void>('dismiss', {
      'profileId': profileId,
    });
  } catch (_) {}
}
