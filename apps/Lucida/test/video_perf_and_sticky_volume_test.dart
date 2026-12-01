import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/screens/locked_photo_detail_screen.dart';
import 'package:lucida/screens/settings_screen.dart';
import 'package:lucida/services/chunked_vault_cipher.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/locked_folder_service.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:lucida/widgets/local_video_player.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RangeCountingStorage extends InMemoryLucidaStorage {
  int rangeReadCount = 0;

  @override
  Future<Uint8List?> readLockedBlobRange(
    String blobKey,
    int offset,
    int length,
  ) {
    rangeReadCount++;
    return super.readLockedBlobRange(blobKey, offset, length);
  }
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  Widget wrapApp(
    InMemoryLucidaStorage storage, {
    LockedFolderService? lockedService,
  }) {
    return ProviderScope(
      key: UniqueKey(),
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
        if (lockedService != null)
          lucidaLockedFolderServiceProvider.overrideWithValue(lockedService),
      ],
      child: const LucidaApp(),
    );
  }

  group('Sticky video volume preference & Settings control', () {
    testWidgets(
      'unmuting one video sticks across PageView swipe, Private Vault videos, and fresh app restart via SharedPreferences',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final storage = InMemoryLucidaStorage();
        final libSvc = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        final vid1 = (await libSvc.ingestInPlace(
          sourcePath: '/storage/emulated/0/DCIM/Camera/VID_01.mp4',
          fileBytes: Uint8List.fromList(utf8.encode('FAKE_VIDEO_ONE')),
          title: 'First Clip',
          mediaType: MediaType.video,
          durationMs: 9000,
          capturedAt: DateTime.utc(2026, 6, 15, 9, 0),
        ))
            .asset;
        final vid2 = (await libSvc.ingestInPlace(
          sourcePath: '/storage/emulated/0/DCIM/Camera/VID_02.mp4',
          fileBytes: Uint8List.fromList(utf8.encode('FAKE_VIDEO_TWO')),
          title: 'Second Clip',
          mediaType: MediaType.video,
          durationMs: 11000,
          capturedAt: DateTime.utc(2026, 6, 14, 9, 0),
        ))
            .asset;

        await tester.pumpWidget(wrapApp(storage));
        await tester.pumpAndSettle();

        // Open Video 1 -> default first-time state is muted.
        await tester.tap(find.byKey(Key('photo_tile_${vid1.id}')));
        await tester.pumpAndSettle();
        expect(find.text('Auto-play (muted)'), findsOneWidget);
        expect(find.byIcon(Icons.volume_off), findsOneWidget);

        // User taps Unmute on Video 1 -> sticks to sound on.
        await tester.tap(find.byKey(const Key('video_mute_toggle_button')));
        await tester.pumpAndSettle();
        expect(find.text('Playing'), findsOneWidget);
        expect(find.byIcon(Icons.volume_up), findsOneWidget);

        // Swipe to Video 2 in the lightbox PageView -> Video 2 immediately starts UNMUTED!
        await tester.drag(
          find.byKey(const Key('photo_lightbox_pager')),
          const Offset(-500, 0),
        );
        await tester.pumpAndSettle();
        expect(find.text('Second Clip'), findsWidgets);
        expect(find.text('Playing'), findsOneWidget);
        expect(find.byIcon(Icons.volume_up), findsOneWidget);

        // Verify preference was persisted to SharedPreferences.
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('lucida.video_last_muted.v1'), isFalse);

        // Simulate full app restart (new ProviderScope) + open a Private Vault video:
        // must immediately start UNMUTED!
        final lockedSvc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 64,
          useBackgroundIsolates: false,
        );
        await lockedSvc.setupPassphrase('4829');
        final vaultVid = PhotoAsset(
          id: 'vault_vid_sticky',
          sourcePath: '/storage/emulated/0/DCIM/Camera/VAULT_VID.mp4',
          folderName: 'Camera',
          fileName: 'VAULT_VID.mp4',
          byteSize: 256,
          sha256Hex: 'sha_vault_vid_sticky',
          capturedAt: DateTime.utc(2026, 6, 15, 8, 0),
          importedAt: DateTime.utc(2026, 6, 15, 8, 0),
          dayKey: '2026-06-15',
          title: 'Private Clip',
          mediaType: MediaType.video,
          durationMs: 7000,
        );
        await lockedSvc.lockAsset(
          vaultVid,
          fileBytes: Uint8List.fromList(utf8.encode('VAULT_VIDEO_BYTES')),
          removeOpenBytes: false,
        );

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              sanctuaryAppDomainProvider.overrideWithValue(
                LucidaLibraryService.appDomain,
              ),
              sanctuaryBackupConfigProvider
                  .overrideWithValue(lucidaBackupConfig),
              backupSerializerProvider.overrideWith(
                (ref) => ref.watch(lucidaBackupSerializerProvider),
              ),
              secureKeyStoreProvider
                  .overrideWithValue(InMemorySecureKeyStore()),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              lucidaStorageProvider.overrideWithValue(storage),
              lucidaClockProvider.overrideWithValue(fixedClock),
              lucidaLockedFolderServiceProvider.overrideWithValue(lockedSvc),
            ],
            child: MaterialApp(
              theme: OhTheme.light(),
              home: LockedPhotoDetailScreen(
                assetId: vaultVid.id,
                assetIds: [vaultVid.id],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Private Vault video inherits sticky unmuted state across restart!
        expect(find.byIcon(Icons.volume_up), findsOneWidget);
        expect(find.text('Playing'), findsOneWidget);

        // User mutes inside Private Vault -> persists muted = true!
        await tester.tap(find.byKey(const Key('video_mute_toggle_button')));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.volume_off), findsOneWidget);
        expect(prefs.getBool('lucida.video_last_muted.v1'), isTrue);

        // Re-open Video 2 in main Library -> starts muted again!
        await tester.pumpWidget(wrapApp(storage));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('photo_tile_${vid2.id}')));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.volume_off), findsOneWidget);
        expect(find.text('Auto-play (muted)'), findsOneWidget);
      },
    );

    testWidgets(
      'Settings Video sound control switches between Remember, Muted, and Sound on and persists choice',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final storage = InMemoryLucidaStorage();
        final libSvc = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        final vid = (await libSvc.ingestInPlace(
          sourcePath: '/storage/emulated/0/DCIM/Camera/VID_SET.mp4',
          fileBytes: Uint8List.fromList(utf8.encode('FAKE_VIDEO_SETTINGS')),
          title: 'Settings Test Clip',
          mediaType: MediaType.video,
          durationMs: 6000,
          capturedAt: DateTime.utc(2026, 6, 15, 9, 0),
        ))
            .asset;

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              sanctuaryAppDomainProvider.overrideWithValue(
                LucidaLibraryService.appDomain,
              ),
              sanctuaryBackupConfigProvider
                  .overrideWithValue(lucidaBackupConfig),
              backupSerializerProvider.overrideWith(
                (ref) => ref.watch(lucidaBackupSerializerProvider),
              ),
              secureKeyStoreProvider
                  .overrideWithValue(InMemorySecureKeyStore()),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              lucidaStorageProvider.overrideWithValue(storage),
              lucidaClockProvider.overrideWithValue(fixedClock),
            ],
            child: MaterialApp(
              theme: OhTheme.light(),
              home: const SettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('settings_video_volume_mode')), findsOneWidget);
        expect(find.text('Video sound'), findsOneWidget);

        // Switch to Always Sound on.
        await tester.tap(find.byKey(const Key('settings_video_volume_on')));
        await tester.pumpAndSettle();
        expect(find.text('Every video starts with sound on'), findsOneWidget);

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('lucida.video_volume_mode.v1'), 'always_on');

        // Open video in fresh app -> starts with sound ON despite never unmuting!
        await tester.pumpWidget(wrapApp(storage));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('photo_tile_${vid.id}')));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.volume_up), findsOneWidget);
        expect(find.text('Playing'), findsOneWidget);
      },
    );
  });

  group('Non-blocking lifecycle close teardown & Dart KSL3 LRU cache', () {
    test(
      'ChunkedVaultBlobReader 8-chunk LRU cache serves 50 small overlapping reads with a single chunk read',
      () async {
        final storage = _RangeCountingStorage();
        final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 11));
        const chunkSize = 16 * 1024;
        final payload = Uint8List.fromList(
          List<int>.generate(chunkSize * 2 + 1024, (i) => (i * 19 + 3) & 0xFF),
        );
        final sealed = await ChunkedVaultCipher.sealBytes(
          assetId: 'dart_lru_vid',
          metaMap: {'version': 3},
          plaintextBytes: payload,
          key: key,
          mimeType: 'video/mp4',
          chunkSize: chunkSize,
        );
        const blobKey = 'locked/dart_lru_vid.lclock';
        await storage.writeLockedBlob(blobKey, sealed);

        final reader = await ChunkedVaultBlobReader.open(
          storage: storage,
          blobKey: blobKey,
          assetId: 'dart_lru_vid',
          key: key,
        );
        try {
          storage.rangeReadCount = 0;
          for (var i = 0; i < 50; i++) {
            final start = i * 128;
            final end = start + 1023;
            final out = BytesBuilder(copy: false);
            await for (final part in reader.streamRange(start, end)) {
              out.add(part);
            }
            expect(out.takeBytes(), payload.sublist(start, end + 1));
          }
          expect(
            storage.rangeReadCount,
            equals(1),
            reason: '50 overlapping reads inside chunk 0 must hit LRU cache after 1 decrypt',
          );
        } finally {
          await reader.close();
        }
      },
    );

    testWidgets(
      'App background/close (paused & detached) completes non-blocking in < 50 ms and auto-locks Private Vault',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final storage = InMemoryLucidaStorage();
        final lockedSvc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 64,
          useBackgroundIsolates: false,
        );
        await lockedSvc.setupPassphrase('4829');
        expect(lockedSvc.isUnlocked, isTrue);

        await tester.pumpWidget(wrapApp(storage, lockedService: lockedSvc));
        await tester.pumpAndSettle();

        final sw = Stopwatch()..start();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
        sw.stop();

        await tester.pump();
        expect(lockedSvc.isUnlocked, isFalse);
        expect(
          sw.elapsedMilliseconds,
          lessThan(50),
          reason: 'Background/close lifecycle handler must be non-blocking O(1)',
        );
      },
    );

    testWidgets(
      'LocalVideoPlayerWidget preserves mute toggle state and reports callback immediately',
      (tester) async {
        final recorded = <bool>[];
        final vid = PhotoAsset(
          id: 'vid_cb_test',
          sourcePath: '/storage/emulated/0/DCIM/Camera/CB.mp4',
          folderName: 'Camera',
          fileName: 'CB.mp4',
          byteSize: 1024,
          sha256Hex: 'sha_cb',
          capturedAt: DateTime.utc(2026, 6, 15, 9, 0),
          importedAt: DateTime.utc(2026, 6, 15, 9, 0),
          dayKey: '2026-06-15',
          title: 'Callback Clip',
          mediaType: MediaType.video,
          durationMs: 5000,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: OhTheme.light(),
            home: Scaffold(
              body: LocalVideoPlayerWidget(
                asset: vid,
                startMuted: true,
                onMutedChanged: recorded.add,
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('video_mute_toggle_button')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('video_mute_toggle_button')));
        await tester.pump();

        expect(recorded, equals(<bool>[false, true]));
      },
    );
  });

  group('Android native freeze-free teardown, speed & Ghost-tier invariants', () {
    test(
      'MainActivity.kt & ChunkedVaultAead.kt enforce non-blocking teardown, 8-chunk LRU + prefetch, BoringSSL JCA probe, and media volume routing',
      () {
        final mainKt = File(
          'android/app/src/main/kotlin/com/openhearth/lucida/MainActivity.kt',
        ).readAsStringSync();
        final aeadKt = File(
          'android/app/src/main/kotlin/com/openhearth/lucida/ChunkedVaultAead.kt',
        ).readAsStringSync();
        final manifest = File(
          'android/app/src/main/AndroidManifest.xml',
        ).readAsStringSync();

        // Zero INTERNET permission.
        expect(manifest, isNot(contains('android.permission.INTERNET')));

        // Hardware volume rocker routes to STREAM_MUSIC and unmuted sets 1.0f.
        expect(mainKt, contains('volumeControlStream = AudioManager.STREAM_MUSIC'));
        expect(mainKt, contains('val vol = if (muted) 0.0f else 1.0f'));
        expect(mainKt, contains('player.setVolume(vol, vol)'));

        // Non-blocking teardown: never runs cleanup.run() synchronously on UI thread,
        // cancels ChunkedAeadMediaDataSource lock-free, and uses background teardown pool.
        expect(mainKt, isNot(contains('cleanup.run()')));
        expect(mainKt, contains('ds.cancel()'));
        expect(mainKt, contains('mediaTeardownExecutor'));
        expect(mainKt, contains('mediaControlExecutor'));
        expect(mainKt, contains('upgradeLegacyBlobToKsl3'));

        // 8-chunk LRU cache + 1-chunk read-ahead prefetch + lock-free AtomicBoolean cancel + JCA probe.
        expect(aeadKt, contains('DEFAULT_MAX_CACHED_CHUNKS = 8'));
        expect(aeadKt, contains('AtomicBoolean(false)'));
        expect(aeadKt, contains('schedulePrefetchIfNeeded'));
        expect(aeadKt, contains('ChaCha20/Poly1305/NoPadding'));
        expect(aeadKt, contains('ChaCha20-Poly1305'));
        expect(aeadKt, contains('upgradeLegacyBlobToKsl3'));
      },
    );

    test(
      'modified UI and Kotlin files contain zero em-dashes and zero banned words',
      () {
        final paths = <String>[
          'lib/state/lucida_providers.dart',
          'lib/screens/settings_screen.dart',
          'lib/screens/photo_detail_screen.dart',
          'lib/screens/locked_photo_detail_screen.dart',
          'lib/widgets/local_video_player.dart',
          'lib/widgets/zoomable_media_page.dart',
          'lib/widgets/memory_reel_player.dart',
          'lib/services/locked_folder_service.dart',
          'lib/services/video_thumbnail_cache.dart',
          'android/app/src/main/kotlin/com/openhearth/lucida/MainActivity.kt',
          'android/app/src/main/kotlin/com/openhearth/lucida/ChunkedVaultAead.kt',
        ];
        final bannedWords = <RegExp>[
          RegExp(r'\bdelve\b', caseSensitive: false),
          RegExp(r'\bseamless(?:ly)?\b', caseSensitive: false),
          RegExp(r'\bleverage\b', caseSensitive: false),
          RegExp(r'\belevate\b', caseSensitive: false),
          RegExp(r'\bholistic\b', caseSensitive: false),
          RegExp(r'\bsynergy\b', caseSensitive: false),
        ];
        for (final path in paths) {
          final content = File(path).readAsStringSync();
          expect(
            content.contains('\u2014'),
            isFalse,
            reason: 'Em-dash found in $path',
          );
          for (final banned in bannedWords) {
            expect(
              banned.hasMatch(content),
              isFalse,
              reason: 'Banned word ${banned.pattern} found in $path',
            );
          }
        }
      },
    );
  });
}
