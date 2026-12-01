import 'package:flutter/foundation.dart';

import 'photo_asset.dart';

/// A muted date span (e.g. a painful week or chapter) that suppresses matching
/// photos from "On This Day" and "This Week Highlights" memory cards without
/// archiving, hiding, or deleting the photos from the Library or Search.
@immutable
class MutedDateRange {
  const MutedDateRange({
    required this.id,
    required this.label,
    required this.startDay,
    required this.endDay,
    this.muteAnniversaries = true,
  });

  final String id;
  final String label;

  /// Inclusive start calendar date formatted as `YYYY-MM-DD`.
  final String startDay;

  /// Inclusive end calendar date formatted as `YYYY-MM-DD`.
  final String endDay;

  /// When true, also suppresses future and past calendar anniversaries matching
  /// the same `MM-DD` window (so "1 Year Ago Today" / "2 Years Ago Today"
  /// throwbacks for a painful chapter stay suppressed).
  final bool muteAnniversaries;

  static final RegExp dayPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static bool isValidDay(String value) {
    if (!dayPattern.hasMatch(value)) return false;
    final parts = value.split('-');
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return false;
    if (month < 1 || month > 12 || day < 1 || day > 31) return false;
    final dt = DateTime.utc(year, month, day);
    return dt.year == year && dt.month == month && dt.day == day;
  }

  /// Returns true if [capturedUtc] falls inside this muted range (either by
  /// exact `YYYY-MM-DD` span, or by `MM-DD` anniversary when
  /// [muteAnniversaries] is true).
  bool matchesDate(DateTime capturedUtc) {
    if (!isValidDay(startDay) || !isValidDay(endDay)) return false;
    final start = startDay.compareTo(endDay) <= 0 ? startDay : endDay;
    final end = startDay.compareTo(endDay) <= 0 ? endDay : startDay;
    final candidateDay = formatDayKey(capturedUtc.toUtc());

    // 1. Exact calendar date range match.
    if (candidateDay.compareTo(start) >= 0 &&
        candidateDay.compareTo(end) <= 0) {
      return true;
    }

    if (!muteAnniversaries) return false;

    // 2. Yearly anniversary `MM-DD` window match.
    final startDate = DateTime.parse('${start}T00:00:00Z');
    final endDate = DateTime.parse('${end}T00:00:00Z');
    if (endDate.difference(startDate).inDays >= 365) {
      return true;
    }

    final startMd = start.substring(5, 10);
    final endMd = end.substring(5, 10);
    final candidateMd = candidateDay.substring(5, 10);

    if (startMd.compareTo(endMd) <= 0) {
      return candidateMd.compareTo(startMd) >= 0 &&
          candidateMd.compareTo(endMd) <= 0;
    }
    // Year-wrapping window such as Dec 28 to Jan 03.
    return candidateMd.compareTo(startMd) >= 0 ||
        candidateMd.compareTo(endMd) <= 0;
  }

  MutedDateRange copyWith({
    String? id,
    String? label,
    String? startDay,
    String? endDay,
    bool? muteAnniversaries,
  }) {
    return MutedDateRange(
      id: id ?? this.id,
      label: label ?? this.label,
      startDay: startDay ?? this.startDay,
      endDay: endDay ?? this.endDay,
      muteAnniversaries: muteAnniversaries ?? this.muteAnniversaries,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'startDay': startDay,
        'endDay': endDay,
        'muteAnniversaries': muteAnniversaries,
      };

  factory MutedDateRange.fromJson(Map<String, dynamic> json) {
    return MutedDateRange(
      id: (json['id'] as String?) ?? '',
      label: (json['label'] as String?) ?? 'Muted chapter',
      startDay: (json['startDay'] as String?) ?? '',
      endDay: (json['endDay'] as String?) ?? '',
      muteAnniversaries: (json['muteAnniversaries'] as bool?) ?? true,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MutedDateRange &&
        other.id == id &&
        other.label == label &&
        other.startDay == startDay &&
        other.endDay == endDay &&
        other.muteAnniversaries == muteAnniversaries;
  }

  @override
  int get hashCode => Object.hash(id, label, startDay, endDay, muteAnniversaries);
}

/// Persisted calm-memory suppression rules for "On This Day" and "This Week
/// Highlights". Strictly separate from Archive and Locked Folder: muted photos
/// remain intact and browsable in the Library and Search.
@immutable
class MemoryMuteConfig {
  const MemoryMuteConfig({
    this.mutedPeople = const {},
    this.mutedDateRanges = const [],
    this.mutedAssetIds = const {},
  });

  final Set<String> mutedPeople;
  final List<MutedDateRange> mutedDateRanges;
  final Set<String> mutedAssetIds;

  bool get isEmpty =>
      mutedPeople.isEmpty && mutedDateRanges.isEmpty && mutedAssetIds.isEmpty;

  int get totalRuleCount =>
      mutedPeople.length + mutedDateRanges.length + mutedAssetIds.length;

  /// Case-insensitive check for whether [personName] is muted from Memories.
  bool isPersonMuted(String personName) {
    final needle = personName.trim().toLowerCase();
    if (needle.isEmpty) return false;
    return mutedPeople.any((p) => p.trim().toLowerCase() == needle);
  }

  bool isAssetDirectlyMuted(String assetId) => mutedAssetIds.contains(assetId);

  /// Returns true if [asset] is suppressed from Memories by direct photo mute,
  /// muted person, or muted date range (including yearly anniversaries when
  /// configured).
  bool isAssetMuted(PhotoAsset asset) {
    if (mutedAssetIds.contains(asset.id)) return true;
    if (asset.people.any(isPersonMuted)) return true;
    final capturedUtc = asset.capturedAt.toUtc();
    for (final range in mutedDateRanges) {
      if (range.matchesDate(capturedUtc)) return true;
    }
    return false;
  }

  MemoryMuteConfig copyWith({
    Set<String>? mutedPeople,
    List<MutedDateRange>? mutedDateRanges,
    Set<String>? mutedAssetIds,
  }) {
    return MemoryMuteConfig(
      mutedPeople: mutedPeople ?? this.mutedPeople,
      mutedDateRanges: mutedDateRanges ?? this.mutedDateRanges,
      mutedAssetIds: mutedAssetIds ?? this.mutedAssetIds,
    );
  }

  Map<String, dynamic> toJson() => {
        'mutedPeople': (mutedPeople.toList()..sort()),
        'mutedDateRanges': mutedDateRanges.map((r) => r.toJson()).toList(),
        'mutedAssetIds': (mutedAssetIds.toList()..sort()),
      };

  factory MemoryMuteConfig.fromJson(Map<String, dynamic> json) {
    final rawPeople =
        (json['mutedPeople'] as List?)?.whereType<String>().toSet() ??
            const <String>{};
    final rawRanges = (json['mutedDateRanges'] as List?) ?? const [];
    final ranges = <MutedDateRange>[
      for (final item in rawRanges)
        if (item is Map)
          MutedDateRange.fromJson(Map<String, dynamic>.from(item)),
    ];
    final rawIds =
        (json['mutedAssetIds'] as List?)?.whereType<String>().toSet() ??
            const <String>{};
    return MemoryMuteConfig(
      mutedPeople: Set<String>.unmodifiable(rawPeople),
      mutedDateRanges: List<MutedDateRange>.unmodifiable(ranges),
      mutedAssetIds: Set<String>.unmodifiable(rawIds),
    );
  }
}
