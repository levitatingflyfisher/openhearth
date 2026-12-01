import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/settings/data/settings_repository.dart';
import 'package:glass/features/settings/settings_controller.dart';
import 'package:openhearth_design/openhearth_design.dart';

/// The theme is light / dark / follow the phone (openhearth_design's
/// OhThemeModePreference), default follow the phone, persisted in Drift SQLite
/// (`AppSettings.themeMode`) using `OhThemeModePreference.storageValue`.
void main() {
  Future<(ProviderContainer, AppDatabase)> containerWith(
      String? storedTheme) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    if (storedTheme != null) {
      await db.into(db.appSettings).insert(
            AppSettingsCompanion.insert(
              id: const Value(SettingsRepository.rowId),
              themeMode: Value(storedTheme),
            ),
          );
    }
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return (c, db);
  }

  const cases = <String?, OhThemeModePreference>{
    'light': OhThemeModePreference.light,
    'dark': OhThemeModePreference.dark,
    'system': OhThemeModePreference.system,
    null: OhThemeModePreference.system,
    'garbage': OhThemeModePreference.system,
  };
  for (final e in cases.entries) {
    test('stored ${e.key} reads as ${e.value.name}', () async {
      final (c, _) = await containerWith(e.key);
      final settings = await c.read(settingsProvider.future);
      expect(settings.theme, e.value);
      expect(settings.themeMode, e.value.themeMode);
    });
  }

  test('a choice is persisted in SQLite under the backup themeMode column',
      () async {
    final (c, db) = await containerWith(null);
    final sub = c.listen(settingsProvider, (_, _) {});
    addTearDown(sub.close);
    await c.read(settingsProvider.notifier).setTheme(OhThemeModePreference.dark);
    final row = await db.select(db.appSettings).getSingle();
    expect(row.themeMode, 'dark');
    final settings = await c.read(settingsProvider.future);
    expect(settings.themeMode, ThemeMode.dark);
  });
}
