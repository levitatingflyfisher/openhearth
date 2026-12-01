import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'library_service.dart';
import 'locked_folder_service.dart';

bool _isBackupWidgetTestHost() {
  if (kReleaseMode || kProfileMode || kIsWeb) return false;
  try {
    return SchedulerBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
  } on Object {
    return false;
  }
}

class _WrapBackupRequest {
  const _WrapBackupRequest({
    required this.appId,
    required this.schemaVersion,
    required this.createdAtUtc,
    required this.payload,
  });

  final String appId;
  final int schemaVersion;
  final DateTime createdAtUtc;
  final Map<String, Object?> payload;
}

Uint8List _wrapBackupWorker(_WrapBackupRequest req) {
  return BackupEnvelope.wrap(
    appId: req.appId,
    schemaVersion: req.schemaVersion,
    createdAt: req.createdAtUtc,
    payload: req.payload,
  );
}

/// Conformant OpenHearth `.ohbk` backup serializer wrapping Lucida's
/// metadata, DAM ratings, non-destructive edit recipes, smart albums,
/// Memory Mutes, Punctum day-key links, and encrypted Locked Folder blobs
/// inside the fleet-standard [BackupEnvelope].
class LucidaBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  LucidaBackupSerializer(
    this._library, {
    LockedFolderService? lockedFolder,
    Clock? backupClock,
  })  : _lockedFolder = lockedFolder,
        _clock = backupClock ?? const Clock();

  static const String appId = 'lucida';
  static const int currentSchemaVersion = 1;

  final LucidaLibraryService _library;
  final LockedFolderService? _lockedFolder;
  final Clock _clock;

  @override
  Future<Uint8List> dumpAll() async {
    final payload = _library.exportBackupMap();
    var hasLockedBlobs = false;
    if (_lockedFolder != null) {
      final lockedBlobs = await _lockedFolder.exportEncryptedBackupBlobs();
      if (lockedBlobs.isNotEmpty) {
        payload['lockedFolderBlobs'] = lockedBlobs;
        hasLockedBlobs = true;
      }
    }
    final now = _clock.now().toUtc();
    if (!kIsWeb && !_isBackupWidgetTestHost() && hasLockedBlobs) {
      return compute(
        _wrapBackupWorker,
        _WrapBackupRequest(
          appId: appId,
          schemaVersion: currentSchemaVersion,
          createdAtUtc: now,
          payload: payload,
        ),
      );
    }
    return BackupEnvelope.wrap(
      appId: appId,
      schemaVersion: currentSchemaVersion,
      createdAt: now,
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
    await _library.restoreBackupMap(unwrapped.payload);
    if (_lockedFolder != null) {
      final rawLocked = unwrapped.payload['lockedFolderBlobs'];
      final blobMap = <String, String>{};
      if (rawLocked is Map) {
        for (final entry in rawLocked.entries) {
          if (entry.key is String && entry.value is String) {
            blobMap[entry.key as String] = entry.value as String;
          }
        }
      }
      await _lockedFolder.restoreEncryptedBackupBlobs(blobMap);
    }
  }

  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    BackupEnvelope.unwrap(
      plaintext,
      expectedAppId: appId,
      currentSchemaVersion: currentSchemaVersion,
    );
    return BackupEnvelope.describe(plaintext);
  }
}
