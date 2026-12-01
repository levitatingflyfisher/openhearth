import 'dart:convert';
import 'dart:typed_data';

import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../../core/storage/app_database.dart';
import '../../adoption/data/checkin_repository.dart';
import '../../adoption/data/habit_state_repository.dart';
import '../../adoption/data/profile_repository.dart';
import '../../adoption/data/pulse_repository.dart';
import '../../adoption/data/shopping_repository.dart';
import '../../settings/data/export_serializer.dart';

/// Serializes Bulwark's user data to/from a JSON [Uint8List] for encrypted
/// backup via `sanctuary_backup_ui`.
///
/// Wraps [BulwarkExport] and reads/writes through the caller's shared
/// [AppDatabase] handle.
///
/// [UserPrefs] (shell prefs: theme, the reminders master switch) stays out of
/// the backup, matching both plaintext export scope and
/// [AppDatabase.eraseUserData]. Per-habit `forgotNudgeAckAt` lives on
/// `HabitStates` and rides cleanly inside backups and erases.
class BulwarkBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  final AppDatabase _db;

  const BulwarkBackupSerializer(this._db);

  static const String _appId = 'bulwark';

  @override
  Future<Uint8List> dumpAll() async {
    final profile = await ProfileRepository(_db).get();
    final habits = await HabitStateRepository(_db).getAll();
    final checkins = await CheckinRepository(_db).getAll();
    final pulses = await PulseRepository(_db).getAll();
    final shopping = await ShoppingRepository(_db).getAll();

    final export = BulwarkExport(
      profile: profile,
      habits: habits,
      checkins: checkins,
      pulses: pulses,
      shopping: shopping,
      createdAt: DateTime.now(),
    );
    return Uint8List.fromList(utf8.encode(export.toPrettyJson()));
  }

  /// Dry-run parse behind preview-before-restore and export verify-by-read-back:
  /// runs the exact same strict validation gate as [restoreAll] (wrong app,
  /// future schema, malformed section shape, or malformed row) without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    _parseStrict(plaintext);
    return BackupEnvelope.describe(plaintext);
  }

  /// Envelope + strict row validation shared by [describeBackup] and
  /// [restoreAll]. Fails closed before any database transaction opens.
  BulwarkExport _parseStrict(Uint8List data) {
    final payload = BackupEnvelope.unwrap(
      data,
      expectedAppId: _appId,
      currentSchemaVersion: BulwarkExport.schemaVersion,
    ).payload;
    return BulwarkExport.fromJson(jsonEncode(payload));
  }

  /// Destructive replace: validates the full payload strictly via
  /// [BulwarkExport.fromJson] BEFORE opening the wipe-and-replace transaction.
  ///
  /// Throws [FormatException] for a wrong app, missing envelope fields, invalid
  /// JSON, wrong section container type, or any malformed row. Throws
  /// [BackupSchemaException] when the payload's schema is newer than supported.
  /// Any validation failure leaves live database rows untouched.
  @override
  Future<void> restoreAll(Uint8List data) async {
    final export = _parseStrict(data);

    await _db.transaction(() async {
      await _db.eraseUserData();

      if (export.profile != null) {
        await ProfileRepository(_db).save(export.profile!);
      }
      for (final habit in export.habits) {
        await HabitStateRepository(_db).upsert(habit);
      }
      for (final checkin in export.checkins) {
        await CheckinRepository(_db).upsert(checkin);
      }
      for (final pulse in export.pulses) {
        await PulseRepository(_db).upsert(pulse);
      }
      for (final item in export.shopping) {
        await ShoppingRepository(_db).setPurchased(
          item.interventionId,
          purchased: item.purchased,
          purchasedAt: item.purchasedAt,
        );
      }
    });
  }
}
