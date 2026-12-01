import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/settings/domain/settings.dart';
import 'package:glass/features/settings/settings_controller.dart';
import 'package:glass/features/weather/data/models.dart';
import 'package:glass/features/weather/presentation/forecast_view.dart';
import 'package:glass/shared/theme/app_theme.dart';

const _loc = SavedLocation(
  id: 'b',
  label: 'Berlin',
  sublabel: null,
  lat: 52.52,
  lon: 13.41,
  isCurrent: false,
  sortOrder: 0,
  createdAt: 0,
);

Forecast _forecast() {
  const baseDate = WallDate(2026, 6, 25);
  const baseTime = WallDateTime(2026, 6, 25);
  return Forecast(
    current: const CurrentConditions(
        time: WallDateTime(2026, 6, 25, 14),
        temperatureC: 20,
        apparentC: 20,
        weatherCode: 0,
        isDay: true,
        windKmh: 5,
        humidity: 50,
        precipMm: 0),
    hourly: [
      for (var i = 0; i < 48; i++)
        HourlyPoint(
            time: baseTime.addHours(i),
            temperatureC: 18.0 + i % 5,
            precipProbability: 40,
            weatherCode: 0),
    ],
    daily: [
      for (var i = 0; i < 7; i++)
        DailyPoint(
            date: baseDate.addDays(i),
            weatherCode: 0,
            highC: 22,
            lowC: 12,
            precipProbabilityMax: 0),
    ],
    utcOffsetSeconds: 0,
  );
}

Future<HourlyPainter> _painterAt(WidgetTester tester, double scale) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      settingsProvider.overrideWithBuild((ref, _) => GlassSettings.initial),
      forecastProvider(_loc.id).overrideWithBuild((ref, _) => _forecast()),
    ],
    child: MaterialApp(
      theme: AppTheme.light,
      builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: const Scaffold(body: ForecastView(location: _loc)),
    ),
  ));
  await tester.pumpAndSettle();
  final paint = tester.widget<CustomPaint>(find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is HourlyPainter));
  return paint.painter! as HourlyPainter;
}

/// audit visual-display-05, mind-in-mind-08: the hourly graph's numerals
/// were painted at literal 13/11/9.5 px with no textScaler and no font
/// family, so they ignored the reader's text size and fell back to the
/// platform sans beside Nunito and Lora.
void main() {
  testWidgets('the graph takes the reader\'s text scale', (tester) async {
    final at1 = await _painterAt(tester, 1.0);
    final at13 = await _painterAt(tester, 1.3);
    expect(at13.textScaler, const TextScaler.linear(1.3));
    expect(at13.bandScale, greaterThan(at1.bandScale),
        reason: 'the bands grow with the text, so labels do not collide');
  });

  testWidgets('the graph paints in the app\'s type, on the ladder',
      (tester) async {
    final p = await _painterAt(tester, 1.0);
    for (final s in [p.valueStyle, p.labelStyle]) {
      expect(s.fontFamily, 'packages/openhearth_design/Nunito');
      expect(s.fontSize, greaterThanOrEqualTo(13),
          reason: 'nothing below the ladder\'s smallest step');
    }
  });

  // Contest 9 ruling: the curve was re-fitted to each window's own min and
  // max, so a one-degree day drew the same swing as a twenty-degree one.
  // The band is anchored to today's range, with today's high and low drawn
  // as two labelled references.
  testWidgets('the curve is anchored to today\'s high and low', (tester) async {
    final p = await _painterAt(tester, 1.0);
    expect(p.dayHighC, 22);
    expect(p.dayLowC, 12);
    expect(p.yFor(22), closeTo(p.curveTop, 0.01));
    expect(p.yFor(12), closeTo(p.curveBottom, 0.01));
    // Window temperatures run 18-22; 18 sits 60% down the band, not at
    // the bottom as a window fit would put it.
    expect(p.yFor(18),
        closeTo(p.curveTop + 0.4 * (p.curveBottom - p.curveTop), 0.01));
    expect(p.referenceLabels, ['High 22°', 'Low 12°']);
    // The dashed references are named in words above the graph.
    expect(find.text('Dashed lines: today’s high 22° and low 12°'),
        findsOneWidget);
  });
}
