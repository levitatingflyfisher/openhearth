import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../../core/storage/app_database.dart';
import '../../../core/storage/legacy_settings_migrator.dart';

/// Serializes all Hatch user data to/from a JSON [Uint8List] for
/// encrypted backup via `sanctuary_backup_ui`.
///
/// One envelope carries every profile with its engine snapshot, answer ledger,
/// vignette completions, habitat arrangement, rush best, quarantined snapshots,
/// and device-wide settings. Uses the fleet-standard [BackupEnvelope] shape
/// (`{app, schemaVersion, createdAt, payload}`). Restoring an older schema v1
/// backup automatically promotes legacy per-profile KV entries out of
/// `settings` into their typed tables.
class HatchBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  final AppDatabase _db;

  const HatchBackupSerializer(this._db);

  static const _appId = 'hatch';

  /// DateTime columns are serialized as ISO-8601 UTC strings (not drift's
  /// epoch ints): the plaintext export is a document a household can read.
  static String _stamp(DateTime dt) => dt.toUtc().toIso8601String();

  @override
  Future<Uint8List> dumpAll() async {
    final profileRows = await _db.select(_db.profiles).get();
    final eventRows = await _db.select(_db.answerEvents).get();
    final vignetteRows = await _db.select(_db.vignetteCompletions).get();
    final snapshotRows = await _db.select(_db.engineSnapshots).get();
    final habitatRows = await _db.select(_db.habitats).get();
    final rushBestRows = await _db.select(_db.rushBests).get();
    final quarantinedRows = await _db.select(_db.quarantinedSnapshots).get();
    final settingRows = await _db.select(_db.settings).get();

    return BackupEnvelope.wrap(
      appId: _appId,
      schemaVersion: _db.schemaVersion,
      createdAt: clock.now(),
      payload: {
        'profiles': [
          for (final r in profileRows)
            {
              'id': r.id,
              'name': r.name,
              'glyphSeed': r.glyphSeed,
              'paletteIndex': r.paletteIndex,
              'createdAt': _stamp(r.createdAt),
            },
        ],
        'engineSnapshots': [
          for (final r in snapshotRows)
            {
              'profileId': r.profileId,
              'json': r.json,
              'updatedAt': _stamp(r.updatedAt),
            },
        ],
        'answerEvents': [
          for (final r in eventRows)
            {
              'id': r.id,
              'profileId': r.profileId,
              'factA': r.factA,
              'factB': r.factB,
              'direction': r.direction,
              'kind': r.kind,
              'rung': r.rung,
              'correct': r.correct,
              'latencyMs': r.latencyMs,
              'production': r.production,
              'at': _stamp(r.at),
              if (r.atMs != null) 'atMs': r.atMs,
            },
        ],
        'vignetteCompletions': [
          for (final r in vignetteRows)
            {
              'id': r.id,
              'profileId': r.profileId,
              'family': r.family,
              'completedAt': _stamp(r.completedAt),
              'afterAnswerEventId': r.afterAnswerEventId,
            },
        ],
        'habitats': [
          for (final r in habitatRows)
            {
              'profileId': r.profileId,
              'json': r.json,
              'updatedAt': _stamp(r.updatedAt),
            },
        ],
        'rushBests': [
          for (final r in rushBestRows)
            {
              'profileId': r.profileId,
              'cumulativeMsJson': r.cumulativeMsJson,
              'updatedAt': _stamp(r.updatedAt),
            },
        ],
        'quarantinedSnapshots': [
          for (final r in quarantinedRows)
            {
              'id': r.id,
              'profileId': r.profileId,
              'kind': r.kind,
              'payload': r.payload,
              'quarantinedAt': _stamp(r.quarantinedAt),
            },
        ],
        'settings': [
          for (final r in settingRows) {'key': r.key, 'value': r.value},
        ],
      },
    );
  }

  /// The dry-run parse behind preview-before-restore and export
  /// verify-by-read-back: validates exactly like [restoreAll] (wrong app,
  /// future schema, missing tables) and reports row counts without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    _requireProfiles(_unwrap(plaintext).payload);
    return BackupEnvelope.describe(plaintext);
  }

  /// The payload gate [restoreAll] applies, shared so describe and restore
  /// can never drift apart. Only `profiles` is required: the other tables
  /// may legitimately be empty lists, and an absent key reads as empty.
  static void _requireProfiles(Map<String, Object?> payload) {
    if (payload['profiles'] is! List) {
      throw const FormatException('Missing profiles in backup payload');
    }
  }

  /// Envelope validation via the shared fleet helper: a missing or wrong
  /// `app`, a missing `schemaVersion`, or a future schema all reject
  /// as defense in depth behind the AEAD context.
  UnwrappedBackup _unwrap(Uint8List data) => BackupEnvelope.unwrap(
    data,
    expectedAppId: _appId,
    currentSchemaVersion: _db.schemaVersion,
  );

  /// Restores all user data from bytes previously created by [dumpAll].
  ///
  /// Destructive: every profile, engine snapshot, answer event, vignette
  /// completion, habitat, rush best, quarantined snapshot, and setting on this
  /// device is wiped and replaced. Runs in a single transaction so a bad row
  /// anywhere aborts the whole restore and leaves prior state untouched.
  @override
  Future<void> restoreAll(Uint8List data) async {
    final payload = _unwrap(data).payload;
    _requireProfiles(payload);
    final now = clock.now();

    await _db.transaction(() async {
      // Wipe in reverse FK order: child tables before profiles.
      await _db.delete(_db.vignetteCompletions).go();
      await _db.delete(_db.answerEvents).go();
      await _db.delete(_db.engineSnapshots).go();
      await _db.delete(_db.habitats).go();
      await _db.delete(_db.rushBests).go();
      await _db.delete(_db.quarantinedSnapshots).go();
      await _db.delete(_db.settings).go();
      await _db.delete(_db.profiles).go();

      final validProfileIds = <int>{};
      for (final row in _rows(payload, 'profiles')) {
        final id = row['id'] as int;
        validProfileIds.add(id);
        await _db
            .into(_db.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: Value(id),
                name: Value(row['name'] as String? ?? ''),
                glyphSeed: row['glyphSeed'] as int,
                paletteIndex: Value(row['paletteIndex'] as int? ?? 0),
                createdAt: DateTime.parse(row['createdAt'] as String),
              ),
            );
      }

      for (final row in _rows(payload, 'engineSnapshots')) {
        await _db
            .into(_db.engineSnapshots)
            .insert(
              EngineSnapshotsCompanion.insert(
                profileId: Value(row['profileId'] as int),
                json: row['json'] as String,
                updatedAt: DateTime.parse(row['updatedAt'] as String),
              ),
            );
      }

      for (final row in _rows(payload, 'answerEvents')) {
        final parsedAt = DateTime.parse(row['at'] as String);
        final rawAtMs = row['atMs'];
        final atMs = rawAtMs is int ? rawAtMs : parsedAt.millisecondsSinceEpoch;
        await _db
            .into(_db.answerEvents)
            .insert(
              AnswerEventsCompanion.insert(
                id: Value(row['id'] as int),
                profileId: row['profileId'] as int,
                factA: row['factA'] as int,
                factB: row['factB'] as int,
                direction: row['direction'] as int,
                kind: row['kind'] as int,
                rung: row['rung'] as int,
                correct: row['correct'] as bool,
                latencyMs: Value(row['latencyMs'] as int?),
                production: row['production'] as bool,
                at: parsedAt,
                atMs: Value(atMs),
              ),
            );
      }

      for (final row in _rows(payload, 'vignetteCompletions')) {
        await _db
            .into(_db.vignetteCompletions)
            .insert(
              VignetteCompletionsCompanion.insert(
                id: Value(row['id'] as int),
                profileId: row['profileId'] as int,
                family: row['family'] as String,
                completedAt: DateTime.parse(row['completedAt'] as String),
                afterAnswerEventId: Value(
                  (row['afterAnswerEventId'] as int?) ?? 0,
                ),
              ),
            );
      }

      final restoredHabitats = <int>{};
      for (final row in _rows(payload, 'habitats')) {
        final profileId = row['profileId'] as int;
        restoredHabitats.add(profileId);
        await _db
            .into(_db.habitats)
            .insert(
              HabitatsCompanion.insert(
                profileId: Value(profileId),
                json: row['json'] as String,
                updatedAt: DateTime.parse(row['updatedAt'] as String),
              ),
            );
      }

      final restoredRushBests = <int>{};
      for (final row in _rows(payload, 'rushBests')) {
        final profileId = row['profileId'] as int;
        restoredRushBests.add(profileId);
        await _db
            .into(_db.rushBests)
            .insert(
              RushBestsCompanion.insert(
                profileId: Value(profileId),
                cumulativeMsJson: row['cumulativeMsJson'] as String,
                updatedAt: DateTime.parse(row['updatedAt'] as String),
              ),
            );
      }

      for (final row in _rows(payload, 'quarantinedSnapshots')) {
        await _db
            .into(_db.quarantinedSnapshots)
            .insert(
              QuarantinedSnapshotsCompanion.insert(
                id: Value(row['id'] as int),
                profileId: row['profileId'] as int,
                kind: row['kind'] as String,
                payload: row['payload'] as String,
                quarantinedAt: DateTime.parse(row['quarantinedAt'] as String),
              ),
            );
      }

      // Partition settings so legacy v1 backups that stored per-profile blobs
      // in settings promote cleanly into their typed tables while keeping
      // settings strictly for device-wide preferences.
      final rawSettings = [
        for (final row in _rows(payload, 'settings'))
          (key: row['key'] as String, value: row['value'] as String),
      ];
      final extracted = extractLegacyPerProfileSettings(
        rawSettings,
        validProfileIds: validProfileIds,
        fallbackAt: now,
      );

      for (final entry in extracted.habitats.entries) {
        if (restoredHabitats.contains(entry.key)) continue;
        await _db
            .into(_db.habitats)
            .insert(
              HabitatsCompanion.insert(
                profileId: Value(entry.key),
                json: entry.value,
                updatedAt: now,
              ),
            );
      }

      for (final entry in extracted.rushBests.entries) {
        if (restoredRushBests.contains(entry.key)) continue;
        await _db
            .into(_db.rushBests)
            .insert(
              RushBestsCompanion.insert(
                profileId: Value(entry.key),
                cumulativeMsJson: jsonEncode(entry.value),
                updatedAt: now,
              ),
            );
      }

      for (final item in extracted.quarantinedSnapshots) {
        await _db
            .into(_db.quarantinedSnapshots)
            .insert(
              QuarantinedSnapshotsCompanion.insert(
                profileId: item.profileId,
                kind: item.kind,
                payload: item.payload,
                quarantinedAt: item.at,
              ),
            );
      }

      for (final setting in extracted.deviceSettings) {
        await _db
            .into(_db.settings)
            .insert(
              SettingsCompanion.insert(key: setting.key, value: setting.value),
            );
      }
    });
  }

  List<Map<String, dynamic>> _rows(Map<String, Object?> payload, String key) {
    final list = payload[key] as List<dynamic>?;
    if (list == null) return const [];
    return list.cast<Map<String, dynamic>>();
  }
}
