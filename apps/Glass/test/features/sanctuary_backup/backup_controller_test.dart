import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/sanctuary_backup/backup_config.dart';
import 'package:glass/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:glass/features/settings/data/settings_repository.dart';
import 'package:glass/features/settings/settings_controller.dart';
import 'package:glass/features/weather/domain/geo.dart';
import 'package:glass/features/weather/domain/units.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// End-to-end net for WeatherGlass's wiring: the real serializer + real
/// crypto, driven through the package's BackupController with WeatherGlass's
/// actual config (appId 'weatherglass', appDomain 'weatherglass', context
/// 'weatherglass-backup/v1', and [glassBackupConfig]'s real
/// [afterGlassRestore] cleanup hook).
const _validPhrase =
    'abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon about';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  ProviderContainer makeContainer({
    required AppDatabase database,
    required SecureKeyStore store,
  }) {
    final c = ProviderContainer(overrides: [
      secureKeyStoreProvider.overrideWithValue(store),
      cryptoServiceProvider.overrideWithValue(const DefaultCryptoService()),
      sanctuaryAppDomainProvider.overrideWithValue('weatherglass'),
      appDatabaseProvider.overrideWithValue(database),
      backupSerializerProvider
          .overrideWith((ref) => GlassBackupSerializer(database)),
      sanctuaryBackupConfigProvider.overrideWithValue(glassBackupConfig),
      vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  test(
      'export -> restore round-trips WeatherGlass data and refreshes '
      'settings, places, pending undo, and the pending city selection',
      () async {
    await db.into(db.savedLocations).insert(SavedLocationsCompanion.insert(
          id: 'L1',
          label: 'Berlin',
          lat: 52.52,
          lon: 13.41,
          createdAt: 1000,
        ));

    final srcRepo = SettingsRepository(db);
    await srcRepo.setUnits(UnitSystem.imperial);
    await srcRepo.setPrecisionAndReRound(LocationPrecision.precise);
    await srcRepo.setTheme(OhThemeModePreference.dark);
    await srcRepo.setLastPlaceId('L1');

    final src = makeContainer(
      database: db,
      store:
          InMemorySecureKeyStore(mnemonic: _validPhrase, acknowledged: true),
    );
    final result =
        await src.read(backupControllerProvider.notifier).exportBackup();
    expect(result, isNotNull);
    expect(result!.filename,
        matches(RegExp(r'^weatherglass-backup-\d{4}-\d{2}-\d{2}\.ohbk$')));
    expect(result.bytes.sublist(0, 4), equals([0x4F, 0x48, 0x42, 0x4B]));

    // Restore into a fresh DB with different settings and an empty keychain.
    final db2 = AppDatabase(NativeDatabase.memory());
    addTearDown(db2.close);
    final dstRepo = SettingsRepository(db2);
    await dstRepo.setUnits(UnitSystem.metric);
    await dstRepo.setPrecisionAndReRound(LocationPrecision.coarse);
    await dstRepo.setTheme(OhThemeModePreference.light);

    final dst = makeContainer(
      database: db2,
      store: InMemorySecureKeyStore(),
    );

    // Queue both a pending jump-to-city request and a pending place-removal
    // Undo offer before restore: afterGlassRestore must clear both.
    dst.read(selectedCityIdProvider.notifier).request('stale-id');
    var undoRan = false;
    dst.read(locationsUndoControllerProvider).show(
      message: 'Removed OldPlace',
      onUndo: () async => undoRan = true,
    );
    expect(dst.read(locationsUndoControllerProvider).pending, isNotNull);

    final settingsSub = dst.listen(settingsProvider, (_, _) {});
    final placesSub = dst.listen(savedLocationsProvider, (_, _) {});
    addTearDown(settingsSub.close);
    addTearDown(placesSub.close);

    final outcome = await dst
        .read(backupControllerProvider.notifier)
        .restoreWithPhrase(result.bytes, _validPhrase);
    expect(outcome, RestoreOutcome.success);

    expect(dst.read(selectedCityIdProvider), isNull,
        reason: 'onAfterRestore must clear a stale jump-to-city request');
    expect(dst.read(locationsUndoControllerProvider).pending, isNull,
        reason: 'onAfterRestore must cancel any pending Undo offer');
    expect(undoRan, isFalse,
        reason: 'cancelling Undo must run neither onUndo nor onCommit');

    final restoredSettings = await dst.read(settingsProvider.future);
    expect(restoredSettings.units, UnitSystem.imperial);
    expect(restoredSettings.precision, LocationPrecision.precise);
    expect(restoredSettings.themeMode, ThemeMode.dark);
    expect(restoredSettings.lastPlaceId, 'L1');

    final places = await dst.read(savedLocationsProvider.future);
    expect(places.map((l) => l.id).toSet(), {'L1'});
  });

  test('a non-OHBK blob restores as corruptFile', () async {
    final c = makeContainer(database: db, store: InMemorySecureKeyStore());
    final outcome = await c
        .read(backupControllerProvider.notifier)
        .restoreWithPhrase(Uint8List.fromList(List.filled(64, 0)), _validPhrase);
    expect(outcome, RestoreOutcome.corruptFile);
  });

  test('a backup encrypted for a different appDomain fails to decrypt',
      () async {
    final src = makeContainer(
      database: db,
      store:
          InMemorySecureKeyStore(mnemonic: _validPhrase, acknowledged: true),
    );
    final result =
        await src.read(backupControllerProvider.notifier).exportBackup();

    final db2 = AppDatabase(NativeDatabase.memory());
    addTearDown(db2.close);
    final c = ProviderContainer(overrides: [
      secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
      cryptoServiceProvider.overrideWithValue(const DefaultCryptoService()),
      // No sanctuaryAppDomainProvider override: stays at the null default.
      appDatabaseProvider.overrideWithValue(db2),
      backupSerializerProvider
          .overrideWith((ref) => GlassBackupSerializer(db2)),
      sanctuaryBackupConfigProvider.overrideWithValue(glassBackupConfig),
      vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
    ]);
    addTearDown(c.dispose);

    final outcome = await c
        .read(backupControllerProvider.notifier)
        .restoreWithPhrase(result!.bytes, _validPhrase);

    expect(outcome, RestoreOutcome.wrongPhrase);
  });
}
