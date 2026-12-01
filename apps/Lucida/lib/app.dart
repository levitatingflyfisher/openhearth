import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'screens/lucida_shell.dart';
import 'state/lucida_providers.dart';

/// Root widget for OpenHearth Lucida Photo Vault.
///
/// Observes [AppLifecycleState] so backgrounding/closing immediately cancels
/// in-flight thumbnail/decrypt work and auto-locks Private Vault keys, while
/// resuming recovers cleanly with zero main-thread blocking.
class LucidaApp extends ConsumerStatefulWidget {
  const LucidaApp({super.key});

  @override
  ConsumerState<LucidaApp> createState() => _LucidaAppState();
}

class _LucidaAppState extends ConsumerState<LucidaApp>
    with WidgetsBindingObserver {
  bool _startupMaintenanceScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _startupMaintenanceScheduled) return;
      _startupMaintenanceScheduled = true;
      unawaited(
        ref.read(backupControllerProvider.notifier).runStartupMaintenance(),
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        ref.read(lucidaProvider.notifier).handleAppBackgrounded();
      case AppLifecycleState.resumed:
        ref.read(lucidaProvider.notifier).handleAppResumed();
      case AppLifecycleState.inactive:
        break;
    }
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
      home: const LucidaShell(),
    );
  }
}
