import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/photo_asset.dart';

/// One day-level highlight entry exported for PunctumTemporis using its exact
/// `YYYY-MM-DD` dayKey contract, with zero Dart package dependency on
/// `apps/PunctumTemporis`.
@immutable
class PunctumDayHighlight {
  const PunctumDayHighlight({
    required this.dayKey,
    required this.lucidaPhotoId,
    required this.filePath,
    required this.exifDate,
    this.notes = '',
    this.tags = const [],
    this.detectedFaces = const [],
    this.locationLabel,
    this.latitude,
    this.longitude,
  });

  /// Exact `YYYY-MM-DD` key matching `PunctumTemporis` `Clip.date`.
  final String dayKey;
  final String lucidaPhotoId;
  final String filePath;
  final String exifDate;
  final String notes;
  final List<String> tags;
  final List<String> detectedFaces;
  final String? locationLabel;
  final double? latitude;
  final double? longitude;

  Map<String, dynamic> toJson() => {
        'dayKey': dayKey,
        'date': dayKey,
        'lucidaPhotoId': lucidaPhotoId,
        'type': 'photo',
        'filePath': filePath,
        'exifDate': exifDate,
        'notes': notes,
        'tags': tags,
        'detectedFaces': detectedFaces,
        if (locationLabel != null && locationLabel!.isNotEmpty)
          'locationLabel': locationLabel,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
      };

  factory PunctumDayHighlight.fromJson(Map<String, dynamic> json) {
    final day = (json['dayKey'] as String?) ?? (json['date'] as String?) ?? '';
    return PunctumDayHighlight(
      dayKey: day,
      lucidaPhotoId: (json['lucidaPhotoId'] as String?) ?? '',
      filePath: (json['filePath'] as String?) ?? '',
      exifDate: (json['exifDate'] as String?) ?? day,
      notes: (json['notes'] as String?) ?? '',
      tags: (json['tags'] as List?)?.cast<String>() ?? const [],
      detectedFaces:
          (json['detectedFaces'] as List?)?.cast<String>() ?? const [],
      locationLabel: json['locationLabel'] as String?,
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
    );
  }
}

/// A day entry imported from either a `lucida_punctum_handoff.v1.json` file
/// or a raw `PunctumTemporis` `metadata.json` export.
@immutable
class PunctumImportedDay {
  const PunctumImportedDay({
    required this.dayKey,
    required this.clipCount,
    this.locationLabel,
    this.notes,
    this.tags = const [],
    this.detectedFaces = const [],
  });

  final String dayKey;
  final int clipCount;
  final String? locationLabel;
  final String? notes;
  final List<String> tags;
  final List<String> detectedFaces;
}

/// Summary of which calendar days in a month already have a PunctumTemporis
/// highlight vs open gaps.
@immutable
class MonthPunctumCoverage {
  const MonthPunctumCoverage({
    required this.year,
    required this.month,
    required this.totalDays,
    required this.coveredDayKeys,
    required this.gapDayKeys,
  });

  final int year;
  final int month;
  final int totalDays;
  final List<String> coveredDayKeys;
  final List<String> gapDayKeys;

  double get completionRatio =>
      totalDays == 0 ? 0.0 : coveredDayKeys.length / totalDays;
}

/// Decoupled, open JSON bridge between Lucida Photo Vault and
/// PunctumTemporis. Keeps both apps independent with zero cross-package Dart
/// imports.
class PunctumBridge {
  const PunctumBridge._();

  static const String handoffSchema = 'openhearth.lucida.punctum_handoff.v1';
  static const String defaultFileName = 'lucida_punctum_handoff.v1.json';

  static final RegExp _dayKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static bool isValidDayKey(String raw) => _dayKeyPattern.hasMatch(raw);

  /// Converts a Lucida [PhotoAsset] into a `PunctumTemporis`-ready day entry.
  /// Defaults to stripping GPS coordinates unless [includeGps] is explicitly
  /// opted in.
  static PunctumDayHighlight toHighlight(
    PhotoAsset asset, {
    bool includeGps = false,
  }) {
    final notesText = asset.caption.trim().isNotEmpty
        ? asset.caption.trim()
        : asset.displayTitle;
    return PunctumDayHighlight(
      dayKey: asset.dayKey,
      lucidaPhotoId: asset.id,
      filePath: asset.sourcePath,
      exifDate: formatDayKey(asset.capturedAt.toUtc()),
      notes: notesText,
      tags: asset.tags,
      detectedFaces: asset.people,
      locationLabel:
          asset.exif.placeLabel.isNotEmpty ? asset.exif.placeLabel : null,
      latitude: includeGps ? asset.exif.latitude : null,
      longitude: includeGps ? asset.exif.longitude : null,
    );
  }

  /// Exports all assets flagged with `punctumHighlight == true` into a clean,
  /// versioned `lucida_punctum_handoff.v1.json` document keyed by
  /// `YYYY-MM-DD`.
  static String exportHandoffJson(
    List<PhotoAsset> assets, {
    DateTime? exportedAt,
    bool includeGps = false,
  }) {
    final highlighted = assets
        .where((a) => !a.isDeleted && !a.isLocked && !a.isArchived && a.punctumHighlight)
        .toList()
      ..sort((a, b) => a.dayKey.compareTo(b.dayKey));

    // One anchor highlight per dayKey (highest rating / favorite wins).
    final byDay = <String, PhotoAsset>{};
    for (final a in highlighted) {
      final prev = byDay[a.dayKey];
      if (prev == null ||
          a.rating > prev.rating ||
          (a.rating == prev.rating && a.isFavorite && !prev.isFavorite)) {
        byDay[a.dayKey] = a;
      }
    }

    final highlightsMap = <String, Map<String, dynamic>>{};
    for (final entry in byDay.entries) {
      highlightsMap[entry.key] =
          toHighlight(entry.value, includeGps: includeGps).toJson();
    }

    final bundle = {
      'schema': handoffSchema,
      'exportedAt': (exportedAt ?? DateTime.now().toUtc()).toUtc().toIso8601String(),
      'sourceApp': 'lucida',
      'targetApp': 'punctum_temporis',
      'dayCount': highlightsMap.length,
      'highlightsByDay': highlightsMap,
    };

    return const JsonEncoder.withIndent('  ').convert(bundle);
  }

  /// Imports either:
  /// 1. A `lucida_punctum_handoff.v1.json` bundle (`highlightsByDay`), OR
  /// 2. A native `PunctumTemporis` `metadata.json` snapshot (`clips: { "YYYY-MM-DD": [...] }`).
  static List<PunctumImportedDay> importSnapshotJson(String jsonText) {
    final decoded = jsonDecode(jsonText);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected a JSON object for Punctum snapshot.');
    }

    final result = <PunctumImportedDay>[];

    // Format A: lucida_punctum_handoff.v1
    if (decoded['highlightsByDay'] is Map) {
      final byDay = Map<String, dynamic>.from(decoded['highlightsByDay'] as Map);
      for (final entry in byDay.entries) {
        if (!isValidDayKey(entry.key) || entry.value is! Map) continue;
        final h = PunctumDayHighlight.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
        result.add(
          PunctumImportedDay(
            dayKey: entry.key,
            clipCount: 1,
            locationLabel: h.locationLabel,
            notes: h.notes,
            tags: h.tags,
            detectedFaces: h.detectedFaces,
          ),
        );
      }
      result.sort((a, b) => a.dayKey.compareTo(b.dayKey));
      return result;
    }

    // Format B: PunctumTemporis native metadata.json (`clips: { "YYYY-MM-DD": [ ... ] }`)
    if (decoded['clips'] is Map) {
      final clipsByDay = Map<String, dynamic>.from(decoded['clips'] as Map);
      for (final entry in clipsByDay.entries) {
        if (!isValidDayKey(entry.key)) continue;
        final rawRows = entry.value is List
            ? entry.value as List
            : (entry.value is Map ? [entry.value] : const []);
        if (rawRows.isEmpty) continue;

        final first = rawRows.first is Map
            ? Map<String, dynamic>.from(rawRows.first as Map)
            : const <String, dynamic>{};
        result.add(
          PunctumImportedDay(
            dayKey: entry.key,
            clipCount: rawRows.length,
            locationLabel: first['locationLabel'] as String?,
            notes: first['notes'] as String?,
            tags: (first['tags'] as List?)?.cast<String>() ?? const [],
            detectedFaces:
                (first['detectedFaces'] as List?)?.cast<String>() ?? const [],
          ),
        );
      }
      result.sort((a, b) => a.dayKey.compareTo(b.dayKey));
      return result;
    }

    throw const FormatException(
      'Unrecognized Punctum snapshot: expected highlightsByDay or clips map.',
    );
  }

  /// Computes which calendar days in [year]-[month] have a Punctum highlight
  /// (either marked inside Lucida or imported from PunctumTemporis) vs gaps.
  static MonthPunctumCoverage monthCoverage({
    required List<PhotoAsset> assets,
    required Set<String> importedPunctumDays,
    required int year,
    required int month,
  }) {
    final daysInMonth = DateTime.utc(year, month + 1, 0).day;
    final lucidaDays = {
      for (final a in assets)
        if (!a.isDeleted && !a.isLocked && !a.isArchived && a.punctumHighlight)
          a.dayKey,
    };
    final allCovered = {...lucidaDays, ...importedPunctumDays};

    final covered = <String>[];
    final gaps = <String>[];
    final monthStr = month.toString().padLeft(2, '0');

    for (var day = 1; day <= daysInMonth; day++) {
      final key = '$year-$monthStr-${day.toString().padLeft(2, '0')}';
      if (allCovered.contains(key)) {
        covered.add(key);
      } else {
        gaps.add(key);
      }
    }

    return MonthPunctumCoverage(
      year: year,
      month: month,
      totalDays: daysInMonth,
      coveredDayKeys: List.unmodifiable(covered),
      gapDayKeys: List.unmodifiable(gaps),
    );
  }
}
