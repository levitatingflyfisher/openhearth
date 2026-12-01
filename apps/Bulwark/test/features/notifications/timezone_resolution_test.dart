import 'package:bulwark/features/notifications/notification_service_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    tzdata.initializeTimeZones();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      AndroidNotificationService.timezoneChannel,
      null,
    );
  });

  void mockTimezoneHandler(Future<Object?> Function(MethodCall) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      AndroidNotificationService.timezoneChannel,
      handler,
    );
  }

  test('resolves exact IANA timezone ID from platform MethodChannel', () async {
    for (final zoneId in [
      'America/New_York',
      'America/Santiago',
      'Asia/Tokyo',
      'Europe/London',
    ]) {
      mockTimezoneHandler((call) async {
        expect(call.method, 'getLocalTimezone');
        return zoneId;
      });

      final loc = await AndroidNotificationService.resolveLocalLocation();
      expect(loc.name, zoneId);
      expect(loc, tz.getLocation(zoneId));
    }
  });

  test('falls back cleanly to UTC when platform channel is unavailable',
      () async {
    // No handler installed -> MissingPluginException.
    final loc = await AndroidNotificationService.resolveLocalLocation();
    expect(loc.name, 'UTC');
  });

  test('falls back cleanly to UTC when channel returns null or empty string',
      () async {
    mockTimezoneHandler((_) async => null);
    expect(
      (await AndroidNotificationService.resolveLocalLocation()).name,
      'UTC',
    );

    mockTimezoneHandler((_) async => '');
    expect(
      (await AndroidNotificationService.resolveLocalLocation()).name,
      'UTC',
    );
  });

  test('falls back cleanly to UTC when channel returns an unrecognized zone ID',
      () async {
    mockTimezoneHandler((_) async => 'Mars/Olympus_Mons');
    final loc = await AndroidNotificationService.resolveLocalLocation();
    expect(loc.name, 'UTC');
  });
}
