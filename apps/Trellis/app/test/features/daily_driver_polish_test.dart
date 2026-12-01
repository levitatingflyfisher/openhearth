import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:comms_core/comms_core.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ml_runtime/ml_runtime.dart';
import 'package:trellis/db/database.dart';
import 'package:trellis/features/backup/backup_gateway.dart';
import 'package:trellis/features/feeds/feed_detail_screen.dart';
import 'package:trellis/features/feeds/feed_ingest.dart';
import 'package:trellis/features/feeds/feeds_repository.dart';
import 'package:trellis/features/intake/share_intake.dart';
import 'package:trellis/features/player/playback_settings_sheet.dart';
import 'package:trellis/features/player/player_controller.dart';
import 'package:trellis/features/player/sleep_timer.dart';
import 'package:trellis/features/reader/reader_screen.dart';
import 'package:trellis/features/reader/speech/language_detect.dart';
import 'package:trellis/features/reader/speech/spoken_text.dart';
import 'package:trellis/features/stats/listening_stats_store.dart';
import 'package:trellis/features/stats/stats_screen.dart';
import 'package:trellis/main.dart';
import 'package:trellis/services/device_services.dart';
import 'package:trellis/services/eml_importer.dart';

import '../support/fake_player.dart';
import '../support/fake_tts.dart';
import '../support/pick_reader.dart';
import '../support/scripted_fetcher.dart';
import '../support/tabs.dart';

class _MemoryGateway implements BackupGateway {
  String? savedName;
  String? savedText;

  @override
  Future<bool> saveBytes(String suggestedName, Uint8List bytes) async {
    savedName = suggestedName;
    savedText = utf8.decode(bytes);
    return true;
  }

  @override
  Future<Uint8List?> pickBytes() async => null;

  @override
  Future<String?> pickText() async => null;
}

void main() {
  group('persistent global and per-podcast playback speed', () {
    late AppDatabase db;
    late int profileId;
    late int feedA;
    late int feedB;
    late FakeEpisodePlayer player;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      profileId = await db.profilesDao.create('Ada');
      feedA = await db.feedsDao.insertFeed(
        profileId: profileId,
        url: 'https://a.test/feed',
        title: 'Show A',
      );
      feedB = await db.feedsDao.insertFeed(
        profileId: profileId,
        url: 'https://b.test/feed',
        title: 'Show B',
      );
      player = FakeEpisodePlayer();
    });

    tearDown(() => db.close());

    Future<Work> seedEpisode(int feedId, String title, String url) async {
      final id = await db.spineDao.insertWork(
        profileId: profileId,
        kind: 'episode',
        title: title,
        persistence: 'ephemeron',
        firstSeenEpochDay: 100,
        sourceUrl: url,
      );
      await db.feedsDao.insertEpisode(
        workId: id,
        feedId: feedId,
        guid: url,
        enclosureUrl: url,
        publishedAtMs: 1000,
      );
      return (await db.spineDao.workById(id))!;
    }

    test('global speed persists across cold start and applies on load/resume',
        () async {
      final epA = await seedEpisode(feedA, 'Ep A', 'https://a.test/1.mp3');
      final epB = await seedEpisode(feedB, 'Ep B', 'https://b.test/1.mp3');

      final c1 = PlayerController(
        db: db,
        profileId: profileId,
        createPlayer: () => player,
      );
      await c1.playWork(epA);
      await c1.setSpeed(1.6);
      expect(c1.speed, 1.6);
      expect(player.lastSpeed, 1.6);
      c1.dispose();

      // Simulate cold app restart with a fresh controller and fresh engine.
      final freshPlayer = FakeEpisodePlayer();
      final c2 = PlayerController(
        db: db,
        profileId: profileId,
        createPlayer: () => freshPlayer,
      );
      await c2.rehydrateLastPlayed();
      expect(c2.speed, 1.6);

      await c2.playWork(epB);
      expect(freshPlayer.lastSpeed, 1.6);

      // Pause and resume re-applies speed even if engine dropped it.
      await c2.toggle(); // pause
      freshPlayer.lastSpeed = 1.0;
      await c2.toggle(); // resume
      expect(freshPlayer.lastSpeed, 1.6);
      c2.dispose();
    });

    test('per-podcast speed override persists without altering global speed',
        () async {
      final epA = await seedEpisode(feedA, 'Ep A', 'https://a.test/1.mp3');
      final epB = await seedEpisode(feedB, 'Ep B', 'https://b.test/1.mp3');
      final c = PlayerController(
        db: db,
        profileId: profileId,
        createPlayer: () => player,
      );
      addTearDown(c.dispose);

      await c.setSpeed(1.4);
      await c.playWork(epA);
      expect(player.lastSpeed, 1.4);

      await c.setFeedSpeedOverrideEnabled(true);
      await c.setSpeed(2.0);
      expect(c.effectiveSpeed, 2.0);
      expect(c.speed, 1.4, reason: 'global speed remains 1.4');
      expect(player.lastSpeed, 2.0);

      // Transitioning to Show B uses global 1.4x; returning to Show A uses 2.0x.
      await c.playWork(epB);
      expect(player.lastSpeed, 1.4);
      await c.playWork(epA);
      expect(player.lastSpeed, 2.0);

      // Turning off per-podcast override reverts to global 1.4x.
      await c.setFeedSpeedOverrideEnabled(false);
      expect(c.hasFeedSpeedOverride, isFalse);
      expect(player.lastSpeed, 1.4);
    });
  });

  group('1-tap Play recovery after idle / background stop', () {
    late AppDatabase db;
    late int profileId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      profileId = await db.profilesDao.create('Ada');
    });
    tearDown(() => db.close());

    test('single toggle/ensurePlaying immediately recovers from idle engine',
        () async {
      final feedId = await db.feedsDao.insertFeed(
        profileId: profileId,
        url: 'https://cast.test/feed',
        title: 'Show',
      );
      final workId = await db.spineDao.insertWork(
        profileId: profileId,
        kind: 'episode',
        title: 'Idle recovery test',
        persistence: 'ephemeron',
        firstSeenEpochDay: 100,
        sourceUrl: 'https://cast.test/idle.mp3',
      );
      await db.feedsDao.insertEpisode(
        workId: workId,
        feedId: feedId,
        guid: 'idle-1',
        enclosureUrl: 'https://cast.test/idle.mp3',
        publishedAtMs: 1000,
      );
      final work = (await db.spineDao.workById(workId))!;
      final engines = <FakeEpisodePlayer>[];
      final c = PlayerController(
        db: db,
        profileId: profileId,
        createPlayer: () {
          final p = FakeEpisodePlayer();
          engines.add(p);
          return p;
        },
      );
      addTearDown(c.dispose);

      await c.setSpeed(1.5);
      await c.playWork(work);
      engines.last.emitPosition(const Duration(seconds: 42));
      // OS / notification stops and releases the engine into idle state.
      engines.last.externalStop(
        snapBackTo: Duration.zero,
        releasedAt: Duration.zero,
      );
      expect(c.playing, isFalse);

      // One single tap must recover, seek to 42s, set speed 1.5x, and play!
      await c.ensurePlaying();
      expect(c.playing, isTrue);
      expect(engines.last.playing, isTrue);
      expect(engines.last.lastSpeed, 1.5);
      expect(engines.last.position, const Duration(seconds: 42));
    });
  });

  group('anti-chipitis PlaybackSettingsSheet', () {
    late AppDatabase db;
    late int profileId;
    late PlayerController controller;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      profileId = await db.profilesDao.create('Ada');
      final feedId = await db.feedsDao.insertFeed(
        profileId: profileId,
        url: 'https://cast.test/feed',
        title: 'Calm Show',
      );
      final workId = await db.spineDao.insertWork(
        profileId: profileId,
        kind: 'episode',
        title: 'Calm Ep',
        persistence: 'ephemeron',
        firstSeenEpochDay: 100,
        sourceUrl: 'https://cast.test/calm.mp3',
      );
      await db.feedsDao.insertEpisode(
        workId: workId,
        feedId: feedId,
        guid: 'calm-1',
        enclosureUrl: 'https://cast.test/calm.mp3',
        publishedAtMs: 1000,
      );
      controller = PlayerController(
        db: db,
        profileId: profileId,
        createPlayer: FakeEpisodePlayer.new,
      );
      await controller.playWork((await db.spineDao.workById(workId))!);
    });

    tearDown(() async {
      controller.dispose();
      await db.close();
    });

    testWidgets('uses stepper + slider + hairline toggles with zero chips',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PlaybackSettingsSheet(controller: controller)),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.byKey(const Key('playback-speed-slider')), findsOneWidget);
      expect(find.byKey(const Key('playback-sleep-up')), findsOneWidget);
      expect(find.byKey(const Key('playback-trim-silence')), findsOneWidget);
      expect(find.byKey(const Key('playback-voice-boost')), findsOneWidget);
      expect(
        find.byKey(const Key('playback-per-podcast-speed')),
        findsOneWidget,
      );

      // Step speed up to 1.2x
      await tester.tap(find.byKey(const Key('playback-speed-up')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('playback-speed-up')));
      await tester.pumpAndSettle();
      expect(controller.effectiveSpeed, 1.2);

      // Step sleep timer: Off -> 15m -> 30m
      await tester.tap(find.byKey(const Key('playback-sleep-up')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('playback-sleep-up')));
      await tester.pumpAndSettle();
      expect(controller.sleepTimerMode, SleepTimerMode.duration);
      expect(find.text('30m'), findsOneWidget);

      // Toggle voice boost and per-podcast speed
      await tester.tap(find.byKey(const Key('playback-voice-boost')));
      await tester.pumpAndSettle();
      expect(controller.voiceBoost, isTrue);

      await tester.tap(find.byKey(const Key('playback-per-podcast-speed')));
      await tester.pumpAndSettle();
      expect(controller.hasFeedSpeedOverride, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('predictable tab navigation back to All Episodes / Queue / Subs', () {
    late AppDatabase db;
    late FakeEpisodePlayer player;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      player = FakeEpisodePlayer();
    });
    tearDown(() => db.close());

    testWidgets('switching to Latest or Subs never traps on a single show',
        (tester) async {
      final profileId = await db.profilesDao.create('Ada');
      final feedId = await db.feedsDao.insertFeed(
        profileId: profileId,
        url: 'https://cast.test/feed',
        title: 'Deep Dive Show',
      );
      final workId = await db.spineDao.insertWork(
        profileId: profileId,
        kind: 'episode',
        title: 'Episode One',
        persistence: 'ephemeron',
        firstSeenEpochDay: DateTime.now().toUtc().millisecondsSinceEpoch ~/
            Duration.millisecondsPerDay,
        sourceUrl: 'https://cast.test/ep1.mp3',
      );
      await db.feedsDao.insertEpisode(
        workId: workId,
        feedId: feedId,
        guid: 'ep1',
        enclosureUrl: 'https://cast.test/ep1.mp3',
        publishedAtMs: 1000,
      );

      await tester.pumpWidget(TrellisApp(
        db: db,
        fetcher: ScriptedFetcher((u, h) => textResponse('')),
        createPlayer: () => player,
      ));
      await tester.pumpAndSettle();
      await pickReader(tester, 'Ada');

      // Open single show from Subs tab
      await toTab(tester, 'Subs');
      await tester.tap(find.text('Deep Dive Show'));
      await tester.pumpAndSettle();
      expect(find.byType(FeedDetailScreen), findsOneWidget);

      // Navigate to Latest (All Episodes) and back to Subs: single show popped!
      await toTab(tester, 'Latest');
      expect(find.byType(FeedDetailScreen), findsNothing);
      await toTab(tester, 'Subs');
      expect(find.byType(FeedDetailScreen), findsNothing);
    });
  });

  group('AntennaPod-style Stats page and Mind Snapshot export', () {
    late AppDatabase db;
    late Profile profile;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      final id = await db.profilesDao.create('Ada');
      profile = (await db.profilesDao.all()).singleWhere((p) => p.id == id);
    });
    tearDown(() => db.close());

    testWidgets('renders listening hours, speed savings, top shows, and exports JSON',
        (tester) async {
      final now = DateTime.utc(2026, 12, 8, 12);
      final nowMs = now.millisecondsSinceEpoch;
      final feedId = await db.feedsDao.insertFeed(
        profileId: profile.id,
        url: 'https://econ.test/feed',
        title: 'Econ Talk',
      );
      final workId = await db.spineDao.insertWork(
        profileId: profile.id,
        kind: 'episode',
        title: 'Episode 1',
        persistence: 'work',
        firstSeenEpochDay: nowMs ~/ Duration.millisecondsPerDay,
        sourceUrl: 'https://econ.test/1.mp3',
      );
      await db.feedsDao.insertEpisode(
        workId: workId,
        feedId: feedId,
        guid: 'e1',
        enclosureUrl: 'https://econ.test/1.mp3',
        publishedAtMs: nowMs,
        durationMs: 3600000,
      );
      await db.feedsDao.setFinished(workId, nowMs);
      await db.profilesDao.recordReadingDay(
        profile.id,
        nowMs ~/ Duration.millisecondsPerDay,
      );

      final store = ListeningStatsStore(db, now: () => now);
      // 120 minutes at 2.0x -> 60 minutes saved by speed!
      await store.recordListening(
        profileId: profile.id,
        workId: workId,
        feedId: feedId,
        feedTitle: 'Econ Talk',
        mediaDeltaMs: 120 * 60 * 1000,
        speed: 2.0,
        nowMs: nowMs,
      );

      final gateway = _MemoryGateway();
      await tester.pumpWidget(MaterialApp(
        home: StatsScreen(
          db: db,
          profile: profile,
          gateway: gateway,
          now: () => now,
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('2 h'), findsWidgets);
      expect(find.text('1 h'), findsOneWidget);
      expect(find.text('Econ Talk'), findsOneWidget);
      expect(find.text('100% (1 of 1)'), findsOneWidget);
      expect(find.text('1 day'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('stats-export-mind-button')),
      );
      await tester.tap(find.byKey(const Key('stats-export-mind-button')));
      await tester.pumpAndSettle();

      expect(gateway.savedName, 'ada-mind-snapshot.json');
      final decoded = json.decode(gateway.savedText!) as Map<String, dynamic>;
      expect(decoded['schema'], 'trellis-mind-snapshot/v1');
      expect((decoded['items'] as List).length, 1);
    });

    testWidgets('right-aligns numeric metric values flush to trailing edge',
        (tester) async {
      final now = DateTime.utc(2026, 12, 8, 12);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        home: StatsScreen(
          db: db,
          profile: profile,
          gateway: _MemoryGateway(),
          now: () => now,
        ),
      ));
      await tester.pumpAndSettle();

      for (final entry in <String, String>{
        'stats-listening-time': '0 min',
        'stats-speed-saved': '0 min',
        'stats-completion': 'None yet',
        'stats-streak': '0 days',
        'stats-cards-mastered': '0',
      }.entries) {
        final rowFinder = find.byKey(Key(entry.key));
        await tester.ensureVisible(rowFinder);
        await tester.pumpAndSettle();
        final rowRight = tester.getTopRight(rowFinder).dx;
        final valueFinder = find.descendant(
          of: rowFinder,
          matching: find.text(entry.value),
        );
        expect(valueFinder, findsOneWidget);
        final valueRight = tester.getTopRight(valueFinder).dx;
        expect(
          valueRight,
          closeTo(rowRight - 16.0, 1.0),
          reason: '${entry.key} (${entry.value}) must sit flush to trailing edge',
        );
      }
    });
  });

  group('multi-language TTS detection, cleaning, chunking, and Piper hooks', () {
    test('detectTextLanguage identifies scripts and Latin languages cleanly', () {
      expect(detectTextLanguage('Привет мир, как твои дела сегодня?'), 'ru');
      expect(detectTextLanguage('Hola amigos, ¿cómo están todos hoy?'), 'es');
      expect(detectTextLanguage('Bonjour, nous sommes dans la maison avec eux.'), 'fr');
      expect(detectTextLanguage('Das ist nicht für mich, aber wir werden sehen.'), 'de');
      expect(detectTextLanguage('The quick brown fox and their friends are here.'), 'en');
      expect(detectTextLanguage('今日はいい天気ですね'), 'ja');
      expect(detectTextLanguage('这是一个中文测试句子'), 'zh');
    });

    test('selectBestVoiceForLanguage prefers local offline voice for locale', () {
      const voices = [
        SystemVoice(name: 'ru-net', locale: 'ru-RU', needsInternet: true),
        SystemVoice(name: 'ru-local', locale: 'ru-RU', needsInternet: false),
        SystemVoice(name: 'en-local', locale: 'en-US', needsInternet: false),
      ];
      final picked = selectBestVoiceForLanguage('ru', voices);
      expect(picked?.name, 'ru-local');
    });

    test('spokenText strips Markdown symbols/URLs and chunkForSpeech splits cleanly', () {
      final cleaned = spokenText(
        '## Heading with **bold** and [a link](https://example.com/a?x=1) and `code` [1].',
      );
      expect(cleaned, isNot(contains('https://')));
      expect(cleaned, isNot(contains('**')));
      expect(cleaned, isNot(contains('##')));
      expect(cleaned, contains('bold'));
      expect(cleaned, contains('a link'));

      final longText = List.generate(
        8,
        (i) => 'Sentence number $i has enough words to stretch past fifty characters cleanly.',
      ).join(' ');
      final chunks = chunkForSpeech(longText, maxChars: 140);
      expect(chunks.length, greaterThan(2));
      for (final c in chunks) {
        expect(c.length, lessThanOrEqualTo(140));
      }
    });

    test('Piper VITS Domovoi hooks resolve local multi-language voices', () {
      expect(domovoiPiperVoiceFor('ru')?.id, 'piper-ru-denis');
      expect(domovoiPiperVoiceFor('es-MX')?.id, 'piper-es-davefx');
      expect(domovoiPiperVoiceFor('de')?.id, 'piper-de-thorsten');
      final installed = resolveInstalledPiperVoice(
        'fr',
        fileExists: (p) => p.contains('fr_FR-upmc-medium'),
      );
      expect(installed?.id, 'piper-fr-upmc');
    });
  });

  group('Reader Minmaxx: E-Ink mode, tap zones, and Read-to-Listen', () {
    late AppDatabase db;
    late int profileId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      profileId = await db.profilesDao.create('Ada');
    });
    tearDown(() => db.close());

    testWidgets('E-Ink mode and tap-zone pagination render cleanly in ReaderScreen',
        (tester) async {
      await db.profilesDao.updateReaderPrefs(
        profileId,
        (p) => p.copyWith(
          typography: p.typography.copyWith(
            eInkMode: true,
            tapZonePagination: true,
          ),
          session: p.session.copyWith(mode: 'scroll'),
        ),
      );
      final workId = await db.spineDao.insertWork(
        profileId: profileId,
        kind: 'article',
        title: 'Boox Essay',
        persistence: 'work',
        firstSeenEpochDay: 100,
      );
      await db.spineDao.insertSegments(workId, [
        for (var i = 0; i < 12; i++)
          (
            idx: i,
            kind: 'prose',
            text: 'Paragraph $i explains incremental reading and spaced repetition cleanly.',
          ),
      ]);
      final work = (await db.spineDao.workById(workId))!;
      final tts = FakeTtsSpeaker();

      await tester.pumpWidget(MaterialApp(
        home: ReaderScreen(
          db: db,
          profileId: profileId,
          work: work,
          tts: tts,
          openOnPage: true,
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('reader-eink-scaffold')), findsOneWidget);
      expect(find.byKey(const Key('reader-tap-prev')), findsOneWidget);
      expect(find.byKey(const Key('reader-tap-next')), findsOneWidget);
    });
  });

  group('Email #4 Substack private RSS and Email #3 offline .eml intake', () {
    test('Substack private authenticated RSS URLs are preserved and redacted', () {
      const privateTokenUrl =
          'https://stratechery.substack.com/feed?token=sec_abc123xyz';
      const privatePodcastUrl =
          'https://api.substack.com/feed/podcast/99999/private/deadbeef9876.rss';

      expect(looksLikeFeedUrl(privateTokenUrl), isTrue);
      expect(looksLikeFeedUrl(privatePodcastUrl), isTrue);
      expect(isPrivateAuthenticatedFeedUrl(privateTokenUrl), isTrue);
      expect(isPrivateAuthenticatedFeedUrl(privatePodcastUrl), isTrue);

      final redacted1 = redactUrlSecrets(privateTokenUrl);
      expect(redacted1, isNot(contains('sec_abc123xyz')));
      expect(redacted1, contains('REDACTED'));

      final redacted2 = redactUrlSecrets(privatePodcastUrl);
      expect(redacted2, isNot(contains('deadbeef9876')));
      expect(redacted2, contains('REDACTED'));

      // Tracker pixel stripping removes 1x1 Substack open beacons.
      const dirtyHtml =
          '<p>Great essay body.</p>'
          '<img src="https://open.substack.com/o/abc" width="1" height="1" />'
          '<img src="https://example.com/photo.jpg" width="600" height="400" />';
      final clean = stripTrackingPixelsHtml(dirtyHtml);
      expect(clean, isNot(contains('open.substack.com')));
      expect(clean, contains('photo.jpg'));
    });

    test('subscribing to private Substack RSS preserves token on HTTP fetch',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final profileId = await db.profilesDao.create('Ada');
      Uri? requestedUri;
      const feedXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>Paid Dispatch</title>
    <item>
      <title>Issue 42</title>
      <guid>issue-42</guid>
      <description>Short teaser</description>
      <content:encoded><![CDATA[<p>Full subscriber analysis of semiconductor supply chains and capital allocation.</p><img src="https://open.substack.com/o/pixel" width="1" height="1"/>]]></content:encoded>
    </item>
  </channel>
</rss>
''';
      final repo = FeedsRepository(
        db: db,
        fetcher: ScriptedFetcher((u, h) {
          requestedUri = u;
          return textResponse(feedXml);
        }),
      );
      const rawUrl = 'https://dispatch.substack.com/feed?token=secret_sub_99';
      final res = await repo.subscribe(profileId: profileId, rawUrl: rawUrl);
      expect(res, isA<SubscribeSuccess>());
      expect(requestedUri.toString(), rawUrl);
      final works = await db.spineDao.worksOf(profileId);
      final segs = await db.spineDao.segmentsOf(works.single.id);
      expect(segs.single.body, contains('semiconductor supply chains'));
    });

    test('parseEml decodes MIME multipart/quoted-printable and strips junk', () {
      const sampleEml = '''
From: =?UTF-8?B?TWF0dCBMZXZpbmU=?= <matt@newsletter.example>
Subject: =?UTF-8?Q?Money_Stuff=3A_Bond_Markets?=
Date: Tue, 08 Dec 2026 09:00:00 +0000
Message-ID: <msg-42@newsletter.example>
MIME-Version: 1.0
Content-Type: multipart/alternative; boundary="b123"

--b123
Content-Type: text/plain; charset=utf-8

Plain fallback text.

--b123
Content-Type: text/html; charset=utf-8
Content-Transfer-Encoding: quoted-printable

<html><body>
<p>Central banks moved rates higher while corporate spreads stayed tight=
 across investment-grade issuers.</p>
<p>Investors focused on long-term duration risk and treasury auctions.</p>
<img src=3D"https://open.substack.com/o/track" width=3D"1" height=3D"1" />
<p>Unsubscribe from this newsletter or update your email preferences.</p>
</body></html>
--b123--
''';
      final parsed = parseEml(sampleEml);
      expect(parsed.title, 'Money Stuff: Bond Markets');
      expect(parsed.senderName, 'Matt Levine');
      expect(parsed.senderAddress, 'matt@newsletter.example');
      expect(parsed.plainText, contains('Central banks moved rates higher'));
      expect(parsed.plainText, contains('duration risk'));
      expect(parsed.plainText, isNot(contains('Unsubscribe')));
    });

    test('ShareIntake imports an .eml file straight into Trellis Latest Inbox',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final profileId = await db.profilesDao.create('Ada');
      final tmp = await Directory.systemTemp.createTemp('trellis-eml-');
      addTearDown(() => tmp.delete(recursive: true));
      final emlFile = File('${tmp.path}/dispatch.eml')
        ..writeAsStringSync(
          'From: Alice Writer <alice@pub.test>\r\n'
          'Subject: Weekly Industrial Note\r\n'
          'Content-Type: text/plain; charset=utf-8\r\n'
          '\r\n'
          'Grid transformers require grain-oriented electrical steel.\r\n\r\n'
          'Unsubscribe from future emails.\r\n',
        );

      final intake = ShareIntake(
        db: db,
        profileId: profileId,
        fetcher: ScriptedFetcher((u, h) => textResponse('')),
      );
      final out = await intake.take(SharedPayload(
        files: [
          SharedFile(
            path: emlFile.path,
            name: 'dispatch.eml',
            mimeType: 'message/rfc822',
          ),
        ],
      ));
      expect(out, isA<ShareSaved>());
      final saved = out as ShareSaved;
      expect(saved.inLatest, isTrue);
      final work = (await db.spineDao.workById(saved.workId))!;
      expect(work.title, 'Weekly Industrial Note');
      final segs = await db.spineDao.segmentsOf(saved.workId);
      expect(segs.single.body, contains('grain-oriented electrical steel'));
    });
  });
}
