import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'screens/lucida_shell.dart';
import 'state/lucida_providers.dart';

/// Root widget for OpenHearth Lucida Photo Vault.
class LucidaApp extends ConsumerStatefulWidget {
  const LucidaApp({super.key});

  @override
  ConsumerState<LucidaApp> createState() => _LucidaAppState();
}

class _LucidaAppState extends ConsumerState<LucidaApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(backupControllerProvider.notifier).runStartupMaintenance(),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final themePref = ref.watch(lucidaThemeModeProvider);

    return MaterialApp(
      title: 'OpenHearth Lucida Photo Vault',
      debugShowCheckedModeBanner: false,
      theme: OhTheme.light(),
      darkTheme: OhTheme.hearthDark(),
      themeMode: themePref.themeMode,
      home: const LucidaShell(),
    );
  }
}
