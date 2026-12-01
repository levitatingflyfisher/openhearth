// lib/features/settings/data/settings_repository.dart
import 'package:drift/drift.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/settings/domain/settings.dart';
import 'package:glass/features/weather/domain/geo.dart';
import 'package:glass/features/weather/domain/units.dart';

/// Persists durable household settings (`units`, `precision`, `themeMode`,
/// `lastPlaceId`) in Drift SQLite alongside `SavedLocations` so privacy
/// precision updates and backup restores run in single atomic transactions.
class SettingsRepository {
  SettingsRepository(this._db);

  final AppDatabase _db;

  /// Primary key of the singleton settings row.
  static const int rowId = 1;

  static GlassSettings fromRow(AppSettingsRow? row) {
    if (row == null) return GlassSettings.initial;
    return GlassSettings(
      units: UnitSystem.fromName(row.units),
      precision: LocationPrecision.fromName(row.precision),
      theme: OhThemeModePreference.fromStorage(row.themeMode),
      lastPlaceId: row.lastPlaceId,
    );
  }

  static GlassSettings fromLegacyPrefs(SharedPreferences prefs) =>
      GlassSettings(
        units: UnitSystem.fromName(prefs.getString(SettingsPrefsKeys.units)),
        precision: LocationPrecision.fromName(
          prefs.getString(SettingsPrefsKeys.precision),
        ),
        theme: OhThemeModePreference.fromStorage(
          prefs.getString(SettingsPrefsKeys.themeMode),
        ),
        lastPlaceId: prefs.getString(SettingsPrefsKeys.lastPlaceId),
      );

  Future<AppSettingsRow?> _readRow() =>
      (_db.select(_db.appSettings)..where((t) => t.id.equals(rowId)))
          .getSingleOrNull();

  Future<GlassSettings> load() async => fromRow(await _readRow());

  /// Read-only lookup used by paths that must not write (such as the move
  /// page export): prefers SQLite, falling back to legacy [SharedPreferences]
  /// if no SQLite settings row exists yet.
  Future<GlassSettings> readOrLegacy(SharedPreferences? legacyPrefs) async {
    final row = await _readRow();
    if (row != null) return fromRow(row);
    if (legacyPrefs != null) return fromLegacyPrefs(legacyPrefs);
    return GlassSettings.initial;
  }

  Stream<GlassSettings> watch() =>
      (_db.select(_db.appSettings)..where((t) => t.id.equals(rowId)))
          .watchSingleOrNull()
          .map(fromRow);

  Future<void> setUnits(UnitSystem units) {
    return _db.into(_db.appSettings).insert(
          AppSettingsCompanion(
            id: const Value(rowId),
            units: Value(units.name),
          ),
          onConflict: DoUpdate(
            (_) => AppSettingsCompanion(units: Value(units.name)),
          ),
        );
  }

  Future<void> setTheme(OhThemeModePreference theme) {
    return _db.into(_db.appSettings).insert(
          AppSettingsCompanion(
            id: const Value(rowId),
            themeMode: Value(theme.storageValue),
          ),
          onConflict: DoUpdate(
            (_) => AppSettingsCompanion(themeMode: Value(theme.storageValue)),
          ),
        );
  }

  Future<void> setLastPlaceId(String? placeId) {
    return _db.into(_db.appSettings).insert(
          AppSettingsCompanion(
            id: const Value(rowId),
            lastPlaceId: Value(placeId),
          ),
          onConflict: DoUpdate(
            (_) => AppSettingsCompanion(lastPlaceId: Value(placeId)),
          ),
        );
  }

  /// Atomically updates `precision`, coarsens every saved place to the new
  /// grid, and evicts any cached forecast whose stored coordinates changed.
  Future<void> setPrecisionAndReRound(LocationPrecision precision) {
    return _db.transaction(() async {
      await _db.into(_db.appSettings).insert(
            AppSettingsCompanion(
              id: const Value(rowId),
              precision: Value(precision.name),
            ),
            onConflict: DoUpdate(
              (_) => AppSettingsCompanion(precision: Value(precision.name)),
            ),
          );
      final rows = await _db.select(_db.savedLocations).get();
      for (final r in rows) {
        final (lat, lon) = roundForPrecision(r.lat, r.lon, precision);
        if (lat == r.lat && lon == r.lon) continue;
        await (_db.update(_db.savedLocations)..where((t) => t.id.equals(r.id)))
            .write(SavedLocationsCompanion(lat: Value(lat), lon: Value(lon)));
        await (_db.delete(_db.forecastCache)
              ..where((t) => t.locationId.equals(r.id)))
            .go();
      }
    });
  }

  /// One-time migration of legacy v1 [SharedPreferences] keys into SQLite.
  ///
  /// Does nothing when none of the legacy keys are present. If SQLite already
  /// has an `AppSettings` row, SQLite remains authoritative and legacy keys
  /// are simply cleared. Returns true when legacy values were imported into
  /// SQLite.
  Future<bool> migrateFromSharedPreferences(SharedPreferences prefs) async {
    final legacyUnits = prefs.getString(SettingsPrefsKeys.units);
    final legacyPrecision = prefs.getString(SettingsPrefsKeys.precision);
    final legacyTheme = prefs.getString(SettingsPrefsKeys.themeMode);
    final legacyLastPlace = prefs.getString(SettingsPrefsKeys.lastPlaceId);
    if (legacyUnits == null &&
        legacyPrecision == null &&
        legacyTheme == null &&
        legacyLastPlace == null) {
      return false;
    }

    final imported = await _db.transaction(() async {
      final existing = await _readRow();
      if (existing != null) return false;
      final resolved = fromLegacyPrefs(prefs);
      await _db.into(_db.appSettings).insert(
            AppSettingsCompanion.insert(
              id: const Value(rowId),
              units: Value(resolved.units.name),
              precision: Value(resolved.precision.name),
              themeMode: Value(resolved.theme.storageValue),
              lastPlaceId: Value(resolved.lastPlaceId),
            ),
          );
      return true;
    });

    await prefs.remove(SettingsPrefsKeys.units);
    await prefs.remove(SettingsPrefsKeys.precision);
    await prefs.remove(SettingsPrefsKeys.themeMode);
    await prefs.remove(SettingsPrefsKeys.lastPlaceId);
    return imported;
  }
}
