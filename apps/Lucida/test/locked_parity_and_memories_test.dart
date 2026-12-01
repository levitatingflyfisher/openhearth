import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/models/memory_reel.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/screens/locked_folder_screen.dart';
import 'package:lucida/screens/memories_screen.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/locked_folder_service.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:lucida/widgets/local_video_player.dart';
import 'package:lucida/widgets/memory_reel_player.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// Minimal valid 1x1 PNG so `Image.memory` decodes real image bytes cleanly.
final Uint8List _kTinyPng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  Future<({
    InMemoryLucidaStorage storage,
    String lockedId1,
    String lockedId2,
  })> buildVaultWithLockedPhotos() async {
    final storage = InMemoryLucidaStorage();
    final lib = LucidaLibraryService(
      storage: storage,
      libraryClock: fixedClock,
    );
    await lib.seedSampleHouseholdLibrary();

    final lockedSvc = LockedFolderService(
      storage: storage,
      lockedClock: fixedClock,
    );
    await lockedSvc.setupPassphrase('4321');

    storage.putVirtualFile('/storage/emulated/0/DCIM/secret_1.png', _kTinyPng);
    final p1 = (await lib.ingestInPlace(
      sourcePath: '/storage/emulated/0/DCIM/secret_1.png',
      fileBytes: _kTinyPng,
      title: 'Private Cabin Sunrise',
      tags: const ['private/trip'],
      capturedAt: DateTime.utc(2026, 6, 10, 8, 0),
    ))
        .asset;
    await lockedSvc.lockAsset(p1, removeOpenBytes: true);
    await lib.removeAssetForLockedFolder(p1.id);

    final bytes2 = Uint8List.fromList([..._kTinyPng]);
    storage.putVirtualFile('/storage/emulated/0/DCIM/secret_2.png', bytes2);
    final p2 = (await lib.ingestInPlace(
      sourcePath: '/storage/emulated/0/DCIM/secret_2.png',
      fileBytes: bytes2,
      title: 'Private Harbor Walk',
      tags: const ['private/coast'],
      isFavorite: true,
      capturedAt: DateTime.utc(2026, 6, 12, 18, 0),
    ))
        .asset;
    await lockedSvc.lockAsset(p2, removeOpenBytes: true);
    await lib.removeAssetForLockedFolder(p2.id);

    lockedSvc.lock();
    return (storage: storage, lockedId1: p1.id, lockedId2: p2.id);
  }

  Widget wrapScope({
    required InMemoryLucidaStorage storage,
    required Widget child,
  }) {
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
      child: MaterialApp(
        theme: OhTheme.light(),
        darkTheme: OhTheme.hearthDark(),
        home: child,
      ),
    );
  }

  testWidgets(
    'Unlocking Locked Folder displays real decrypted photo, opens full-screen viewer with edit/revert/delete-undo and ZERO Share button',
    (tester) async {
      final setup = await buildVaultWithLockedPhotos();

      // Confirm open source files were shredded when sealed.
      expect(
        await setup.storage.readSourceFileBytes(
          '/storage/emulated/0/DCIM/secret_1.png',
        ),
        isNull,
      );

      await tester.pumpWidget(
        wrapScope(storage: setup.storage, child: const LockedFolderScreen()),
      );
      await tester.pumpAndSettle();

      // Unlock with PIN
      await tester.enterText(
        find.byKey(const Key('locked_unlock_pin_field')),
        '4321',
      );
      await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
      await tester.pumpAndSettle();

      // Real decrypted visual-first grid rendered (Image used inside PhotoCanvasView)
      expect(find.byKey(const Key('locked_photos_grid')), findsOneWidget);
      expect(find.byType(Image), findsWidgets);
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId1}')), findsOneWidget);
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId2}')), findsOneWidget);

      // Parallel search & favorite filter strictly inside Locked Folder
      await tester.tap(find.byKey(const Key('locked_filter_favorites')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId2}')), findsOneWidget);
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId1}')), findsNothing);
      await tester.tap(find.byKey(const Key('locked_filter_favorites')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('locked_search_field')),
        'Cabin',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId1}')), findsOneWidget);
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId2}')), findsNothing);

      // Tap locked photo to open full-screen LockedPhotoDetailScreen
      await tester.tap(find.byKey(Key('locked_photo_tap_${setup.lockedId1}')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('locked_photo_detail_screen')), findsOneWidget);
      expect(
        find.byKey(const Key('locked_photo_interactive_viewer')),
        findsOneWidget,
      );
      expect(find.byType(Image), findsWidgets);

      // STRICT PRIVACY BOUNDARY: ZERO Share button anywhere in locked detail!
      expect(find.text('Share'), findsNothing);
      expect(find.byIcon(Icons.ios_share_outlined), findsNothing);
      expect(find.byIcon(Icons.share), findsNothing);
      expect(find.byKey(const Key('detail_share_bar_button')), findsNothing);
      expect(find.byKey(const Key('privacy_share_button')), findsNothing);

      // Edit parity: Favorite on floating bar + open Info sheet for tags, revision history & Revert
      await tester.tap(find.byKey(const Key('locked_detail_favorite_chip')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('locked_lightbox_info_button')));
      await tester.pumpAndSettle();

      final detailList = find.byKey(const Key('locked_photo_detail_list'));
      await tester.dragUntilVisible(
        find.byKey(const Key('locked_tag_field')),
        detailList,
        const Offset(0, -180),
      );
      await tester.ensureVisible(find.byKey(const Key('locked_tag_field')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('locked_tag_field')),
        'private/keep',
      );
      await tester.tap(find.byKey(const Key('locked_add_tag_button')));
      await tester.pumpAndSettle();
      expect(find.text('private/keep'), findsOneWidget);

      await tester.dragUntilVisible(
        find.byKey(const Key('locked_detail_revert_button')),
        detailList,
        const Offset(0, -180),
      );
      await tester.ensureVisible(
        find.byKey(const Key('locked_detail_revert_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('locked_detail_revert_button')));
      await tester.pumpAndSettle();
      expect(find.text('private/keep'), findsNothing);

      // Close sheet and delete locked photo -> pops back with OhUndoBar offering Undo!
      Navigator.of(tester.element(detailList)).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('locked_detail_delete_button')));
      await tester.pumpAndSettle();

      expect(find.text('Undo'), findsOneWidget);
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId1}')), findsNothing);

      // Tap Undo -> restores locked photo right back inside Locked Folder!
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('locked_photo_tap_${setup.lockedId1}')), findsOneWidget);
    },
  );

  testWidgets(
    'Locked Memories creates and plays animated short reel with ZERO Share button and ZERO leak to main Memories or catalog when locked',
    (tester) async {
      final setup = await buildVaultWithLockedPhotos();

      await tester.pumpWidget(
        ProviderScope(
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
            lucidaStorageProvider.overrideWithValue(setup.storage),
            lucidaClockProvider.overrideWithValue(fixedClock),
          ],
          child: const LucidaApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Open Settings -> discreet Private Vault entry
      await tester.tap(find.byKey(const Key('open_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
      await tester.pumpAndSettle();

      // Unlock
      await tester.enterText(
        find.byKey(const Key('locked_unlock_pin_field')),
        '4321',
      );
      await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
      await tester.pumpAndSettle();

      // Create a custom Locked Reel via New Reel
      await tester.tap(find.byKey(const Key('locked_new_reel_button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('new_reel_title_field')),
        'Secret Weekend',
      );
      await tester.tap(find.byKey(const Key('confirm_new_reel_button')));
      await tester.pumpAndSettle();

      // Locked Memories tab is active and shows both custom & auto reels!
      expect(find.text('Secret Weekend'), findsOneWidget);
      expect(find.text('Private Highlights'), findsOneWidget);

      // Tap custom reel -> plays animated Ken Burns MemoryReelPlayerScreen!
      await tester.tap(find.text('Secret Weekend'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byKey(const Key('locked_reel_player_screen')), findsOneWidget);
      expect(find.byKey(const Key('reel_play_pause_button')), findsOneWidget);
      expect(find.byKey(const Key('reel_progress_slider')), findsOneWidget);
      expect(find.byKey(const Key('reel_next_button')), findsOneWidget);
      expect(find.byKey(const Key('reel_prev_button')), findsOneWidget);

      // STRICT PRIVACY BOUNDARY: ZERO Share button in locked reel player!
      expect(find.text('Share'), findsNothing);
      expect(find.byIcon(Icons.ios_share_outlined), findsNothing);
      expect(find.byIcon(Icons.share), findsNothing);

      // Advance slide and close reel
      await tester.tap(find.byKey(const Key('reel_next_button')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('reel_close_button')));
      await tester.pumpAndSettle();

      // Lock folder and return to main app -> ZERO leak anywhere!
      await tester.tap(find.byKey(const Key('locked_lock_now_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('locked_unlock_pin_field')), findsOneWidget);
      expect(find.text('Secret Weekend'), findsNothing);

      // Pop back out of Private Vault and Settings to main shell
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Check Main Memories tab -> zero locked photos & zero locked reels!
      await tester.tap(find.text('Memories'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('open_memories_list_view')), findsOneWidget);
      expect(find.text('Secret Weekend'), findsNothing);
      expect(find.text('Private Highlights'), findsNothing);
      expect(find.text('Private Cabin Sunrise'), findsNothing);

      // Main Memories reel plays cleanly!
      await tester.dragUntilVisible(
        find.text('Recent Highlights'),
        find.byKey(const Key('open_memories_list_view')),
        const Offset(0, -180),
      );
      await tester.ensureVisible(find.text('Recent Highlights'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recent Highlights'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('open_reel_player_screen')), findsOneWidget);
      await tester.tap(find.byKey(const Key('reel_close_button')));
      await tester.pumpAndSettle();

      // Verify raw open catalog.json contains ZERO locked reel or photo titles!
      final rawCatalog = (await setup.storage.readCatalogJson()) ?? '';
      expect(rawCatalog, isNot(contains('Secret Weekend')));
      expect(rawCatalog, isNot(contains('Private Cabin Sunrise')));
      expect(rawCatalog, isNot(contains('Private Harbor Walk')));

      // Verify raw locked/index.lclock on disk is encrypted (no plaintext reel title!)
      final rawLockedIndex =
          await setup.storage.readLockedBlob(LockedFolderService.indexBlobKey);
      expect(rawLockedIndex, isNotNull);
      expect(
        utf8.decode(rawLockedIndex!, allowMalformed: true),
        isNot(contains('Secret Weekend')),
      );
    },
  );

  testWidgets(
    'Every auto-generated memory (throwbacks, open reels, locked reels) can be deleted, persists across reload, and can be restored',
    (tester) async {
      final setup = await buildVaultWithLockedPhotos();

      await tester.pumpWidget(
        wrapScope(storage: setup.storage, child: const MemoriesScreen()),
      );
      await tester.pumpAndSettle();

      // Auto-generated throwback + auto-generated reels all show delete icons!
      expect(find.byIcon(Icons.delete_outline), findsWidgets);

      // Delete every memory card (ListView is lazy, so loop until empty).
      var deletedCount = 0;
      while (find.byIcon(Icons.delete_outline).evaluate().isNotEmpty &&
          deletedCount < 20) {
        await tester.tap(find.byIcon(Icons.delete_outline).first);
        await tester.pumpAndSettle();
        deletedCount++;
      }
      expect(deletedCount, greaterThanOrEqualTo(3));
      expect(find.text('No memories yet'), findsOneWidget);
      expect(
        find.byKey(const Key('restore_dismissed_open_reels_button')),
        findsOneWidget,
      );

      // Verify dismissal persisted across a fresh LucidaLibraryService reload.
      final reloadedLib = LucidaLibraryService(
        storage: setup.storage,
        libraryClock: fixedClock,
      );
      await reloadedLib.load();
      expect(reloadedLib.openReels, isEmpty);
      expect(reloadedLib.dismissedOpenReelIds.length, deletedCount);

      // Restore dismissed memories brings them back cleanly.
      await tester.tap(
        find.byKey(const Key('restore_dismissed_open_reels_button')),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.delete_outline), findsWidgets);
      expect(find.text('No memories yet'), findsNothing);

      // Verify auto-generated locked reels can also be deleted and persist!
      final lockedSvc = LockedFolderService(
        storage: setup.storage,
        lockedClock: fixedClock,
      );
      expect(await lockedSvc.unlock('4321'), isTrue);
      expect(lockedSvc.lockedReels, isNotEmpty);
      final autoLockedId = lockedSvc.lockedReels.first.id;
      await lockedSvc.deleteLockedReel(autoLockedId);
      expect(
        lockedSvc.lockedReels.any((r) => r.id == autoLockedId),
        isFalse,
      );
      lockedSvc.lock();

      final reloadedLocked = LockedFolderService(
        storage: setup.storage,
        lockedClock: fixedClock,
      );
      expect(await reloadedLocked.unlock('4321'), isTrue);
      expect(
        reloadedLocked.lockedReels.any((r) => r.id == autoLockedId),
        isFalse,
      );
      await reloadedLocked.restoreDismissedLockedReels();
      expect(
        reloadedLocked.lockedReels.any((r) => r.id == autoLockedId),
        isTrue,
      );
    },
  );

  testWidgets(
    'MemoryReelPlayerScreen plays video slides via LocalVideoPlayerWidget with mute toggle and switches cleanly to still photos',
    (tester) async {
      final videoAsset = PhotoAsset(
        id: 'vid_1',
        sourcePath: '/storage/emulated/0/DCIM/clip.mp4',
        folderName: 'DCIM',
        fileName: 'clip.mp4',
        byteSize: 4096,
        sha256Hex: 'abc123',
        capturedAt: DateTime.utc(2026, 6, 14, 12, 0),
        importedAt: DateTime.utc(2026, 6, 14, 12, 0),
        dayKey: '2026-06-14',
        title: 'Backyard Swing Clip',
        mediaType: MediaType.video,
        durationMs: 7000,
      );
      final photoAsset = PhotoAsset(
        id: 'img_1',
        sourcePath: '/storage/emulated/0/DCIM/still.jpg',
        folderName: 'DCIM',
        fileName: 'still.jpg',
        byteSize: 2048,
        sha256Hex: 'def456',
        capturedAt: DateTime.utc(2026, 6, 14, 12, 5),
        importedAt: DateTime.utc(2026, 6, 14, 12, 5),
        dayKey: '2026-06-14',
        title: 'Porch Sunset',
        mediaType: MediaType.photo,
      );
      final reel = MemoryReel(
        id: 'mixed_reel_1',
        title: 'Mixed Reel',
        subtitle: '2 items',
        assetIds: const ['vid_1', 'img_1'],
        createdAt: DateTime.utc(2026, 6, 15, 10, 0),
        isLocked: false,
        isAutoGenerated: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: OhTheme.light(),
          home: MemoryReelPlayerScreen(
            reel: reel,
            assets: [videoAsset, photoAsset],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // First slide is video -> renders LocalVideoPlayerWidget + mute toggle!
      expect(find.byType(LocalVideoPlayerWidget), findsOneWidget);
      expect(find.byKey(const Key('reel_mute_button')), findsOneWidget);
      expect(find.byIcon(Icons.volume_up), findsOneWidget);

      await tester.tap(find.byKey(const Key('reel_mute_button')));
      await tester.pump();
      expect(find.byIcon(Icons.volume_off), findsOneWidget);

      // Advance to second slide (still photo) -> LocalVideoPlayerWidget unmounts!
      await tester.tap(find.byKey(const Key('reel_next_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(LocalVideoPlayerWidget), findsNothing);
      expect(find.byKey(const Key('reel_mute_button')), findsNothing);
    },
  );
}
