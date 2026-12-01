@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/settings/domain/settings.dart';
import 'package:glass/features/settings/settings_controller.dart';
import 'package:glass/features/weather/data/models.dart';
import 'package:glass/shared/theme/app_theme.dart';
import 'package:glass/features/weather/presentation/home_screen.dart';

import 'visual_golden_helper.dart';

// The app's real theme, so a change to the shared type ladder or tokens
// shows up here (the fonts are bundled package fonts, loaded by
// flutter_test_config.dart — nothing is fetched).
final _theme = AppTheme.light;

SavedLocation _loc(String id, String label) => SavedLocation(
      id: id,
      label: label,
      sublabel: null,
      lat: 52.52,
      lon: 13.41,
      isCurrent: false,
      sortOrder: 0,
      createdAt: 0,
    );

Forecast _forecast(int code) {
  const baseDate = WallDate(2026, 6, 25);
  const baseTime = WallDateTime(2026, 6, 25);
  return Forecast(
    current: CurrentConditions(
      time: const WallDateTime(2026, 6, 25, 14),
      temperatureC: 23.6,
      apparentC: 24.8,
      weatherCode: code,
      isDay: true,
      windKmh: 12,
      humidity: 47,
      precipMm: 0,
    ),
    hourly: [
      for (var i = 0; i < 48; i++)
        HourlyPoint(
          time: baseTime.addHours(i),
          temperatureC: 18 + (i % 9),
          precipProbability: (i % 5) * 12,
          weatherCode: code,
        ),
    ],
    daily: [
      for (var i = 0; i < 7; i++)
        DailyPoint(
          date: baseDate.addDays(i),
          weatherCode: code,
          highC: 25 - i.toDouble(),
          lowC: 14 - (i % 3).toDouble(),
          precipProbabilityMax: i * 8,
        ),
    ],
    utcOffsetSeconds: 7200,
  );
}

void main() {
  testWidgets('home — multiple places show named, tappable city tabs',
      (tester) async {
    final berlin = _loc('berlin', 'Berlin');
    final london = _loc('london', 'London');
    final tokyo = _loc('tokyo', 'Tokyo');

    await goldenAtSizes(
      tester,
      name: 'home_multi',
      theme: _theme,
      sizes: const {'phone': Size(390, 844)},
      home: ProviderScope(
        overrides: [
          settingsProvider.overrideWithBuild(
              (ref, _) => GlassSettings.initial),
          savedLocationsProvider
              .overrideWith((ref) => Stream.value([berlin, london, tokyo])),
          forecastProvider(berlin.id)
              .overrideWithBuild((ref, _) => _forecast(0)),
          forecastProvider(london.id)
              .overrideWithBuild((ref, _) => _forecast(3)),
          forecastProvider(tokyo.id)
              .overrideWithBuild((ref, _) => _forecast(61)),
        ],
        child: const HomeScreen(),
      ),
    );
  });
}
