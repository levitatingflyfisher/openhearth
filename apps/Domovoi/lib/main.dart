import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'l10n/generated/app_localizations.dart';
import 'screens/domovoi_home_screen.dart';
import 'services/domovoi_host_bridge.dart';
import 'services/model_vault_storage.dart';
import 'services/model_zoo_catalog.dart';
import 'state/domovoi_providers.dart';
import 'theme/domovoi_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final bridge = MethodChannelDomovoiHostBridge();

  var catalogEntries = const <ModelZooEntry>[];
  try {
    catalogEntries = await ModelZooCatalog.loadFromAssetBundle();
  } catch (_) {
    // Keep empty catalog if bundled asset fails to load rather than hardcoding stale copies.
  }

  final storage = ModelVaultStorage(
    resolveModelsDir: () async {
      final path = await bridge.getModelsDirectory();
      if (path == null || path.isEmpty) return null;
      return Directory(path);
    },
  );
  final installedIds = await storage.scanInstalledModelIds(catalogEntries);
  final initialSnapshot = await bridge.loadSnapshot(
    installedModelIds: installedIds,
  );

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        domovoiHostBridgeProvider.overrideWithValue(bridge),
        modelVaultStorageProvider.overrideWithValue(storage),
        modelZooEntriesProvider.overrideWithValue(catalogEntries),
        domovoiHostSnapshotProvider.overrideWithValue(initialSnapshot),
      ],
      child: const DomovoiApp(),
    ),
  );
}

/// Root widget for OpenHearth Domovoi companion app.
class DomovoiApp extends ConsumerWidget {
  const DomovoiApp({super.key, this.locale});

  final Locale? locale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themePref = ref.watch(themeModePreferenceProvider);
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: DomovoiTheme.light,
      darkTheme: DomovoiTheme.dark,
      themeMode: themePref.themeMode,
      home: const DomovoiHomeScreen(),
      builder: (context, child) {
        final theme = Theme.of(context);
        final overlay = theme.appBarTheme.systemOverlayStyle ??
            (theme.brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
