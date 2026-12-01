import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'screens/vault_home_screen.dart';
import 'state/folio_providers.dart';

/// Root widget for OpenHearth Folio Document Vault & PDF Signer.
class FolioApp extends ConsumerStatefulWidget {
  const FolioApp({super.key});

  @override
  ConsumerState<FolioApp> createState() => _FolioAppState();
}

class _FolioAppState extends ConsumerState<FolioApp> {
  @override
  void initState() {
    super.initState();
    // Run OpenHearth backup vault freshness maintenance after the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(backupControllerProvider.notifier).runStartupMaintenance());
    });
  }

  @override
  Widget build(BuildContext context) {
    final themePref = ref.watch(folioThemeModeProvider);

    return MaterialApp(
      title: 'OpenHearth Folio Document Vault & PDF Signer',
      debugShowCheckedModeBanner: false,
      theme: OhTheme.light(),
      darkTheme: OhTheme.hearthDark(),
      themeMode: themePref.themeMode,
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
      home: const VaultHomeScreen(),
    );
  }
}
