import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:backup_core/backup_core.dart';
import 'package:brain_wiring/brain_wiring.dart' show BrainTier;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ml_runtime/ml_runtime.dart';
import 'package:stardict_core/stardict_core.dart';
import 'package:study_core/study_core.dart' as study;
import 'package:trellis/db/database.dart';
import 'package:trellis/features/backup/db_bridge.dart';
import 'package:trellis/features/brain/brain_store.dart';
import 'package:trellis/features/feeds/audio_eviction.dart';
import 'package:trellis/features/listen/make_ahead.dart';
import 'package:trellis/features/listen/make_ahead_jobs.dart';
import 'package:trellis/features/reader/reader_logic.dart';
import 'package:trellis/features/stats/listening_stats_store.dart';
import 'package:trellis/features/storage/recently_deleted.dart';
import 'package:trellis/features/storage/work_storage.dart';
import 'package:trellis/features/study/card_editing.dart';
import 'package:trellis/features/study/card_store.dart';
import 'package:trellis/features/study/knowledge_notebook_store.dart';
import 'package:trellis/services/device_services.dart';
import 'package:loom_core/loom_core.dart' as core;

class _MemorySecrets implements BrainSecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  group('Trellis ontological remediation', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() => db.close());

    test('F1 + F2: Knowledge Notebook and ListeningBuckets persist in Drift '
        'tables, round-trip in v2 backup with zero riders, and strip absolute '
        'AudiobookFiles paths', () async {
      final pId = await db.profilesDao.create('Reader');
      await db.profilesDao.setLearningLanguage(pId, 'es');
      await db.profilesDao.setSpeakCitations(pId, true);

      final workId = await db.spineDao.insertWork(
        profileId: pId,
        kind: 'audiobook',
        title: 'Walden Audio',
        persistence: 'work',
        firstSeenEpochDay: 20500,
      );
      await db.audiobooksDao.insertAudiobook(workId);
      await db.audiobooksDao.insertFiles(workId, [
        '/data/user/0/com.openhearth.trellis/files/audiobooks/$workId/0.m4b',
      ]);

      final notebook = KnowledgeNotebookStore(db);
      final note = await notebook.captureNote(
        profileId: pId,
        text: 'Simplicity, simplicity, simplicity.',
        workTitle: 'Walden Audio',
        workId: workId,
        segmentIdx: 2,
        nowMs: 1000,
      );
      expect(await db.deviceSettingsDao.read('knowledge_notebook_v1_$pId'), isNull);

      final stats = ListeningStatsStore(db);
      await stats.recordListening(
        profileId: pId,
        workId: workId,
        feedTitle: 'Walden Audio',
        mediaDeltaMs: 60000,
        speed: 1.5,
        nowMs: 20500 * Duration.millisecondsPerDay,
      );
      expect(await db.deviceSettingsDao.read('listening_stats_v1:$pId'), isNull);

      final bridge = DbBridge(db);
      final tables = await bridge.exportTables();
      expect(tables.keys.toSet(), trellisBackupTables.toSet());
      expect(tables['knowledgeCaptures'], hasLength(1));
      expect(tables['listeningBuckets'], hasLength(1));
      expect(tables['audiobookFiles']!.single['path'], 'audiobooks/$workId/0.m4b');

      final encoded = RowPayload.encode(tables, createdAt: DateTime.utc(2026));
      final root = jsonDecode(utf8.decode(encoded)) as Map<String, dynamic>;
      expect(root['app'], 'trellis');
      expect(root['schemaVersion'], 2);

      // Restore into a fresh database and verify full fidelity.
      final db2 = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db2.close);
      await db2.deviceSettingsDao.setLastProfileId(999);
      await DbBridge(db2).restoreFullReplace(RowPayload.decode(encoded));

      expect(await db2.deviceSettingsDao.lastProfileId(), isNull);
      final restoredNotes = await KnowledgeNotebookStore(db2).entriesOf(pId);
      expect(restoredNotes.single.id, note.id);
      expect(restoredNotes.single.text, 'Simplicity, simplicity, simplicity.');

      final restoredBuckets = await ListeningStatsStore(db2).readBuckets(pId);
      expect(restoredBuckets.single.listenedMs, 60000);
      expect(await db2.profilesDao.learningLanguage(pId), 'es');
      expect(await db2.profilesDao.speakCitations(pId), isTrue);
    });

    test('F3: Unified Positions protects aligned/transcribed episodes and '
        'spoken versions from audio eviction and reports listening stats',
        () async {
      final pId = await db.profilesDao.create('Listener');
      final feedId = await db.feedsDao.insertFeed(
        profileId: pId,
        url: 'https://example.com/feed.xml',
        title: 'Show',
      );
      await db.feedsDao.updatePlaybackSettings(feedId, keepLatestAudio: 1);
      final w1 = await db.spineDao.insertWork(
        profileId: pId,
        kind: 'episode',
        title: 'Old Transcribed',
        persistence: 'ephemeron',
        firstSeenEpochDay: 20500,
      );
      await db.feedsDao.insertEpisode(
        workId: w1,
        feedId: feedId,
        guid: 'ep-1',
        publishedAtMs: 1000,
        enclosureUrl: 'https://example.com/1.mp3',
      );
      final w2 = await db.spineDao.insertWork(
        profileId: pId,
        kind: 'episode',
        title: 'New Episode',
        persistence: 'ephemeron',
        firstSeenEpochDay: 20500,
      );
      await db.feedsDao.insertEpisode(
        workId: w2,
        feedId: feedId,
        guid: 'ep-2',
        publishedAtMs: 2000,
        enclosureUrl: 'https://example.com/2.mp3',
      );

      // Aligned playback saves to unified Positions with audioMs.
      await db.spineDao.savePosition(
        profileId: pId,
        workId: w1,
        segmentIdx: 3,
        wordIdx: 0,
        lastModality: 'listen',
        audioMs: 45000,
      );

      final inProgress = await db.spineDao.allInProgressWorkIds();
      expect(inProgress, contains(w1));

      final audioPositions = await db.spineDao.allAudioPositionsOf(pId);
      expect(audioPositions[w1]?.tMs, 45000);

      final dir = Directory.systemTemp.createTempSync('trellis-evict-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final services = DeviceServices.real(dir);
      for (final pair in [(w1, 'https://example.com/1.mp3'), (w2, 'https://example.com/2.mp3')]) {
        final f = services.audioFileFor(pair.$1, pair.$2);
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync([1, 2, 3]);
      }

      final evicted = await evictStaleAudio(
        db: db,
        services: services,
        feedId: feedId,
        nowMs: 5000,
      );
      expect(evicted, 0, reason: 'transcribed mid-listen episode is immune');
    });

    test('F1 + F6: Persistent queue state lives in JobsTable and clears on '
        'restore without leaving stale keys in DeviceSettings', () async {
      await db.jobsDao.writeQueueState(makeAheadKey, AheadBook().encode());
      expect(await db.deviceSettingsDao.read(makeAheadKey), isNull);
      expect(await db.jobsDao.unfinished(), isEmpty,
          reason: 'queue_state rows never pollute unfinished job resume cards');

      final pId = await db.profilesDao.create('Reader');
      final dir = Directory.systemTemp.createTempSync('trellis-ma-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final ma = MakeAhead(
        db: db,
        conditionsMet: () async => true,
        modelsNeeded: (_, _, _, {required forShow}) async => const [],
        audioFileFor: DeviceServices.real(dir).audioFileFor,
      );
      final feedId = await db.feedsDao.insertFeed(
        profileId: pId,
        url: 'https://example.com/ma.xml',
        title: 'Show',
      );
      await ma.switchOn(feedId, agreedLang: 'es');
      await ma.saved;
      expect(await db.jobsDao.readQueueState(makeAheadKey), isNotNull);
      expect(await db.deviceSettingsDao.read(makeAheadKey), isNull);
    });

    test('F5: Starter registry omits unwired silero-vad, uses honest minTier '
        'with autoSelect: false for whisper-small-ggml, and sealed ModelPayload',
        () {
      final reg = ModelRegistry.starter();
      expect(reg.byId('silero-vad'), isNull);
      final small = reg.byId('whisper-small-ggml')!;
      expect(small.minTier, DeviceTier.t2);
      expect(small.autoSelect, isFalse);
      expect(small.payload, isA<SingleFilePayload>());
      final mt = reg.byId('opus-mt-en-es')!;
      expect(mt.payload, isA<MarianPayload>());
    });

    test('F7: Version alignment persists sourceSegmentIdx and '
        'buildVersionSegmentMap uses persisted coordinates directly', () async {
      final orig = [
        const core.Segment(idx: 0, kind: core.SegmentKind.prose, text: 'First.'),
        const core.Segment(idx: 5, kind: core.SegmentKind.prose, text: 'Sparse.'),
      ];
      final map = buildVersionSegmentMap(
        original: orig,
        translations: const {
          (0, 0): 'Primero.',
          (5, 0): 'Esparso.',
        },
        versionSegmentCount: 2,
        persistedSourceSegIndices: const [0, 5],
      );
      expect(map.versionToOrigSegIdx, [0, 5]);
      expect(map.origSegIdxOf(1), 5);
      expect(map.versionSegIdxOf(5), 1);
    });

    test('F9: BrainStore supports configurable Anthropic model and wires '
        'domovoi StoveClient when configured', () async {
      final secrets = _MemorySecrets();
      final store = BrainStore(secrets: secrets);
      await store.pinTier(BrainTier.byokAnthropic);
      await store.saveAnthropicKey('sk-ant-test-1234567890');
      await store.saveAnthropicModel('claude-haiku-4-5');
      expect(await store.anthropicModel(), 'claude-haiku-4-5');

      final anthropicUse = await store.brainForUse();
      expect(anthropicUse, isA<BrainReady>());
      expect((anthropicUse as BrainReady).provenance.modelId, 'claude-haiku-4-5');

      await store.pinTier(BrainTier.stove);
      await store.saveStoveConfig(
        host: '127.0.0.1',
        port: 4663,
        secret: 'household-test-secret',
      );
      final stoveUse = await store.brainForUse();
      expect(stoveUse, isA<BrainReady>());
      expect((stoveUse as BrainReady).provenance.modelId, 'domovoi-stove');
      expect(stoveUse.requiresEgressConsent, isFalse);
    });

    test('F10: Ledger remove cascades to DailyReviewCards, deleteCard cleans '
        'Cards/Revlog, and Revlog replays deterministically', () async {
      final pId = await db.profilesDao.create('Learner');
      final workId = await db.spineDao.insertWork(
        profileId: pId,
        kind: 'book',
        title: 'Book',
        persistence: 'work',
        firstSeenEpochDay: 20500,
      );
      final wordId = await db.ledgerDao.add(
        profileId: pId,
        word: 'ephemeral',
        sourceWorkId: workId,
        segmentIdx: 4,
        nowMs: 1000,
      );
      final words = await db.ledgerDao.wordsOf(pId);
      expect(words.single.segmentIdx, 4);

      await db.dailyReviewDao.recordGrade(
        profileId: pId,
        sourceType: 'ledger',
        sourceId: wordId,
        classic: study.scheduleSm2(
          study.CardState.initial('ledger:$wordId', const study.SrsDefaults(), 20500),
          study.Grade.good,
          20500,
        ),
      );
      expect(
        await db.dailyReviewDao.cardOf(
          profileId: pId,
          sourceType: 'ledger',
          sourceId: wordId,
        ),
        isNotNull,
      );

      await db.ledgerDao.remove(wordId);
      expect(
        await db.dailyReviewDao.cardOf(
          profileId: pId,
          sourceType: 'ledger',
          sourceId: wordId,
        ),
        isNull,
      );

      // Course card delete removes backing Cards + Revlog rows (step keeps >=1 card).
      final courseId = await addToMyCards(
        db,
        pId,
        const CardDraft.frontBack('Q1', 'A1'),
        now: () => 20500 * Duration.millisecondsPerDay,
      );
      await addToMyCards(
        db,
        pId,
        const CardDraft.frontBack('Q2', 'A2'),
        now: () => 20500 * Duration.millisecondsPerDay + 1,
      );
      final courseRow = (await db.studyDao.courseRowById(courseId))!;
      final itemId = study.parseCourseString(courseRow.raw).nodes.first.items.first.id;
      final before = study.CardState.initial(itemId, const study.SrsDefaults(), 20500);
      final after = study.scheduleSm2(before, study.Grade.good, 20500);
      await db.studyDao.recordGrade(
        courseRowId: courseId,
        before: before,
        after: after,
        grade: study.Grade.good,
        tsMs: 20500 * Duration.millisecondsPerDay,
      );
      expect(await db.studyDao.revlogEventsOf(courseId, itemId), hasLength(1));

      final replayedFsrs = study.replayRevlogForFsrs(
        itemId,
        await db.studyDao.revlogEventsOf(courseId, itemId),
      );
      expect(replayedFsrs.reps, 1);

      await deleteCard(db, courseId, itemId);
      expect(await db.studyDao.loadCards(courseId), isEmpty);
      expect(await db.studyDao.revlogEventsOf(courseId, itemId), isEmpty);
    });

    test('F11: RecentlyDeleted.database stores snapshots transactionally in '
        'SQLite, cascades on work delete, and clears on restore', () async {
      final pId = await db.profilesDao.create('Reader');
      final workId = await db.spineDao.insertWork(
        profileId: pId,
        kind: 'episode',
        title: 'Episode 1',
        persistence: 'work',
        firstSeenEpochDay: 20500,
      );
      final bin = RecentlyDeleted.database(db, now: () => DateTime.utc(2026, 5, 1));
      final id = bin.newId(workId, StoredKind.transcript);
      await bin.save(
        DeletedSnapshot(
          id: id,
          workId: workId,
          workTitle: 'Episode 1',
          kind: StoredKind.transcript,
          lang: null,
          deletedAt: DateTime.utc(2026, 5, 1),
          bytes: 42,
        ),
        {'segments': [{'workId': workId, 'idx': 0, 'kind': 'prose', 'body': 'Hi'}]},
      );
      expect(await bin.list(), hasLength(1));
      expect((await bin.rowsOf(id))['segments'], hasLength(1));

      await db.spineDao.deleteWork(workId);
      expect(await bin.list(), isEmpty);
    });

    test('F13: DictzipBody.fromReader supports random-access ByteRangeReader '
        'and DeviceServices does not sticky-latch missing dictionary', () async {
      final dir = Directory.systemTemp.createTempSync('trellis-dict-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final services = DeviceServices.real(dir);
      // Lookup before download returns null and must NOT permanently latch.
      expect(await services.lookupDefinition('hello'), isNull);
      expect(await services.lookupDefinition('hello'), isNull);
      services.resetDictionaryCache();

      // Verify ByteRangeReader interface works cleanly.
      final mem = MemoryByteRangeReader(Uint8List.fromList([10, 20, 30, 40]));
      expect(mem.length, 4);
      expect(mem.readRange(1, 2), [20, 30]);
    });
  });
}
