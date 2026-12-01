import 'package:drift/drift.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sundial/core/storage/app_database.dart';
import 'package:sundial/features/sessions/domain/session_scope.dart';
import 'package:sundial/features/settings/data/local_settings_repository.dart';

/// Strict, lossless serializer for Sundial's encrypted `.ohbk` backups.
///
/// Separate from the lenient human-oriented `.json` export/import
/// (`JsonExporter` / `JsonImporter`):
/// - Covers ALL `UserPrefs` rows, every `Session` field (including `scope`,
///   `locationLabel`, `lat`, `lng`), every `Profile` row, and earned `Badges`.
/// - Fails closed with [FormatException] on any malformed row, out-of-range
///   value, or dangling `profile_id` before opening the destructive restore
///   transaction.
class SundialBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  final AppDatabase _db;

  const SundialBackupSerializer(this._db);

  static const String _appId = 'sundial';

  @override
  Future<Uint8List> dumpAll() async {
    final sessions = await _db.select(_db.sessions).get();
    final profiles = await _db.select(_db.profiles).get();
    final badges = await _db.select(_db.badges).get();
    final prefRows = await _db.select(_db.userPrefs).get();
    final userPrefsMap = <String, String>{
      for (final row in prefRows) row.key: row.value,
    };
    final prefs = await LocalSettingsRepository(_db).getUserPrefs();

    final payload = <String, Object?>{
      'version': _db.schemaVersion,
      'exported': DateTime.now().toUtc().toIso8601String(),
      'annual_goal_hours': prefs.annualGoalHours,
      'user_prefs': userPrefsMap,
      'profiles': [
        for (final p in profiles)
          <String, Object?>{
            'id': p.id,
            'name': p.name,
            if (p.emoji != null) 'emoji': p.emoji,
            'color_value': p.colorValue,
            'sort_order': p.sortOrder,
            'created_at': p.createdAt,
          },
      ],
      'sessions': [
        for (final s in sessions)
          <String, Object?>{
            'id': s.id,
            'start_time': s.startTime,
            'end_time': s.endTime,
            'duration_secs': s.durationSecs,
            'date_day': s.dateDay,
            if (s.profileId != null) 'profile_id': s.profileId,
            'scope': s.scope,
            if (s.notes != null) 'notes': s.notes,
            if (s.locationLabel != null) 'location_label': s.locationLabel,
            if (s.lat != null) 'lat': s.lat,
            if (s.lng != null) 'lng': s.lng,
            'created_at': s.createdAt,
            'updated_at': s.updatedAt,
          },
      ],
      'badges': [
        for (final b in badges)
          if (b.earnedAt != null)
            <String, Object?>{
              'id': b.id,
              'earned_at': b.earnedAt,
            },
      ],
    };

    return BackupEnvelope.wrap(
      appId: _appId,
      schemaVersion: _db.schemaVersion,
      createdAt: DateTime.now(),
      payload: payload,
    );
  }

  /// Dry-run parse behind preview-before-restore and verify-by-read-back:
  /// runs the exact same strict validation as [restoreAll] without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    final unwrapped = _unwrap(plaintext);
    _parseStrictPayload(unwrapped.payload, unwrapped.schemaVersion);
    return BackupEnvelope.describe(plaintext);
  }

  UnwrappedBackup _unwrap(Uint8List data) => BackupEnvelope.unwrap(
        data,
        expectedAppId: _appId,
        currentSchemaVersion: _db.schemaVersion,
      );

  /// Destructively restores all user data from an OHBK envelope inside a
  /// single transaction after full fail-closed validation.
  @override
  Future<void> restoreAll(Uint8List data) async {
    final unwrapped = _unwrap(data);
    final parsed = _parseStrictPayload(
      unwrapped.payload,
      unwrapped.schemaVersion,
    );

    await _db.transaction(() async {
      // Wipe in FK-safe order: sessions (child) before profiles (parent).
      await _db.delete(_db.sessions).go();
      await _db.delete(_db.profiles).go();
      if (parsed.userPrefs != null) {
        await _db.delete(_db.userPrefs).go();
      }
      // Badges are a fixed catalog seeded at install: reset earned markers
      // only so catalog rows and thresholds remain intact.
      await _db
          .update(_db.badges)
          .write(const BadgesCompanion(earnedAt: Value(null)));

      await _db.batch((b) {
        if (parsed.profiles.isNotEmpty) {
          b.insertAllOnConflictUpdate(_db.profiles, parsed.profiles);
        }
        if (parsed.sessions.isNotEmpty) {
          b.insertAllOnConflictUpdate(_db.sessions, parsed.sessions);
        }
        if (parsed.userPrefs != null && parsed.userPrefs!.isNotEmpty) {
          b.insertAllOnConflictUpdate(
            _db.userPrefs,
            [
              for (final entry in parsed.userPrefs!.entries)
                UserPrefsCompanion.insert(key: entry.key, value: entry.value),
            ],
          );
        }
        for (final entry in parsed.earnedBadges.entries) {
          b.update(
            _db.badges,
            BadgesCompanion(earnedAt: Value(entry.value)),
            where: (t) => t.id.equals(entry.key),
          );
        }
      });

      // Legacy pre-v4 backups carried only annual_goal_hours without the full
      // user_prefs map. Restore it when present without clobbering other prefs.
      if (parsed.userPrefs == null && parsed.annualGoalHours != null) {
        await LocalSettingsRepository(_db)
            .setAnnualGoalHours(parsed.annualGoalHours!);
      }
    });
  }

  static _StrictBackupPayload _parseStrictPayload(
    Map<String, Object?> payloadJson,
    int schemaVersion,
  ) {
    if (payloadJson.isEmpty) {
      throw const FormatException('Missing payload in backup file');
    }

    final rawProfiles = payloadJson['profiles'];
    if (rawProfiles is! List) {
      throw const FormatException('Missing or invalid profiles list in backup');
    }
    final rawSessions = payloadJson['sessions'];
    if (rawSessions is! List) {
      throw const FormatException('Missing or invalid sessions list in backup');
    }
    final rawBadges = payloadJson['badges'];
    if (rawBadges != null && rawBadges is! List) {
      throw const FormatException('Invalid badges list in backup');
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // 1. Parse and validate profiles.
    final profiles = <ProfilesCompanion>[];
    final profileIds = <String>{};
    for (var i = 0; i < rawProfiles.length; i++) {
      final raw = rawProfiles[i];
      if (raw is! Map) {
        throw FormatException('Malformed profile at index $i');
      }
      final id = raw['id'];
      final name = raw['name'];
      final colorValue = raw['color_value'];
      final emoji = raw['emoji'];
      final sortOrder = raw['sort_order'];
      final createdAt = raw['created_at'];
      if (id is! String || id.isEmpty) {
        throw FormatException('Invalid profile id at index $i');
      }
      if (name is! String) {
        throw FormatException('Invalid profile name at index $i');
      }
      if (colorValue is! int) {
        throw FormatException('Invalid profile color_value at index $i');
      }
      if (emoji != null && emoji is! String) {
        throw FormatException('Invalid profile emoji at index $i');
      }
      if (sortOrder != null && sortOrder is! int) {
        throw FormatException('Invalid profile sort_order at index $i');
      }
      if (createdAt != null && createdAt is! int) {
        throw FormatException('Invalid profile created_at at index $i');
      }
      profileIds.add(id);
      profiles.add(ProfilesCompanion(
        id: Value(id),
        name: Value(name),
        emoji: Value(emoji as String?),
        colorValue: Value(colorValue),
        sortOrder: Value((sortOrder as int?) ?? 0),
        createdAt: Value((createdAt as int?) ?? nowMs),
      ));
    }

    // 2. Parse and validate sessions strictly (fail closed on any bad row).
    final sessions = <Session>[];
    for (var i = 0; i < rawSessions.length; i++) {
      final raw = rawSessions[i];
      if (raw is! Map) {
        throw FormatException('Malformed session at index $i');
      }
      final id = raw['id'];
      final startTime = raw['start_time'];
      final endTime = raw['end_time'];
      final durationSecs = raw['duration_secs'];
      final dateDay = raw['date_day'];
      final profileId = raw['profile_id'];
      final rawScope = raw['scope'];
      final notes = raw['notes'];
      final locationLabel = raw['location_label'];
      final lat = raw['lat'];
      final lng = raw['lng'];
      final createdAt = raw['created_at'];
      final updatedAt = raw['updated_at'];

      if (id is! String || id.isEmpty) {
        throw FormatException('Invalid session id at index $i');
      }
      if (startTime is! int || endTime is! int || startTime > endTime) {
        throw FormatException('Invalid session timestamps at index $i');
      }
      if (durationSecs is! int || durationSecs < 0 || durationSecs > 86400) {
        throw FormatException('Invalid session duration_secs at index $i');
      }
      if (dateDay is! String || dateDay.isEmpty) {
        throw FormatException('Invalid session date_day at index $i');
      }
      if (profileId != null && profileId is! String) {
        throw FormatException('Invalid session profile_id at index $i');
      }
      if (profileId is String && !profileIds.contains(profileId)) {
        throw FormatException(
          'Session at index $i references unknown profile_id: $profileId',
        );
      }
      if (notes != null && notes is! String) {
        throw FormatException('Invalid session notes at index $i');
      }
      if (locationLabel != null && locationLabel is! String) {
        throw FormatException('Invalid session location_label at index $i');
      }
      if (lat != null && lat is! num) {
        throw FormatException('Invalid session lat at index $i');
      }
      if (lng != null && lng is! num) {
        throw FormatException('Invalid session lng at index $i');
      }
      if (createdAt != null && createdAt is! int) {
        throw FormatException('Invalid session created_at at index $i');
      }
      if (updatedAt != null && updatedAt is! int) {
        throw FormatException('Invalid session updated_at at index $i');
      }

      final String scope;
      if (rawScope == null) {
        if (schemaVersion >= 4) {
          throw FormatException('Missing session scope at index $i');
        }
        scope = SessionScope.inferFromProfileId(profileId as String?);
      } else {
        if (rawScope is! String || !SessionScope.isValid(rawScope)) {
          throw FormatException('Invalid session scope at index $i');
        }
        if (rawScope == SessionScope.profile && profileId == null) {
          throw FormatException(
            'Profile-scoped session at index $i is missing profile_id',
          );
        }
        if (rawScope != SessionScope.profile && profileId != null) {
          throw FormatException(
            'Non-profile session at index $i must not carry profile_id',
          );
        }
        scope = rawScope;
      }

      sessions.add(Session(
        id: id,
        startTime: startTime,
        endTime: endTime,
        durationSecs: durationSecs,
        dateDay: dateDay,
        profileId: profileId as String?,
        scope: scope,
        notes: notes as String?,
        locationLabel: locationLabel as String?,
        lat: (lat as num?)?.toDouble(),
        lng: (lng as num?)?.toDouble(),
        createdAt: (createdAt as int?) ?? nowMs,
        updatedAt: (updatedAt as int?) ?? nowMs,
      ));
    }

    // 3. Parse and validate earned badges strictly.
    final earnedBadges = <String, int>{};
    if (rawBadges is List) {
      for (var i = 0; i < rawBadges.length; i++) {
        final raw = rawBadges[i];
        if (raw is! Map) {
          throw FormatException('Malformed badge entry at index $i');
        }
        final id = raw['id'];
        final earnedAt = raw['earned_at'];
        if (id is! String || id.isEmpty || earnedAt is! int) {
          throw FormatException('Invalid badge fields at index $i');
        }
        earnedBadges[id] = earnedAt;
      }
    }

    // 4. Parse and validate user_prefs (all settings) strictly.
    Map<String, String>? userPrefs;
    final rawPrefs = payloadJson['user_prefs'];
    if (rawPrefs != null) {
      if (rawPrefs is! Map) {
        throw const FormatException('Invalid user_prefs map in backup');
      }
      userPrefs = <String, String>{};
      for (final entry in rawPrefs.entries) {
        if (entry.key is! String || entry.value is! String) {
          throw const FormatException(
            'user_prefs entries must be String key/value pairs',
          );
        }
        userPrefs[entry.key as String] = entry.value as String;
      }
    }

    // 5. Validate optional top-level annual_goal_hours.
    final rawGoal = payloadJson['annual_goal_hours'];
    if (rawGoal != null && rawGoal is! int) {
      throw const FormatException('Invalid annual_goal_hours in backup');
    }

    return _StrictBackupPayload(
      profiles: profiles,
      sessions: sessions,
      earnedBadges: earnedBadges,
      userPrefs: userPrefs,
      annualGoalHours: rawGoal as int?,
    );
  }
}

class _StrictBackupPayload {
  const _StrictBackupPayload({
    required this.profiles,
    required this.sessions,
    required this.earnedBadges,
    required this.userPrefs,
    required this.annualGoalHours,
  });

  final List<ProfilesCompanion> profiles;
  final List<Session> sessions;
  final Map<String, int> earnedBadges;
  final Map<String, String>? userPrefs;
  final int? annualGoalHours;
}
