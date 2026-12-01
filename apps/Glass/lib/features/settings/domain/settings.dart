// lib/features/settings/domain/settings.dart
import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:glass/features/weather/domain/geo.dart';
import 'package:glass/features/weather/domain/units.dart';

/// Legacy [SharedPreferences] keys retained solely for one-time migration
/// from v1 installs into Drift SQLite (`AppSettings`).
abstract final class SettingsPrefsKeys {
  static const units = 'units';
  static const precision = 'precision';
  static const themeMode = 'themeMode';

  /// The saved place Home showed last, so a relaunch opens on it.
  static const lastPlaceId = 'lastPlaceId';
}

const _unsetLastPlaceId = Object();

/// The household's preferences. All local; nothing leaves the device, and none
/// of these alter the request shape sent to the provider.
@immutable
class GlassSettings {
  const GlassSettings({
    required this.units,
    required this.precision,
    required this.theme,
    this.lastPlaceId,
  });

  final UnitSystem units;
  final LocationPrecision precision;

  /// Light, dark, or follow the phone (the fleet default). Stored as its
  /// [OhThemeModePreference.storageValue], which matches the backup wire value.
  final OhThemeModePreference theme;

  /// The saved place Home showed last, so a relaunch opens on it.
  final String? lastPlaceId;

  ThemeMode get themeMode => theme.themeMode;

  static const initial = GlassSettings(
    units: UnitSystem.metric,
    precision: LocationPrecision.balanced,
    theme: OhThemeModePreference.defaultValue,
    lastPlaceId: null,
  );

  GlassSettings copyWith({
    UnitSystem? units,
    LocationPrecision? precision,
    OhThemeModePreference? theme,
    Object? lastPlaceId = _unsetLastPlaceId,
  }) =>
      GlassSettings(
        units: units ?? this.units,
        precision: precision ?? this.precision,
        theme: theme ?? this.theme,
        lastPlaceId: identical(lastPlaceId, _unsetLastPlaceId)
            ? this.lastPlaceId
            : lastPlaceId as String?,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GlassSettings &&
          units == other.units &&
          precision == other.precision &&
          theme == other.theme &&
          lastPlaceId == other.lastPlaceId;

  @override
  int get hashCode => Object.hash(units, precision, theme, lastPlaceId);
}
