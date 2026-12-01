import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/settings/data/settings_repository.dart';
import 'package:glass/features/settings/domain/settings.dart';
import 'package:glass/features/weather/data/locations_repository.dart';
import 'package:glass/features/weather/domain/geo.dart';
import 'package:glass/features/weather/domain/units.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('PRAGMA foreign_keys and ON DELETE CASCADE', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() => db.close());

    test('PRAGMA foreign_keys is enabled on open', () async {
      final row = await db.customSelect('PRAGMA foreign_keys').getSingle();
      expect(row.read<int>('foreign_keys'), 1);
    });

    test('ForecastCache rejects inserts for unknown locationId', () async {
      await expectLater(
        () => db.into(db.forecastCache).insert(
              ForecastCacheCompanion.insert(
                locationId: 'does-not-exist',
                payload: '{}',
                fetchedAt: 1000,
              ),
            ),
        throwsA(isA<SqliteException>()),
      );
    });

    test('deleting a SavedLocation cascades to ForecastCache automatically',
        () async {
      await db.into(db.savedLocations).insert(
            SavedLocationsCompanion.insert(
              id: 'L1',
              label: 'Berlin',
              lat: 52.52,
              lon: 13.41,
              createdAt: 1000,
            ),
          );
      await db.into(db.forecastCache).insert(
            ForecastCacheCompanion.insert(
              locationId: 'L1',
              payload: '{"ok":true}',
              fetchedAt: 2000,
            ),
          );

      // Delete only from saved_locations; SQLite FK cascade removes the cache.
      await (db.delete(db.savedLocations)..where((t) => t.id.equals('L1')))
          .go();

      expect(await db.select(db.forecastCache).get(), isEmpty);
    });
  });

  group('Drift v1 -> v2 schema migration', () {
    test(
        'creates app_settings, cleans orphan cache rows, preserves valid '
        'cache, and installs ON DELETE CASCADE FK', () async {
      // Seed a raw v1 schema (no app_settings, no FK constraint on
      // forecast_cache) before Drift opens and runs onUpgrade(1 -> 2).
      final db = AppDatabase(NativeDatabase.memory(
        setup: (raw) {
          raw.execute('''
            CREATE TABLE saved_locations (
              id TEXT NOT NULL PRIMARY KEY,
              label TEXT NOT NULL,
              sublabel TEXT NULL,
              lat REAL NOT NULL,
              lon REAL NOT NULL,
              is_current INTEGER NOT NULL DEFAULT 0 CHECK (is_current IN (0, 1)),
              sort_order INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL
            );
          ''');
          raw.execute('''
            CREATE TABLE forecast_cache (
              location_id TEXT NOT NULL PRIMARY KEY,
              payload TEXT NOT NULL,
              fetched_at INTEGER NOT NULL
            );
          ''');
          raw.execute('''
            INSERT INTO saved_locations
              (id, label, sublabel, lat, lon, is_current, sort_order, created_at)
            VALUES ('L1', 'Berlin', 'Germany', 52.52, 13.41, 0, 0, 1000);
          ''');
          raw.execute('''
            INSERT INTO forecast_cache (location_id, payload, fetched_at)
            VALUES ('L1', '{"valid":true}', 1500);
          ''');
          raw.execute('''
            INSERT INTO forecast_cache (location_id, payload, fetched_at)
            VALUES ('orphan-id', '{"orphan":true}', 1500);
          ''');
          raw.execute('PRAGMA user_version = 1;');
        },
      ));
      addTearDown(db.close);

      final fkRow = await db.customSelect('PRAGMA foreign_keys').getSingle();
      expect(fkRow.read<int>('foreign_keys'), 1);

      final settings = await SettingsRepository(db).load();
      expect(settings, GlassSettings.initial);

      final cacheRows = await db.select(db.forecastCache).get();
      expect(cacheRows.map((r) => r.locationId).toList(), ['L1'],
          reason: 'orphan cache row is purged while valid cache survives');

      // Deleting the saved location must now cascade to the migrated cache.
      await (db.delete(db.savedLocations)..where((t) => t.id.equals('L1')))
          .go();
      expect(await db.select(db.forecastCache).get(), isEmpty);
    });
  });

  group('SettingsRepository SQLite persistence and SharedPreferences migration',
      () {
    late AppDatabase db;
    late SettingsRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = SettingsRepository(db);
    });

    tearDown(() => db.close());

    test('one-time migration imports legacy SharedPreferences and clears them',
        () async {
      SharedPreferences.setMockInitialValues({
        SettingsPrefsKeys.units: 'imperial',
        SettingsPrefsKeys.precision: 'coarse',
        SettingsPrefsKeys.themeMode: 'dark',
        SettingsPrefsKeys.lastPlaceId: 'L9',
      });
      final prefs = await SharedPreferences.getInstance();

      final migrated = await repo.migrateFromSharedPreferences(prefs);
      expect(migrated, isTrue);

      final loaded = await repo.load();
      expect(loaded.units, UnitSystem.imperial);
      expect(loaded.precision, LocationPrecision.coarse);
      expect(loaded.theme, OhThemeModePreference.dark);
      expect(loaded.lastPlaceId, 'L9');

      // Legacy keys are cleared so migration runs once.
      expect(prefs.getString(SettingsPrefsKeys.units), isNull);
      expect(prefs.getString(SettingsPrefsKeys.precision), isNull);
      expect(prefs.getString(SettingsPrefsKeys.themeMode), isNull);
      expect(prefs.getString(SettingsPrefsKeys.lastPlaceId), isNull);

      final secondRun = await repo.migrateFromSharedPreferences(prefs);
      expect(secondRun, isFalse);
    });

    test('existing SQLite settings win over stale legacy SharedPreferences',
        () async {
      await repo.setUnits(UnitSystem.imperial);
      await repo.setTheme(OhThemeModePreference.light);

      SharedPreferences.setMockInitialValues({
        SettingsPrefsKeys.units: 'metric',
        SettingsPrefsKeys.themeMode: 'dark',
      });
      final prefs = await SharedPreferences.getInstance();

      final migrated = await repo.migrateFromSharedPreferences(prefs);
      expect(migrated, isFalse);

      final loaded = await repo.load();
      expect(loaded.units, UnitSystem.imperial);
      expect(loaded.theme, OhThemeModePreference.light);
      expect(prefs.getString(SettingsPrefsKeys.units), isNull);
    });

    test('individual setters preserve sibling columns without clobbering',
        () async {
      await repo.setUnits(UnitSystem.imperial);
      await repo.setTheme(OhThemeModePreference.dark);
      await repo.setLastPlaceId('L2');
      await repo.setPrecisionAndReRound(LocationPrecision.coarse);

      final loaded = await repo.load();
      expect(loaded.units, UnitSystem.imperial);
      expect(loaded.theme, OhThemeModePreference.dark);
      expect(loaded.lastPlaceId, 'L2');
      expect(loaded.precision, LocationPrecision.coarse);
    });

    test(
        'setPrecisionAndReRound updates precision, coarsens coordinates, and '
        'evicts changed caches atomically', () async {
      final locRepo = LocationsRepository(db);
      final id = await locRepo.add(label: 'Home', lat: 52.524, lon: 13.414);
      await db.into(db.forecastCache).insert(
            ForecastCacheCompanion.insert(
              locationId: id,
              payload: '{"latitude":52.524}',
              fetchedAt: 5000,
            ),
          );

      await repo.setPrecisionAndReRound(LocationPrecision.coarse);

      final loaded = await repo.load();
      expect(loaded.precision, LocationPrecision.coarse);
      final row = await locRepo.byId(id);
      expect((row!.lat, row.lon), (52.5, 13.4));
      expect(await db.select(db.forecastCache).get(), isEmpty);
    });
  });
}
