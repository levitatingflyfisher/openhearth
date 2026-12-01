import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/screens/locked_folder_screen.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/locked_folder_service.dart';
import 'package:lucida/services/video_thumbnail_cache.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// Minimal valid 1x1 PNG decodable by Flutter's Image widget.
Uint8List _makePng(int seed) {
  const header = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
  ];
  final out = Uint8List(header.length + 64);
  out.setRange(0, header.length, header);
  for (var i = header.length; i < out.length; i++) {
    out[i] = (seed + i) & 0xFF;
  }
  return out;
}

PhotoAsset _asset(int i, DateTime now) {
  final t = now.subtract(Duration(minutes: i));
  return PhotoAsset(
    id: 'fast_asset_$i',
    sourcePath: '/storage/emulated/0/DCIM/Camera/IMG_$i.png',
    folderName: 'Camera',
    fileName: 'IMG_$i.png',
    byteSize: 256,
    sha256Hex: 'sha_$i',
    capturedAt: t,
    importedAt: now,
    dayKey: formatDayKey(t),
    title: 'Vault Shot $i',
  );
}

/// Controllable storage wrapper that records exact blob read order, tracks
/// concurrent active reads, and lets tests pause/release reads deterministically.
class _GatedStorage extends InMemoryLucidaStorage {
  final List<String> startedAssetReads = <String>[];
  final Map<String, Completer<void>> _gates = <String, Completer<void>>{};
  bool gateEnabled = false;
  Duration? simulatedReadDelay;
  int activeReads = 0;
  int peakActiveReads = 0;

  void releaseAllGates() {
    gateEnabled = false;
    for (final c in _gates.values) {
      if (!c.isCompleted) c.complete();
    }
    _gates.clear();
  }

  void releaseOne(String blobKey) {
    final c = _gates.remove(blobKey);
    if (c != null && !c.isCompleted) c.complete();
  }

  @override
  Future<Uint8List?> readLockedBlob(String blobKey) async {
    final isAssetBlob = blobKey.endsWith('.lclock') &&
        blobKey != LockedFolderService.indexBlobKey;
    if (isAssetBlob) {
      startedAssetReads.add(blobKey);
      activeReads++;
      if (activeReads > peakActiveReads) {
        peakActiveReads = activeReads;
      }
      if (gateEnabled) {
        final gate = _gates.putIfAbsent(blobKey, Completer<void>.new);
        await gate.future;
      } else if (simulatedReadDelay != null) {
        await Future<void>.delayed(simulatedReadDelay!);
      }
      try {
        return await super.readLockedBlob(blobKey);
      } finally {
        activeReads--;
      }
    }
    return super.readLockedBlob(blobKey);
  }
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));
  const pin = '7391';

  group('Fast-scroll bounded concurrency, LIFO priority & cancellation', () {
    test(
      'LockedFolderService enforces maxConcurrentDecrypts, runs newest visible tiles LIFO, and skips cancelled tiles with zero disk reads',
      () async {
        final storage2 = _GatedStorage();
        final svc2 = LockedFolderService(
          storage: storage2,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          maxConcurrentDecrypts: 2,
          useBackgroundIsolates: false,
        );
        await svc2.setupPassphrase(pin);
        final now = fixedClock.now().toUtc();
        final assets = [for (var i = 0; i < 12; i++) _asset(i, now)];
        for (var i = 0; i < assets.length; i++) {
          storage2.putVirtualFile(assets[i].sourcePath, _makePng(i));
        }
        await svc2.lockAssets(assets, removeOpenBytes: false);
        svc2.lock();
        expect(await svc2.unlock(pin), isTrue);

        storage2.startedAssetReads.clear();
        storage2.peakActiveReads = 0;
        storage2.gateEnabled = true;
        svc2.resetDecryptMetrics();

        // Simulate a fast scroll queueing 12 tiles in order 0..11.
        final tasks = <LockedDecryptTask>[
          for (final a in assets) svc2.requestDecryptedBytes(a.id),
        ];

        // Cancel scrolled-past middle tiles (2..8) before workers even start.
        for (var i = 2; i <= 8; i++) {
          tasks[i].cancel();
        }

        // Yield one microtask so the bounded LIFO pump starts the first 2 slots.
        await Future<void>.delayed(Duration.zero);

        // Concurrency must stay strictly bounded at <= 2!
        expect(svc2.activeDecryptCount, lessThanOrEqualTo(2));
        expect(svc2.peakConcurrentDecrypts, lessThanOrEqualTo(2));
        expect(storage2.peakActiveReads, lessThanOrEqualTo(2));

        // LIFO order: newest visible tiles (11, 10) must start FIRST!
        expect(
          storage2.startedAssetReads,
          containsAll(<String>[
            LockedFolderService.blobStorageKey(assets[11].id),
            LockedFolderService.blobStorageKey(assets[10].id),
          ]),
        );

        // Cancelled tiles (2..8) must have resolved cleanly to null with ZERO reads!
        for (var i = 2; i <= 8; i++) {
          expect(await tasks[i].future, isNull);
          expect(
            storage2.startedAssetReads,
            isNot(contains(LockedFolderService.blobStorageKey(assets[i].id))),
          );
        }

        // Release remaining gates and verify remaining active tiles finish cleanly.
        storage2.releaseAllGates();
        expect(await tasks[11].future, isNotNull);
        expect(await tasks[10].future, isNotNull);
        expect(await tasks[9].future, isNotNull);
        expect(await tasks[1].future, isNotNull);
        expect(await tasks[0].future, isNotNull);

        expect(svc2.peakConcurrentDecrypts, lessThanOrEqualTo(2));
        expect(svc2.cancelledDecryptCount, greaterThanOrEqualTo(7));
        expect(storage2.startedAssetReads.length, equals(5));
      },
    );

    test(
      'VideoThumbnailCache bounds concurrency, prioritizes LIFO, and drops cancelled tasks before calling native extractor',
      () async {
        final cache = VideoThumbnailCache.instance;
        cache.clearAll();
        cache.resetMetrics();
        addTearDown(() {
          cache.extractorOverrideForTest = null;
          cache.clearAll();
        });

        final startedPaths = <String>[];
        final gates = <String, Completer<void>>{};
        var active = 0;
        var peak = 0;

        cache.extractorOverrideForTest = ({
          String? sourcePath,
          Uint8List? videoBytes,
          required int maxWidth,
        }) async {
          final id = sourcePath ?? 'mem';
          startedPaths.add(id);
          active++;
          if (active > peak) peak = active;
          final gate = gates.putIfAbsent(id, Completer<void>.new);
          await gate.future;
          active--;
          return _makePng(startedPaths.length);
        };

        final tasks = <VideoThumbTask>[
          for (var i = 0; i < 8; i++)
            cache.requestKeyFrame(
              assetId: 'vid_$i',
              sourcePath: '/dcim/vid_$i.mp4',
              maxWidth: 320,
            ),
        ];

        // Cancel off-screen videos 1..5 immediately.
        for (var i = 1; i <= 5; i++) {
          tasks[i].cancel();
        }

        await Future<void>.delayed(Duration.zero);

        expect(peak, lessThanOrEqualTo(VideoThumbnailCache.maxConcurrentExtractions));
        expect(startedPaths, containsAll(<String>['/dcim/vid_7.mp4', '/dcim/vid_6.mp4']));

        for (final g in gates.values) {
          if (!g.isCompleted) g.complete();
        }
        // Also ensure future gates complete immediately for remaining vid_0.
        cache.extractorOverrideForTest = ({
          String? sourcePath,
          Uint8List? videoBytes,
          required int maxWidth,
        }) async {
          startedPaths.add(sourcePath ?? 'mem');
          return _makePng(99);
        };

        expect(await tasks[7].future, isNotNull);
        expect(await tasks[6].future, isNotNull);
        expect(await tasks[0].future, isNotNull);
        for (var i = 1; i <= 5; i++) {
          expect(await tasks[i].future, isNull);
          expect(startedPaths, isNot(contains('/dcim/vid_$i.mp4')));
        }
        expect(cache.cancelledExtractionCount, greaterThanOrEqualTo(5));
      },
    );

    testWidgets(
      'Fast-scrolling LockedFolderScreen keeps decrypt concurrency bounded and skips scrolled-past tiles',
      (tester) async {
        final storage = _GatedStorage();
        final seedSvc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          maxConcurrentDecrypts: 2,
          useBackgroundIsolates: false,
        );
        await seedSvc.setupPassphrase(pin);
        final now = fixedClock.now().toUtc();
        final assets = [for (var i = 0; i < 90; i++) _asset(i, now)];
        for (var i = 0; i < assets.length; i++) {
          storage.putVirtualFile(assets[i].sourcePath, _makePng(i));
        }
        await seedSvc.lockAssets(assets, removeOpenBytes: false);
        seedSvc.lock();

        late LockedFolderService liveLockedSvc;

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
              lucidaStorageProvider.overrideWithValue(storage),
              lucidaClockProvider.overrideWithValue(fixedClock),
              lucidaLockedFolderServiceProvider.overrideWith((ref) {
                liveLockedSvc = LockedFolderService(
                  storage: ref.watch(lucidaStorageProvider),
                  lockedClock: ref.watch(lucidaClockProvider),
                  pbkdf2Iterations: 128,
                  maxConcurrentDecrypts: 2,
                  useBackgroundIsolates: false,
                );
                return liveLockedSvc;
              }),
            ],
            child: MaterialApp(
              theme: OhTheme.light(),
              home: const LockedFolderScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();

        storage.startedAssetReads.clear();
        storage.simulatedReadDelay = const Duration(milliseconds: 120);
        liveLockedSvc.resetDecryptMetrics();

        // Fling rapidly down the 3-column grid of 90 encrypted photos.
        await tester.fling(
          find.byKey(const Key('locked_unlocked_list_view')),
          const Offset(0, -3200),
          5500,
        );
        await tester.pumpAndSettle();

        expect(liveLockedSvc.peakConcurrentDecrypts, lessThanOrEqualTo(2));
        expect(liveLockedSvc.cancelledDecryptCount, greaterThan(0));
        expect(
          storage.startedAssetReads.length,
          lessThan(40),
          reason: 'Fast fling should defer/cancel off-screen tiles instead of '
              'decrypting all 90 blobs (read ${storage.startedAssetReads.length})',
        );
      },
    );
  });

  group('Lifecycle pause -> resume without freeze or deadlock', () {
    testWidgets(
      'Backgrounding cancels in-flight decrypts, auto-locks Private Vault, and resuming recovers cleanly across repeated cycles',
      (tester) async {
        final storage = _GatedStorage();
        final lib = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        await lib.seedSampleHouseholdLibrary();

        final seedLocked = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          useBackgroundIsolates: false,
        );
        await seedLocked.setupPassphrase(pin);
        final a0 = _asset(0, fixedClock.now().toUtc());
        storage.putVirtualFile(a0.sourcePath, _makePng(0));
        await seedLocked.lockAsset(a0, removeOpenBytes: false);
        seedLocked.lock();

        late LockedFolderService liveLockedSvc;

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
              lucidaStorageProvider.overrideWithValue(storage),
              lucidaClockProvider.overrideWithValue(fixedClock),
              lucidaLockedFolderServiceProvider.overrideWith((ref) {
                liveLockedSvc = LockedFolderService(
                  storage: ref.watch(lucidaStorageProvider),
                  lockedClock: ref.watch(lucidaClockProvider),
                  pbkdf2Iterations: 128,
                  maxConcurrentDecrypts: 2,
                  useBackgroundIsolates: false,
                );
                return liveLockedSvc;
              }),
            ],
            child: const LucidaApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Open Settings -> discreet Private Vault and unlock.
        await tester.tap(find.byKey(const Key('open_settings_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();
        expect(liveLockedSvc.isUnlocked, isTrue);

        // Queue a gated in-flight decrypt before pausing the app.
        storage.gateEnabled = true;
        final pendingTask = liveLockedSvc.requestDecryptedBytes('non_cached_id');

        // Simulate Android close/background -> reopen cycles.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();

        // Pending future must resolve immediately (never hang!) and Vault must auto-lock.
        expect(await pendingTask.future, isNull);
        expect(liveLockedSvc.isUnlocked, isFalse);
        expect(liveLockedSvc.cachedDecryptedEntryCount, 0);

        // Reopen (paused -> hidden -> inactive -> resumed) -> repaints sealed gate immediately.
        storage.releaseAllGates();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('locked_unlock_pin_field')), findsOneWidget);

        // Repeat full close (resumed -> inactive -> hidden -> paused -> detached) -> reopen cycle.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();

        // App remains responsive: can re-unlock Vault and return to Photos cleanly.
        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();
        expect(liveLockedSvc.isUnlocked, isTrue);
        expect(find.byKey(Key('locked_photo_tap_${a0.id}')), findsOneWidget);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(liveLockedSvc.isUnlocked, isFalse);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('library_scroll_view')), findsOneWidget);
      },
    );
  });

  group('Discreet 3-tab shell & Private Vault folder separation', () {
    testWidgets(
      'Bottom nav has ONLY 3 tabs (Photos, Memories, Search) with no prominent Vault tab, and Private Vault opens discreetly from Settings and auto-locks on back',
      (tester) async {
        final storage = InMemoryLucidaStorage();
        final lib = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        await lib.seedSampleHouseholdLibrary();

        final seedLocked = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          useBackgroundIsolates: false,
        );
        await seedLocked.setupPassphrase(pin);
        final a0 = _asset(0, fixedClock.now().toUtc());
        storage.putVirtualFile(a0.sourcePath, _makePng(0));
        await seedLocked.lockAsset(a0, removeOpenBytes: false);
        seedLocked.lock();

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
              lucidaStorageProvider.overrideWithValue(storage),
              lucidaClockProvider.overrideWithValue(fixedClock),
            ],
            child: const LucidaApp(),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Bottom nav has strictly 3 destinations: Photos, Memories, Search (NO Vault tab!).
        final nav = tester.widget<NavigationBar>(
          find.byKey(const Key('lucida_bottom_nav')),
        );
        expect(nav.destinations.length, 3);
        expect(
          find.descendant(
            of: find.byKey(const Key('lucida_bottom_nav')),
            matching: find.text('Vault'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('lucida_bottom_nav')),
            matching: find.text('Photos'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('lucida_bottom_nav')),
            matching: find.text('Memories'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('lucida_bottom_nav')),
            matching: find.text('Search'),
          ),
          findsOneWidget,
        );

        // 2. Search stays focused on discovery (no Locked/Integrity cards).
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('dam_search_field')), findsOneWidget);
        expect(find.byKey(const Key('search_open_locked_folder')), findsNothing);
        expect(find.byKey(const Key('run_integrity_audit_button')), findsNothing);

        // 3. Settings opens from Photos AppBar with discreet Private Vault entry.
        await tester.tap(find.text('Photos'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('open_settings_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_screen')), findsOneWidget);
        expect(find.byKey(const Key('settings_open_archived')), findsOneWidget);
        expect(find.byKey(const Key('settings_open_memory_mutes')), findsOneWidget);
        expect(find.byKey(const Key('settings_open_locked_folder')), findsOneWidget);

        // 4. Opening Private Vault shows ONLY Private Vault (zero Settings/Backup widgets).
        await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('private_vault_screen')), findsOneWidget);
        expect(find.byKey(const Key('settings_list_view')), findsNothing);
        expect(find.byKey(const Key('offline_ml_toggle')), findsNothing);

        // Unlock, then pop back -> MUST auto-lock immediately!
        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('locked_photos_grid')), findsOneWidget);

        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('locked_unlock_pin_field')), findsOneWidget);
        expect(find.byKey(const Key('locked_photos_grid')), findsNothing);
      },
    );

    testWidgets(
      'Private Vault separates photos into clean short folder names (zero raw paths), supports creating folders, moving photos, and filtering by folder chips',
      (tester) async {
        final storage = InMemoryLucidaStorage();
        final seedLocked = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          useBackgroundIsolates: false,
        );
        await seedLocked.setupPassphrase(pin);

        final now = fixedClock.now().toUtc();
        final camAsset = PhotoAsset(
          id: 'vault_cam_1',
          sourcePath: '/storage/emulated/0/DCIM/Camera/IMG_101.png',
          folderName: '/storage/emulated/0/DCIM/Camera',
          fileName: 'IMG_101.png',
          byteSize: 256,
          sha256Hex: 'cam_sha',
          capturedAt: now,
          importedAt: now,
          dayKey: formatDayKey(now),
          title: 'Camera Shot',
        );
        final dlAsset = PhotoAsset(
          id: 'vault_dl_1',
          sourcePath: '/storage/emulated/0/Download/SCAN_202.png',
          folderName: 'Downloads',
          fileName: 'SCAN_202.png',
          byteSize: 256,
          sha256Hex: 'dl_sha',
          capturedAt: now.subtract(const Duration(minutes: 5)),
          importedAt: now,
          dayKey: formatDayKey(now),
          title: 'Passport Scan',
        );
        final genericAsset = PhotoAsset(
          id: 'vault_gen_1',
          sourcePath: '/picked/doc.png',
          folderName: 'Library',
          fileName: 'doc.png',
          byteSize: 256,
          sha256Hex: 'gen_sha',
          capturedAt: now.subtract(const Duration(minutes: 10)),
          importedAt: now,
          dayKey: formatDayKey(now),
          title: 'Tax Note',
        );

        await seedLocked.lockAsset(
          camAsset,
          fileBytes: _makePng(1),
          removeOpenBytes: false,
          persistIndex: false,
        );
        await seedLocked.lockAsset(
          dlAsset,
          fileBytes: _makePng(2),
          removeOpenBytes: false,
          persistIndex: false,
        );
        await seedLocked.lockAsset(
          genericAsset,
          fileBytes: _makePng(3),
          removeOpenBytes: false,
          persistIndex: true,
        );
        seedLocked.lock();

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
              lucidaStorageProvider.overrideWithValue(storage),
              lucidaClockProvider.overrideWithValue(fixedClock),
            ],
            child: MaterialApp(
              theme: OhTheme.light(),
              home: const LockedFolderScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();

        // Raw filesystem paths must NEVER be displayed anywhere!
        expect(find.textContaining('/storage/emulated'), findsNothing);
        expect(find.textContaining('/DCIM/'), findsNothing);

        // Clean short folder chips + grouped folder sections rendered!
        expect(find.byKey(const Key('locked_folder_chip_all')), findsOneWidget);
        expect(find.byKey(const Key('locked_folder_chip_General')), findsOneWidget);
        expect(find.byKey(const Key('locked_folder_chip_Camera')), findsOneWidget);
        expect(find.byKey(const Key('locked_folder_chip_Downloads')), findsOneWidget);
        expect(find.byKey(const Key('locked_folder_section_General')), findsOneWidget);
        expect(find.byKey(const Key('locked_folder_section_Camera')), findsOneWidget);
        await tester.dragUntilVisible(
          find.byKey(const Key('locked_folder_section_Downloads')),
          find.byKey(const Key('locked_unlocked_list_view')),
          const Offset(0, -180),
        );
        expect(find.byKey(const Key('locked_folder_section_Downloads')), findsOneWidget);

        // Scroll back to top and filter to Downloads -> shows ONLY Passport Scan!
        await tester.dragUntilVisible(
          find.byKey(const Key('locked_folder_chip_Downloads')),
          find.byKey(const Key('locked_unlocked_list_view')),
          const Offset(0, 220),
        );
        await tester.tap(find.byKey(const Key('locked_folder_chip_Downloads')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('locked_photo_tap_vault_dl_1')), findsOneWidget);
        expect(find.byKey(const Key('locked_photo_tap_vault_cam_1')), findsNothing);
        expect(find.byKey(const Key('locked_photo_tap_vault_gen_1')), findsNothing);

        // Create a brand-new Private Vault folder ("IDs")
        await tester.tap(find.byKey(const Key('locked_new_folder_button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('locked_new_folder_name_field')),
          'IDs',
        );
        await tester.tap(
          find.byKey(const Key('locked_new_folder_confirm_button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('locked_folder_chip_IDs')), findsOneWidget);
        expect(find.text('No photos in IDs'), findsOneWidget);

        // Switch to Downloads, long-press Passport Scan, and move it into "IDs"!
        await tester.tap(find.byKey(const Key('locked_folder_chip_Downloads')));
        await tester.pumpAndSettle();
        await tester.longPress(
          find.byKey(const Key('locked_photo_tap_vault_dl_1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('move_to_locked_folder_IDs')));
        await tester.pumpAndSettle();

        // Filter to IDs -> Passport Scan is now inside IDs!
        await tester.tap(find.byKey(const Key('locked_folder_chip_IDs')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('locked_photo_tap_vault_dl_1')), findsOneWidget);

        // Lock and verify encrypted persistence across fresh reload (zero plaintext leak).
        final rawIndex = await storage.readLockedBlob(
          LockedFolderService.indexBlobKey,
        );
        expect(rawIndex, isNotNull);
        expect(String.fromCharCodes(rawIndex!), isNot(contains('IDs')));

        final reloaded = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          useBackgroundIsolates: false,
        );
        expect(await reloaded.unlock(pin), isTrue);
        expect(reloaded.lockedFolders, contains('IDs'));
        expect(reloaded.getLockedEntry('vault_dl_1')?.effectiveFolderName, 'IDs');
      },
    );
  });
}
