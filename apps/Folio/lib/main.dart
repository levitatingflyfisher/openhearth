import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'app.dart';
import 'services/vault_service.dart';
import 'state/folio_providers.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    ProviderScope(
      overrides: [
        sanctuaryAppDomainProvider.overrideWithValue(VaultService.appDomain),
        sanctuaryBackupConfigProvider.overrideWithValue(folioBackupConfig),
        backupSerializerProvider.overrideWith(
          (ref) => ref.watch(folioBackupSerializerProvider),
        ),
      ],
      child: const FolioApp(),
    ),
  );
}
