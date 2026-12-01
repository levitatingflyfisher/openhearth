import 'dart:convert';

/// Parsed per-profile records extracted from legacy v1 `settings` KV rows.
class ExtractedLegacySettings {
  const ExtractedLegacySettings({
    required this.deviceSettings,
    required this.habitats,
    required this.rushBests,
    required this.quarantinedSnapshots,
    required this.legacyKeys,
  });

  /// Genuine device-wide key-value preferences to keep in `settings`.
  final List<({String key, String value})> deviceSettings;

  /// Extracted habitat JSON payloads keyed by profileId.
  final Map<int, String> habitats;

  /// Extracted best rush cumulative-ms curves keyed by profileId.
  final Map<int, List<int>> rushBests;

  /// Extracted quarantined snapshots (engine or habitat) for valid profiles.
  final List<({int profileId, String kind, String payload, DateTime at})>
  quarantinedSnapshots;

  /// Every legacy per-profile key recognized (including orphaned or corrupt
  /// ones) so callers can delete them from `settings`.
  final List<String> legacyKeys;
}

/// Decodes a JSON-encoded list of cumulative millisecond marks.
/// Returns null for corrupt JSON, wrong shape, or non-numeric entries.
List<int>? decodeRushRunJson(String value) {
  try {
    final decoded = jsonDecode(value);
    if (decoded is! List) return null;
    return decoded.map((e) => (e as num).toInt()).toList(growable: false);
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

/// Average milliseconds per hatched egg for a non-empty run.
double rushRunPace(List<int> run) => run.last / run.length;

/// Partitions raw `(key, value)` rows from the v1 `settings` table into
/// device-wide preferences and structured per-profile records.
///
/// Only profiles present in [validProfileIds] emit structured domain records;
/// orphaned legacy keys for deleted profiles are still recorded in
/// [ExtractedLegacySettings.legacyKeys] so they are cleaned out of `settings`.
ExtractedLegacySettings extractLegacyPerProfileSettings(
  Iterable<({String key, String value})> rows, {
  required Set<int> validProfileIds,
  required DateTime fallbackAt,
}) {
  final deviceSettings = <({String key, String value})>[];
  final habitats = <int, String>{};
  final currentRush = <int, List<int>>{};
  final legacyRush = <int, List<List<int>>>{};
  final quarantined =
      <({int profileId, String kind, String payload, DateTime at})>[];
  final legacyKeys = <String>[];

  for (final row in rows) {
    final key = row.key;
    final value = row.value;

    if (key.startsWith('habitat.aside.')) {
      legacyKeys.add(key);
      final parsed = _parseAsideKey(key.substring('habitat.aside.'.length));
      if (parsed != null && validProfileIds.contains(parsed.profileId)) {
        quarantined.add((
          profileId: parsed.profileId,
          kind: 'habitat',
          payload: value,
          at: parsed.at ?? fallbackAt,
        ));
      }
      continue;
    }

    if (key.startsWith('habitat.')) {
      legacyKeys.add(key);
      final profileId = int.tryParse(key.substring('habitat.'.length));
      if (profileId != null && validProfileIds.contains(profileId)) {
        habitats[profileId] = value;
      }
      continue;
    }

    if (key.startsWith('engine.aside.')) {
      legacyKeys.add(key);
      final parsed = _parseAsideKey(key.substring('engine.aside.'.length));
      if (parsed != null && validProfileIds.contains(parsed.profileId)) {
        quarantined.add((
          profileId: parsed.profileId,
          kind: 'engine',
          payload: value,
          at: parsed.at ?? fallbackAt,
        ));
      }
      continue;
    }

    if (key.startsWith('rush.best.')) {
      legacyKeys.add(key);
      final rest = key.substring('rush.best.'.length);
      final dot = rest.indexOf('.');
      if (dot == -1) {
        final profileId = int.tryParse(rest);
        if (profileId != null && validProfileIds.contains(profileId)) {
          final run = decodeRushRunJson(value);
          if (run != null && run.isNotEmpty) {
            currentRush[profileId] = run;
          }
        }
      } else {
        final profileId = int.tryParse(rest.substring(0, dot));
        if (profileId != null && validProfileIds.contains(profileId)) {
          final run = decodeRushRunJson(value);
          if (run != null && run.isNotEmpty) {
            legacyRush.putIfAbsent(profileId, () => []).add(run);
          }
        }
      }
      continue;
    }

    deviceSettings.add(row);
  }

  final rushBests = <int, List<int>>{};
  for (final profileId in validProfileIds) {
    final current = currentRush[profileId];
    if (current != null && current.isNotEmpty) {
      rushBests[profileId] = current;
      continue;
    }
    final candidates = legacyRush[profileId];
    if (candidates == null || candidates.isEmpty) continue;
    List<int>? best;
    for (final run in candidates) {
      if (best == null || rushRunPace(run) < rushRunPace(best)) {
        best = run;
      }
    }
    if (best != null) {
      rushBests[profileId] = best;
    }
  }

  return ExtractedLegacySettings(
    deviceSettings: deviceSettings,
    habitats: habitats,
    rushBests: rushBests,
    quarantinedSnapshots: quarantined,
    legacyKeys: legacyKeys,
  );
}

({int profileId, DateTime? at})? _parseAsideKey(String rest) {
  final dot = rest.indexOf('.');
  if (dot <= 0) return null;
  final profileId = int.tryParse(rest.substring(0, dot));
  if (profileId == null) return null;
  final stamp = rest.substring(dot + 1);
  return (profileId: profileId, at: DateTime.tryParse(stamp));
}
