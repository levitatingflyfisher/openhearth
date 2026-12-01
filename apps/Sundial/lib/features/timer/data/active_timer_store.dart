// lib/features/timer/data/active_timer_store.dart
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum ActiveTimerStatus {
  idle,
  running,
  paused,
  stopped;

  static ActiveTimerStatus? tryParse(String? value) => switch (value) {
        'idle' => ActiveTimerStatus.idle,
        'running' => ActiveTimerStatus.running,
        'paused' => ActiveTimerStatus.paused,
        'stopped' => ActiveTimerStatus.stopped,
        _ => null,
      };
}

/// Immutable snapshot of the single authoritative persisted timer state shared
/// between Kotlin (`ActiveTimerStore.kt`) and Dart (`TimerNotifier`).
class ActiveTimerRecord {
  const ActiveTimerRecord({
    required this.status,
    required this.profileId,
    required this.startedAtMs,
    required this.pausedAtMs,
    required this.stoppedAtMs,
    required this.accumulatedSecs,
    required this.revision,
  });

  const ActiveTimerRecord.idle({
    this.profileId = 'default',
    this.revision = 0,
  })  : status = ActiveTimerStatus.idle,
        startedAtMs = null,
        pausedAtMs = null,
        stoppedAtMs = null,
        accumulatedSecs = 0;

  final ActiveTimerStatus status;
  final String profileId;
  final int? startedAtMs;
  final int? pausedAtMs;
  final int? stoppedAtMs;
  final int accumulatedSecs;
  final int revision;

  /// Wall-clock origin accounting for prior paused accumulation when running.
  int? get effectiveOriginMs =>
      startedAtMs == null ? null : startedAtMs! - accumulatedSecs * 1000;

  String toJsonString() => jsonEncode(<String, Object?>{
        'state': status.name,
        'profileId': profileId,
        'startedAtMs': startedAtMs,
        'pausedAtMs': pausedAtMs,
        'stoppedAtMs': stoppedAtMs,
        'accumulatedSecs': accumulatedSecs,
        'revision': revision,
      });

  static ActiveTimerRecord? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final status = ActiveTimerStatus.tryParse(decoded['state'] as String?);
      if (status == null) return null;
      final rawProfile = decoded['profileId'];
      final profileId =
          (rawProfile is String && rawProfile.isNotEmpty) ? rawProfile : 'default';
      final startedAtMs = decoded['startedAtMs'];
      final pausedAtMs = decoded['pausedAtMs'];
      final stoppedAtMs = decoded['stoppedAtMs'];
      final acc = decoded['accumulatedSecs'];
      final rev = decoded['revision'];
      return ActiveTimerRecord(
        status: status,
        profileId: profileId,
        startedAtMs: startedAtMs is int ? startedAtMs : null,
        pausedAtMs: pausedAtMs is int ? pausedAtMs : null,
        stoppedAtMs: stoppedAtMs is int ? stoppedAtMs : null,
        accumulatedSecs: acc is int && acc > 0 ? acc : 0,
        revision: rev is int && rev > 0 ? rev : 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Single persisted store for the live timer state machine in SharedPreferences.
///
/// Mirrors Kotlin `ActiveTimerStore.kt` under the same `active_timer_state_v1`
/// key (prefixed `flutter.` by the shared_preferences Android plugin).
class ActiveTimerStore {
  const ActiveTimerStore(this._prefs);

  final SharedPreferences _prefs;

  static const stateKey = 'active_timer_state_v1';

  // Legacy keys read only for one-time upgrade compatibility and cleared on write.
  static const legacyStartKey = 'timer_start_ms';
  static const legacyAccKey = 'timer_paused_accumulated_secs';
  static const legacyProfileKey = 'timer_profile_id';

  ActiveTimerRecord read() {
    final parsed = ActiveTimerRecord.tryParse(_prefs.getString(stateKey));
    if (parsed != null) return parsed;

    // One-time read fallback for installs upgrading from legacy split keys.
    final startMs = _prefs.getInt(legacyStartKey);
    final accSecs = _prefs.getInt(legacyAccKey) ?? 0;
    final profileId = _prefs.getString(legacyProfileKey) ?? 'default';
    if (startMs != null && startMs > 0) {
      return ActiveTimerRecord(
        status: ActiveTimerStatus.running,
        profileId: profileId,
        startedAtMs: startMs,
        pausedAtMs: null,
        stoppedAtMs: null,
        accumulatedSecs: accSecs > 0 ? accSecs : 0,
        revision: 0,
      );
    }
    if (accSecs > 0) {
      return ActiveTimerRecord(
        status: ActiveTimerStatus.paused,
        profileId: profileId,
        startedAtMs: null,
        pausedAtMs: null,
        stoppedAtMs: null,
        accumulatedSecs: accSecs,
        revision: 0,
      );
    }
    return ActiveTimerRecord.idle(profileId: profileId);
  }

  Future<void> write(ActiveTimerRecord record) async {
    await _prefs.setString(stateKey, record.toJsonString());
    await _clearLegacyKeys();
  }

  Future<ActiveTimerRecord> clear({int? revision}) async {
    final current = read();
    final nextRev = revision ?? (current.revision + 1);
    final idle = ActiveTimerRecord.idle(revision: nextRev);
    await _prefs.setString(stateKey, idle.toJsonString());
    await _clearLegacyKeys();
    return idle;
  }

  Future<void> _clearLegacyKeys() async {
    if (_prefs.containsKey(legacyStartKey)) {
      await _prefs.remove(legacyStartKey);
    }
    if (_prefs.containsKey(legacyAccKey)) {
      await _prefs.remove(legacyAccKey);
    }
    if (_prefs.containsKey(legacyProfileKey)) {
      await _prefs.remove(legacyProfileKey);
    }
  }
}
