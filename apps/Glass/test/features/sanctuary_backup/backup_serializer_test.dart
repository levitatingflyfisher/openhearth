import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:glass/features/settings/data/settings_repository.dart';
import 'package:glass/features/weather/domain/geo.dart';
import 'package:glass/features/weather/domain/units.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

void main() {
  late AppDatabase db;
  late SettingsRepository settingsRepo;
  late GlassBackupSerializer serializer;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    settingsRepo = SettingsRepository(db);
    serializer = GlassBackupSerializer(db);
  });

  tearDown(() => db.close());

  Future<void> seedLocation({String id = 'L1'}) async {
    await db.into(db.savedLocations).insert(SavedLocationsCompanion.insert(
          id: id,
          label: 'Berlin',
          sublabel: const Value('Germany'),
          lat: 52.52,
          lon: 13.41,
          isCurrent: const Value(false),
          sortOrder: const Value(0),
          createdAt: 1000,
        ));
  }

  group('BackupSerializer', () {
    test('dumpAll carries app + schemaVersion envelope', () async {
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      expect(json['app'], equals('weatherglass'));
      expect(json['schemaVersion'], equals(db.schemaVersion));
      expect(json['exportedAt'], isNotNull);
    });

    test('dumpAll includes saved locations', () async {
      await seedLocation();
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final tables = json['tables'] as Map<String, dynamic>;
      final locations =
          (tables['savedLocations'] as List).cast<Map<String, dynamic>>();

      expect(locations, hasLength(1));
      expect(locations.single['id'], equals('L1'));
      expect(locations.single['label'], equals('Berlin'));
      expect(locations.single['lat'], equals(52.52));
    });

    test('dumpAll never includes ForecastCache — disposable derived data',
        () async {
      await seedLocation();
      await db.into(db.forecastCache).insert(ForecastCacheCompanion.insert(
            locationId: 'L1',
            payload: '{"raw":"open-meteo json"}',
            fetchedAt: 1000,
          ));

      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final tables = json['tables'] as Map<String, dynamic>;

      expect(tables.containsKey('forecastCache'), isFalse);
      expect(jsonEncode(json), isNot(contains('open-meteo json')));
    });

    test('dumpAll includes a settings snapshot', () async {
      await settingsRepo.setUnits(UnitSystem.imperial);
      await settingsRepo.setPrecisionAndReRound(LocationPrecision.precise);
      await settingsRepo.setTheme(OhThemeModePreference.dark);

      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final settings = json['settings'] as Map<String, dynamic>;

      expect(settings['units'], equals('imperial'));
      expect(settings['precision'], equals('precise'));
      expect(settings['themeMode'], equals('dark'));
    });

    test('restoreAll round-trips saved locations', () async {
      await seedLocation();
      final bytes = await serializer.dumpAll();

      await serializer.restoreAll(bytes);

      final locations = await db.select(db.savedLocations).get();
      expect(locations, hasLength(1));
      expect(locations.single.id, equals('L1'));
      expect(locations.single.label, equals('Berlin'));
      expect(locations.single.lat, equals(52.52));
      expect(locations.single.sublabel, equals('Germany'));
    });

    test('restoreAll round-trips settings', () async {
      await settingsRepo.setUnits(UnitSystem.imperial);
      await settingsRepo.setPrecisionAndReRound(LocationPrecision.precise);
      await settingsRepo.setTheme(OhThemeModePreference.dark);
      await settingsRepo.setLastPlaceId('L1');
      final bytes = await serializer.dumpAll();

      // Simulate a fresh device with defaults before restoring.
      final db2 = AppDatabase(NativeDatabase.memory());
      addTearDown(db2.close);
      final serializer2 = GlassBackupSerializer(db2);
      await serializer2.restoreAll(bytes);

      final restored = await SettingsRepository(db2).load();
      expect(restored.units, equals(UnitSystem.imperial));
      expect(restored.precision, equals(LocationPrecision.precise));
      expect(restored.theme, equals(OhThemeModePreference.dark));
      expect(restored.lastPlaceId, equals('L1'));
    });

    test('restoreAll wipes existing locations before inserting', () async {
      await seedLocation(id: 'old');

      final db2 = AppDatabase(NativeDatabase.memory());
      addTearDown(db2.close);
      final serializer2 = GlassBackupSerializer(db2);
      await db2.into(db2.savedLocations).insert(SavedLocationsCompanion.insert(
            id: 'new',
            label: 'Tokyo',
            lat: 35.68,
            lon: 139.76,
            createdAt: 2000,
          ));
      final otherDump = await serializer2.dumpAll();

      await serializer.restoreAll(otherDump);

      final locations = await db.select(db.savedLocations).get();
      expect(locations.map((l) => l.id).toSet(), {'new'});
    });

    test('restoreAll clears the forecast cache (it is not part of the backup)',
        () async {
      await seedLocation();
      await db.into(db.forecastCache).insert(ForecastCacheCompanion.insert(
            locationId: 'L1',
            payload: '{}',
            fetchedAt: 1000,
          ));
      final bytes = await serializer.dumpAll();

      await serializer.restoreAll(bytes);

      final cache = await db.select(db.forecastCache).get();
      expect(cache, isEmpty);
    });

    test('dumpAll adds createdAt ADDITIVELY, keeping every legacy key',
        () async {
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

      // The v0.2.0 stamp preview/staleness copy needs...
      expect(DateTime.tryParse(json['createdAt'] as String), isNotNull);
      // ...WITHOUT dropping any key the shipped app reads (wire-compat:
      // an old install must still restore backups made by this build).
      expect(json['app'], 'weatherglass');
      expect(json['schemaVersion'], db.schemaVersion);
      expect(json['exportedAt'], json['createdAt']);
      expect(json['tables'], isA<Map<String, dynamic>>());
      expect(json['settings'], isA<Map<String, dynamic>>());
    });

    test('a legacy blob (no createdAt) still restores — tolerant unwrap',
        () async {
      // Byte-for-byte the shape every shipped WeatherGlass build wrote:
      // app/schemaVersion/exportedAt/tables/settings, no createdAt.
      final legacy = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 1,
        'exportedAt': '2026-01-01T00:00:00.000Z',
        'tables': {
          'savedLocations': [
            {
              'id': 'legacy1',
              'label': 'Oslo',
              'sublabel': null,
              'lat': 59.91,
              'lon': 10.75,
              'isCurrent': false,
              'sortOrder': 0,
              'createdAt': 500,
            },
          ],
        },
        'settings': {'units': 'metric', 'precision': 'coarse',
            'themeMode': 'light'},
      })));

      await serializer.restoreAll(legacy);

      final locations = await db.select(db.savedLocations).get();
      expect(locations.single.id, 'legacy1');
      expect(locations.single.label, 'Oslo');
      expect((await settingsRepo.load()).units, UnitSystem.metric);
      expect((await settingsRepo.load()).precision, LocationPrecision.coarse);
      expect(locations.single.lat, 59.9);
      expect(locations.single.lon, 10.8);
    });

    test('restoreAll rejects a backup from a different app', () async {
      final payload = jsonEncode({
        'app': 'lullaby',
        'schemaVersion': 1,
        'exportedAt': DateTime.now().toIso8601String(),
        'tables': {'savedLocations': <dynamic>[]},
        'settings': <String, dynamic>{},
      });
      final bytes = Uint8List.fromList(utf8.encode(payload));

      // BackupEnvelope.unwrap reports a mismatched app as FormatException
      // (v0.1.0's hand-rolled check threw BackupFormatException).
      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('restoreAll rejects a future schema version', () async {
      final payload = jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 999,
        'exportedAt': DateTime.now().toIso8601String(),
        'tables': {'savedLocations': <dynamic>[]},
        'settings': <String, dynamic>{},
      });
      final bytes = Uint8List.fromList(utf8.encode(payload));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<BackupSchemaException>()),
      );
    });

    test('restoreAll rejects missing schemaVersion', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'weatherglass',
        'tables': {'savedLocations': <dynamic>[]},
        'settings': <String, dynamic>{},
      })));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('restoreAll rejects missing tables key', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 1,
        'settings': <String, dynamic>{},
      })));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('restoreAll rejects missing settings key', () async {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 1,
        'tables': {'savedLocations': <dynamic>[]},
      })));

      expect(
        () => serializer.restoreAll(bytes),
        throwsA(isA<FormatException>()),
      );
    });

    test('a rejected restore never touches existing data (fail closed)',
        () async {
      await seedLocation();
      await settingsRepo.setUnits(UnitSystem.imperial);

      final badPayload = jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 999,
        'tables': {'savedLocations': <dynamic>[]},
        'settings': {'units': 'metric'},
      });
      final bytes = Uint8List.fromList(utf8.encode(badPayload));

      await expectLater(
        () => serializer.restoreAll(bytes),
        throwsA(isA<BackupSchemaException>()),
      );

      final locations = await db.select(db.savedLocations).get();
      expect(locations, hasLength(1), reason: 'original data must survive');
      expect((await settingsRepo.load()).units, equals(UnitSystem.imperial),
          reason: 'original settings must survive');
    });

    test('dumpAll explicitly serializes resolved defaults when no row exists',
        () async {
      final bytes = await serializer.dumpAll();
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final settings = json['settings'] as Map<String, dynamic>;

      expect(settings['units'], 'metric');
      expect(settings['precision'], 'balanced');
      expect(settings['themeMode'], 'system');
      expect(settings.containsKey('lastPlaceId'), isTrue);
      expect(settings['lastPlaceId'], isNull);
    });

    test(
        'restoreAll of a default backup overwrites non-default settings on '
        'the receiving device', () async {
      // Source has untouched defaults.
      final defaultDump = await serializer.dumpAll();

      // Receiving device has non-default settings and a remembered place.
      final dstDb = AppDatabase(NativeDatabase.memory());
      addTearDown(dstDb.close);
      final dstRepo = SettingsRepository(dstDb);
      await dstRepo.setUnits(UnitSystem.imperial);
      await dstRepo.setPrecisionAndReRound(LocationPrecision.precise);
      await dstRepo.setTheme(OhThemeModePreference.dark);
      await dstRepo.setLastPlaceId('old-place');

      await GlassBackupSerializer(dstDb).restoreAll(defaultDump);

      final restored = await dstRepo.load();
      expect(restored.units, UnitSystem.metric);
      expect(restored.precision, LocationPrecision.balanced);
      expect(restored.theme, OhThemeModePreference.system);
      expect(restored.lastPlaceId, isNull);
    });

    test('restoreAll re-rounds restored coordinates to the restored precision',
        () async {
      final blob = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 2,
        'exportedAt': '2026-06-01T00:00:00.000Z',
        'createdAt': '2026-06-01T00:00:00.000Z',
        'tables': {
          'savedLocations': [
            {
              'id': 'fine1',
              'label': 'Berlin',
              'sublabel': null,
              'lat': 52.524,
              'lon': 13.414,
              'isCurrent': false,
              'sortOrder': 0,
              'createdAt': 1000,
            },
          ],
        },
        'settings': {
          'units': 'metric',
          'precision': 'coarse',
          'themeMode': 'system',
        },
      })));

      await serializer.restoreAll(blob);

      final row = await db.select(db.savedLocations).getSingle();
      expect((row.lat, row.lon), (52.5, 13.4));
      expect((await settingsRepo.load()).precision, LocationPrecision.coarse);
    });

    test(
        'restoreAll rolls back both SavedLocations and AppSettings atomically '
        'if SQLite insert fails mid-transaction', () async {
      await seedLocation(id: 'original');
      await settingsRepo.setUnits(UnitSystem.imperial);
      await settingsRepo.setTheme(OhThemeModePreference.dark);

      // Duplicate primary key 'dup' passes shape checks but violates SQLite PK
      // mid-transaction, proving settings and locations roll back together.
      final duplicatePkBlob = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 2,
        'exportedAt': '2026-06-01T00:00:00.000Z',
        'tables': {
          'savedLocations': [
            {
              'id': 'dup',
              'label': 'One',
              'sublabel': null,
              'lat': 10.0,
              'lon': 20.0,
              'isCurrent': false,
              'sortOrder': 0,
              'createdAt': 1,
            },
            {
              'id': 'dup',
              'label': 'Two',
              'sublabel': null,
              'lat': 11.0,
              'lon': 21.0,
              'isCurrent': false,
              'sortOrder': 1,
              'createdAt': 2,
            },
          ],
        },
        'settings': {
          'units': 'metric',
          'precision': 'coarse',
          'themeMode': 'light',
        },
      })));

      await expectLater(
        () => serializer.restoreAll(duplicatePkBlob),
        throwsA(anything),
      );

      final locations = await db.select(db.savedLocations).get();
      expect(locations.map((l) => l.id).toList(), ['original']);
      final settings = await settingsRepo.load();
      expect(settings.units, UnitSystem.imperial);
      expect(settings.theme, OhThemeModePreference.dark);
    });
  });

  group('describeBackup (PreviewableBackupSerializer)', () {
    test('describes a valid backup without writing anything', () async {
      await seedLocation();
      await settingsRepo.setUnits(UnitSystem.imperial);
      final bytes = await serializer.dumpAll();

      // Wipe, then describe — a dry run must not resurrect anything.
      await db.delete(db.savedLocations).go();
      final manifest = await serializer.describeBackup(bytes);

      expect(manifest.appId, 'weatherglass');
      expect(manifest.schemaVersion, db.schemaVersion);
      expect(manifest.createdAt, isNotNull);
      expect(manifest.tableCounts['savedLocations'], 1);
      expect(await db.select(db.savedLocations).get(), isEmpty,
          reason: 'describe must never write');
    });

    test('reads createdAt from a legacy exportedAt stamp', () async {
      final legacy = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'weatherglass',
        'schemaVersion': 1,
        'exportedAt': '2026-01-01T00:00:00.000Z',
        'tables': {'savedLocations': <dynamic>[]},
        'settings': <String, dynamic>{},
      })));

      final manifest = await serializer.describeBackup(legacy);
      expect(manifest.createdAt, DateTime.utc(2026, 1, 1));
    });

    test('shares restoreAll\'s gate: rejects exactly what restore rejects',
        () async {
      Uint8List blob(Map<String, dynamic> json) =>
          Uint8List.fromList(utf8.encode(jsonEncode(json)));

      // Wrong app.
      await expectLater(
        () => serializer.describeBackup(blob({
          'app': 'lullaby',
          'schemaVersion': 1,
          'tables': {'savedLocations': <dynamic>[]},
          'settings': <String, dynamic>{},
        })),
        throwsA(isA<FormatException>()),
      );
      // Future schema.
      await expectLater(
        () => serializer.describeBackup(blob({
          'app': 'weatherglass',
          'schemaVersion': 999,
          'tables': {'savedLocations': <dynamic>[]},
          'settings': <String, dynamic>{},
        })),
        throwsA(isA<BackupSchemaException>()),
      );
      // Missing tables.
      await expectLater(
        () => serializer.describeBackup(blob({
          'app': 'weatherglass',
          'schemaVersion': 1,
          'settings': <String, dynamic>{},
        })),
        throwsA(isA<FormatException>()),
      );
      // Missing settings.
      await expectLater(
        () => serializer.describeBackup(blob({
          'app': 'weatherglass',
          'schemaVersion': 1,
          'tables': {'savedLocations': <dynamic>[]},
        })),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
