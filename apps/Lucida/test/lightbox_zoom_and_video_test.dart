import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  Widget wrapApp(InMemoryLucidaStorage storage) {
    return ProviderScope(
      overrides: [
        sanctuaryAppDomainProvider.overrideWithValue(
          LucidaLibraryService.appDomain,
        ),
        sanctuaryBackupConfigProvider.overrideWithValue(lucidaBackupConfig),
        backupSerializerProvider.overrideWith(
          (ref) => ref.watch(lucidaBackupSerializerProvider),
        ),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
        lucidaStorageProvider.overrideWithValue(storage),
        lucidaClockProvider.overrideWithValue(fixedClock),
      ],
      child: const LucidaApp(),
    );
  }

  testWidgets(
    'Grid tap opens edge-to-edge full-screen lightbox with PageView swipe, double-tap 2.5x zoom, InteractiveViewer maxScale >= 4.0, and single-tap chrome toggle',
    (tester) async {
      final storage = InMemoryLucidaStorage();
      final svc = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final p1 = (await svc.ingestInPlace(
        sourcePath: '/storage/emulated/0/DCIM/Camera/IMG_01.jpg',
        fileBytes: Uint8List.fromList(utf8.encode('PHOTO_ONE_BYTES')),
        title: 'First Light',
        capturedAt: DateTime.utc(2026, 6, 15, 9, 0),
      ))
          .asset;
      await svc.ingestInPlace(
        sourcePath: '/storage/emulated/0/DCIM/Camera/IMG_02.jpg',
        fileBytes: Uint8List.fromList(utf8.encode('PHOTO_TWO_BYTES')),
        title: 'Second Frame',
        capturedAt: DateTime.utc(2026, 6, 14, 9, 0),
      );

      await tester.pumpWidget(wrapApp(storage));
      await tester.pumpAndSettle();

      // Tap first grid tile -> opens full-screen edge-to-edge lightbox
      await tester.tap(find.byKey(Key('photo_tile_${p1.id}')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('photo_lightbox_screen')), findsOneWidget);
      expect(find.byKey(const Key('photo_lightbox_pager')), findsOneWidget);
      expect(find.byKey(const Key('lightbox_top_bar')), findsOneWidget);
      expect(find.byKey(const Key('lightbox_bottom_bar')), findsOneWidget);
      expect(find.text('First Light'), findsWidgets);

      // InteractiveViewer has maxScale >= 4.0 (5.0x configured)
      final viewer = tester.widget<InteractiveViewer>(
        find.byKey(const Key('photo_detail_interactive_viewer')),
      );
      expect(viewer.maxScale, greaterThanOrEqualTo(4.0));

      // Double-tap toggles 2.5x zoom (disabling PageView swipe while zoomed)
      final gestureFinder = find.byKey(Key('zoom_gesture_${p1.id}'));
      final center = tester.getCenter(gestureFinder);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      final zoomedScale =
          viewer.transformationController!.value.getMaxScaleOnAxis();
      expect(zoomedScale, greaterThan(2.0));

      final zoomedPager = tester.widget<PageView>(
        find.byKey(const Key('photo_lightbox_pager')),
      );
      expect(zoomedPager.physics, isA<NeverScrollableScrollPhysics>());

      // Double-tap again zooms back to 1.0x and restores swipe physics
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      expect(
        viewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.05),
      );

      // Single-tap hides chrome completely, second tap restores it
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('lightbox_top_bar')), findsNothing);
      expect(find.byKey(const Key('lightbox_bottom_bar')), findsNothing);

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('lightbox_top_bar')), findsOneWidget);
      expect(find.byKey(const Key('lightbox_bottom_bar')), findsOneWidget);

      // Swipe left in PageView advances to Second Frame!
      await tester.drag(
        find.byKey(const Key('photo_lightbox_pager')),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('Second Frame'), findsWidgets);
    },
  );

  testWidgets(
    'Video asset shows duration badge in grid and opens muted auto-play video player with unmute & play/pause controls',
    (tester) async {
      final storage = InMemoryLucidaStorage();
      final svc = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final vid = (await svc.ingestInPlace(
        sourcePath: '/storage/emulated/0/DCIM/Camera/VID_20260615.mp4',
        fileBytes: Uint8List.fromList(utf8.encode('FAKE_MP4_CONTAINER_DATA')),
        title: 'Porch Rain Clip',
        mediaType: MediaType.video,
        durationMs: 12000,
        capturedAt: DateTime.utc(2026, 6, 15, 9, 0),
      ))
          .asset;
      expect(vid.isVideo, isTrue);
      expect(vid.formattedDuration, '0:12');

      await tester.pumpWidget(wrapApp(storage));
      await tester.pumpAndSettle();

      // Grid tile renders video badge with formatted duration
      expect(find.byKey(Key('video_badge_${vid.id}')), findsOneWidget);
      expect(find.text('0:12'), findsOneWidget);

      // Tapping video tile opens full-screen muted auto-play video player
      await tester.tap(find.byKey(Key('photo_tile_${vid.id}')));
      await tester.pumpAndSettle();

      expect(find.byKey(Key('video_player_${vid.id}')), findsOneWidget);
      expect(find.text('Auto-play (muted)'), findsOneWidget);
      expect(find.byKey(const Key('video_mute_toggle_button')), findsOneWidget);
      expect(find.byKey(const Key('video_play_pause_button')), findsOneWidget);
      expect(find.byKey(const Key('video_progress_slider')), findsOneWidget);

      // Tap mute button -> unmutes cleanly!
      await tester.tap(find.byKey(const Key('video_mute_toggle_button')));
      await tester.pumpAndSettle();
      expect(find.text('Playing'), findsOneWidget);

      // Tap pause button -> pauses cleanly!
      await tester.tap(find.byKey(const Key('video_play_pause_button')));
      await tester.pumpAndSettle();
      expect(find.text('Paused'), findsOneWidget);
    },
  );
}
