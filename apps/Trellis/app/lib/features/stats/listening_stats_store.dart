/// Local listening and study statistics store and Mind Library snapshot export.
///
/// Tracks per-day listening duration and speed-adjusted time saved in
/// `device_settings` without requiring a Drift schema bump, and combines
/// that log with existing database tables (`episodes`, `player_positions`,
/// `feeds`, `reading_days`, `cards`, `revlog`) to power the Stats screen
/// and the Mind Library JSON snapshot.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' show innerJoin;
import 'package:study_core/study_core.dart' as study;

import '../../db/database.dart';

/// Time window for the Stats screen.
enum StatsRange {
  week('7d', 7),
  month('30d', 30),
  allTime('All time', null);

  final String label;
  final int? days;
  const StatsRange(this.label, this.days);
}

/// One recorded listening bucket (aggregated per day + work).
class ListeningBucket {
  final int epochDay;
  final int workId;
  final int? feedId;
  final String feedTitle;
  final int listenedMs;
  final int savedBySpeedMs;

  const ListeningBucket({
    required this.epochDay,
    required this.workId,
    required this.feedId,
    required this.feedTitle,
    required this.listenedMs,
    required this.savedBySpeedMs,
  });

  Map<String, Object?> toJson() => {
        'day': epochDay,
        'workId': workId,
        'feedId': ?feedId,
        'feedTitle': feedTitle,
        'listenedMs': listenedMs,
        'savedBySpeedMs': savedBySpeedMs,
      };

  static ListeningBucket? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final day = raw['day'];
    final workId = raw['workId'];
    final listened = raw['listenedMs'];
    if (day is! num || workId is! num || listened is! num) return null;
    final feedId = raw['feedId'];
    final saved = raw['savedBySpeedMs'];
    return ListeningBucket(
      epochDay: day.toInt(),
      workId: workId.toInt(),
      feedId: feedId is num ? feedId.toInt() : null,
      feedTitle: raw['feedTitle'] is String ? raw['feedTitle'] as String : '',
      listenedMs: listened.toInt().clamp(0, 1 << 50),
      savedBySpeedMs: saved is num ? saved.toInt().clamp(0, 1 << 50) : 0,
    );
  }
}

/// One podcast ranked on the Stats screen.
class PodcastStat {
  final int? feedId;
  final String title;
  final int listenedMs;
  final int episodesCompleted;

  const PodcastStat({
    required this.feedId,
    required this.title,
    required this.listenedMs,
    required this.episodesCompleted,
  });
}

/// Aggregated listening and study metrics for a chosen [StatsRange].
class StatsSnapshot {
  final StatsRange range;
  final int listenedMs;
  final int savedBySpeedMs;
  final int savedByTrimMs;
  final int episodesStarted;
  final int episodesCompleted;
  final List<PodcastStat> topPodcasts;
  final int activeReadingDays;
  final int readingStreakDays;
  final int worksFinished;
  final int cardsMastered;
  final int cardsReviewed;

  const StatsSnapshot({
    required this.range,
    required this.listenedMs,
    required this.savedBySpeedMs,
    required this.savedByTrimMs,
    required this.episodesStarted,
    required this.episodesCompleted,
    required this.topPodcasts,
    required this.activeReadingDays,
    required this.readingStreakDays,
    required this.worksFinished,
    required this.cardsMastered,
    required this.cardsReviewed,
  });

  /// Total time saved from playback speed and silence trimming combined.
  int get totalSavedMs => savedBySpeedMs + savedByTrimMs;

  /// Completion rate from 0 to 100; null when no episode has been started.
  int? get completionPercent {
    if (episodesStarted <= 0) return null;
    return ((episodesCompleted * 100) / episodesStarted).round().clamp(0, 100);
  }
}

/// Time saved in milliseconds when [mediaMs] of audio is played at [speed].
///
/// At 1.0x or slower, speed saves 0 ms. At 2.0x, 60 min of audio takes 30 min
/// of wall time, saving 30 min.
int speedSavedMs(int mediaMs, double speed) {
  if (mediaMs <= 0 || speed <= 1.0) return 0;
  final wallMs = mediaMs / speed;
  return math.max(0, (mediaMs - wallMs).round());
}

/// Computes the current streak of consecutive UTC epoch days ending on [todayDay]
/// or [todayDay - 1].
int computeDayStreak(Iterable<int> epochDays, int todayDay) {
  final days = epochDays.toSet();
  if (days.isEmpty) return 0;
  var cursor = days.contains(todayDay) ? todayDay : todayDay - 1;
  var streak = 0;
  while (days.contains(cursor)) {
    streak++;
    cursor--;
  }
  return streak;
}

class ListeningStatsStore {
  ListeningStatsStore(this.db, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final AppDatabase db;
  final DateTime Function() _now;

  static String _keyFor(int profileId) => 'listening_stats_v1:$profileId';

  /// Reads all stored listening buckets for [profileId].
  Future<List<ListeningBucket>> readBuckets(int profileId) async {
    final raw = await db.deviceSettingsDao.read(_keyFor(profileId));
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = json.decode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded) ?ListeningBucket.fromJson(item),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Appends [mediaDeltaMs] listened at [speed] for [workId] on [nowMs].
  Future<void> recordListening({
    required int profileId,
    required int workId,
    int? feedId,
    required String feedTitle,
    required int mediaDeltaMs,
    required double speed,
    required int nowMs,
  }) async {
    if (mediaDeltaMs <= 0) return;
    final day = nowMs ~/ Duration.millisecondsPerDay;
    final saved = speedSavedMs(mediaDeltaMs, speed);
    final existing = List<ListeningBucket>.of(await readBuckets(profileId));
    final idx = existing.indexWhere(
      (b) => b.epochDay == day && b.workId == workId,
    );
    if (idx >= 0) {
      final prev = existing[idx];
      existing[idx] = ListeningBucket(
        epochDay: day,
        workId: workId,
        feedId: feedId ?? prev.feedId,
        feedTitle: feedTitle.isNotEmpty ? feedTitle : prev.feedTitle,
        listenedMs: prev.listenedMs + mediaDeltaMs,
        savedBySpeedMs: prev.savedBySpeedMs + saved,
      );
    } else {
      existing.add(ListeningBucket(
        epochDay: day,
        workId: workId,
        feedId: feedId,
        feedTitle: feedTitle,
        listenedMs: mediaDeltaMs,
        savedBySpeedMs: saved,
      ));
    }
    // Keep up to 4000 daily-work rows (many years of daily listening).
    if (existing.length > 4000) {
      existing.removeRange(0, existing.length - 4000);
    }
    await db.deviceSettingsDao.write(
      _keyFor(profileId),
      json.encode([for (final b in existing) b.toJson()]),
    );
  }

  /// Computes a complete [StatsSnapshot] for [profileId] over [range].
  Future<StatsSnapshot> loadSnapshot(int profileId, StatsRange range) async {
    final nowMs = _now().millisecondsSinceEpoch;
    final todayDay = nowMs ~/ Duration.millisecondsPerDay;
    final minDay = range.days == null ? null : todayDay - (range.days! - 1);
    final minMs = minDay == null ? null : minDay * Duration.millisecondsPerDay;

    final buckets = await readBuckets(profileId);
    final prefs = await db.profilesDao.readerPrefs(profileId);
    final globalSpeed = prefs.playbackSpeed;

    final feeds = await db.feedsDao.feedsOf(profileId);
    final feedById = {for (final f in feeds) f.id: f};

    final episodeRows = await (db.select(db.episodes).join([
      innerJoin(db.works, db.works.id.equalsExp(db.episodes.workId)),
    ])..where(db.works.profileId.equals(profileId)))
        .get();
    final episodeByWork = <int, Episode>{};
    for (final r in episodeRows) {
      final ep = r.readTable(db.episodes);
      episodeByWork[ep.workId] = ep;
    }

    final rawPositions = await (db.select(db.playerPositions)
          ..where((p) => p.profileId.equals(profileId)))
        .get();
    final positionByWork = {for (final p in rawPositions) p.workId: p};

    var listenedMs = 0;
    var savedSpeedTotal = 0;
    final perFeedMs = <String, int>{};
    final perFeedId = <String, int?>{};
    final perFeedCompleted = <String, int>{};
    final coveredWorks = <int>{};

    for (final b in buckets) {
      if (minDay != null && b.epochDay < minDay) continue;
      coveredWorks.add(b.workId);
      listenedMs += b.listenedMs;
      savedSpeedTotal += b.savedBySpeedMs;
      final key = b.feedTitle.isNotEmpty
          ? b.feedTitle
          : (b.feedId != null && feedById[b.feedId!] != null
              ? (feedById[b.feedId!]!.title.isNotEmpty
                  ? feedById[b.feedId!]!.title
                  : feedById[b.feedId!]!.url)
              : 'Local audio');
      perFeedMs[key] = (perFeedMs[key] ?? 0) + b.listenedMs;
      perFeedId[key] = b.feedId;
    }

    // Backfill from existing player positions and finished episodes for works
    // that played before bucket logging existed.
    var started = 0;
    var completed = 0;
    var savedByTrimMs = 0;

    for (final entry in episodeByWork.entries) {
      final workId = entry.key;
      final ep = entry.value;
      final pos = positionByWork[workId];
      final feed = feedById[ep.feedId];
      final feedTitle = feed == null
          ? 'Podcast'
          : (feed.title.isNotEmpty ? feed.title : feed.url);
      final activityMs = ep.finishedAtMs ?? pos?.updatedAtMs ?? ep.readAtMs;
      final inWindow =
          minMs == null || (activityMs != null && activityMs >= minMs);

      final isFinished = ep.finishedAtMs != null;
      final hasProgress = (pos?.tMs ?? 0) > 0 || isFinished;
      if (hasProgress && inWindow) {
        started++;
        if (isFinished) {
          completed++;
          perFeedCompleted[feedTitle] = (perFeedCompleted[feedTitle] ?? 0) + 1;
        }
      }

      if (ep.dspOriginalDurationMs != null &&
          ep.dspProcessedDurationMs != null &&
          inWindow) {
        final diff = ep.dspOriginalDurationMs! - ep.dspProcessedDurationMs!;
        if (diff > 0) savedByTrimMs += diff;
      }

      if (!coveredWorks.contains(workId) && hasProgress && inWindow) {
        final fallbackMs = isFinished
            ? (ep.durationMs ?? pos?.tMs ?? 0)
            : (pos?.tMs ?? 0);
        if (fallbackMs > 0) {
          final effSpeed = feed?.speedOverride ?? globalSpeed;
          listenedMs += fallbackMs;
          savedSpeedTotal += speedSavedMs(fallbackMs, effSpeed);
          perFeedMs[feedTitle] = (perFeedMs[feedTitle] ?? 0) + fallbackMs;
          perFeedId[feedTitle] = ep.feedId;
        }
      }
    }

    final topPodcasts = [
      for (final e in perFeedMs.entries)
        PodcastStat(
          feedId: perFeedId[e.key],
          title: e.key,
          listenedMs: e.value,
          episodesCompleted: perFeedCompleted[e.key] ?? 0,
        ),
    ]..sort((a, b) => b.listenedMs.compareTo(a.listenedMs));

    final readingDayRows = await (db.select(db.readingDays)
          ..where((r) => r.profileId.equals(profileId)))
        .get();
    final allDays = <int>{for (final r in readingDayRows) r.epochDay};

    final courseRows = await db.studyDao.coursesOf(profileId);
    var cardsMastered = 0;
    var cardsReviewed = 0;
    for (final c in courseRows) {
      final states = await db.studyDao.loadCards(c.id);
      for (final s in states.values) {
        if (study.isMastered(s.progress)) cardsMastered++;
      }
      final cardRows = await (db.select(db.cards)
            ..where((x) => x.courseId.equals(c.id)))
          .get();
      final cardIds = [for (final cr in cardRows) cr.id];
      if (cardIds.isNotEmpty) {
        final logs = await (db.select(db.revlog)
              ..where((r) => r.cardId.isIn(cardIds)))
            .get();
        for (final l in logs) {
          final day = l.tsMs ~/ Duration.millisecondsPerDay;
          allDays.add(day);
          if (minMs == null || l.tsMs >= minMs) {
            cardsReviewed++;
          }
        }
      }
    }

    final windowReadingDays = minDay == null
        ? allDays.length
        : allDays.where((d) => d >= minDay).length;
    final streak = computeDayStreak(allDays, todayDay);

    final workRows = await db.spineDao.worksOf(profileId);
    final worksFinished = workRows.where((w) {
      final d = w.finishedEpochDay;
      if (d == null) return false;
      return minDay == null || d >= minDay;
    }).length;

    return StatsSnapshot(
      range: range,
      listenedMs: listenedMs,
      savedBySpeedMs: savedSpeedTotal,
      savedByTrimMs: savedByTrimMs,
      episodesStarted: started,
      episodesCompleted: completed,
      topPodcasts: topPodcasts.take(8).toList(),
      activeReadingDays: windowReadingDays,
      readingStreakDays: streak,
      worksFinished: worksFinished,
      cardsMastered: cardsMastered,
      cardsReviewed: cardsReviewed,
    );
  }

  /// Exports a complete Mind Library JSON snapshot for [profile] that
  /// `mind_sync.py` can directly ingest into `~/.opendaisugi/mind-library/`.
  Future<String> exportMindSnapshotJson(Profile profile) async {
    final nowMs = _now().millisecondsSinceEpoch;
    final feeds = await db.feedsDao.feedsOf(profile.id);
    final feedMap = {for (final f in feeds) f.id: f};
    final works = await db.spineDao.worksOf(profile.id);
    final rawPositions = await (db.select(db.playerPositions)
          ..where((p) => p.profileId.equals(profile.id)))
        .get();
    final posMap = {for (final p in rawPositions) p.workId: p};
    final episodeRows = await (db.select(db.episodes).join([
      innerJoin(db.works, db.works.id.equalsExp(db.episodes.workId)),
    ])..where(db.works.profileId.equals(profile.id)))
        .get();
    final epMap = <int, Episode>{
      for (final r in episodeRows) r.readTable(db.episodes).workId: r.readTable(db.episodes),
    };
    final captures = await db.capturesDao.capturesOfProfile(profile.id);
    final words = await db.ledgerDao.wordsOf(profile.id);
    final stats = await loadSnapshot(profile.id, StatsRange.allTime);

    final items = <Map<String, Object?>>[];
    for (final w in works) {
      final ep = epMap[w.id];
      final feed = ep == null ? null : feedMap[ep.feedId];
      final pos = posMap[w.id];
      final segs = await db.spineDao.segmentsOf(w.id);
      final body = [for (final s in segs) s.body].join('\n\n').trim();
      final finished = w.finishedEpochDay != null || ep?.finishedAtMs != null;
      items.add({
        'id': 'trellis-${w.id}',
        'workId': w.id,
        'kind': w.kind,
        'title': w.title,
        'feedTitle': feed?.title ?? '',
        'feedUrl': feed?.url ?? '',
        'sourceUrl': w.sourceUrl ?? '',
        'enclosureUrl': ep?.enclosureUrl ?? '',
        'publishedAtMs': ep?.publishedAtMs,
        'finishedAtMs': ep?.finishedAtMs ??
            (w.finishedEpochDay == null
                ? null
                : w.finishedEpochDay! * Duration.millisecondsPerDay),
        'finished': finished,
        'positionMs': pos?.tMs ?? 0,
        'durationMs': ep?.durationMs,
        'persistence': w.persistence,
        'language': w.lang ?? feed?.language ?? '',
        'body': body.length > 24000 ? body.substring(0, 24000) : body,
      });
    }

    final payload = {
      'schema': 'trellis-mind-snapshot/v1',
      'exportedAtMs': nowMs,
      'profile': profile.name,
      'summary': {
        'listenedMs': stats.listenedMs,
        'savedBySpeedMs': stats.savedBySpeedMs,
        'episodesCompleted': stats.episodesCompleted,
        'worksFinished': stats.worksFinished,
        'cardsMastered': stats.cardsMastered,
        'readingStreakDays': stats.readingStreakDays,
      },
      'feeds': [
        for (final f in feeds)
          {
            'id': f.id,
            'title': f.title,
            'url': f.url,
            'origin': f.origin,
            'speedOverride': f.speedOverride,
          },
      ],
      'items': items,
      'captures': [
        for (final c in captures)
          {
            'workId': c.workId,
            'positionMs': c.positionMs,
            'segmentIdx': c.segmentIdx,
            'createdAtMs': c.createdAtMs,
          },
      ],
      'words': [
        for (final wd in words)
          {
            'word': wd.word,
            'lang': wd.lang,
            'addedAtMs': wd.addedAtMs,
          },
      ],
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }
}
