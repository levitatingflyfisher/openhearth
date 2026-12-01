import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ml_runtime/ml_runtime.dart';
import 'package:trellis/db/database.dart';
import 'package:trellis/features/episodes/episode_actions.dart';
import 'package:trellis/features/feeds/feed_detail_screen.dart';
import 'package:trellis/features/listen/listen_chain.dart';
import 'package:trellis/features/listen/listen_jobs.dart';
import 'package:trellis/features/listen/spoken_episode.dart';
import 'package:trellis/features/player/now_playing_screen.dart';
import 'package:trellis/features/player/player_controller.dart';
import 'package:trellis/features/reader/reader_doors.dart';
import 'package:trellis/features/reader/reader_screen.dart';
import 'package:trellis/features/reader/speech/piper/piper_voice_config.dart';
import 'package:trellis/features/reader/speech/read_aloud_voices.dart';
import 'package:trellis/features/reader/speech/speech_engine.dart';
import 'package:trellis/features/works/work_open.dart';
import 'package:trellis/features/works/work_page.dart';
import 'package:trellis/main.dart';

import '../support/fake_player.dart';
import '../support/fake_services.dart';
import '../support/pick_reader.dart';
import '../support/scripted_fetcher.dart';
import '../support/tabs.dart';

void main() {
  late AppDatabase db;
  late FakeEpisodePlayer fakePlayer;
  late PlayerController controller;
  late Directory tempDir;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    fakePlayer = FakeEpisodePlayer();
    tempDir = Directory.systemTemp.createTempSync('trellis-real-fixes-');
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<({int profileId, int feedId, Work original, Episode episode, Work version})>
      seedTranslatedRussianPodcast({bool setActiveLang = false}) async {
    final profileId = await db.profilesDao.create('Ada');
    final feedId = await db.feedsDao.insertFeed(
      profileId: profileId,
      url: 'https://cast.test/feed',
      title: 'Science Weekly',
    );
    final workId = await db.spineDao.insertWork(
      profileId: profileId,
      kind: 'episode',
      title: 'Quantum Mechanics',
      persistence: 'work',
      firstSeenEpochDay: 100,
      lang: 'en',
      sourceUrl: 'https://cast.test/ep1.mp3',
    );
    await db.feedsDao.insertEpisode(
      workId: workId,
      feedId: feedId,
      guid: 'guid-quantum-1',
      enclosureUrl: 'https://cast.test/ep1.mp3',
      publishedAtMs: 5000,
    );
    await db.spineDao.insertSegments(workId, const [
      (idx: 0, kind: 'prose', text: 'First sentence. Second sentence.'),
      (idx: 1, kind: 'prose', text: 'Third paragraph here.'),
    ]);
    await db.spineDao.insertAlignments(workId, const [
      (segmentIdx: 0, tStartMs: 0, tEndMs: 10000),
      (segmentIdx: 1, tStartMs: 10000, tEndMs: 20000),
    ]);
    for (final (seg, i, src, body) in const [
      (0, 0, 'First sentence.', 'Первое предложение.'),
      (0, 1, 'Second sentence.', 'Второе предложение.'),
      (1, 0, 'Third paragraph here.', 'Третий абзац здесь.'),
    ]) {
      await db.spineDao.upsertTranslationSentence(
        workId: workId,
        segmentIdx: seg,
        sentenceIdx: i,
        lang: 'ru',
        sourceText: src,
        body: body,
      );
    }
    if (setActiveLang) {
      await db.spineDao.setActiveTranslationLang(workId, 'ru');
    }

    final original = (await db.spineDao.workById(workId))!;
    final episode = (await db.feedsDao.episodeOf(workId))!;

    // Store a spoken Russian version with distinct Russian audio timestamps:
    // Segment 0: "Первое предложение." [0..4000], "Второе предложение." [4250..8250]
    // Segment 1: "Третий абзац здесь." [8700..13000]
    final fakeWav = File('${tempDir.path}/ru.wav')..writeAsBytesSync(Uint8List(64));
    final render = const SpokenRender(
      sampleRate: 22050,
      durationMs: 13000,
      sentences: [
        (seg: 0, text: 'Первое предложение.', startMs: 0, endMs: 4000),
        (seg: 0, text: 'Второе предложение.', startMs: 4250, endMs: 8250),
        (seg: 1, text: 'Третий абзац здесь.', startMs: 8700, endMs: 13000),
      ],
    );
    final versionId = await storeSpokenEpisode(
      db: db,
      original: original,
      lang: 'ru',
      voice: 'Piper',
      render: render,
      audio: fakeWav,
      audioFileFor: (id, url) => File('${tempDir.path}/audio-$id.wav'),
    );
    final version = (await db.spineDao.workById(versionId))!;
    return (
      profileId: profileId,
      feedId: feedId,
      original: original,
      episode: episode,
      version: version,
    );
  }

  group('Bug 1: Russian translation first-open & follow-along sync', () {
    testWidgets(
      'first time clicking Read on a translated podcast shows Russian text immediately',
      (tester) async {
        // Deliberately start with activeTranslationLang == null (the exact
        // state left when a podcast was translated into Russian via Listen).
        final seeded = (await tester.runAsync(
          () => seedTranslatedRussianPodcast(setActiveLang: false),
        ))!;
        expect(await db.spineDao.activeTranslationLang(seeded.original.id), isNull);

        controller = PlayerController(
          db: db,
          profileId: seeded.profileId,
          createPlayer: () => fakePlayer,
          localAudioFileFor: (id, url) => File('${tempDir.path}/audio-$id.wav'),
        );
        addTearDown(controller.dispose);

        await db.deviceSettingsDao.write(learningLanguageKey, 'ru');
        final services = testServices(tempDir);
        final chain = ListenChain(
          db: db,
          transcribe: (_, _) async {},
          translate: (_, _, _, _) async => null,
          voiceFor: (_, _) async => (
            name: 'Piper',
            voiceKind: VoiceKind.machine,
            say: (_, _) async => SynthResult(
              samples: Float32List.fromList([0.1, 0.2]),
              sampleRate: 22050,
            ),
          ),
          audioFileFor: services.audioFileFor,
          tempDir: tempDir,
        );
        // Copy version file where services.audioFileFor expects it so
        // WorkPage sees versions.withAudio('ru') != null.
        final verFile = services.audioFileFor(
          seeded.version.id,
          seeded.version.sourceUrl!,
        );
        verFile.parent.createSync(recursive: true);
        File('${tempDir.path}/audio-${seeded.version.id}.wav')
            .copySync(verFile.path);

        final jobs = ListenJobs(
          db: db,
          chain: chain,
          languagesFor: ({required workLang, required feedLang}) => ['ru'],
          downloadsFor: (_, _, _) async => const [],
          player: controller,
        );
        await tester.runAsync(() => jobs.ready);
        addTearDown(jobs.dispose);

        final actions = EpisodeActions(
          db: db,
          profileId: seeded.profileId,
          player: controller,
          services: services,
          listenJobs: jobs,
        );
        final doors = WorkDoors(
          db: db,
          profileId: seeded.profileId,
          readerDoors: ReaderDoors(player: controller),
          actions: actions,
        );

        await tester.pumpWidget(MaterialApp(
          home: WorkPage(
            doors: doors,
            entry: (work: seeded.original, episode: seeded.episode),
            showTitle: 'Science Weekly',
          ),
        ));
        await tester.pumpAndSettle();

        // Tap Read directly on first open (no extra tap on Russian row).
        await tester.tap(find.byKey(const Key('mode-read')));
        await tester.pumpAndSettle();

        expect(find.byType(ReaderScreen), findsOneWidget);
        expect(find.byKey(const Key('translation-0-0')), findsOneWidget,
            reason: 'Russian translation must render on first Read open');
        expect(find.text('Первое предложение.'), findsOneWidget);
        expect(find.text('Второе предложение.'), findsOneWidget);
      },
    );

    testWidgets(
      'follow-along highlights and tracks spoken Russian audio in both Bilingual and Russian-only views',
      (tester) async {
        final seeded = (await tester.runAsync(
          () => seedTranslatedRussianPodcast(setActiveLang: true),
        ))!;
        controller = PlayerController(
          db: db,
          profileId: seeded.profileId,
          createPlayer: () => fakePlayer,
          localAudioFileFor: (id, url) => File('${tempDir.path}/audio-$id.wav'),
        );
        addTearDown(controller.dispose);

        // Start playing the Russian spoken version audio!
        await controller.playWork(seeded.version);
        expect(controller.current?.id, seeded.version.id);
        expect(controller.playing, isTrue);

        // Open ReaderScreen on the original episode (which holds Bilingual /
        // Russian-only toggles).
        await tester.pumpWidget(MaterialApp(
          home: ReaderScreen(
            db: db,
            profileId: seeded.profileId,
            work: seeded.original,
            player: controller,
            openOnPage: true,
          ),
        ));
        await tester.pumpAndSettle();

        // 1. Bilingual ("Both") mode: advance Russian audio into sentence 2
        // ("Второе предложение." at 5000 ms).
        fakePlayer.emitPosition(const Duration(milliseconds: 5000));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const Key('translation-lit')),
            matching: find.byKey(const Key('translation-0-1')),
          ),
          findsOneWidget,
          reason: 'Bilingual follow-along lights the active Russian sentence',
        );

        // Advance Russian audio into paragraph 2 ("Третий абзац здесь." at 9500 ms).
        fakePlayer.emitPosition(const Duration(milliseconds: 9500));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const Key('translation-lit')),
            matching: find.byKey(const Key('translation-1-0')),
          ),
          findsOneWidget,
          reason: 'Bilingual follow-along advances to paragraph 2',
        );
        expect(find.byKey(const Key('back-to-audio')), findsNothing);

        // 2. Switch to Russian-only ("Translation only") via top of overflow menu!
        await tester.tap(find.byKey(const Key('reader-overflow')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('translation-view-only')));
        await tester.pumpAndSettle();

        // In Russian-only mode, advancing time highlights exact Russian words!
        fakePlayer.emitPosition(const Duration(milliseconds: 5000));
        await tester.pump();
        final cursor1 = tester.widget<Text>(find.byKey(const Key('cursor-word'))).data;
        expect(['Второе', 'предложение.'], contains(cursor1),
            reason: 'Russian-only follow-along highlights active Russian word');

        fakePlayer.emitPosition(const Duration(milliseconds: 11500));
        await tester.pump();
        final cursor2 = tester.widget<Text>(find.byKey(const Key('cursor-word'))).data;
        expect(['Третий', 'абзац', 'здесь.'], contains(cursor2),
            reason: 'Russian-only follow-along tracks into paragraph 2');

        // Tapping a Russian word seeks the Russian version audio (not English)!
        fakePlayer.log.clear();
        await tester.tap(find.text('Второе'));
        await tester.pumpAndSettle();
        expect(controller.current?.id, seeded.version.id,
            reason: 'seeking stays on the Russian audio version');
        expect(
          fakePlayer.log.any((e) => e.startsWith('seek:')),
          isTrue,
        );
      },
    );
  });

  group('Bug 2 & Bug 3: Latest tab reset & podcast cover opens show', () {
    Future<({int profileId, int feedId, int workId})> seedLatestApp(
      WidgetTester tester,
    ) async {
      final profileId = await db.profilesDao.create('Ada');
      final feedId = await db.feedsDao.insertFeed(
        profileId: profileId,
        url: 'https://cast.test/feed',
        title: 'History Daily',
      );
      final workId = await db.spineDao.insertWork(
        profileId: profileId,
        kind: 'episode',
        title: 'Fall of Rome',
        persistence: 'ephemeron',
        firstSeenEpochDay: DateTime.now().toUtc().millisecondsSinceEpoch ~/
            Duration.millisecondsPerDay,
        sourceUrl: 'https://cast.test/rome.mp3',
      );
      await db.spineDao.insertSegments(
        workId,
        const [(idx: 0, kind: 'prose', text: 'Notes.')],
      );
      await db.feedsDao.insertEpisode(
        workId: workId,
        feedId: feedId,
        guid: 'guid-rome',
        enclosureUrl: 'https://cast.test/rome.mp3',
        publishedAtMs: 2000,
      );
      await tester.pumpWidget(TrellisApp(
        db: db,
        fetcher: ScriptedFetcher((u, h) => textResponse('')),
        createPlayer: () => fakePlayer,
      ));
      await tester.pumpAndSettle();
      await pickReader(tester, 'Ada');
      return (profileId: profileId, feedId: feedId, workId: workId);
    }

    testWidgets(
      'Latest tab returns to Latest feed root both on re-tap and when returning from another tab',
      (tester) async {
        await seedLatestApp(tester);

        // Open an episode from Latest.
        await tester.tap(find.text('Fall of Rome'));
        await tester.pumpAndSettle();
        expect(find.byType(WorkPage), findsOneWidget);

        // Switch away to Queue, then later tap Latest -> must return to Latest
        // feed root without lingering on WorkPage!
        await toTab(tester, 'Queue');
        await toTab(tester, 'Latest');
        expect(find.byType(WorkPage), findsNothing);
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('Latest')),
          findsOneWidget,
        );

        // Open episode -> open show via cover tap -> tap Latest while already
        // on Latest -> pops all nested routes back to Latest feed root!
        await tester.tap(find.text('Fall of Rome'));
        await tester.pumpAndSettle();
        expect(find.byType(WorkPage), findsOneWidget);
        await tester.tap(find.byKey(const Key('work-page-artwork')));
        await tester.pumpAndSettle();
        expect(find.byType(FeedDetailScreen), findsOneWidget);

        await toTab(tester, 'Latest');
        expect(find.byType(FeedDetailScreen), findsNothing);
        expect(find.byType(WorkPage), findsNothing);
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('Latest')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping podcast cover artwork on Latest opens the podcast home screen with >= 48dp target',
      (tester) async {
        final seeded = await seedLatestApp(tester);

        final artFinder = find.byKey(Key('artwork-tap-${seeded.workId}'));
        expect(artFinder, findsOneWidget);
        final size = tester.getSize(artFinder);
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));

        await tester.tap(artFinder);
        await tester.pumpAndSettle();

        expect(find.byType(FeedDetailScreen), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('History Daily'),
          ),
          findsOneWidget,
        );
        // Bug 4: podcast-settings sits cleanly in the AppBar with >= 48dp target.
        final settingsBtn = find.byKey(const Key('podcast-settings'));
        expect(
          find.descendant(of: find.byType(AppBar), matching: settingsBtn),
          findsOneWidget,
        );
        expect(tester.getSize(settingsBtn).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(settingsBtn).height, greaterThanOrEqualTo(48));
      },
    );

    testWidgets(
      'tapping big artwork in NowPlayingScreen opens the show page',
      (tester) async {
        final seeded = (await tester.runAsync(
          () => seedTranslatedRussianPodcast(setActiveLang: false),
        ))!;
        controller = PlayerController(
          db: db,
          profileId: seeded.profileId,
          createPlayer: () => fakePlayer,
        );
        addTearDown(controller.dispose);
        await controller.playWork(seeded.original);

        var openedShow = 0;
        await tester.pumpWidget(MaterialApp(
          home: NowPlayingScreen(
            controller: controller,
            onOpenShow: () => openedShow++,
          ),
        ));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('now-playing-art-tap')));
        await tester.pumpAndSettle();
        expect(openedShow, 1);
      },
    );
  });

  group('Bug 5: Upgraded Russian TTS voice catalog & selection', () {
    test('default Russian voice is irina, with dmitri and denis selectable', () {
      final reg = ModelRegistry.starter();
      expect(reg.voiceFor('ru', DeviceTier.t1)?.id, 'piper-ru-irina');
      expect(
        reg.voicesFor('ru', DeviceTier.t1).map((s) => s.id).toList(),
        ['piper-ru-irina', 'piper-ru-dmitri', 'piper-ru-denis'],
      );
    });

    test('PiperVoiceConfig parses irina config (integer length_scale, null vowel_clusters)', () {
      final config = PiperVoiceConfig.parse('''
        {
          "audio": {"sample_rate": 22050},
          "inference": {"noise_scale": 0.667, "length_scale": 1, "noise_w": 0.8},
          "phoneme_id_map": {"_": [0], "^": [1], "\$": [2], "a": [14], "ˈ": [120]}
        }
      ''');
      expect(config.sampleRate, 22050);
      expect(config.noiseScale, closeTo(0.667, 1e-6));
      expect(config.lengthScale, 1.0);
      expect(config.noiseW, closeTo(0.8, 1e-6));
      expect(config.vowelClusters, isEmpty);
      expect(config.ids(['ˈ', 'a']), [1, 0, 120, 0, 14, 0, 2]);
    });

    test('readAloudVoiceOptions lists each downloaded Russian voice with clear labels', () {
      final options = readAloudVoiceOptions(
        'ru',
        neuralLangs: const {'ru'},
        installed: const [],
        downloadedModels: [piperRuIrina(), piperRuDmitri()],
      );
      expect(options.map((o) => o.id).toList(), [
        'model:piper-ru-irina',
        'model:piper-ru-dmitri',
      ]);
      expect(options[0].label, 'Irina (preview)');
      expect(options[0].detail, contains('clear female voice, recommended'));
      expect(options[1].label, 'Dmitri (preview)');
      expect(options[1].detail, contains('male voice, CC0'));
      expect(
        neuralReads(
          'ru',
          neuralLangs: const {'ru'},
          choices: const {'ru': 'model:piper-ru-dmitri'},
        ),
        isTrue,
      );
    });

    test('DeviceServices honors irina default, explicit dmitri choice, and legacy denis fallback', () async {
      // Both irina and dmitri downloaded -> defaults to irina, honors dmitri choice.
      final both = testServices(
        tempDir,
        modelStore: FakeModelStore(
          downloadedIds: {'piper-ru-irina', 'piper-ru-dmitri'},
        ),
        tier: DeviceTier.t1,
      );
      final models = await both.downloadedVoiceModels();
      expect(
        models['ru']?.map((s) => s.id).toList(),
        ['piper-ru-irina', 'piper-ru-dmitri'],
      );
      expect(await both.resolveSpeechEngine(lang: 'ru'), isNotNull);
      expect(
        await both.resolveSpeechEngine(
          lang: 'ru',
          voiceChoices: const {'ru': 'model:piper-ru-dmitri'},
        ),
        isNotNull,
      );

      // Legacy user with only denis downloaded -> still resolves cleanly.
      final legacy = testServices(
        tempDir,
        modelStore: FakeModelStore(downloadedIds: {'piper-ru-denis'}),
        tier: DeviceTier.t1,
      );
      expect(await legacy.downloadedVoiceLangs(), {'ru'});
      expect(await legacy.resolveSpeechEngine(lang: 'ru'), isNotNull);
    });
  });
}
