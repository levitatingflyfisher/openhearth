import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../core/providers/database_provider.dart';
import '../../core/providers/stored_data_caches.dart';
import '../../core/providers/sync_providers.dart';
import '../../services/backup/still_life_backup_serializer.dart';

/// Root-scope overrides that wire `sanctuary_backup_ui` to StillLife.
/// Applied on the `ProviderContainer` in `main.dart`.
List<Override> sanctuaryBackupOverrides({
  bool web = kIsWeb,
  bool appKeyStore = true,
}) => [
  sanctuaryBackupConfigProvider.overrideWithValue(
    SanctuaryBackupConfig(
      appId: 'stilllife',
      aadContext: 'stilllife-backup/v1',
      appDisplayName: 'Still Life',
      // Honest copy matching true point-in-time wipe-and-replace restore.
      restoreReplaceConsequence:
          'Restoring replaces all inventory records on this device with this '
          'backup snapshot. Items added since the backup are removed, while '
          'existing photos for backed-up items are kept on this device.',
      confirmTitle: 'Replace all data?',
      confirmActionLabel: 'Replace everything',
      onAfterRestore: (ref) => forgetCachedData(ref.invalidate, ref.read),
    ),
  ),
  backupSerializerProvider.overrideWith(
    (ref) => StillLifeBackupSerializer(
      db: ref.watch(databaseProvider),
      crdtManager: ref.watch(crdtManagerProvider),
    ),
  ),
  sanctuaryAppDomainProvider.overrideWithValue('stilllife'),
  if (appKeyStore) appScopedKeyStoreOverride(web: web),
];
