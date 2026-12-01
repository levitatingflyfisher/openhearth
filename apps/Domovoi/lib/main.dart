import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'l10n/generated/app_localizations.dart';
import 'screens/domovoi_home_screen.dart';
import 'services/model_zoo_catalog.dart';
import 'state/domovoi_providers.dart';
import 'theme/domovoi_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  var catalogEntries = ModelZooCatalog.bundledDefaults;
  try {
    final raw = await rootBundle.loadString(ModelZooCatalog.bundledAssetPath);
    final parsed = ModelZooCatalog.parseManifestJson(raw);
    if (parsed.isNotEmpty) {
      catalogEntries = parsed;
    }
  } catch (_) {
    // Keep compile-time defaults if asset load is unavailable.
  }
  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        modelZooEntriesProvider.overrideWithValue(catalogEntries),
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
