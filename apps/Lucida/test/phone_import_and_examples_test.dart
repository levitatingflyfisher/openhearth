import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/services/device_photo_importer.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

class _FakeDevicePhotoImporter implements DevicePhotoImporter {
  _FakeDevicePhotoImporter({
    this.pickedPhotos = const [],
  });

  final List<PickedDevicePhoto> pickedPhotos;

  @override
  Future<List<PickedDevicePhoto>> pickPhotosFromPhone() async => pickedPhotos;

  @override
  Future<FolderScanOutput> scanPhoneCameraAndPictures() async {
    return const FolderScanOutput(
      status: FolderScanStatus.empty,
      message: 'No photos found in Camera (DCIM) or Pictures.',
    );
  }

  @override
  Future<FolderScanOutput> scanCustomPath(String rawPath) async {
    return LocalDevicePhotoImporter().scanCustomPath(rawPath);
  }
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  Widget wrapApp({
    required InMemoryLucidaStorage storage,
    required DevicePhotoImporter importer,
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
        devicePhotoImporterProvider.overrideWithValue(importer),
      ],
      child: const LucidaApp(),
    );
  }

  group('Dual-mode originals & non-destructive revision manifest', () {
    test(
      'managedVersioned organizes into YYYY/MM/ with SHA-256 dedup and preserves untouched original across edits, tags, and reversions',
      () async {
        final storage = InMemoryLucidaStorage();
        final service = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );

        expect(service.storageMode, LibraryStorageMode.indexInPlace);
        await service.setStorageMode(LibraryStorageMode.managedVersioned);
        expect(service.storageMode, LibraryStorageMode.managedVersioned);

        final originalBytes = Uint8List.fromList(
          utf8.encode('RAW_CAMERA_JPEG_BYTES_2026_06_15'),
        );
        final expectedHash = LucidaLibraryService.computeSha256(originalBytes);

        final ingest1 = await service.ingestInPlace(
          sourcePath: '/storage/emulated/0/DCIM/Camera/IMG_20260615_001.jpg',
          fileBytes: originalBytes,
          capturedAt: DateTime.utc(2026, 6, 15, 9, 30),
          title: 'Porch Coffee',
          tags: const ['family/morning'],
          rating: 3,
        );

        final original = ingest1.asset;
        expect(original.storageMode, LibraryStorageMode.managedVersioned);
        expect(original.sourcePath, contains('/vault/originals/2026/06/'));
        expect(original.sourcePath, contains(expectedHash.substring(0, 8)));
        expect(storage.virtualFiles[original.sourcePath], originalBytes);

        final rev1Manifest = original.revisionManifest;
        expect(rev1Manifest, isNotNull);
        expect(rev1Manifest!.originalSha256Hex, expectedHash);
        expect(
          rev1Manifest.originalSourcePath,
          '/storage/emulated/0/DCIM/Camera/IMG_20260615_001.jpg',
        );
        expect(rev1Manifest.managedVaultPath, original.sourcePath);
        expect(rev1Manifest.revisions.length, 1);
        expect(rev1Manifest.originalRevision!.revisionNumber, 1);
        expect(rev1Manifest.originalRevision!.tags, ['family/morning']);
        expect(rev1Manifest.originalRevision!.rating, 3);
        expect(rev1Manifest.originalRevision!.editRecipe.isDefault, isTrue);

        // Ingesting identical bytes from another path reuses the same managed file.
        final ingestDup = await service.ingestInPlace(
          sourcePath: '/storage/emulated/0/Pictures/Copy_IMG_001.jpg',
          fileBytes: originalBytes,
          capturedAt: DateTime.utc(2026, 6, 15, 9, 30),
          skipIfDuplicate: false,
        );
        expect(ingestDup.isExactDuplicate, isTrue);
        expect(ingestDup.asset.sourcePath, original.sourcePath);
        expect(storage.virtualFiles.length, 1);

        // Apply metadata & tag edit -> revision 2
        final afterTags = await service.updateAsset(
          original.copyWith(
            title: 'Summer Porch Coffee',
            tags: const ['family/morning', 'home/porch'],
            rating: 5,
            cullFlag: CullFlag.pick,
          ),
        );
        expect(afterTags.revisionManifest!.revisions.length, 2);
        expect(afterTags.revisionManifest!.originalSha256Hex, expectedHash);
        expect(afterTags.revisionManifest!.originalRevision!.title, 'Porch Coffee');
        expect(afterTags.revisionManifest!.originalRevision!.rating, 3);

        // Apply non-destructive rotation, crop & film LUT -> revision 3
        final afterEdit = await service.updateAsset(
          afterTags.copyWith(
            editRecipe: const PhotoEditRecipe(
              filmPreset: FilmPreset.warmHearth,
              cropAspect: CropAspect.portrait4x5,
              quarterTurns: 1,
              exposure: 0.25,
              quickCaption: 'Morning light',
            ),
          ),
        );
        expect(afterEdit.revisionManifest!.revisions.length, 3);
        expect(afterEdit.editRecipe.filmPreset, FilmPreset.warmHearth);
        expect(afterEdit.editRecipe.quarterTurns, 1);
        expect(afterEdit.revisionManifest!.originalRevision!.editRecipe.isDefault, isTrue);

        // Reload fresh service from persisted JSON and verify revision history persists.
        final reloaded = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        await reloaded.load();
        expect(reloaded.storageMode, LibraryStorageMode.managedVersioned);
        final loadedAsset = reloaded.getAsset(original.id)!;
        expect(loadedAsset.revisionManifest!.revisions.length, 3);
        expect(loadedAsset.revisionManifest!.originalSha256Hex, expectedHash);

        // Revert to revision 1 (untouched original) -> restores fields & appends rev 4.
        final reverted = await reloaded.revertAssetToRevision(original.id, 1);
        expect(reverted.title, 'Porch Coffee');
        expect(reverted.tags, ['family/morning']);
        expect(reverted.rating, 3);
        expect(reverted.cullFlag, CullFlag.unflagged);
        expect(reverted.editRecipe.isDefault, isTrue);
        expect(reverted.revisionManifest!.revisions.length, 4);
        expect(reverted.revisionManifest!.revisions.last.summary, 'Reverted to revision 1');
        expect(reverted.revisionManifest!.originalSha256Hex, expectedHash);
        expect(reverted.revisionManifest!.originalRevision!.revisionNumber, 1);
        // Untouched original bytes in vault remain byte-for-byte identical.
        expect(storage.virtualFiles[reverted.sourcePath], originalBytes);
      },
    );

    test(
      'legacy sample photos without isSample flag are detected and removed without touching real user photos',
      () async {
        final storage = InMemoryLucidaStorage();
        // Simulate catalog.json saved before isSample field existed.
        final legacyCatalog = {
          'schemaVersion': 1,
          'appId': 'lucida',
          'indexedFolders': [
            '/nas/photos/2026/lake_tahoe',
            '/storage/emulated/0/DCIM/Camera',
          ],
          'assets': [
            {
              'id': 'legacy-sample-1',
              'sourcePath': '/nas/photos/2026/lake_tahoe/DSC_4011.jpg',
              'folderName': 'lake_tahoe',
              'fileName': 'DSC_4011.jpg',
              'byteSize': 64,
              'sha256Hex': 'abc123',
              'capturedAt': '2026-06-13T07:00:00.000Z',
              'title': 'Dock Jump Burst 1',
            },
            {
              'id': 'real-user-photo-1',
              'sourcePath': '/storage/emulated/0/DCIM/Camera/PXL_20260615.jpg',
              'folderName': 'Camera',
              'fileName': 'PXL_20260615.jpg',
              'byteSize': 2048,
              'sha256Hex': 'def456',
              'capturedAt': '2026-06-15T08:00:00.000Z',
              'title': 'Backyard Oak',
            },
          ],
        };
        await storage.writeCatalogJson(jsonEncode(legacyCatalog));

        final service = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        await service.load();

        expect(service.hasSamplePhotos, isTrue);
        expect(service.samplePhotoCount, 1);
        expect(service.activeAssets.length, 2);

        final removed = await service.removeSamplePhotos();
        expect(removed, 1);
        expect(service.hasSamplePhotos, isFalse);
        expect(service.activeAssets.length, 1);
        expect(service.activeAssets.first.id, 'real-user-photo-1');
        expect(service.indexedFolders, ['/storage/emulated/0/DCIM/Camera']);
      },
    );
  });

  group('LocalDevicePhotoImporter real filesystem checks', () {
    test('returns clear notFound message for nonexistent custom path', () async {
      final importer = LocalDevicePhotoImporter();
      final result = await importer.scanCustomPath('/nas/nonexistent/folder_404');
      expect(result.status, FolderScanStatus.notFound);
      expect(result.photos, isEmpty);
      expect(result.message, contains('Folder or file not found'));
    });

    test('scans real directory with photos and handles permission denied cleanly', () async {
      final tmpDir = Directory.systemTemp.createTempSync('lucida_scan_test_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final imgFile = File('${tmpDir.path}/IMG_001.jpg')
        ..writeAsBytesSync(utf8.encode('FAKE_JPEG_DATA_FOR_SCAN_TEST'));
      final ignoredTxt = File('${tmpDir.path}/notes.txt')
        ..writeAsStringSync('not a photo');
      expect(imgFile.existsSync(), isTrue);
      expect(ignoredTxt.existsSync(), isTrue);

      final grantedImporter = LocalDevicePhotoImporter(
        defaultScanRoots: [tmpDir.path],
        permissionRequester: () async => MediaPermissionStatus.granted,
      );
      final okScan = await grantedImporter.scanPhoneCameraAndPictures();
      expect(okScan.status, FolderScanStatus.ok);
      expect(okScan.photos.length, 1);
      expect(okScan.photos.first.fileName, 'IMG_001.jpg');

      final deniedImporter = LocalDevicePhotoImporter(
        defaultScanRoots: [tmpDir.path],
        permissionRequester: () async => MediaPermissionStatus.denied,
      );
      final deniedScan = await deniedImporter.scanPhoneCameraAndPictures();
      expect(deniedScan.status, FolderScanStatus.permissionDenied);
      expect(deniedScan.photos, isEmpty);
      expect(deniedScan.message, contains('Pick Photos from Phone'));
    });
  });

  group('Phone-first UX widget flows', () {
    testWidgets(
      'Empty state leads with phone-first actions; Try with example photos shows 1-tap Remove examples banner and preserves user photos',
      (tester) async {
        final storage = InMemoryLucidaStorage();
        final importer = _FakeDevicePhotoImporter(
          pickedPhotos: [
            PickedDevicePhoto(
              sourcePath: '/storage/emulated/0/DCIM/Camera/IMG_FAMILY_01.jpg',
              fileName: 'IMG_FAMILY_01.jpg',
              fileBytes: Uint8List.fromList(utf8.encode('REAL_USER_PHOTO_BYTES')),
              capturedAt: DateTime.utc(2026, 6, 15, 9, 0),
            ),
          ],
        );

        await tester.pumpWidget(wrapApp(storage: storage, importer: importer));
        await tester.pumpAndSettle();

        // Empty state leads with Pick photos + Scan device
        expect(find.byKey(const Key('empty_pick_photos_button')), findsOneWidget);
        expect(find.text('Pick photos'), findsOneWidget);
        expect(find.byKey(const Key('empty_scan_camera_button')), findsOneWidget);
        expect(find.text('Scan device'), findsOneWidget);
        expect(find.text('Keep in place'), findsOneWidget);
        expect(find.byKey(const Key('empty_load_sample_button')), findsOneWidget);
        expect(find.text('Try examples'), findsOneWidget);

        // Tap Try examples -> banner immediately appears!
        await tester.tap(find.byKey(const Key('empty_load_sample_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('example_photos_banner')), findsOneWidget);
        expect(find.textContaining('Showing example photos'), findsOneWidget);
        expect(find.byKey(const Key('remove_examples_banner_button')), findsOneWidget);
        expect(find.text('Remove examples'), findsOneWidget);

        // Import a real user photo via Add -> Pick Photos from Phone
        await tester.tap(find.byKey(const Key('import_photo_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('import_pick_photos_button')));
        await tester.pumpAndSettle();

        // Now tap Remove examples in 1 tap -> removes 100% of examples, keeps user photo!
        await tester.tap(find.byKey(const Key('remove_examples_banner_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('example_photos_banner')), findsNothing);
        expect(find.textContaining('Removed 7 example photos.'), findsOneWidget);
        // Library is NOT empty because the real user photo survived!
        expect(find.byKey(const Key('empty_pick_photos_button')), findsNothing);
        expect(find.byKey(const Key('library_scroll_view')), findsOneWidget);

        // Verify via Search tab that ONLY the real user photo remains
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('dam_search_field')),
          'IMG_FAMILY_01',
        );
        await tester.pumpAndSettle();
        expect(find.text('IMG_FAMILY_01.jpg'), findsOneWidget);
      },
    );

    testWidgets(
      'Remove examples returns straight to empty state when only examples were loaded',
      (tester) async {
        final storage = InMemoryLucidaStorage();
        final importer = _FakeDevicePhotoImporter();

        await tester.pumpWidget(wrapApp(storage: storage, importer: importer));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('empty_load_sample_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('example_photos_banner')), findsOneWidget);

        await tester.tap(find.byKey(const Key('remove_examples_banner_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('example_photos_banner')), findsNothing);
        expect(find.byKey(const Key('empty_pick_photos_button')), findsOneWidget);
      },
    );

    testWidgets(
      'Add Photos sheet has ZERO pre-filled /nas/ path, supports 1-tap mode switcher, and shows human error on invalid custom path',
      (tester) async {
        final storage = InMemoryLucidaStorage();
        final importer = _FakeDevicePhotoImporter();

        await tester.pumpWidget(wrapApp(storage: storage, importer: importer));
        await tester.pumpAndSettle();

        // Open Add Photos sheet from top bar
        await tester.tap(find.byKey(const Key('import_photo_button')));
        await tester.pumpAndSettle();

        // Primary phone-first buttons present
        expect(find.byKey(const Key('import_pick_photos_button')), findsOneWidget);
        expect(find.byKey(const Key('import_scan_camera_button')), findsOneWidget);
        expect(find.text('Scan device'), findsWidgets);

        // ZERO hardcoded /nas/ path shown anywhere in default import UI!
        expect(find.textContaining('/nas/'), findsNothing);

        // Mode switcher updates selection immediately
        expect(find.text('Keep in place'), findsWidgets);
        await tester.tap(find.byKey(const Key('import_mode_managed_versioned')));
        await tester.pumpAndSettle();
        expect(find.text('Organize copies'), findsWidgets);
        final modeSegment = tester.widget<SegmentedButton<LibraryStorageMode>>(
          find.byKey(const Key('import_mode_card')),
        );
        expect(modeSegment.selected, {LibraryStorageMode.managedVersioned});

        // Advanced custom path tile starts collapsed (field not visible yet)
        expect(find.byKey(const Key('custom_path_field')), findsNothing);
        final sheetScroll = find.byKey(const Key('add_photos_sheet_scroll'));
        await tester.dragUntilVisible(
          find.byKey(const Key('advanced_custom_path_tile')),
          sheetScroll,
          const Offset(0, -150),
        );
        await tester.tap(find.byKey(const Key('advanced_custom_path_tile')));
        await tester.pumpAndSettle();

        // Field starts empty (zero pre-filled /nas/)
        final fieldWidget = tester.widget<TextField>(
          find.byKey(const Key('custom_path_field')),
        );
        expect(fieldWidget.controller?.text ?? '', isEmpty);

        // Entering an invalid path shows clear human error instead of failing silently
        await tester.enterText(
          find.byKey(const Key('custom_path_field')),
          '/nas/nonexistent/path',
        );
        await tester.dragUntilVisible(
          find.byKey(const Key('custom_path_scan_button')),
          sheetScroll,
          const Offset(0, -120),
        );
        await tester.tap(find.byKey(const Key('custom_path_scan_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('custom_path_error')), findsOneWidget);
        expect(find.textContaining('Folder or file not found'), findsOneWidget);
      },
    );

    testWidgets(
      'Settings exposes mode switcher & Remove example photos; PhotoDetailScreen exposes 1-tap top-bar Delete',
      (tester) async {
        final storage = InMemoryLucidaStorage();
        final svc = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        await svc.seedSampleHouseholdLibrary();
        final sampleId = svc.activeAssets
            .firstWhere((a) => a.burstGroupId == null)
            .id;
        final importer = _FakeDevicePhotoImporter();

        await tester.pumpWidget(wrapApp(storage: storage, importer: importer));
        await tester.pumpAndSettle();

        // Open photo viewer and verify unmistakable top-bar Delete button
        await tester.dragUntilVisible(
          find.byKey(Key('photo_tile_$sampleId')),
          find.byKey(const Key('library_scroll_view')),
          const Offset(0, -150),
        );
        await tester.ensureVisible(find.byKey(Key('photo_tile_$sampleId')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('photo_tile_$sampleId')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('detail_bar_delete_button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('detail_bar_delete_button')));
        await tester.pumpAndSettle();

        // Back on Library with OhUndoBar offering Undo
        expect(find.text('Undo'), findsOneWidget);

        // Open Settings from Photos top bar -> verify mode switcher & Remove examples
        await tester.tap(find.byKey(const Key('open_settings_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('settings_remove_examples_button')), findsOneWidget);
        expect(find.byKey(const Key('settings_storage_mode_card')), findsOneWidget);
        expect(find.text('Keep in place'), findsOneWidget);

        await tester.tap(find.byKey(const Key('settings_mode_managed_versioned')));
        await tester.pumpAndSettle();
        final settingsSeg = tester.widget<SegmentedButton<LibraryStorageMode>>(
          find.byKey(const Key('settings_storage_mode_card')),
        );
        expect(settingsSeg.selected, {LibraryStorageMode.managedVersioned});

        await tester.tap(find.byKey(const Key('settings_remove_examples_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_remove_examples_button')), findsNothing);
      },
    );
  });
}
