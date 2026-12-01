// lib/main.dart
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/providers/retry_policy.dart';
import 'package:glass/core/router/app_router.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/move/move_page.dart';
import 'package:glass/features/sanctuary_backup/backup_config.dart';
import 'package:glass/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:glass/features/settings/data/settings_repository.dart';
import 'package:glass/features/settings/domain/settings.dart';
import 'package:glass/features/settings/settings_controller.dart';
import 'package:glass/shared/theme/app_theme.dart';
import 'package:openhearth_design/openhearth_design.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The move page build (OH_MOVE_PAGE=true) is only the move screen: it
  // returns here, before anything at the normal start can write. Reading
  // the preferences writes nothing.
  if (ohMovePage) {
    final prefs = await SharedPreferences.getInstance();
    runApp(MovePageApp(
      overrides: glassRootOverrides(legacyPrefs: prefs),
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
    ));
    return;
  }
  final prefs = await SharedPreferences.getInstance();
  final db = AppDatabase();
  final settingsRepo = SettingsRepository(db);
  await settingsRepo.migrateFromSharedPreferences(prefs);
  final initialSettings = await settingsRepo.load();
  runApp(
    glassProviderScope(
      overrides: glassRootOverrides(
        database: db,
        initialSettings: initialSettings,
      ),
      child: const GlassApp(),
    ),
  );
}

/// The root overrides, shared by the app and the move page build.
List<Override> glassRootOverrides({
  AppDatabase? database,
  GlassSettings? initialSettings,
  SharedPreferences? legacyPrefs,
}) => [
      if (database != null)
        appDatabaseProvider.overrideWith((ref) {
          ref.onDispose(database.close);
          return database;
        }),
      if (initialSettings != null)
        initialSettingsProvider.overrideWithValue(initialSettings),
      // Encrypted-backup wiring (sanctuary_backup_ui). WeatherGlass gets its
      // own isolated key material (appDomain 'weatherglass') and AEAD context.
      sanctuaryAppDomainProvider.overrideWithValue('weatherglass'),
      sanctuaryBackupConfigProvider.overrideWithValue(glassBackupConfig),
      // On web every fleet PWA shares one origin, so one localStorage:
      // without this the recovery words would be shared with sibling apps.
      // Does nothing on native.
      appScopedKeyStoreOverride(),
      backupSerializerProvider.overrideWith(
        (ref) => GlassBackupSerializer(
          ref.watch(appDatabaseProvider),
          legacyPrefs: legacyPrefs,
        ),
      ),
    ];

class GlassApp extends ConsumerStatefulWidget {
  const GlassApp({super.key});

  @override
  ConsumerState<GlassApp> createState() => _GlassAppState();
}

class _GlassAppState extends ConsumerState<GlassApp> {
  @override
  void initState() {
    super.initState();
    // Silent backup freshness net: if a key exists and the newest vault
    // snapshot is >7 days old, take one. Post-frame + fire-and-forget so it
    // never blocks boot and never surfaces errors.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(backupControllerProvider.notifier).runStartupMaintenance();
    });
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(currentSettingsProvider).themeMode;
    return MaterialApp.router(
      title: 'WeatherGlass',
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      // Wide screens: each screen caps its own content with OhPage, so the
      // app bars and Home's sky still reach the window edges.
      routerConfig: router,
      // On the web the data lives in this browser: say so above every screen.
      builder: ohWebDataNoticeBuilder,
    );
  }
}
