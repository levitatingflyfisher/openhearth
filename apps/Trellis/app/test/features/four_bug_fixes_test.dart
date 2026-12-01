import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show kPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trellis/db/database.dart';
import 'package:trellis/features/feeds/feed_detail_screen.dart';
import 'package:trellis/features/player/mini_player_bar.dart';
import 'package:trellis/features/player/mini_player_host.dart';
import 'package:trellis/features/player/player_controller.dart';
import 'package:trellis/features/player/queue_screen.dart';
import 'package:trellis/features/reader/reader_logic.dart';
import 'package:trellis/features/reader/reader_screen.dart';
import 'package:trellis/features/works/work_open.dart';
import 'package:trellis/features/works/work_page.dart';
import 'package:trellis/main.dart';

import '../support/fake_player.dart';
import '../support/fake_tts.dart';
import '../support/pick_reader.dart';
import '../support/scripted_fetcher.dart';
import '../support/tabs.dart';

void main() {
  group('Bug 1: Queue reorder optimistic stability (zero flicker)', () {
    late AppDatabase db;
    late int profileId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      profileId = await db.profilesDao.create('Ada');
    });

    tearDown(() => db.close());

    Future<int> seedWork(String title) => db.spineDao.insertWork(
          profileId: profileId,
          kind: 'episode',
          title: title,
          persistence: 'ephemeron',
          firstSeenEpochDay: 100,
          sourceUrl: 'https://cast.test/$title.mp3',
        );

    testWidgets(
      'reordered row stays at its new position on the first frame and across '
      'every frame while async persistence is still in flight',
      (tester) async {
        final a = await seedWork('Aurora');
        final b = await seedWork('Perseid');
        final c = await seedWork('Leonid');
        for (final (i, id) in [a, b, c].indexed) {
          await db.queueDao.playLast(profileId: profileId, workId: id, nowMs: i);
        }

        final persistGate = Completer<void>();
        final persisted = <(int, int)>[];
        final player = PlayerController(
          db: db,
          profileId: profileId,
          createPlayer: FakeEpisodePlayer.new,
        );
        addTearDown(player.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: QueueScreen(
              db: db,
              profile: (await db.profilesDao.all()).single,
              player: player,
              onPersistReorder: (workId, newPos) async {
                persisted.add((workId, newPos));
                await persistGate.future;
                await db.queueDao.reorder(
                  profileId: profileId,
                  workId: workId,
                  newPosition: newPos,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final rowHeight =
            tester.getSize(find.byKey(Key('queue-item-$a'))).height;
        final drag = await tester.startGesture(
          tester.getCenter(find.byKey(Key('queue-handle-$c'))),
        );
        await tester.pump(kPressTimeout);
        for (var i = 0; i < 10; i++) {
          await drag.moveBy(Offset(0, -rowHeight * 2.5 / 10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await drag.up();

        // Pump frame-by-frame across the drop settle (~250ms) and for 10
        // additional frames AFTER onReorder has fired while persistence is
        // still blocked on persistGate: Leonid must stay above Aurora on
        // EVERY SINGLE FRAME with zero snap-back flicker.
        var framesAfterReorder = 0;
        for (var frame = 0; frame < 40 && framesAfterReorder < 10; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (persisted.isNotEmpty) {
            framesAfterReorder++;
          }
          final cY = tester.getTopLeft(find.text('Leonid')).dy;
          final aY = tester.getTopLeft(find.text('Aurora')).dy;
          expect(
            cY,
            lessThan(aY),
            reason:
                'frame $frame (afterReorder=$framesAfterReorder) reverted to '
                'pre-reorder order while persisting',
          );
        }

        // Complete persistence and verify final DB + UI agreement.
        expect(persisted, [(c, 0)]);
        expect(framesAfterReorder, 10);
        persistGate.complete();
        await tester.pumpAndSettle();

        final dbOrder =
            (await db.queueDao.queueOf(profileId)).map((r) => r.workId);
        expect(dbOrder, [c, a, b]);
        expect(
          tester.getTopLeft(find.text('Leonid')).dy,
          lessThan(tester.getTopLeft(find.text('Aurora')).dy),
        );
      },
    );
  });

  group('Bug 2: Queue tab never stays highlighted on an episode/show home page', () {
    late AppDatabase db;
    late FakeEpisodePlayer player;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      player = FakeEpisodePlayer();
    });

    tearDown(() => db.close());

    Future<({int profileId, int feedId, int workId})> seedQueuedEpisode(
      WidgetTester tester,
    ) async {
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
      await db.queueDao.playLast(profileId: profileId, workId: workId, nowMs: 1);

      await tester.pumpWidget(
        TrellisApp(
          db: db,
          fetcher: ScriptedFetcher((u, h) => textResponse('')),
          createPlayer: () => player,
        ),
      );
      await tester.pumpAndSettle();
      await pickReader(tester, 'Ada');
      return (profileId: profileId, feedId: feedId, workId: workId);
    }

    int selectedNavIndex(WidgetTester tester) =>
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;

    testWidgets(
      'tapping show cover on Queue opens show under Subs (not Queue) and '
      'returning to Queue shows Queue root',
      (tester) async {
        final seeded = await seedQueuedEpisode(tester);

        await toTab(tester, 'Queue');
        expect(selectedNavIndex(tester), 2);
        expect(find.byType(QueueScreen), findsOneWidget);

        await tester.tap(find.byKey(Key('artwork-tap-${seeded.workId}')));
        await tester.pumpAndSettle();

        expect(find.byType(FeedDetailScreen), findsOneWidget);
        expect(
          selectedNavIndex(tester),
          0,
          reason: 'show home page must highlight Subs, never Queue',
        );

        await toTab(tester, 'Queue');
        expect(selectedNavIndex(tester), 2);
        expect(find.byType(FeedDetailScreen), findsNothing);
        expect(find.byType(WorkPage), findsNothing);
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('Queue')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'leaving Queue after opening an episode resets Queue to its root',
      (tester) async {
        await seedQueuedEpisode(tester);

        await toTab(tester, 'Queue');
        await tester.tap(find.text('Episode One'));
        await tester.pumpAndSettle();
        expect(find.byType(WorkPage), findsOneWidget);

        // Switch away and back to Queue: Queue must show Queue root, not WorkPage.
        await toTab(tester, 'Latest');
        await toTab(tester, 'Queue');
        expect(selectedNavIndex(tester), 2);
        expect(find.byType(WorkPage), findsNothing);
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('Queue')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'opening the episode or show from Now Playing while on Queue moves '
      'off Queue so Queue is never highlighted on an episode/show page',
      (tester) async {
        final seeded = await seedQueuedEpisode(tester);

        // Start playing from Latest, then move to Queue.
        await tester.tap(find.byKey(Key('play-${seeded.workId}')));
        await tester.pumpAndSettle();
        await toTab(tester, 'Queue');
        expect(selectedNavIndex(tester), 2);

        // Open Now Playing -> Open the episode: lands under Latest, not Queue.
        await tester.tap(find.byKey(const Key('player-open-work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('now-playing-open-work')));
        await tester.pumpAndSettle();
        expect(find.byType(WorkPage), findsOneWidget);
        expect(
          selectedNavIndex(tester),
          1,
          reason: 'episode page opened from Now Playing highlights Latest',
        );

        // Go back to Queue -> Now Playing -> Go to show: lands under Subs.
        await toTab(tester, 'Queue');
        expect(find.byType(WorkPage), findsNothing);
        await tester.tap(find.byKey(const Key('player-open-work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('now-playing-show')));
        await tester.pumpAndSettle();
        expect(find.byType(FeedDetailScreen), findsOneWidget);
        expect(
          selectedNavIndex(tester),
          0,
          reason: 'show page opened from Now Playing highlights Subs',
        );
      },
    );
  });

  group('Bug 3: Single audio locus and zero competing Play buttons', () {
    late AppDatabase db;
    late FakeEpisodePlayer fakePlayer;
    late FakeTtsSpeaker tts;
    late PlayerController controller;
    late int profileId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      fakePlayer = FakeEpisodePlayer();
      tts = FakeTtsSpeaker(utteranceLength: const Duration(milliseconds: 500));
      profileId = await db.profilesDao.create('Ada');
      controller = PlayerController(
        db: db,
        profileId: profileId,
        createPlayer: () => fakePlayer,
      );
    });

    tearDown(() async {
      controller.dispose();
      await db.close();
    });

    Future<({Work work, Episode episode})> seedPodcast(
      String title,
      String url,
    ) async {
      final feedId = await db.feedsDao.insertFeed(
        profileId: profileId,
        url: 'https://cast.test/feed-$title',
        title: 'Show $title',
      );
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
        guid: 'guid-$title',
        enclosureUrl: url,
        publishedAtMs: 1000,
      );
      await db.spineDao.insertSegments(id, const [
        (idx: 0, kind: 'prose', text: 'First transcript line.'),
      ]);
      await db.spineDao.insertAlignments(id, const [
        (segmentIdx: 0, tStartMs: 0, tEndMs: 5000),
      ]);
      return (
        work: (await db.spineDao.workById(id))!,
        episode: (await db.feedsDao.episodeOf(id))!,
      );
    }

    Future<Work> seedArticle(String title) async {
      final id = await db.spineDao.insertWork(
        profileId: profileId,
        kind: 'article',
        title: title,
        persistence: 'work',
        firstSeenEpochDay: 100,
        lang: 'en',
      );
      await db.spineDao.insertSegments(id, const [
        (idx: 0, kind: 'prose', text: 'First article sentence. Second one.'),
      ]);
      return (await db.spineDao.workById(id))!;
    }

    testWidgets(
      'reading an article while a podcast plays suppresses MiniPlayerBar so '
      'only one playback control is on screen, and Read Aloud <-> podcast '
      'mutually pause each other',
      (tester) async {
        final podcast = await seedPodcast('Podcast A', 'https://cast.test/a.mp3');
        final article = await seedArticle('Essay B');
        await controller.playWork(podcast.work);
        expect(controller.playing, isTrue);

        final navKey = GlobalKey<NavigatorState>();
        final routes = MiniPlayerRoutes();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: [routes],
            builder: (context, child) => MiniPlayerHost(
              routes: routes,
              navigatorKey: navKey,
              child: child!,
            ),
            home: const Scaffold(body: Text('shell')),
          ),
        );
        tester
            .state<MiniPlayerHostState>(find.byType(MiniPlayerHost))
            .attach(controller, (_) => MiniPlayerBar(controller: controller));

        unawaited(
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => ReaderScreen(
                db: db,
                profileId: profileId,
                work: article,
                player: controller,
                tts: tts,
                openOnPage: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Overlapping podcast MiniPlayerBar must be suppressed on the text reader.
        expect(find.byKey(const Key('mini-player')), findsNothing);
        expect(find.byKey(const Key('player-toggle')), findsNothing);
        expect(find.byIcon(Icons.play_arrow), findsNothing);

        // Exactly ONE playback control: Read Aloud with unmistakable voice icon.
        final readAloudBtn = find.byKey(const Key('reader-play'));
        expect(readAloudBtn, findsOneWidget);
        expect(
          find.descendant(
            of: readAloudBtn,
            matching: find.byIcon(Icons.record_voice_over_outlined),
          ),
          findsOneWidget,
        );

        // Starting Read Aloud immediately pauses podcast playback.
        await tester.tap(readAloudBtn);
        await tester.pump();
        await tester.pump();
        expect(controller.playing, isFalse);
        expect(tts.utterances, isNotEmpty);
        expect(find.byTooltip('Stop reading'), findsOneWidget);

        // Resuming podcast playback immediately stops Read Aloud.
        await controller.toggle();
        await tester.pump();
        await tester.pump();
        expect(controller.playing, isTrue);
        expect(find.byTooltip('Read aloud'), findsOneWidget);

        // Leaving ReaderScreen restores MiniPlayerBar on the underlying pushed page.
        navKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mini-player')), findsNothing,
            reason: 'at shell root, shell renders its own inline bar');
      },
    );

    testWidgets(
      'WorkPage shows Pause while this episode is playing so it never '
      'contradicts the active player state',
      (tester) async {
        final podcast = await seedPodcast('Podcast A', 'https://cast.test/a.mp3');
        await controller.playWork(podcast.work);

        await tester.pumpWidget(
          MaterialApp(
            home: WorkPage(
              doors: WorkDoors(
                db: db,
                profileId: profileId,
                player: controller,
              ),
              entry: (work: podcast.work, episode: podcast.episode),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const Key('mode-listen')),
            matching: find.text('Pause'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('mode-listen')),
            matching: find.byIcon(Icons.pause),
          ),
          findsOneWidget,
        );

        await controller.pause();
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const Key('mode-listen')),
            matching: find.text('Play'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('Bug 4: RSVP smoothness, ORP alignment stability, and steady pacing', () {
    test('RsvpSchedule maintains drift-free cadence at 600 and 900 WPM with '
        'punctuation pauses and caps large stalls', () {
      final schedule = RsvpSchedule();
      // 600 WPM = 100,000 us/word; word 2 has comma (1.2x = 120,000 us),
      // word 4 has period (1.7x = 170,000 us).
      final pacings = [1.0, 1.0, 1.2, 1.0, 1.7, 1.0];
      schedule.start(wpm: 600, pacing: pacings[0]);

      var idx = 0;
      final transitions = <int>[];
      // Simulate 60Hz frames (16,667 us per frame) across 1 second.
      for (var frame = 1; frame <= 60; frame++) {
        final elapsedUs = frame * 16667;
        final res = schedule.tick(
          elapsedUs: elapsedUs,
          wordIdx: idx,
          wordCount: pacings.length,
          wpm: 600,
          pacingAt: (i) => pacings[i],
        );
        if (res.wordIdx != idx) {
          idx = res.wordIdx;
          transitions.add(elapsedUs);
        }
        if (res.reachedEnd) break;
      }

      // Expected cumulative deadlines (us): 100k, 200k, 320k, 420k, 590k.
      expect(transitions.length, 5);
      final expectedUs = [100000, 200000, 320000, 420000, 590000];
      for (var i = 0; i < expectedUs.length; i++) {
        // Every word lands on the exact first 60Hz frame at or after deadline
        // with ZERO cumulative drift across the passage.
        expect(transitions[i], greaterThanOrEqualTo(expectedUs[i]));
        expect(transitions[i] - expectedUs[i], lessThan(16667));
      }

      // 900 WPM drift check across 10 plain words (66,667 us/word):
      final fast = RsvpSchedule();
      fast.start(wpm: 900, pacing: 1.0);
      idx = 0;
      for (var t = 16667; t <= 700000; t += 16667) {
        final res = fast.tick(
          elapsedUs: t,
          wordIdx: idx,
          wordCount: 12,
          wpm: 900,
          pacingAt: (_) => 1.0,
        );
        idx = res.wordIdx;
      }
      // At 700ms and 66.67ms/word, floor(700 / 66.67) = 10 advances.
      expect(idx, 10);

      // Large OS/GC stall (> 250ms) advances at most 1 word instead of
      // jumping past an entire sentence.
      final stalled = RsvpSchedule();
      stalled.start(wpm: 600, pacing: 1.0);
      final afterStall = stalled.tick(
        elapsedUs: 1000000,
        wordIdx: 0,
        wordCount: 10,
        wpm: 600,
        pacingAt: (_) => 1.0,
      );
      expect(afterStall.wordIdx, 1);
      expect(afterStall.reachedEnd, isFalse);
    });

    testWidgets(
      'ORP pivot stays strictly pinned to the horizontal center guide and '
      'vertical baseline across short and very long words inside RepaintBoundary',
      (tester) async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        final profileId = await db.profilesDao.create('Ada');
        final workId = await db.spineDao.insertWork(
          profileId: profileId,
          kind: 'note',
          title: 'ORP Stability',
          persistence: 'work',
          firstSeenEpochDay: 100,
          lang: 'en',
        );
        await db.spineDao.insertSegments(workId, const [
          (
            idx: 0,
            kind: 'prose',
            text: 'a is gy AT wonderful extraordinarily',
          ),
        ]);
        final work = (await db.spineDao.workById(workId))!;

        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(db: db, profileId: profileId, work: work),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('rsvp-stage')),
          findsOneWidget,
        );
        expect(
          tester.widget(find.byKey(const Key('rsvp-stage'))),
          isA<RepaintBoundary>(),
        );

        final guideX =
            tester.getCenter(find.byKey(const Key('rsvp-guide'))).dx;
        final firstPivotY =
            tester.getCenter(find.byKey(const Key('rsvp-piv'))).dy;
        final tapRect =
            tester.getRect(find.byKey(const Key('reader-tapzone')));

        for (var i = 0; i < 6; i++) {
          final pivCenter =
              tester.getCenter(find.byKey(const Key('rsvp-piv')));
          expect(
            pivCenter.dx,
            closeTo(guideX, 0.5),
            reason: 'word $i pivot drifted horizontally off center guide',
          );
          expect(
            pivCenter.dy,
            closeTo(firstPivotY, 0.5),
            reason: 'word $i pivot bounced vertically off baseline',
          );
          if (i < 5) {
            await tester.tapAt(
              Offset(tapRect.left + tapRect.width * 5 / 6, tapRect.center.dy),
            );
            await tester.pump();
          }
        }
      },
    );

    testWidgets(
      'long RSVP words survive 320dp at 2.0x text scale with zero overflow '
      'and centered ORP pivot',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);

        final db = AppDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        final profileId = await db.profilesDao.create('Ada');
        final workId = await db.spineDao.insertWork(
          profileId: profileId,
          kind: 'note',
          title: 'Narrow RSVP',
          persistence: 'work',
          firstSeenEpochDay: 100,
          lang: 'en',
        );
        await db.spineDao.insertSegments(workId, const [
          (idx: 0, kind: 'prose', text: 'extraordinarily'),
        ]);
        final work = (await db.spineDao.workById(workId))!;

        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(db: db, profileId: profileId, work: work),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final guideX =
            tester.getCenter(find.byKey(const Key('rsvp-guide'))).dx;
        final pivX = tester.getCenter(find.byKey(const Key('rsvp-piv'))).dx;
        expect(pivX, closeTo(guideX, 0.5));
      },
    );
  });
}
