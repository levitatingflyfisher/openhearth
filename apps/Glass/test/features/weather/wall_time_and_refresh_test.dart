import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/weather/data/locations_repository.dart';
import 'package:glass/features/weather/data/models.dart';
import 'package:glass/features/weather/data/open_meteo_client.dart';
import 'package:http/http.dart' as http;

void main() {
  group('WallDate and WallDateTime', () {
    test('parses valid wall dates and timestamps without zone shifting', () {
      final date = WallDate.parse('2026-03-08');
      expect(date, const WallDate(2026, 3, 8));
      expect(date.weekday, DateTime.sunday);
      expect(date.shortWeekday, 'Sun');
      expect(date.toString(), '2026-03-08');

      final dt = WallDateTime.parse('2026-03-08T02:30');
      expect(dt, const WallDateTime(2026, 3, 8, 2, 30));
      expect(dt.date, date);
      expect(dt.startOfHour, const WallDateTime(2026, 3, 8, 2, 0));
      expect(dt.toString(), '2026-03-08T02:30');

      final withSeconds = WallDateTime.parse('2024-02-29T23:59:45');
      expect(withSeconds, const WallDateTime(2024, 2, 29, 23, 59));
    });

    test('rejects offset timestamps and invalid calendar dates', () {
      for (final bad in [
        '2026-03-08T02:00Z',
        '2026-03-08T02:00+02:00',
        '2026-03-08T02:00-05:00',
        '2026-02-30T12:00',
        '2026-03-08T24:00',
        '2026-03-08T12:60',
        'not-a-date',
      ]) {
        expect(
          () => WallDateTime.parse(bad),
          throwsA(isA<FormatException>()),
          reason: 'WallDateTime.parse must reject "$bad"',
        );
      }

      for (final bad in [
        '2026-02-30',
        '2026-13-01',
        '2026-03-08T00:00',
        '2026-03-08Z',
      ]) {
        expect(
          () => WallDate.parse(bad),
          throwsA(isA<FormatException>()),
          reason: 'WallDate.parse must reject "$bad"',
        );
      }
    });

    test('fromInstant explicitly projects a UTC instant by utcOffsetSeconds',
        () {
      final instant = DateTime.utc(2026, 6, 30, 23, 15);
      // UTC+2 crosses midnight into July 1 at 01:15.
      expect(
        WallDateTime.fromInstant(instant, utcOffsetSeconds: 7200),
        const WallDateTime(2026, 7, 1, 1, 15),
      );
      // UTC-5 stays on June 30 at 18:15.
      expect(
        WallDateTime.fromInstant(instant, utcOffsetSeconds: -5 * 3600),
        const WallDateTime(2026, 6, 30, 18, 15),
      );
    });

    test('calendar arithmetic, comparisons, and shortHourLabel formatting', () {
      const base = WallDate(2026, 6, 30);
      expect(base.addDays(1), const WallDate(2026, 7, 1));
      expect(base.isBefore(base.addDays(1)), isTrue);
      expect(base.addDays(1).isAfter(base), isTrue);

      final t0 = base.at(23, 0);
      expect(t0.addHours(2), const WallDateTime(2026, 7, 1, 1, 0));
      expect(t0.isBefore(t0.addHours(1)), isTrue);
      expect(t0.addHours(1).isAfter(t0), isTrue);

      expect(const WallDateTime(2026, 6, 25, 0).shortHourLabel, '12am');
      expect(const WallDateTime(2026, 6, 25, 1).shortHourLabel, '1am');
      expect(const WallDateTime(2026, 6, 25, 12).shortHourLabel, '12pm');
      expect(const WallDateTime(2026, 6, 25, 13).shortHourLabel, '1pm');
      expect(const WallDateTime(2026, 6, 25, 23).shortHourLabel, '11pm');
    });
  });

  group('ForecastNotifier.forceRefresh (no forceRefreshProvider)', () {
    final fixture =
        File('test/features/weather/fixtures/forecast_berlin.json')
            .readAsStringSync();

    test('forceRefresh bypasses a fresh cache in one fetch and updates state',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      var attempts = 0;
      var failNetwork = false;
      final client = _CountingOpenMeteo(() async {
        attempts++;
        if (failNetwork) throw http.ClientException('offline');
        return fixture;
      });
      final container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWithValue(db),
        openMeteoProvider.overrideWithValue(client),
      ]);
      addTearDown(container.dispose);

      final id = await LocationsRepository(db)
          .add(label: 'Berlin', lat: 52.52, lon: 13.41);
      final sub = container.listen(forecastProvider(id), (_, _) {});
      addTearDown(sub.close);

      final first = await container.read(forecastProvider(id).future);
      expect(first.stale, isFalse);
      expect(attempts, 1);

      // Force refresh bypasses the fresh 30-minute cache with exactly 1 fetch.
      await container.read(forecastProvider(id).notifier).forceRefresh();
      expect(attempts, 2);
      expect(container.read(forecastProvider(id)).value!.stale, isFalse);

      // Force refresh while offline falls back to the cached copy as stale in
      // exactly 1 fetch attempt.
      failNetwork = true;
      await container.read(forecastProvider(id).notifier).forceRefresh();
      expect(attempts, 3);
      expect(container.read(forecastProvider(id)).value!.stale, isTrue);
    });

    test('forceRefresh sets AsyncError when offline with nothing cached',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      var attempts = 0;
      final client = _CountingOpenMeteo(() async {
        attempts++;
        throw http.ClientException('offline');
      });
      final container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWithValue(db),
        openMeteoProvider.overrideWithValue(client),
      ]);
      addTearDown(container.dispose);

      final id = await LocationsRepository(db)
          .add(label: 'Berlin', lat: 52.52, lon: 13.41);
      final sub = container.listen(forecastProvider(id), (_, _) {});
      addTearDown(sub.close);

      await expectLater(
        container.read(forecastProvider(id).future),
        throwsA(isA<http.ClientException>()),
      );
      expect(attempts, 1);

      await container.read(forecastProvider(id).notifier).forceRefresh();
      expect(attempts, 2);
      expect(container.read(forecastProvider(id)).hasError, isTrue);
    });

    test('forceRefreshProvider is deleted from lib/', () {
      final hits = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) => f.readAsStringSync().contains('forceRefreshProvider'))
          .map((f) => f.path)
          .toList();
      expect(hits, isEmpty);
    });
  });
}

class _CountingOpenMeteo extends OpenMeteo {
  _CountingOpenMeteo(this._onFetch);
  final Future<String> Function() _onFetch;

  @override
  Future<String> fetchForecastJson(double lat, double lon) => _onFetch();
}
