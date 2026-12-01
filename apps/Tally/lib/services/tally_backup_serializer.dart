import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../models/receipt.dart';
import 'receipt_repository.dart';

/// Shared OpenHearth encrypted backup configuration for Tally.
SanctuaryBackupConfig buildTallyBackupConfig({
  void Function(Ref ref)? onAfterRestore,
}) {
  return SanctuaryBackupConfig(
    appId: 'tally',
    aadContext: 'tally-backup/v1',
    appDisplayName: 'OpenHearth Tally Receipt Scanner',
    restoreReplaceConsequence:
        'All scanned receipts, line-item category splits, export history, and '
        'default Glean account settings on this device will be replaced.',
    onAfterRestore: onAfterRestore,
    vaultKeepN: 10,
  );
}

/// Serializes Tally's local receipt ledger and preferences into the standard
/// OpenHearth [BackupEnvelope] for `.ohbk` encrypted backups and plaintext JSON
/// exports.
class TallyBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  TallyBackupSerializer(
    this._repository, {
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const String appId = 'tally';
  static const int currentSchemaVersion = 1;

  final ReceiptRepository _repository;
  final DateTime Function() _clock;

  @override
  Future<Uint8List> dumpAll() async {
    final receipts = _repository.loadReceipts();
    final settings = _repository.loadSettings();
    return BackupEnvelope.wrap(
      appId: appId,
      schemaVersion: currentSchemaVersion,
      createdAt: _clock().toUtc(),
      payload: {
        'receipts': [for (final r in receipts) r.toJson()],
        'settings': settings.toJson(),
      },
    );
  }

  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    final unwrapped = _unwrapStrict(plaintext);
    final rawReceipts = unwrapped.payload['receipts'] as List<dynamic>;
    return BackupManifest(
      appId: appId,
      schemaVersion: unwrapped.schemaVersion,
      createdAt: unwrapped.createdAt,
      tableCounts: {'receipts': rawReceipts.length},
    );
  }

  @override
  Future<void> restoreAll(Uint8List plaintext) async {
    final unwrapped = _unwrapStrict(plaintext);
    final rawReceipts = unwrapped.payload['receipts'] as List<dynamic>;
    final receipts = <Receipt>[];
    for (final entry in rawReceipts) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Invalid receipt entry in backup payload.');
      }
      receipts.add(Receipt.fromJson(entry));
    }

    final rawSettings = unwrapped.payload['settings'];
    final settings = rawSettings is Map<String, dynamic>
        ? TallySettings.fromJson(rawSettings)
        : const TallySettings();

    await _repository.saveReceipts(
      receipts,
      allowAfterCorruptionRecovery: true,
    );
    await _repository.saveSettings(settings);
  }

  UnwrappedBackup _unwrapStrict(Uint8List plaintext) {
    final unwrapped = BackupEnvelope.unwrap(
      plaintext,
      expectedAppId: appId,
      currentSchemaVersion: currentSchemaVersion,
    );
    final receipts = unwrapped.payload['receipts'];
    if (receipts is! List) {
      throw const FormatException(
        'Backup payload is missing the receipts list.',
      );
    }
    return unwrapped;
  }
}
