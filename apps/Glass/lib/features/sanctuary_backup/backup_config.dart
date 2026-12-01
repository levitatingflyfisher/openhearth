import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../core/providers/core_providers.dart';
import '../settings/settings_controller.dart';

/// WeatherGlass's [SanctuaryBackupConfig].
///
/// Kept outside `main.dart` so the restore-consequence copy and the
/// post-restore cleanup hook are directly unit-testable without bootstrapping
/// the whole app widget tree.
const glassBackupConfig = SanctuaryBackupConfig(
  appId: 'weatherglass',
  aadContext: 'weatherglass-backup/v1',
  appDisplayName: 'WeatherGlass',
  restoreReplaceConsequence:
      'Restoring will delete all saved places and settings on this device, '
      'then replace them with the contents of the backup file. Cached '
      'forecasts are not part of the backup: WeatherGlass fetches them '
      'again automatically the next time you open a place.',
  onAfterRestore: afterGlassRestore,
);

/// Cleans up in-memory state and refreshes reactive providers after a
/// destructive backup restore:
///
/// - Cancels any pending removal Undo offer on [locationsUndoControllerProvider]
///   so a stale Undo closure cannot re-insert rows from before the restore.
/// - Invalidates [savedLocationsProvider] and [settingsProvider] (both Drift
///   watch streams) as an explicit refresh belt.
/// - Invalidates [selectedCityIdProvider] so a pending jump-to-city request
///   cannot target a wiped id.
void afterGlassRestore(Ref ref) {
  ref.read(locationsUndoControllerProvider).cancel();
  ref.invalidate(savedLocationsProvider);
  ref.invalidate(settingsProvider);
  ref.invalidate(selectedCityIdProvider);
}
