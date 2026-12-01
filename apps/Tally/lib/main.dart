import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:openhearth_design/openhearth_design.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screens/home_screen.dart';
import 'services/tally_backup_serializer.dart';
import 'state/tally_providers.dart';
import 'theme/tally_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  Directory? receiptStorageDir;
  if (!kIsWeb) {
    final docsDir = await getApplicationDocumentsDirectory();
    receiptStorageDir = Directory('${docsDir.path}/tally_ledger');
  }
  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        if (receiptStorageDir != null)
          receiptStorageDirectoryProvider.overrideWithValue(receiptStorageDir),
        ...tallyBackupOverrides(),
      ],
      child: const TallyApp(),
    ),
  );
}

/// Shared encrypted-backup wiring for Tally.
List<Override> tallyBackupOverrides({SecureKeyStore? keyStoreOverride}) => [
      sanctuaryAppDomainProvider.overrideWithValue('tally'),
      sanctuaryBackupConfigProvider.overrideWithValue(
        buildTallyBackupConfig(
          onAfterRestore: (ref) {
            ref.read(receiptsProvider.notifier).reloadFromStorage();
            ref.read(tallySettingsProvider.notifier).reloadFromStorage();
          },
        ),
      ),
      if (keyStoreOverride != null)
        secureKeyStoreProvider.overrideWithValue(keyStoreOverride)
      else
        appScopedKeyStoreOverride(),
      backupSerializerProvider.overrideWith(
        (ref) => TallyBackupSerializer(ref.watch(receiptRepositoryProvider)),
      ),
    ];

/// Root widget for OpenHearth Tally Receipt Scanner.
class TallyApp extends ConsumerStatefulWidget {
  const TallyApp({super.key});

  @override
  ConsumerState<TallyApp> createState() => _TallyAppState();
}

class _TallyAppState extends ConsumerState<TallyApp> {
  @override
  void initState() {
    super.initState();
    // Refresh/prune local snapshot vault post-first-frame without blocking boot.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(backupControllerProvider.notifier).runStartupMaintenance();
    });
  }

  @override
  Widget build(BuildContext context) {
    final themePref = ref.watch(themeModePreferenceProvider);
    return MaterialApp(
      title: 'OpenHearth Tally Receipt Scanner',
      theme: TallyTheme.light,
      darkTheme: TallyTheme.dark,
      themeMode: themePref.themeMode,
      home: const HomeScreen(),
      builder: (context, child) {
        final wrapped = ohWebDataNoticeBuilder(context, child);
        final theme = Theme.of(context);
        final overlay = theme.appBarTheme.systemOverlayStyle ??
            (theme.brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: wrapped,
        );
      },
    );
  }
}
