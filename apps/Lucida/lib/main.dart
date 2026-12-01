import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'app.dart';
import 'services/library_service.dart';
import 'state/lucida_providers.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    ProviderScope(
      overrides: [
        sanctuaryAppDomainProvider.overrideWithValue(
          LucidaLibraryService.appDomain,
        ),
        sanctuaryBackupConfigProvider.overrideWithValue(lucidaBackupConfig),
        backupSerializerProvider.overrideWith(
          (ref) => ref.watch(lucidaBackupSerializerProvider),
        ),
      ],
      child: const LucidaApp(),
    ),
  );
}
