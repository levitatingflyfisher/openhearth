import 'dart:convert';

import 'package:backup_core/backup_core.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:study_core/study_core.dart' as study;

import '../../db/database.dart';
import '../../db/search_index.dart';

/// Converts a device-local absolute audiobook path into a portable relative
/// key (`audiobooks/<workId>/<basename>`) so backups never leak absolute OS
/// filesystem paths across devices.
String portableAudiobookPath(int workId, String rawPath) {
  final normalized = rawPath.replaceAll('\\', '/');
  final marker = '/audiobooks/';
  final idx = normalized.indexOf(marker);
  if (idx >= 0) {
    return normalized.substring(idx + 1);
  }
  if (!normalized.startsWith('/') && !RegExp(r'^[A-Za-z]:/').hasMatch(normalized)) {
    return normalized;
  }
  return 'audiobooks/$workId/${p.basename(normalized)}';
}

/// The Drift <-> backup_core bridge. backup_core never sees a database;
/// it speaks DB-agnostic row maps so this bridge is the single place the
/// app's schema and the canonical v2 top-level payload tables meet.
///
/// Own backups are full-replace inside one transaction. All 27 user tables
/// travel as first-class top-level keys in v2 (zero nested riders). Legacy
/// v1 backups carrying nested riders remain restorable read-only.
///
/// The `jobs` and `deletedSnapshots` tables never travel: checkpoints and
/// trash belong to this device.
class DbBridge {
  DbBridge(this.db);

  final AppDatabase db;

  static const int _msPerDay = 86400000;

  // ── Own backup: export ─────────────────────────────────────────────

  /// The whole device as canonical v2 row maps, deterministically ordered so
  /// two exports of equal databases are deeply equal.
  Future<RowTables> exportTables() async {
    List<Map<String, Object?>> rows(List<dynamic> data) => [
          for (final d in data)
            Map<String, Object?>.from((d as DataClass).toJson())
        ];

    final cardImages = await (db.select(db.cardImages)
          ..orderBy([(i) => OrderingTerm.asc(i.name)]))
        .get();

    final audiobookFiles = await (db.select(db.audiobookFiles)
          ..orderBy([
            (f) => OrderingTerm.asc(f.workId),
            (f) => OrderingTerm.asc(f.fileIdx),
          ]))
        .get();

    return {
      'profiles': rows(await (db.select(db.profiles)
            ..orderBy([(p) => OrderingTerm.asc(p.id)]))
          .get()),
      'works': rows(await (db.select(db.works)
            ..orderBy([(w) => OrderingTerm.asc(w.id)]))
          .get()),
      'segments': rows(await (db.select(db.segments)
            ..orderBy([
              (s) => OrderingTerm.asc(s.workId),
              (s) => OrderingTerm.asc(s.idx)
            ]))
          .get()),
      'segmentLinks': rows(await (db.select(db.segmentLinks)
            ..orderBy([
              (l) => OrderingTerm.asc(l.workId),
              (l) => OrderingTerm.asc(l.segIdx),
              (l) => OrderingTerm.asc(l.ord)
            ]))
          .get()),
      'layers': rows(await (db.select(db.layers)
            ..orderBy([
              (l) => OrderingTerm.asc(l.workId),
              (l) => OrderingTerm.asc(l.segmentIdx),
              (l) => OrderingTerm.asc(l.lang)
            ]))
          .get()),
      'translationSentences': rows(await (db.select(db.translationSentences)
            ..orderBy([
              (t) => OrderingTerm.asc(t.workId),
              (t) => OrderingTerm.asc(t.segmentIdx),
              (t) => OrderingTerm.asc(t.sentenceIdx),
              (t) => OrderingTerm.asc(t.lang),
            ]))
          .get()),
      'alignments': rows(await (db.select(db.alignments)
            ..orderBy([
              (a) => OrderingTerm.asc(a.workId),
              (a) => OrderingTerm.asc(a.segmentIdx)
            ]))
          .get()),
      'positions': rows(await (db.select(db.positions)
            ..orderBy([
              (p) => OrderingTerm.asc(p.profileId),
              (p) => OrderingTerm.asc(p.workId)
            ]))
          .get()),
      'playerPositions': rows(await (db.select(db.playerPositions)
            ..orderBy([
              (p) => OrderingTerm.asc(p.profileId),
              (p) => OrderingTerm.asc(p.workId)
            ]))
          .get()),
      // Whether a show still owes this device a notes fill is this
      // device's refresh plan, not the show's; a restore sets its own.
      'feeds': [
        for (final f in rows(await (db.select(db.feeds)
              ..orderBy([(f) => OrderingTerm.asc(f.id)]))
            .get()))
          f..remove('notesFillPending'),
      ],
      'episodes': rows(await (db.select(db.episodes)
            ..orderBy([(e) => OrderingTerm.asc(e.workId)]))
          .get()),
      'versions': rows(await (db.select(db.versions)
            ..orderBy([(v) => OrderingTerm.asc(v.workId)]))
          .get()),
      'audiobooks': rows(await (db.select(db.audiobooks)
            ..orderBy([(a) => OrderingTerm.asc(a.workId)]))
          .get()),
      'audiobookFiles': [
        for (final f in audiobookFiles)
          {
            ...f.toJson(),
            'path': portableAudiobookPath(f.workId, f.path),
          },
      ],
      'captures': rows(await (db.select(db.captures)
            ..orderBy([(c) => OrderingTerm.asc(c.id)]))
          .get()),
      'wordLedger': rows(await (db.select(db.wordLedger)
            ..orderBy([(w) => OrderingTerm.asc(w.id)]))
          .get()),
      'readingDays': rows(await (db.select(db.readingDays)
            ..orderBy([
              (r) => OrderingTerm.asc(r.profileId),
              (r) => OrderingTerm.asc(r.epochDay),
            ]))
          .get()),
      'queue': rows(await (db.select(db.queueTable)
            ..orderBy([
              (q) => OrderingTerm.asc(q.profileId),
              (q) => OrderingTerm.asc(q.position),
              (q) => OrderingTerm.asc(q.id),
            ]))
          .get()),
      'savedViews': rows(await (db.select(db.savedViews)
            ..orderBy([
              (s) => OrderingTerm.asc(s.profileId),
              (s) => OrderingTerm.asc(s.position),
              (s) => OrderingTerm.asc(s.id),
            ]))
          .get()),
      'dailyReviewCards': rows(await (db.select(db.dailyReviewCards)
            ..orderBy([
              (d) => OrderingTerm.asc(d.profileId),
              (d) => OrderingTerm.asc(d.id),
            ]))
          .get()),
      'courses': rows(await (db.select(db.courses)
            ..orderBy([(c) => OrderingTerm.asc(c.id)]))
          .get()),
      'cardImages': [
        for (final img in cardImages)
          {
            'name': img.name,
            'bytesB64': base64.encode(img.bytes),
          },
      ],
      'cards': rows(await (db.select(db.cards)
            ..orderBy([(c) => OrderingTerm.asc(c.id)]))
          .get()),
      'revlog': rows(await (db.select(db.revlog)
            ..orderBy([(r) => OrderingTerm.asc(r.id)]))
          .get()),
      'knowledgeCaptures': rows(await (db.select(db.knowledgeCaptures)
            ..orderBy([
              (k) => OrderingTerm.asc(k.profileId),
              (k) => OrderingTerm.asc(k.createdAtMs),
              (k) => OrderingTerm.asc(k.id),
            ]))
          .get()),
      'listeningBuckets': rows(await (db.select(db.listeningBuckets)
            ..orderBy([
              (b) => OrderingTerm.asc(b.profileId),
              (b) => OrderingTerm.asc(b.epochDay),
              (b) => OrderingTerm.asc(b.workId),
            ]))
          .get()),
      'householdPin': rows(await (db.select(db.householdPin)
            ..orderBy([(h) => OrderingTerm.asc(h.id)]))
          .get()),
    };
  }

  // ── Own backup: restore ────────────────────────────────────────────

  /// Replaces this device's data with [payload], wholesale, in ONE
  /// transaction. Supports both canonical v2 top-level tables and legacy v1
  /// payloads carrying nested riders.
  Future<void> restoreFullReplace(DecodedPayload payload) {
    Map<String, dynamic> cast(Map<String, Object?> row) =>
        Map<String, dynamic>.from(row);

    return db.transaction(() async {
      // Children before parents across ALL user/FK tables.
      for (final table in <TableInfo>[
        db.jobsTable,
        db.deletedSnapshots,
        db.knowledgeCaptures,
        db.listeningBuckets,
        db.revlog,
        db.cards,
        db.cardImages,
        db.courses,
        db.dailyReviewCards,
        db.savedViews,
        db.queueTable,
        db.readingDays,
        db.wordLedger,
        db.captures,
        db.audiobookFiles,
        db.audiobooks,
        db.versions,
        db.translationSentences,
        db.playerPositions,
        // Show notes don't travel: they come from the feed again.
        db.workNotes,
        db.episodes,
        db.positions,
        db.alignments,
        db.layers,
        db.segmentLinks,
        db.segments,
        db.feeds,
        db.works,
        db.profiles,
        db.householdPin,
      ]) {
        await db.delete(table).go();
      }
      // Scrub entity-id-bearing keys in deviceSettings so restored DB rows
      // never alias stale profile/work/feed IDs from before restore.
      await db.deviceSettingsDao.setLastProfileId(null);

      final t = payload.tables;
      List<Map<String, Object?>> tableOf(String name) =>
          t[name] ?? const <Map<String, Object?>>[];

      for (final row in tableOf('profiles')) {
        await db.into(db.profiles).insert(Profile.fromJson(cast(row)));
      }
      for (final row in tableOf('works')) {
        final work = Work.fromJson(cast(row));
        await db.into(db.works).insert(work.persistence == 'decayed'
            ? work.copyWith(persistence: 'ephemeron')
            : work);
      }
      for (final row in tableOf('feeds')) {
        await db.into(db.feeds).insert(Feed.fromJson(cast(row)));
      }

      // First-class v2 top-level tables:
      for (final row in tableOf('episodes')) {
        await db.into(db.episodes).insert(Episode.fromJson(cast(row)));
      }
      for (final row in tableOf('wordLedger')) {
        await db.into(db.wordLedger).insert(WordLedgerRow.fromJson(cast(row)));
      }
      for (final row in tableOf('readingDays')) {
        await db.into(db.readingDays).insert(ReadingDay.fromJson(cast(row)));
      }
      for (final row in tableOf('queue')) {
        await db.into(db.queueTable).insert(QueueRow.fromJson(cast(row)));
      }
      for (final row in tableOf('savedViews')) {
        await db.into(db.savedViews).insert(SavedViewRow.fromJson(cast(row)));
      }
      for (final row in tableOf('dailyReviewCards')) {
        await db
            .into(db.dailyReviewCards)
            .insert(DailyReviewCardRow.fromJson(cast(row)));
      }
      for (final row in tableOf('householdPin')) {
        await db
            .into(db.householdPin)
            .insertOnConflictUpdate(HouseholdPinRow.fromJson(cast(row)));
      }
      for (final row in tableOf('captures')) {
        await db.into(db.captures).insert(CaptureRow.fromJson(cast(row)));
      }
      for (final row in tableOf('translationSentences')) {
        await db
            .into(db.translationSentences)
            .insert(TranslationSentence.fromJson(cast(row)));
      }
      for (final row in tableOf('versions')) {
        await db.into(db.versions).insert(VersionRow.fromJson(cast(row)));
      }
      for (final row in tableOf('audiobooks')) {
        await db.into(db.audiobooks).insert(AudiobookRow.fromJson(cast(row)));
      }
      for (final row in tableOf('audiobookFiles')) {
        final m = cast(row);
        if (m['workId'] is int && m['path'] is String) {
          m['path'] =
              portableAudiobookPath(m['workId'] as int, m['path'] as String);
        }
        await db.into(db.audiobookFiles).insert(AudiobookFileRow.fromJson(m));
      }
      for (final row in tableOf('segments')) {
        await db.into(db.segments).insert(Segment.fromJson(cast(row)));
      }
      for (final row in tableOf('segmentLinks')) {
        await db.into(db.segmentLinks).insert(SegmentLink.fromJson(cast(row)));
      }
      for (final row in tableOf('layers')) {
        await db.into(db.layers).insert(Layer.fromJson(cast(row)));
      }
      for (final row in tableOf('alignments')) {
        await db.into(db.alignments).insert(Alignment.fromJson(cast(row)));
      }
      for (final row in tableOf('positions')) {
        await db.into(db.positions).insert(Position.fromJson(cast(row)));
      }
      for (final row in tableOf('playerPositions')) {
        await db
            .into(db.playerPositions)
            .insert(PlayerPosition.fromJson(cast(row)));
      }
      for (final row in tableOf('courses')) {
        await db.into(db.courses).insert(CourseRow.fromJson(cast(row)));
      }
      for (final row in tableOf('cardImages')) {
        final name = row['name'];
        final b64 = row['bytesB64'];
        if (name is String && b64 is String) {
          await db.studyDao.putCardImage(name, base64.decode(b64));
        }
      }
      for (final row in tableOf('cards')) {
        await db.into(db.cards).insert(CardRow.fromJson(cast(row)));
      }
      for (final row in tableOf('revlog')) {
        await db.into(db.revlog).insert(RevlogRow.fromJson(cast(row)));
      }
      for (final row in tableOf('knowledgeCaptures')) {
        await db
            .into(db.knowledgeCaptures)
            .insert(KnowledgeCaptureRow.fromJson(cast(row)));
      }
      for (final row in tableOf('listeningBuckets')) {
        await db
            .into(db.listeningBuckets)
            .insert(ListeningBucketRow.fromJson(cast(row)));
      }

      // Legacy v1 riders fallback (only populated on schemaVersion == 1 files):
      if (payload.schemaVersion < 2) {
        for (final row in tableOf('works')) {
          final episode = row['episode'];
          if (episode is Map) {
            await db.into(db.episodes).insert(
                Episode.fromJson(Map<String, dynamic>.from(episode)),
                mode: InsertMode.insertOrIgnore);
          }
          final captures = row['captures'];
          if (captures is List) {
            for (final entry in captures) {
              if (entry is Map) {
                await db.into(db.captures).insert(
                    CaptureRow.fromJson(Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final translations = row['translationSentences'];
          if (translations is List) {
            for (final entry in translations) {
              if (entry is Map) {
                await db.into(db.translationSentences).insert(
                    TranslationSentence.fromJson(
                        Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final version = row['version'];
          if (version is Map) {
            await db.into(db.versions).insert(
                VersionRow.fromJson(Map<String, dynamic>.from(version)),
                mode: InsertMode.insertOrIgnore);
          }
          final audiobook = row['audiobook'];
          if (audiobook is Map) {
            await db.into(db.audiobooks).insert(
                AudiobookRow.fromJson(Map<String, dynamic>.from(audiobook)),
                mode: InsertMode.insertOrIgnore);
          }
          final audiobookFiles = row['audiobookFiles'];
          if (audiobookFiles is List) {
            for (final entry in audiobookFiles) {
              if (entry is Map) {
                final m = Map<String, dynamic>.from(entry);
                if (m['workId'] is int && m['path'] is String) {
                  m['path'] = portableAudiobookPath(
                      m['workId'] as int, m['path'] as String);
                }
                await db.into(db.audiobookFiles).insert(
                    AudiobookFileRow.fromJson(m),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final links = row['links'];
          if (links is List) {
            for (final entry in links) {
              if (entry is Map) {
                await db.into(db.segmentLinks).insert(
                    SegmentLink.fromJson(Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
        }
        for (final row in tableOf('profiles')) {
          final ledger = row['wordLedger'];
          if (ledger is List) {
            for (final entry in ledger) {
              if (entry is Map) {
                await db.into(db.wordLedger).insert(
                    WordLedgerRow.fromJson(Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final readingDays = row['readingDays'];
          if (readingDays is List) {
            for (final entry in readingDays) {
              if (entry is Map) {
                await db.into(db.readingDays).insert(
                    ReadingDay.fromJson(Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final queue = row['queue'];
          if (queue is List) {
            for (final entry in queue) {
              if (entry is Map) {
                await db.into(db.queueTable).insert(
                    QueueRow.fromJson(Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final savedViews = row['savedViews'];
          if (savedViews is List) {
            for (final entry in savedViews) {
              if (entry is Map) {
                await db.into(db.savedViews).insert(
                    SavedViewRow.fromJson(Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final dailyReviewCards = row['dailyReviewCards'];
          if (dailyReviewCards is List) {
            for (final entry in dailyReviewCards) {
              if (entry is Map) {
                await db.into(db.dailyReviewCards).insert(
                    DailyReviewCardRow.fromJson(
                        Map<String, dynamic>.from(entry)),
                    mode: InsertMode.insertOrIgnore);
              }
            }
          }
          final householdPin = row['householdPin'];
          if (householdPin is Map) {
            await db.into(db.householdPin).insertOnConflictUpdate(
                HouseholdPinRow.fromJson(
                    Map<String, dynamic>.from(householdPin)));
          }
        }
        for (final row in tableOf('courses')) {
          final images = row['images'];
          if (images is Map) {
            for (final MapEntry(:key, :value) in images.entries) {
              if (key is String && value is String) {
                await db.studyDao.putCardImage(key, base64.decode(value));
              }
            }
          }
        }
      }
      // Show notes don't travel, so every podcast parses in full again to
      // bring them back: a few shows per check, as after the 1.5.4
      // upgrade, rather than every show on the first refresh. Validators
      // and hashes stay; the restored rows are the ones they vouch for.
      await db.customStatement('UPDATE feeds SET notes_fill_pending = 1 '
          'WHERE EXISTS (SELECT 1 FROM episodes e '
          'WHERE e.feed_id = feeds.id AND e.enclosure_url IS NOT NULL)');
      // Auto-download is consent to downloads nobody taps, and consent is
      // per device (ADR-0003 law 6, ADR-0018): a backup from another phone
      // must not start fetching here. The marks name the old feed ids.
      await db.feedsDao.clearAutoDownloadConsent();
      // The index fills a feed item's body when its feed row lands, and a
      // restore writes that row before the body; refill it from the rows.
      await installSearchIndex(db);
    });
  }

  // ── Donor merges ───────────────────────────────────────────────────

  /// Merges a decoded donor Trellis backup into [profileId]: course bodies
  /// go through [StudyDao.importCourse] (the strict parser or nothing),
  /// SM-2 card state lands 1:1 — including progress for a course this
  /// device already has (the donor's bundled-course case). Returns the
  /// engine's report extended with what actually found a home.
  Future<MigrationReport> applyTrellis(
    TrellisImportResult result, {
    required int profileId,
    required int nowMs,
  }) {
    return db.transaction(() async {
      final imported = <String, int>{};
      final skipped = Map<String, int>.of(result.report.skipped);
      void skip(String reason) =>
          skipped[reason] = (skipped[reason] ?? 0) + 1;

      final rowIdByDonorId = <String, int>{};
      for (final row in result.tables['courses'] ?? const []) {
        final donorId = row['id'] as String;
        final body = row['body'] as String;
        try {
          rowIdByDonorId[donorId] = await db.studyDao
              .importCourse(profileId: profileId, raw: body, nowMs: nowMs);
          imported['courses'] = (imported['courses'] ?? 0) + 1;
        } on FormatException {
          skip("a course this app’s parser refused");
        }
      }

      for (final row in result.tables['cards'] ?? const []) {
        final donorCourseId = row['courseId'] as String;
        var rowId = rowIdByDonorId[donorCourseId];
        // Bundled-course progress: the body never travelled, but this
        // device may hold the same course — the progress is the user's.
        rowId ??= (await (db.select(db.courses)
                  ..where((c) =>
                      c.profileId.equals(profileId) &
                      c.courseId.equals(donorCourseId)))
                .getSingleOrNull())
            ?.id;
        if (rowId == null) {
          skip('progress for a course not on this device');
          continue;
        }
        await _upsertCardState(
            courseRowId: rowId,
            state: study.CardState(
              itemId: row['itemId'] as String,
              ease: (row['ease'] as num).toDouble(),
              intervalDays: row['intervalDays'] as int,
              dueEpochDay: row['dueEpochDay'] as int,
              reps: row['reps'] as int,
              lapses: row['lapses'] as int,
            ));
        imported['cards'] = (imported['cards'] ?? 0) + 1;
      }

      return MigrationReport(
          imported: imported,
          skipped: skipped,
          dropped: result.report.dropped);
    });
  }

  /// Merges a decoded ohPrimer export into [profileId]. Named mappings:
  ///
  ///  - books -> works + segments + a reading position (the donor's global
  ///    word offset arrives under segment 0 and the reader clamps —
  ///    backup_core names this loss);
  ///  - **vocabulary extracts -> the word ledger**: a `focusWord` extract is
  ///    exactly what the ledger keeps — a word the user's hand set aside
  ///    while reading (ADR-0003 law 2). Its SM-2 timers stay behind: the
  ///    ledger keeps the words, not the schedules — named in `dropped`.
  ///  - passage extracts and their review history have no home here (no
  ///    course exists to hold them) — counted in `skipped`, never silent;
  ///  - the donor profile row is NOT applied: the merge lands in a profile
  ///    the user already named here, and this app keeps no reading stats.
  Future<MigrationReport> applyPrimer(
    PrimerImportResult result, {
    required int profileId,
    required int nowMs,
  }) {
    return db.transaction(() async {
      final imported = <String, int>{};
      final skipped = Map<String, int>.of(result.report.skipped);
      void skip(String reason, [int count = 1]) {
        if (count <= 0) return;
        skipped[reason] = (skipped[reason] ?? 0) + count;
      }

      void count(String table, [int by = 1]) =>
          imported[table] = (imported[table] ?? 0) + by;

      // Works. The donor deduped by (filename, size); those columns do not
      // exist here, so a work that already arrived is recognized the way a
      // person would — same title, same kind.
      final existing = await db.spineDao.worksOf(profileId);
      final workIdByDonorId = <String, int>{};
      for (final row in result.tables['works'] ?? const []) {
        final donorId = row['id'] as String;
        final title = row['title'] as String? ?? 'Untitled';
        final kind = row['kind'] as String? ?? 'book';
        if (existing.any((w) => w.title == title && w.kind == kind)) {
          skip('a work already in this library');
          continue;
        }
        final addedAt = row['addedAt'] as int?;
        final source = row['source'];
        workIdByDonorId[donorId] = await db.spineDao.insertWork(
            profileId: profileId,
            kind: kind,
            title: title,
            persistence: 'work', // a kept book is a work; ephemera never came
            firstSeenEpochDay:
                (addedAt ?? nowMs) ~/ _msPerDay,
            sourceUrl: source is Map && source['url'] is String
                ? source['url'] as String
                : null,
            lang: row['detectedLang'] as String?);
        count('works');
      }

      final segmentsByWork = <int, List<({int idx, String kind, String text})>>{};
      for (final row in result.tables['segments'] ?? const []) {
        final workId = workIdByDonorId[row['workId']];
        if (workId == null) continue; // its work was already here
        segmentsByWork.putIfAbsent(workId, () => []).add((
          idx: row['idx'] as int,
          kind: row['kind'] as String,
          text: row['text'] as String? ?? '',
        ));
      }
      for (final entry in segmentsByWork.entries) {
        await db.spineDao.insertSegments(entry.key, entry.value);
        count('segments', entry.value.length);
      }

      for (final row in result.tables['positions'] ?? const []) {
        final workId = workIdByDonorId[row['workId']];
        if (workId == null) continue;
        // Direct insert, not savePosition: the donor knew when the book was
        // last read, and that timestamp is worth keeping.
        await db.into(db.positions).insertOnConflictUpdate(
            PositionsCompanion.insert(
                profileId: profileId,
                workId: workId,
                segmentIdx: row['segmentIdx'] as int? ?? 0,
                wordIdx: row['wordIdx'] as int? ?? 0,
                lastModality: row['lastModality'] as String? ?? 'read',
                updatedAtMs: row['updatedAt'] as int? ?? nowMs));
        count('positions');
      }

      for (final row in result.tables['feeds'] ?? const []) {
        final url = row['url'] as String;
        // Also a show followed here that has since moved on from [url].
        if (await db.feedsDao.feedByAnyUrl(profileId, url) != null) {
          skip('a feed already subscribed here');
          continue;
        }
        await db.feedsDao.insertFeed(
            profileId: profileId,
            url: url,
            title: row['title'] as String? ?? url);
        count('feeds');
      }

      // Extracts: vocabulary joins the word ledger; the rest is counted out.
      var historySkipped = 0;
      for (final row in result.tables['cards'] ?? const []) {
        final word = row['focusWord'] as String?;
        if (word == null || word.isEmpty) {
          skip('a passage extract with no course to hold it');
          continue;
        }
        final already = await (db.select(db.wordLedger)
              ..where((w) =>
                  w.profileId.equals(profileId) & w.word.equals(word)))
            .getSingleOrNull();
        if (already != null) {
          skip('a word already in the ledger');
          continue;
        }
        await db.ledgerDao.add(
            profileId: profileId,
            word: word,
            sourceWorkId: workIdByDonorId[row['workId']],
            nowMs: row['createdAt'] as int? ?? nowMs);
        count('wordLedger');
      }
      historySkipped = (result.tables['revlog'] ?? const []).length;
      skip('review history for extracts', historySkipped);

      return MigrationReport(
        imported: imported,
        skipped: skipped,
        dropped: [
          ...result.report.dropped,
          'Reading stats stay with the old app; this one counts from here.',
          'Vocabulary extracts joined the word ledger; the ledger keeps the '
              'words, not their review schedules.',
        ],
      );
    });
  }

  /// Donor progress wins over whatever state the card had here: a restore
  /// that quietly keeps the older of two schedules would be a silent loss.
  /// It lands as the newer classic half; an FSRS half already here stays,
  /// so the card keeps its FSRS difficulty if the learner grades it there.
  Future<void> _upsertCardState(
      {required int courseRowId, required study.CardState state}) async {
    final existing = await (db.select(db.cards)
          ..where((c) =>
              c.courseId.equals(courseRowId) & c.itemId.equals(state.itemId)))
        .getSingleOrNull();
    if (existing != null) {
      await (db.update(db.cards)..where((c) => c.id.equals(existing.id)))
          .write(CardsCompanion(
              stateJson: Value(
                  mergeCardStateJson(existing.stateJson, classic: state))));
    } else {
      await db.into(db.cards).insert(CardsCompanion.insert(
          courseId: courseRowId,
          itemId: state.itemId,
          stateJson: mergeCardStateJson(null, classic: state)));
    }
  }
}
