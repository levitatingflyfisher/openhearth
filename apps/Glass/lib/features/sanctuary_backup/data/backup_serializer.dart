import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/storage/app_database.dart';
import '../../settings/data/settings_repository.dart';
import '../../weather/domain/geo.dart';
import '../../weather/domain/units.dart';

/// Serializes WeatherGlass's user data to/from a JSON [Uint8List] for
/// encrypted backup via sanctuary_backup_ui.
///
/// **Scope: SavedLocations + AppSettings. ForecastCache is deliberately
/// excluded.** The forecast cache is disposable derived data (raw Open-Meteo
/// JSON, re-fetched automatically the next time a saved place is viewed).
/// Saved places and durable household settings (`units`, `precision`,
/// `themeMode`, `lastPlaceId`) live together in Drift SQLite so `restoreAll`
/// replaces both inside one atomic transaction.
class GlassBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  static const _appId = 'weatherglass';

  final AppDatabase _db;
  final SharedPreferences? _legacyPrefs;

  const GlassBackupSerializer(this._db, {SharedPreferences? legacyPrefs})
      : _legacyPrefs = legacyPrefs;

  /// Reads saved places and resolved settings and returns the JSON payload as
  /// bytes. Always serializes explicit resolved default values so restoring on
  /// a device with non-default settings overwrites them cleanly.
  @override
  Future<Uint8List> dumpAll() async {
    final allLocations = await _db.select(_db.savedLocations).get();
    final settings = await SettingsRepository(_db).readOrLegacy(_legacyPrefs);

    final stamp = DateTime.now().toUtc().toIso8601String();
    final payload = <String, dynamic>{
      'app': _appId,
      'schemaVersion': _db.schemaVersion,
      'exportedAt': stamp,
      'createdAt': stamp,
      'tables': {
        'savedLocations': allLocations.map((r) => r.toJson()).toList(),
      },
      'settings': {
        'units': settings.units.name,
        'precision': settings.precision.name,
        'themeMode': settings.theme.storageValue,
        'lastPlaceId': settings.lastPlaceId,
      },
    };

    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }

  /// Dry-run parse behind preview-before-restore and export verify-by-read-back:
  /// validates identically to [restoreAll] and reports row counts without
  /// writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    _requireContent(_unwrap(plaintext).payload);
    return BackupEnvelope.describe(plaintext);
  }

  static ({
    List<Map<String, dynamic>> locations,
    UnitSystem units,
    LocationPrecision precision,
    OhThemeModePreference theme,
    String? lastPlaceId,
  }) _requireContent(Map<String, Object?> payload) {
    final tables = payload['tables'];
    if (tables is! Map<String, dynamic>) {
      throw const FormatException('Missing tables in backup payload');
    }
    final settings = payload['settings'];
    if (settings is! Map<String, dynamic>) {
      throw const FormatException('Missing settings in backup payload');
    }

    final rawLocations = tables['savedLocations'];
    final List<Map<String, dynamic>> locations;
    if (rawLocations == null) {
      locations = const [];
    } else if (rawLocations is List) {
      locations = [
        for (final item in rawLocations)
          if (item is Map<String, dynamic>)
            item
          else
            throw const FormatException('Invalid savedLocations row in backup'),
      ];
    } else {
      throw const FormatException('Invalid savedLocations table in backup');
    }

    for (final row in locations) {
      if (row['id'] is! String ||
          row['label'] is! String ||
          (row['sublabel'] != null && row['sublabel'] is! String) ||
          row['lat'] is! num ||
          row['lon'] is! num ||
          (row['isCurrent'] != null && row['isCurrent'] is! bool) ||
          (row['sortOrder'] != null && row['sortOrder'] is! int) ||
          row['createdAt'] is! int) {
        throw const FormatException('Malformed savedLocations row in backup');
      }
    }

    String? optionalString(String key) {
      final value = settings[key];
      if (value == null) return null;
      if (value is! String) {
        throw FormatException('Invalid settings.$key value in backup');
      }
      return value;
    }

    return (
      locations: locations,
      units: UnitSystem.fromName(optionalString('units')),
      precision: LocationPrecision.fromName(optionalString('precision')),
      theme: OhThemeModePreference.fromStorage(optionalString('themeMode')),
      lastPlaceId: optionalString('lastPlaceId'),
    );
  }

  UnwrappedBackup _unwrap(Uint8List data) => BackupEnvelope.unwrap(
        data,
        expectedAppId: _appId,
        currentSchemaVersion: _db.schemaVersion,
      );

  /// Destructively replaces saved places, clears cached forecasts (via FK
  /// cascade), and replaces durable household settings inside one atomic
  /// SQLite transaction.
  ///
  /// Every restored location's coordinates are re-rounded to the restored
  /// [LocationPrecision] so no restored row can be finer than the restored
  /// privacy setting.
  @override
  Future<void> restoreAll(Uint8List data) async {
    final content = _requireContent(_unwrap(data).payload);

    await _db.transaction(() async {
      // Deleting SavedLocations cascades to ForecastCache via FK ON DELETE CASCADE.
      await _db.delete(_db.savedLocations).go();

      await _db.into(_db.appSettings).insertOnConflictUpdate(
            AppSettingsCompanion.insert(
              id: const Value(SettingsRepository.rowId),
              units: Value(content.units.name),
              precision: Value(content.precision.name),
              themeMode: Value(content.theme.storageValue),
              lastPlaceId: Value(content.lastPlaceId),
            ),
          );

      for (final row in content.locations) {
        final (lat, lon) = roundForPrecision(
          (row['lat'] as num).toDouble(),
          (row['lon'] as num).toDouble(),
          content.precision,
        );
        await _db.into(_db.savedLocations).insert(
              SavedLocationsCompanion.insert(
                id: row['id'] as String,
                label: row['label'] as String,
                sublabel: Value(row['sublabel'] as String?),
                lat: lat,
                lon: lon,
                isCurrent: Value(row['isCurrent'] as bool? ?? false),
                sortOrder: Value(row['sortOrder'] as int? ?? 0),
                createdAt: row['createdAt'] as int,
              ),
            );
      }
    });
  }
}
