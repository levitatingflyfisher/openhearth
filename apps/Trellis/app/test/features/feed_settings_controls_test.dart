import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trellis/db/database.dart';
import 'package:trellis/features/feeds/feed_settings_screen.dart';

/// Anti-chipitis per-podcast playback settings: full-width hairline-divided
/// rows, speed stepper + slider, and zero ChoiceChip clouds.
void main() {
  late AppDatabase db;
  late int feedId;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final profileId = await db.profilesDao.create('Reader');
    feedId = await db.feedsDao
        .insertFeed(profileId: profileId, url: 'https://cast.test/feed');
  });
  tearDown(() => db.close());

  Future<void> pumpSettings(WidgetTester tester) async {
    final feed = (await db.feedsDao.feedById(feedId))!;
    await tester.pumpWidget(
        MaterialApp(home: FeedSettingsScreen(db: db, feed: feed)));
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final f = find.byKey(Key(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<Feed> save(WidgetTester tester) async {
    await tapKey(tester, 'feed-settings-save');
    return (await db.feedsDao.feedById(feedId))!;
  }

  testWidgets('zero ChoiceChips on playback settings and only one rule text box',
      (tester) async {
    await pumpSettings(tester);
    expect(find.byType(ChoiceChip), findsNothing);
    final boxes = tester.widgetList<TextField>(find.byType(TextField));
    expect(boxes.map((b) => b.key), [const Key('rule-text')]);
  });

  testWidgets('skip lengths and keep-latest use clean steppers and persist',
      (tester) async {
    await pumpSettings(tester);
    // Skip intro: Off -> 5 -> 10 -> 15
    for (var i = 0; i < 3; i++) {
      await tapKey(tester, 'feed-settings-skip-intro-up');
    }
    // Skip outro: Off -> 5 -> 10 -> 15 -> 30 -> 45
    for (var i = 0; i < 5; i++) {
      await tapKey(tester, 'feed-settings-skip-outro-up');
    }
    // Keep newest: All -> 1 -> 3 -> 5
    for (var i = 0; i < 3; i++) {
      await tapKey(tester, 'feed-settings-keep-latest-audio-up');
    }
    final feed = await save(tester);
    expect(feed.skipIntroSeconds, 15);
    expect(feed.skipOutroSeconds, 45);
    expect(feed.keepLatestAudio, 5);
  });

  testWidgets('stepping back to Off and All clears saved choices to null',
      (tester) async {
    await db.feedsDao.updatePlaybackSettings(feedId,
        skipIntroSeconds: 10, skipOutroSeconds: 15, keepLatestAudio: 1);
    await pumpSettings(tester);
    expect(find.text('10 s'), findsOneWidget);
    // 10 -> 5 -> Off
    await tapKey(tester, 'feed-settings-skip-intro-down');
    await tapKey(tester, 'feed-settings-skip-intro-down');
    // 1 -> All
    await tapKey(tester, 'feed-settings-keep-latest-audio-down');
    final feed = await save(tester);
    expect(feed.skipIntroSeconds, isNull);
    expect(feed.skipOutroSeconds, 15, reason: 'untouched choices survive');
    expect(feed.keepLatestAudio, isNull);
  });

  testWidgets('a previously saved custom value is displayed and preserved',
      (tester) async {
    await db.feedsDao.updatePlaybackSettings(feedId,
        skipIntroSeconds: 22, keepLatestAudio: 7);
    await pumpSettings(tester);
    expect(find.text('22 s'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    final feed = await save(tester);
    expect(feed.skipIntroSeconds, 22);
    expect(feed.keepLatestAudio, 7);
  });

  testWidgets('trim silence uses one calm SegmentedButton: Default, On, Off',
      (tester) async {
    await pumpSettings(tester);
    expect(find.byKey(const Key('feed-settings-dsp')), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('On'), findsOneWidget);
    expect(find.text('Off'), findsWidgets);
  });

  testWidgets('enabling custom speed shows stepper and slider and saves',
      (tester) async {
    await pumpSettings(tester);
    await tapKey(tester, 'feed-settings-speed-override');
    expect(find.byKey(const Key('feed-settings-speed-slider')), findsOneWidget);
    // 1.0 -> 1.5 in 0.1 steps
    for (var i = 0; i < 5; i++) {
      await tapKey(tester, 'feed-settings-speed-up');
    }
    expect(find.text('1.5×'), findsOneWidget);
    final feed = await save(tester);
    expect(feed.speedOverride, 1.5);
  });

  for (final scale in [1.0, 2.0, 3.0]) {
    testWidgets('at 320 dp and ${scale}x text nothing overflows',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpSettings(tester);
      expect(tester.takeException(), isNull);
      await tapKey(tester, 'feed-settings-speed-override');
      await tapKey(tester, 'feed-settings-speed-up');
      await tapKey(tester, 'feed-settings-skip-outro-up');
      expect(tester.takeException(), isNull);
      final feed = await save(tester);
      expect(feed.speedOverride, 1.1);
      expect(feed.skipOutroSeconds, 5);
    });
  }
}
