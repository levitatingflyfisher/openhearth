import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'vault_service.dart';

/// Conformant OpenHearth backup serializer wrapping the Folio vault inside
/// the fleet-standard [BackupEnvelope] with preview-before-restore support.
class FolioBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  FolioBackupSerializer(this._vault, {Clock? backupClock})
      : _clock = backupClock ?? const Clock();

  static const String appId = 'folio';
  static const int currentSchemaVersion = 1;

  final VaultService _vault;
  final Clock _clock;

  @override
  Future<Uint8List> dumpAll() async {
    final payload = await _vault.exportPlaintextPayload();
    return BackupEnvelope.wrap(
      appId: appId,
      schemaVersion: currentSchemaVersion,
      createdAt: _clock.now().toUtc(),
      payload: payload,
    );
  }

  @override
  Future<void> restoreAll(Uint8List plaintext) async {
    final unwrapped = BackupEnvelope.unwrap(
      plaintext,
      expectedAppId: appId,
      currentSchemaVersion: currentSchemaVersion,
    );
    await _vault.restoreFromPlaintextPayload(unwrapped.payload);
  }

  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    // Validate envelope before returning preview manifest.
    BackupEnvelope.unwrap(
      plaintext,
      expectedAppId: appId,
      currentSchemaVersion: currentSchemaVersion,
    );
    return BackupEnvelope.describe(plaintext);
  }
}
