// lib/features/weather/data/models.dart
import 'dart:math' as math;

import 'package:glass/features/weather/domain/wall_time.dart';
import 'package:glass/features/weather/domain/weather_code.dart';

export 'package:glass/features/weather/domain/wall_time.dart';

/// A place from the geocoding search (also the shape we store as a saved
/// location). Coordinates here are the *raw* geocoder result; they are rounded
/// at the boundary before being persisted or queried.
class GeoPlace {
  const GeoPlace({
    required this.name,
    required this.latitude,
    required this.longitude,
    this.admin1,
    this.country,
    this.countryCode,
  });

  final String name;
  final double latitude;
  final double longitude;
  final String? admin1; // state/region
  final String? country;
  final String? countryCode;

  /// "State of Berlin, Germany" — the secondary line under the place name.
  String get region => [admin1, country].whereType<String>().join(', ');

  factory GeoPlace.fromGeocoding(Map<String, dynamic> j) => GeoPlace(
        name: j['name'] as String,
        latitude: (j['latitude'] as num).toDouble(),
        longitude: (j['longitude'] as num).toDouble(),
        admin1: j['admin1'] as String?,
        country: j['country'] as String?,
        countryCode: j['country_code'] as String?,
      );
}

/// Current conditions slice of a forecast.
class CurrentConditions {
  const CurrentConditions({
    required this.time,
    required this.temperatureC,
    required this.apparentC,
    required this.weatherCode,
    required this.isDay,
    required this.windKmh,
    required this.humidity,
    required this.precipMm,
  });

  final WallDateTime time; // location-local civil wall clock
  final double temperatureC;
  final double apparentC;
  final int weatherCode;
  final bool isDay;
  final double windKmh;
  final int humidity;
  final double precipMm;

  WeatherCondition get condition => conditionFromWmo(weatherCode);
}

/// One hour of the hourly forecast.
class HourlyPoint {
  const HourlyPoint({
    required this.time,
    required this.temperatureC,
    required this.precipProbability,
    required this.weatherCode,
  });
  final WallDateTime time;
  final double temperatureC;
  final int precipProbability;
  final int weatherCode;
  WeatherCondition get condition => conditionFromWmo(weatherCode);
}

/// One day of the daily forecast.
class DailyPoint {
  const DailyPoint({
    required this.date,
    required this.weatherCode,
    required this.highC,
    required this.lowC,
    required this.precipProbabilityMax,
    this.sunrise,
    this.sunset,
  });
  final WallDate date;
  final int weatherCode;
  final double highC;
  final double lowC;
  final int precipProbabilityMax;
  final WallDateTime? sunrise;
  final WallDateTime? sunset;
  WeatherCondition get condition => conditionFromWmo(weatherCode);
}

/// A full forecast for one location.
class Forecast {
  const Forecast({
    required this.current,
    required this.hourly,
    required this.daily,
    required this.utcOffsetSeconds,
    this.fetchedAt,
    this.stale = false,
  });

  final CurrentConditions current;
  final List<HourlyPoint> hourly;
  final List<DailyPoint> daily;
  final int utcOffsetSeconds;

  /// When this forecast was fetched from Open-Meteo (null when unknown, e.g.
  /// a forecast built in a test).
  final DateTime? fetchedAt;

  /// True when a fresh fetch just failed and this is the cached copy served
  /// instead, so the screen says how old it is.
  final bool stale;

  Forecast withFreshness({required DateTime? fetchedAt, required bool stale}) =>
      Forecast(
        current: current,
        hourly: hourly,
        daily: daily,
        utcOffsetSeconds: utcOffsetSeconds,
        fetchedAt: fetchedAt,
        stale: stale,
      );

  /// Parse Open-Meteo's `/v1/forecast` response (parallel arrays). Times are
  /// the location's local wall clock (we requested `timezone=auto`), so they
  /// are parsed into zone-free [WallDateTime] / [WallDate] values and never
  /// timezone-shifted.
  factory Forecast.fromJson(Map<String, dynamic> j) {
    WallDateTime? parseOpt(String? s) =>
        (s == null) ? null : WallDateTime.parse(s);

    final c = j['current'] as Map<String, dynamic>;
    final current = CurrentConditions(
      time: WallDateTime.parse(c['time'] as String),
      temperatureC: (c['temperature_2m'] as num).toDouble(),
      apparentC: (c['apparent_temperature'] as num).toDouble(),
      weatherCode: (c['weather_code'] as num).toInt(),
      isDay: (c['is_day'] as num).toInt() == 1,
      windKmh: (c['wind_speed_10m'] as num).toDouble(),
      humidity: (c['relative_humidity_2m'] as num).toInt(),
      precipMm: (c['precipitation'] as num?)?.toDouble() ?? 0,
    );

    // The parallel arrays are untrusted provider output: clamp every loop to
    // the SHORTEST array so a length mismatch degrades to a shorter forecast
    // instead of a RangeError (which, cached, would re-throw on every read).
    int shortest(List<List<dynamic>> arrays) =>
        arrays.map((a) => a.length).reduce(math.min);

    final h = j['hourly'] as Map<String, dynamic>;
    final ht = (h['time'] as List).cast<String>();
    final htemp = (h['temperature_2m'] as List);
    final hpp = (h['precipitation_probability'] as List);
    final hcode = (h['weather_code'] as List);
    final hn = shortest([ht, htemp, hpp, hcode]);
    final hourly = [
      for (var i = 0; i < hn; i++)
        HourlyPoint(
          time: WallDateTime.parse(ht[i]),
          temperatureC: (htemp[i] as num).toDouble(),
          precipProbability: (hpp[i] as num?)?.toInt() ?? 0,
          weatherCode: (hcode[i] as num).toInt(),
        ),
    ];

    final d = j['daily'] as Map<String, dynamic>;
    final dt = (d['time'] as List).cast<String>();
    final dcode = (d['weather_code'] as List);
    final dmax = (d['temperature_2m_max'] as List);
    final dmin = (d['temperature_2m_min'] as List);
    final dpp = (d['precipitation_probability_max'] as List);
    final dsr = (d['sunrise'] as List?)?.cast<String?>();
    final dss = (d['sunset'] as List?)?.cast<String?>();
    final dn = shortest([dt, dcode, dmax, dmin, dpp]);
    // Sunrise/sunset are optional extras: a short one drops that day's sun
    // times (null) rather than shortening the whole forecast.
    String? at(List<String?>? a, int i) =>
        (a != null && i < a.length) ? a[i] : null;
    final daily = [
      for (var i = 0; i < dn; i++)
        DailyPoint(
          date: WallDate.parse(dt[i]),
          weatherCode: (dcode[i] as num).toInt(),
          highC: (dmax[i] as num).toDouble(),
          lowC: (dmin[i] as num).toDouble(),
          precipProbabilityMax: (dpp[i] as num?)?.toInt() ?? 0,
          sunrise: parseOpt(at(dsr, i)),
          sunset: parseOpt(at(dss, i)),
        ),
    ];

    return Forecast(
      current: current,
      hourly: hourly,
      daily: daily,
      utcOffsetSeconds: (j['utc_offset_seconds'] as num?)?.toInt() ?? 0,
    );
  }
}
