import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../models/memory_mute.dart';
import '../models/photo_asset.dart';
import 'dam_service.dart';
import 'library_service.dart';
import 'visual_burst_analyzer.dart';

/// Apple Photos stepped timeline zoom levels.
enum TimelineZoomLevel {
  years('Years'),
  months('Months'),
  days('Days'),
  all('All');

  const TimelineZoomLevel(this.label);
  final String label;
}

/// Chronological group returned by [MemorySearchService.groupTimeline].
@immutable
class TimelineSection {
  const TimelineSection({
    required this.key,
    required this.title,
    required this.subtitle,
    required this.assets,
  });

  final String key;
  final String title;
  final String subtitle;
  final List<PhotoAsset> assets;
}

/// Smart burst stack grouping near-simultaneous shots and picking the crispest
/// frame as the stack cover.
@immutable
class BurstStack {
  const BurstStack({
    required this.stackId,
    required this.bestShot,
    required this.members,
  });

  final String stackId;
  final PhotoAsset bestShot;
  final List<PhotoAsset> members;

  bool get isMultiShot => members.length > 1;
  int get count => members.length;
}

/// Local "On This Day" or Snapchat-style flashback memory card.
@immutable
class ThrowbackMemory {
  const ThrowbackMemory({
    required this.id,
    required this.headline,
    required this.subtitle,
    required this.badge,
    required this.assets,
  });

  final String id;
  final String headline;
  final String subtitle;
  final String badge;
  final List<PhotoAsset> assets;

  PhotoAsset get cover => assets.first;
}

/// Local person or pet cluster built from on-device face labels.
@immutable
class PersonCluster {
  const PersonCluster({
    required this.name,
    required this.coverAsset,
    required this.assetCount,
    required this.assetIds,
  });

  final String name;
  final PhotoAsset coverAsset;
  final int assetCount;
  final List<String> assetIds;
}

/// Offline geographic cluster grouped by place label or 0.1-degree grid bucket
/// (zero cloud map tiles required).
@immutable
class OfflinePlaceCluster {
  const OfflinePlaceCluster({
    required this.label,
    required this.gridKey,
    required this.coverAsset,
    required this.assetCount,
    this.centerLat,
    this.centerLon,
  });

  final String label;
  final String gridKey;
  final PhotoAsset coverAsset;
  final int assetCount;
  final double? centerLat;
  final double? centerLon;
}

/// Scored offline search result combining BM25 lexical score and pluggable
/// SigLIP 2 cosine similarity.
@immutable
class MemorySearchHit {
  const MemorySearchHit({
    required this.asset,
    required this.score,
    required this.bm25Score,
    required this.semanticScore,
    required this.matchedReasons,
  });

  final PhotoAsset asset;
  final double score;
  final double bm25Score;
  final double semanticScore;
  final List<String> matchedReasons;
}

/// Intelligence engine combining Apple Photos stepped zoom & burst stacks,
/// Google Photos BM25 + SigLIP 2 offline search & people/places clustering,
/// and Snapchat-style local "On This Day" throwback cards.
class MemorySearchService {
  const MemorySearchService._();

  /// Groups [assets] chronologically according to Apple Photos [zoom] level.
  static List<TimelineSection> groupTimeline(
    List<PhotoAsset> assets,
    TimelineZoomLevel zoom,
  ) {
    final sorted = assets
        .where((a) => !a.isDeleted && !a.isLocked)
        .toList()
      ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    if (sorted.isEmpty) return const [];

    if (zoom == TimelineZoomLevel.all) {
      return [
        TimelineSection(
          key: 'all',
          title: 'All Photos',
          subtitle: sorted.length == 1 ? '1 photo' : '${sorted.length} photos',
          assets: sorted,
        ),
      ];
    }

    final grouped = <String, List<PhotoAsset>>{};
    final titles = <String, String>{};
    final monthFmt = DateFormat('MMMM yyyy');
    final dayFmt = DateFormat('EEE, MMM d, yyyy');

    for (final asset in sorted) {
      final dt = asset.capturedAt.toUtc();
      late final String key;
      late final String title;
      switch (zoom) {
        case TimelineZoomLevel.years:
          key = '${dt.year}';
          title = '${dt.year}';
        case TimelineZoomLevel.months:
          key = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
          title = monthFmt.format(dt);
        case TimelineZoomLevel.days:
          key = asset.dayKey;
          title = dayFmt.format(dt);
        case TimelineZoomLevel.all:
          key = 'all';
          title = 'All Photos';
      }
      grouped.putIfAbsent(key, () => []).add(asset);
      titles[key] = title;
    }

    return [
      for (final entry in grouped.entries)
        TimelineSection(
          key: entry.key,
          title: titles[entry.key]!,
          subtitle: _sectionPlaceSubtitle(entry.value),
          assets: List.unmodifiable(entry.value),
        ),
    ];
  }

  static String _sectionPlaceSubtitle(List<PhotoAsset> items) {
    final places = items
        .map((a) => a.exif.placeLabel.trim())
        .where((p) => p.isNotEmpty)
        .toSet()
        .take(2)
        .toList();
    final countText = '${items.length} ${items.length == 1 ? 'photo' : 'photos'}';
    if (places.isEmpty) return countText;
    return '$countText | ${places.join(', ')}';
  }

  /// Groups rapid-fire burst shots (either sharing `burstGroupId` or captured
  /// within [window] seconds of each other in the same folder) and picks the
  /// crispest frame by sharpness, rating, and Pick flag.
  ///
  /// When [visualFingerprints] are supplied for assets, ungrouped shots within
  /// [window] are only merged when [VisualBurstAnalyzer.isNearDuplicate] holds
  /// against the sharpest anchor in the stack, preventing distinct scenes shot
  /// seconds apart from being falsely merged.
  static List<BurstStack> buildBurstStacks(
    List<PhotoAsset> assets, {
    Duration window = const Duration(seconds: 12),
    Map<String, VisualFingerprint>? visualFingerprints,
  }) {
    final eligible = assets
        .where((a) => !a.isDeleted && !a.isArchived && !a.isLocked)
        .toList();
    if (eligible.isEmpty) return const [];
    final chrono = eligible
      ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));

    final explicitGroups = <String, List<PhotoAsset>>{};
    final ungrouped = <PhotoAsset>[];

    for (final a in chrono) {
      if (a.burstGroupId != null && a.burstGroupId!.isNotEmpty) {
        explicitGroups.putIfAbsent(a.burstGroupId!, () => []).add(a);
      } else {
        ungrouped.add(a);
      }
    }

    final rawClusters = <({String id, List<PhotoAsset> members})>[
      for (final e in explicitGroups.entries) (id: e.key, members: e.value),
    ];

    if (ungrouped.isNotEmpty) {
      if (visualFingerprints == null || visualFingerprints.isEmpty) {
        var current = <PhotoAsset>[ungrouped.first];
        for (var i = 1; i < ungrouped.length; i++) {
          final prev = current.last;
          final next = ungrouped[i];
          final withinWindow =
              next.capturedAt.difference(prev.capturedAt).abs() <= window &&
                  next.folderName == prev.folderName;
          if (withinWindow) {
            current.add(next);
          } else {
            rawClusters.add((id: 'stack_${current.first.id}', members: current));
            current = [next];
          }
        }
        rawClusters.add((id: 'stack_${current.first.id}', members: current));
      } else {
        final openClusters = <List<PhotoAsset>>[];
        for (final next in ungrouped) {
          final nextFp = visualFingerprints[next.id];
          List<PhotoAsset>? matchedCluster;
          var bestSim = -1.0;

          for (final cluster in openClusters) {
            final latest = cluster.last;
            final withinWindow =
                next.capturedAt.difference(latest.capturedAt).abs() <= window &&
                    next.folderName == latest.folderName;
            if (!withinWindow) continue;

            if (nextFp == null) {
              matchedCluster = cluster;
              break;
            }
            final anchor = pickBestShot(
              cluster,
              visualFingerprints: visualFingerprints,
            );
            final anchorFp = visualFingerprints[anchor.id];
            if (anchorFp == null) {
              matchedCluster = cluster;
              break;
            }
            if (VisualBurstAnalyzer.isNearDuplicate(nextFp, anchorFp)) {
              final sim = VisualBurstAnalyzer.visualSimilarity(nextFp, anchorFp);
              if (sim > bestSim) {
                bestSim = sim;
                matchedCluster = cluster;
              }
            }
          }

          if (matchedCluster != null) {
            matchedCluster.add(next);
          } else {
            openClusters.add([next]);
          }
        }

        for (final cluster in openClusters) {
          rawClusters.add((id: 'stack_${cluster.first.id}', members: cluster));
        }
      }
    }

    final stacks = <BurstStack>[];
    for (final cluster in rawClusters) {
      final best = pickBestShot(
        cluster.members,
        visualFingerprints: visualFingerprints,
      );
      stacks.add(
        BurstStack(
          stackId: cluster.id,
          bestShot: best,
          members: List.unmodifiable(cluster.members),
        ),
      );
    }

    stacks.sort((a, b) => b.bestShot.capturedAt.compareTo(a.bestShot.capturedAt));
    return stacks;
  }

  /// Selects the best frame in a burst stack: non-rejected Pick beats others,
  /// then highest local sharpness score (using [visualFingerprints] when
  /// provided), then star rating.
  static PhotoAsset pickBestShot(
    List<PhotoAsset> members, {
    Map<String, VisualFingerprint>? visualFingerprints,
  }) {
    assert(members.isNotEmpty);
    double sharpnessOf(PhotoAsset a) =>
        visualFingerprints?[a.id]?.sharpnessScore ?? a.mlIndex.sharpnessScore;

    final ordered = List<PhotoAsset>.from(members)
      ..sort((a, b) {
        // Rejects never beat non-rejects.
        final aRej = a.cullFlag == CullFlag.reject ? 1 : 0;
        final bRej = b.cullFlag == CullFlag.reject ? 1 : 0;
        if (aRej != bRej) return aRej.compareTo(bRej);

        // Highest sharpness score wins primary technical quality.
        final sharpCmp = sharpnessOf(b).compareTo(sharpnessOf(a));
        if (sharpCmp != 0) return sharpCmp;

        // Pick flag breaks sharpness ties.
        final aPick = a.cullFlag == CullFlag.pick ? 1 : 0;
        final bPick = b.cullFlag == CullFlag.pick ? 1 : 0;
        if (aPick != bPick) return bPick.compareTo(aPick);

        // Rating breaks remaining ties.
        final ratingCmp = b.rating.compareTo(a.rating);
        if (ratingCmp != 0) return ratingCmp;

        return a.capturedAt.compareTo(b.capturedAt);
      });
    return ordered.first;
  }

  /// Generates 100% local "On This Day" and "This Week Highlights" memory cards
  /// using [now], strictly enforcing [muteConfig] and excluding deleted,
  /// archived, locked, and rejected photos.
  static List<ThrowbackMemory> buildMemories(
    List<PhotoAsset> assets,
    DateTime now, {
    MemoryMuteConfig muteConfig = const MemoryMuteConfig(),
    Set<String> lockedAssetIds = const {},
  }) {
    final active = assets
        .where(
          (a) =>
              !a.isDeleted &&
              !a.isArchived &&
              !a.isLocked &&
              !lockedAssetIds.contains(a.id) &&
              a.cullFlag != CullFlag.reject &&
              !muteConfig.isAssetMuted(a),
        )
        .toList();
    if (active.isEmpty) return const [];
    final utcNow = now.toUtc();
    final cards = <ThrowbackMemory>[];

    // 1. Exact "N Years Ago Today" cards (same month & day in prior years).
    final onThisDayByYear = <int, List<PhotoAsset>>{};
    for (final a in active) {
      final dt = a.capturedAt.toUtc();
      if (dt.year < utcNow.year &&
          dt.month == utcNow.month &&
          dt.day == utcNow.day) {
        onThisDayByYear.putIfAbsent(dt.year, () => []).add(a);
      }
    }
    final yearsDesc = onThisDayByYear.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final year in yearsDesc) {
      final diff = utcNow.year - year;
      final group = onThisDayByYear[year]!
        ..sort((a, b) => b.rating.compareTo(a.rating));
      cards.add(
        ThrowbackMemory(
          id: 'on_this_day_$year',
          headline: diff == 1 ? '1 Year Ago Today' : '$diff Years Ago Today',
          subtitle: '${group.first.displayTitle} (${group.length} ${group.length == 1 ? 'shot' : 'shots'})',
          badge: '$year',
          assets: List.unmodifiable(group),
        ),
      );
    }

    // 2. "This Week in Years Past" (within +-3 days of today's month/day).
    final weekPast = <PhotoAsset>[];
    for (final a in active) {
      final dt = a.capturedAt.toUtc();
      if (dt.year >= utcNow.year) continue;
      if (dt.month == utcNow.month && dt.day == utcNow.day) continue;
      final projected = DateTime.utc(utcNow.year, dt.month, dt.day);
      final delta = projected.difference(
        DateTime.utc(utcNow.year, utcNow.month, utcNow.day),
      ).inDays.abs();
      if (delta <= 3) {
        weekPast.add(a);
      }
    }
    if (weekPast.isNotEmpty) {
      weekPast.sort((a, b) => b.rating.compareTo(a.rating));
      cards.add(
        ThrowbackMemory(
          id: 'this_week_past',
          headline: 'This Week Highlights',
          subtitle: '${weekPast.length} throwbacks from past years',
          badge: 'Flashback',
          assets: List.unmodifiable(weekPast),
        ),
      );
    }

    // 3. Recent Top Selects (favorites or 4+ stars from last 30 days).
    final cutoff = utcNow.subtract(const Duration(days: 30));
    final recentTop = active
        .where(
          (a) =>
              a.capturedAt.isAfter(cutoff) &&
              (a.isFavorite || a.rating >= 4 || a.cullFlag == CullFlag.pick),
        )
        .toList()
      ..sort((a, b) => b.rating.compareTo(a.rating));
    if (recentTop.isNotEmpty) {
      cards.add(
        ThrowbackMemory(
          id: 'recent_highlights',
          headline: 'Recent Top Selects',
          subtitle: '${recentTop.length} favorite moments from the last 30 days',
          badge: '30 Days',
          assets: List.unmodifiable(recentTop),
        ),
      );
    }

    return cards;
  }

  /// Compatibility alias delegating to [buildMemories].
  static List<ThrowbackMemory> generateThrowbacks(
    List<PhotoAsset> assets,
    DateTime now, {
    MemoryMuteConfig muteConfig = const MemoryMuteConfig(),
    Set<String> lockedAssetIds = const {},
  }) =>
      buildMemories(
        assets,
        now,
        muteConfig: muteConfig,
        lockedAssetIds: lockedAssetIds,
      );

  /// Builds local People & Pets clusters ordered by photo count.
  /// Strictly excludes locked and deleted assets.
  static List<PersonCluster> buildPeopleClusters(List<PhotoAsset> assets) {
    final map = <String, List<PhotoAsset>>{};
    for (final a in assets) {
      if (a.isDeleted || a.isLocked) continue;
      for (final p in a.people) {
        final clean = p.trim();
        if (clean.isEmpty) continue;
        map.putIfAbsent(clean, () => []).add(a);
      }
    }
    final clusters = <PersonCluster>[];
    for (final e in map.entries) {
      final ordered = List<PhotoAsset>.from(e.value)
        ..sort((a, b) {
          final r = b.rating.compareTo(a.rating);
          return r != 0 ? r : b.capturedAt.compareTo(a.capturedAt);
        });
      clusters.add(
        PersonCluster(
          name: e.key,
          coverAsset: ordered.first,
          assetCount: ordered.length,
          assetIds: ordered.map((a) => a.id).toList(),
        ),
      );
    }
    clusters.sort((a, b) => b.assetCount.compareTo(a.assetCount));
    return clusters;
  }

  /// Builds offline Places clusters using `placeLabel` when present, or a
  /// coarse 0.1-degree (~11 km) lat/lon grid bucket when only coordinates exist.
  static List<OfflinePlaceCluster> buildPlaceClusters(List<PhotoAsset> assets) {
    final grouped = <String, List<PhotoAsset>>{};
    final labels = <String, String>{};

    for (final a in assets) {
      if (a.isDeleted || a.isLocked) continue;
      final hasLabel = a.exif.placeLabel.trim().isNotEmpty;
      final hasGps = a.exif.hasGps;
      if (!hasLabel && !hasGps) continue;

      late final String key;
      late final String label;
      if (hasLabel) {
        label = a.exif.placeLabel.trim();
        key = 'label:${label.toLowerCase()}';
      } else {
        final latCell = (a.exif.latitude! * 10).round() / 10.0;
        final lonCell = (a.exif.longitude! * 10).round() / 10.0;
        key = 'geo:${latCell.toStringAsFixed(1)},${lonCell.toStringAsFixed(1)}';
        label = 'Near ${latCell.toStringAsFixed(1)}°, ${lonCell.toStringAsFixed(1)}°';
      }
      grouped.putIfAbsent(key, () => []).add(a);
      labels[key] = label;
    }

    final clusters = <OfflinePlaceCluster>[];
    for (final entry in grouped.entries) {
      final list = entry.value
        ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
      final withGps = list.where((a) => a.exif.hasGps).toList();
      final avgLat = withGps.isEmpty
          ? null
          : withGps.map((a) => a.exif.latitude!).reduce((x, y) => x + y) /
              withGps.length;
      final avgLon = withGps.isEmpty
          ? null
          : withGps.map((a) => a.exif.longitude!).reduce((x, y) => x + y) /
              withGps.length;
      clusters.add(
        OfflinePlaceCluster(
          label: labels[entry.key]!,
          gridKey: entry.key,
          coverAsset: list.first,
          assetCount: list.length,
          centerLat: avgLat,
          centerLon: avgLon,
        ),
      );
    }

    clusters.sort((a, b) => b.assetCount.compareTo(a.assetCount));
    return clusters;
  }

  /// Cosine similarity helper for pluggable SigLIP 2 semantic vectors.
  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.isEmpty || b.isEmpty || a.length != b.length) return 0.0;
    var dot = 0.0;
    var normA = 0.0;
    var normB = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }
    if (normA <= 1e-12 || normB <= 1e-12) return 0.0;
    return dot / (sqrt(normA) * sqrt(normB));
  }

  /// Natural-language + structured DAM offline search combining BM25 lexical
  /// scoring, DAM structured operators, and pluggable SigLIP 2 cosine
  /// similarity.
  ///
  /// Strictly excludes locked and deleted assets. Excludes archived assets by
  /// default unless [includeArchived] is true or [query] explicitly references
  /// `archived` (e.g. `archived == true`).
  static List<MemorySearchHit> search({
    required List<PhotoAsset> assets,
    required String query,
    SemanticEmbedder embedder = const DeterministicLocalEmbedder(),
    bool includeArchived = false,
  }) {
    final trimmed = query.trim();
    final explicitlyQueriesArchived = RegExp(
      r'\barchived\s*(==|!=|:)',
      caseSensitive: false,
    ).hasMatch(trimmed);
    final allowArchived = includeArchived || explicitlyQueriesArchived;

    final searchable = assets
        .where(
          (a) =>
              !a.isDeleted &&
              !a.isLocked &&
              (allowArchived || !a.isArchived),
        )
        .toList();

    if (trimmed.isEmpty) {
      return [
        for (final a in searchable)
          MemorySearchHit(
            asset: a,
            score: 1.0,
            bm25Score: 0.0,
            semanticScore: 0.0,
            matchedReasons: const [],
          ),
      ];
    }

    // If the query uses structured Corporate DAM syntax, delegate to DAM filter
    // first so exact relational constraints are never diluted by fuzzy ranking.
    final isStructured = RegExp(
      r'(==|!=|>=|<=|>|<|\bAND\b|\bOR\b|\bNOT\b|\w+:\S+)',
    ).hasMatch(trimmed);

    if (isStructured) {
      final filtered = DamService.filterByQuery(searchable, trimmed);
      return [
        for (final a in filtered)
          MemorySearchHit(
            asset: a,
            score: 10.0 + a.rating,
            bm25Score: 10.0,
            semanticScore: 0.0,
            matchedReasons: const ['DAM Filter'],
          ),
      ];
    }

    final queryTerms = _tokenize(trimmed);
    if (queryTerms.isEmpty) return const [];

    final queryVec = embedder.embedText(trimmed);

    // Precompute BM25 document frequencies.
    final docTokens = <String, List<String>>{};
    final df = <String, int>{};
    var totalLen = 0;
    for (final a in searchable) {
      final toks = _tokenize(_assetSearchDocument(a));
      docTokens[a.id] = toks;
      totalLen += toks.length;
      for (final unique in toks.toSet()) {
        df[unique] = (df[unique] ?? 0) + 1;
      }
    }
    final avgdl = searchable.isEmpty ? 1.0 : max(1.0, totalLen / searchable.length);
    const k1 = 1.5;
    const b = 0.75;
    final nDocs = searchable.length;

    final hits = <MemorySearchHit>[];
    for (final a in searchable) {
      final toks = docTokens[a.id] ?? const [];
      final tfMap = <String, int>{};
      for (final t in toks) {
        tfMap[t] = (tfMap[t] ?? 0) + 1;
      }

      var bm25 = 0.0;
      final reasons = <String>{};
      for (final q in queryTerms) {
        // Exact token or prefix match for natural typing.
        var tf = tfMap[q] ?? 0;
        if (tf == 0) {
          for (final entry in tfMap.entries) {
            if (entry.key.startsWith(q)) {
              tf += entry.value;
            }
          }
        }
        if (tf > 0) {
          final docFreq = df[q] ?? 1;
          final idf = log(((nDocs - docFreq + 0.5) / (docFreq + 0.5)) + 1.0);
          bm25 += idf * ((tf * (k1 + 1.0)) / (tf + k1 * (1.0 - b + b * (toks.length / avgdl))));
          _collectMatchReason(a, q, reasons);
        }
      }

      final semantic = a.mlIndex.hasEmbedding
          ? max(0.0, cosineSimilarity(queryVec, a.mlIndex.embeddingVector))
          : 0.0;

      // Require either a lexical hit OR a strong semantic vector match.
      if (bm25 > 0.0 || semantic >= 0.45) {
        if (semantic >= 0.45 && reasons.isEmpty) {
          reasons.add('Semantic (${a.mlIndex.embeddingModel})');
        }
        final combined = (bm25 * 1.4) + (semantic * 2.5);
        hits.add(
          MemorySearchHit(
            asset: a,
            score: combined,
            bm25Score: bm25,
            semanticScore: semantic,
            matchedReasons: reasons.toList(),
          ),
        );
      }
    }

    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits;
  }

  static void _collectMatchReason(PhotoAsset a, String term, Set<String> out) {
    if (a.people.any((p) => p.toLowerCase().contains(term))) {
      out.add('Person');
    }
    if (a.exif.placeLabel.toLowerCase().contains(term)) {
      out.add('Place');
    }
    if (a.tags.any((t) => t.toLowerCase().contains(term))) {
      out.add('Tag');
    }
    if (a.ocrText.toLowerCase().contains(term)) {
      out.add('OCR');
    }
    if (a.exif.cameraSummary.toLowerCase().contains(term)) {
      out.add('Camera');
    }
    if ('${a.capturedAt.year}' == term) {
      out.add('Year');
    }
    if (a.title.toLowerCase().contains(term) ||
        a.caption.toLowerCase().contains(term)) {
      out.add('Caption');
    }
  }

  static String _assetSearchDocument(PhotoAsset a) {
    final tagSegments = a.tags.expand((t) => t.split('/')).join(' ');
    return [
      a.title,
      a.caption,
      a.fileName,
      a.folderName,
      a.dayKey,
      '${a.capturedAt.year}',
      a.exif.placeLabel,
      a.exif.cameraSummary,
      a.exif.lensModel,
      a.ocrText,
      a.clearance.label,
      a.cullFlag.label,
      ...a.people,
      ...a.tags,
      tagSegments,
    ].join(' ');
  }

  static List<String> _tokenize(String text) {
    return text
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length >= 2)
        .toList();
  }
}
