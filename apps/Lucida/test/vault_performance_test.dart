import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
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

/// Counting wrapper around [InMemoryLucidaStorage] that tracks exact disk/blob
/// read and write counts so O(1) vs O(N) I/O scaling is proven deterministically.
class _CountingLucidaStorage extends InMemoryLucidaStorage {
  int lockedBlobReads = 0;
  int lockedBlobWrites = 0;
  int catalogWrites = 0;

  void resetCounters() {
    lockedBlobReads = 0;
    lockedBlobWrites = 0;
    catalogWrites = 0;
  }

  @override
  Future<Uint8List?> readLockedBlob(String blobKey) {
    lockedBlobReads++;
    return super.readLockedBlob(blobKey);
  }

  @override
  Future<void> writeLockedBlob(String blobKey, Uint8List bytes) {
    lockedBlobWrites++;
    return super.writeLockedBlob(blobKey, bytes);
  }

  @override
  Future<void> writeCatalogJson(String jsonText) {
    catalogWrites++;
    return super.writeCatalogJson(jsonText);
  }
}

/// Minimal valid 1x1 PNG padded with trailing bytes to simulate realistic photo
/// payload sizes in benchmarks while remaining decodable by Flutter's Image.memory.
Uint8List _makeSizedPng(int targetBytes, int seed) {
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
  final out = Uint8List(targetBytes < header.length ? header.length : targetBytes);
  out.setRange(0, header.length, header);
  for (var i = header.length; i < out.length; i++) {
    out[i] = (seed + i) & 0xFF;
  }
  return out;
}

PhotoAsset _syntheticAsset(int index, int byteSize, DateTime baseTime) {
  final captured = baseTime.subtract(Duration(minutes: index));
  return PhotoAsset(
    id: 'vault_asset_$index',
    sourcePath: '/storage/emulated/0/DCIM/Camera/IMG_${index.toString().padLeft(4, '0')}.png',
    folderName: 'Camera',
    fileName: 'IMG_${index.toString().padLeft(4, '0')}.png',
    byteSize: byteSize,
    sha256Hex: 'hash_${index.toString().padLeft(8, '0')}',
    capturedAt: captured,
    importedAt: baseTime,
    dayKey: formatDayKey(captured),
    title: 'Private Photo $index',
  );
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));
  const pin = '8492';

  Future<_CountingLucidaStorage> seedVault({
    required int count,
    required int photoBytes,
  }) async {
    final storage = _CountingLucidaStorage();
    final svc = LockedFolderService(
      storage: storage,
      lockedClock: fixedClock,
      pbkdf2Iterations: 512,
    );
    await svc.setupPassphrase(pin);

    // Build N legacy LCL1 blobs + single encrypted index.lclock directly so
    // seeding N=1000 is fast and exercises real existing on-disk vaults.
    final metaJson = jsonDecode(
      utf8.decode((await storage.readLockedBlob(LockedFolderService.metaBlobKey))!),
    ) as Map<String, dynamic>;
    final salt = Uint8List.fromList(base64Decode(metaJson['saltB64'] as String));
    final iterations = (metaJson['iterations'] as num).toInt();

    final hmac = Hmac(sha512, utf8.encode(pin));
    final saltWithIndex = Uint8List(salt.length + 4)
      ..setRange(0, salt.length, salt)
      ..[salt.length + 3] = 1;
    var u = Uint8List.fromList(hmac.convert(saltWithIndex).bytes);
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = Uint8List.fromList(hmac.convert(u).bytes);
      for (var j = 0; j < 64; j++) {
        t[j] ^= u[j];
      }
    }
    final rootSecret = Uint8List.fromList(t.sublist(0, 32));
    final blobKey = await KeyDerivation.deriveKey(
      rootSecret,
      domain: 'openhearth.lucida_locked.blob-key.v1',
    );
    final indexKey = await KeyDerivation.deriveKey(
      rootSecret,
      domain: 'openhearth.lucida_locked.index-key.v1',
    );
    final cipher = EnvelopeCipher();
    final baseTime = fixedClock.now().toUtc();
    final entries = <Map<String, dynamic>>[];

    // Reuse one pre-sealed template payload pattern per item (each gets unique
    // AEAD ciphertext + per-asset AAD).
    for (var i = 0; i < count; i++) {
      final bytes = _makeSizedPng(photoBytes, i);
      final asset = _syntheticAsset(i, bytes.length, baseTime);
      final lockedAt = baseTime.subtract(Duration(seconds: i));
      final entry = LockedFolderEntry(
        asset: asset,
        lockedAt: lockedAt,
        hasEncryptedBytes: true,
        openBytesRemoved: true,
      );
      entries.add(entry.toJson());

      final payload = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'version': 1,
            'lockedAt': lockedAt.toIso8601String(),
            'asset': asset.toJson(),
            'hasEncryptedBytes': true,
            'openBytesRemoved': true,
            'contentBytesB64': base64Encode(bytes),
          }),
        ),
      );
      final env = await cipher.encrypt(
        payload,
        blobKey,
        additionalData: Uint8List.fromList(
          utf8.encode(LockedFolderService.blobAad(asset.id)),
        ),
      );
      final sealed = (BytesBuilder(copy: false)
            ..add(const [0x4B, 0x53, 0x4C, 0x31])
            ..add(env.nonce)
            ..add(env.mac)
            ..add(env.ciphertext))
          .takeBytes();
      await storage.writeLockedBlob(
        LockedFolderService.blobStorageKey(asset.id),
        sealed,
      );
    }

    final indexPlain = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'version': 2,
          'entries': entries,
          'reels': const [],
          'dismissedReelIds': const [],
        }),
      ),
    );
    final idxEnv = await cipher.encrypt(
      indexPlain,
      indexKey,
      additionalData: Uint8List.fromList(utf8.encode('lucida:locked:__index__')),
    );
    final sealedIndex = (BytesBuilder(copy: false)
          ..add(const [0x4B, 0x53, 0x4C, 0x31])
          ..add(idxEnv.nonce)
          ..add(idxEnv.mac)
          ..add(idxEnv.ciphertext))
        .takeBytes();
    await storage.writeLockedBlob(LockedFolderService.indexBlobKey, sealedIndex);

    svc.lock();
    storage.resetCounters();
    return storage;
  }

  group('O(1) Vault Lock/Unlock Scaling Benchmark', () {
    test('unlock and lock stay O(1) across N=10, N=200, and N=1000 photos', () async {
      const payloadBytes = 32 * 1024; // 32 KiB per photo (32 MiB at N=1000)
      final counts = <int>[10, 200, 1000];
      final unlockMs = <int, int>{};
      final lockMs = <int, int>{};
      final unlockReads = <int, int>{};
      final lockReads = <int, int>{};

      for (final n in counts) {
        final storage = await seedVault(count: n, photoBytes: payloadBytes);
        final svc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 512,
          useBackgroundIsolates: true,
        );
        await svc.loadStatus();
        storage.resetCounters();

        final swUnlock = Stopwatch()..start();
        final ok = await svc.unlock(pin);
        swUnlock.stop();
        expect(ok, isTrue);
        expect(svc.lockedEntries.length, n);
        unlockMs[n] = swUnlock.elapsedMilliseconds;
        unlockReads[n] = storage.lockedBlobReads;

        storage.resetCounters();
        final swLock = Stopwatch()..start();
        svc.lock();
        swLock.stop();
        expect(svc.isUnlocked, isFalse);
        lockMs[n] = swLock.elapsedMilliseconds;
        lockReads[n] = storage.lockedBlobReads;
      }

      // Print benchmark telemetry for before/after comparison.
      // ignore: avoid_print
      print(
        'BENCHMARK unlock_ms=$unlockMs lock_ms=$lockMs '
        'unlock_blob_reads=$unlockReads lock_blob_reads=$lockReads',
      );

      // O(1) disk I/O invariant: unlock must ONLY read meta.json + index.lclock
      // (2 reads), NEVER decrypting all N photo blobs upfront!
      for (final n in counts) {
        expect(
          unlockReads[n],
          equals(2),
          reason: 'unlock(N=$n) must only read meta.json and index.lclock (O(1)), '
              'not all $n photo blobs (got ${unlockReads[n]} reads)',
        );
        expect(
          lockReads[n],
          equals(0),
          reason: 'lock(N=$n) must perform zero disk reads',
        );
        expect(
          lockMs[n]!,
          lessThan(25),
          reason: 'lock(N=$n) must be instant O(1) (<25ms, got ${lockMs[n]}ms)',
        );
      }

      // Unlocking 1000 photos must NOT scale linearly with N * photoBytes.
      expect(
        unlockMs[1000]!,
        lessThan(600),
        reason: 'unlock(N=1000) should stay well under 600ms (got ${unlockMs[1000]}ms)',
      );
    });

    test('decryptLockedAsset remains 100% backward compatible with legacy LCL1 JSON+base64 blobs', () async {
      final storage = _CountingLucidaStorage();
      final svc = LockedFolderService(
        storage: storage,
        lockedClock: fixedClock,
        pbkdf2Iterations: 512,
        useBackgroundIsolates: true,
      );
      await svc.setupPassphrase(pin);

      final rawPhoto = _makeSizedPng(4096, 77);
      final asset = _syntheticAsset(42, rawPhoto.length, fixedClock.now().toUtc());
      await svc.lockAsset(asset, fileBytes: rawPhoto, removeOpenBytes: false);

      // Manually overwrite the blob with a legacy LCL1 (JSON + base64) blob
      // encrypted with the exact same key derivation to guarantee existing
      // user vaults on-device keep opening with zero data loss.
      final metaJson = jsonDecode(
        utf8.decode((await storage.readLockedBlob(LockedFolderService.metaBlobKey))!),
      ) as Map<String, dynamic>;
      final salt = Uint8List.fromList(base64Decode(metaJson['saltB64'] as String));
      final iterations = (metaJson['iterations'] as num).toInt();

      // Re-derive legacy blobKey via PBKDF2-HMAC-SHA512 + HKDF and seal an LCL1 blob.
      final hmac = Hmac(sha512, utf8.encode(pin));
      final saltWithIndex = Uint8List(salt.length + 4)
        ..setRange(0, salt.length, salt)
        ..[salt.length + 3] = 1;
      var u = Uint8List.fromList(hmac.convert(saltWithIndex).bytes);
      final t = Uint8List.fromList(u);
      for (var i = 1; i < iterations; i++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < 64; j++) {
          t[j] ^= u[j];
        }
      }
      final rootSecret = Uint8List.fromList(t.sublist(0, 32));
      final blobKey = await KeyDerivation.deriveKey(
        rootSecret,
        domain: 'openhearth.lucida_locked.blob-key.v1',
      );
      final legacyPayload = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'version': 1,
            'lockedAt': fixedClock.now().toUtc().toIso8601String(),
            'asset': asset.toJson(),
            'hasEncryptedBytes': true,
            'openBytesRemoved': false,
            'contentBytesB64': base64Encode(rawPhoto),
          }),
        ),
      );
      final env = await EnvelopeCipher().encrypt(
        legacyPayload,
        blobKey,
        additionalData: Uint8List.fromList(
          utf8.encode(LockedFolderService.blobAad(asset.id)),
        ),
      );
      final legacyBlob = (BytesBuilder(copy: false)
            ..add(const [0x4B, 0x53, 0x4C, 0x31])
            ..add(env.nonce)
            ..add(env.mac)
            ..add(env.ciphertext))
          .takeBytes();
      await storage.writeLockedBlob(
        LockedFolderService.blobStorageKey(asset.id),
        legacyBlob,
      );

      svc.lock();
      expect(await svc.unlock(pin), isTrue);

      final decrypted = await svc.decryptLockedAsset(asset.id);
      expect(decrypted.asset.id, asset.id);
      expect(decrypted.asset.title, 'Private Photo 42');
      expect(decrypted.bytes, rawPhoto);
    });
  });

  group('LockedFolderScreen Lazy Viewport Virtualization', () {
    testWidgets('opening LockedFolderScreen with 200 photos only decrypts visible viewport tiles', (tester) async {
      final storage = await seedVault(count: 200, photoBytes: 2048);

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
            lucidaLockedFolderServiceProvider.overrideWith(
              (ref) => LockedFolderService(
                storage: ref.watch(lucidaStorageProvider),
                lockedClock: ref.watch(lucidaClockProvider),
                pbkdf2Iterations: 512,
              ),
            ),
          ],
          child: MaterialApp(
            theme: OhTheme.light(),
            home: const LockedFolderScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      storage.resetCounters();
      await tester.enterText(
        find.byKey(const Key('locked_unlock_pin_field')),
        pin,
      );
      await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('locked_photos_grid')), findsOneWidget);
      expect(find.byType(Image), findsWidgets);

      // Must only read meta.json + index.lclock + visible viewport tiles (<< 200)!
      expect(
        storage.lockedBlobReads,
        lessThan(30),
        reason: 'LockedFolderScreen must lazily decrypt only visible tiles, '
            'not all 200 photos (read ${storage.lockedBlobReads} blobs)',
      );
    });
  });

  group('LRU Cache, LCL2 Efficiency, Batch Seal & Metadata-Only Updates', () {
    test('bounded LRU cache evicts and zeroizes oldest buffers and evicts locked video thumbs on lock', () async {
      final storage = _CountingLucidaStorage();
      final svc = LockedFolderService(
        storage: storage,
        lockedClock: fixedClock,
        pbkdf2Iterations: 256,
        maxCachedEntries: 3,
      );
      await svc.setupPassphrase(pin);

      final baseTime = fixedClock.now().toUtc();
      final assets = [
        for (var i = 0; i < 5; i++)
          _syntheticAsset(i, 4096, baseTime),
      ];
      for (var i = 0; i < assets.length; i++) {
        await svc.lockAsset(
          assets[i],
          fileBytes: _makeSizedPng(4096, i),
          removeOpenBytes: false,
          persistIndex: false,
        );
      }
      expect(svc.cachedDecryptedEntryCount, lessThanOrEqualTo(3));

      // Capture reference to currently cached oldest buffer and verify eviction
      // zeroizes its bytes in memory.
      final oldestId = svc.decryptedBytesSnapshot.keys.first;
      final oldestBuf = svc.decryptedBytesSnapshot[oldestId]!;
      expect(oldestBuf.any((b) => b != 0), isTrue);

      await svc.getDecryptedBytes(assets.first.id);
      expect(svc.cachedDecryptedEntryCount, lessThanOrEqualTo(3));
      expect(oldestBuf.every((b) => b == 0), isTrue);

      // Locked video key frames must be evicted immediately on lock().
      VideoThumbnailCache.instance.putForTest(
        'vid_secret_1',
        _makeSizedPng(512, 9),
        isLocked: true,
      );
      VideoThumbnailCache.instance.putForTest(
        'vid_open_1',
        _makeSizedPng(512, 10),
        isLocked: false,
      );
      expect(
        VideoThumbnailCache.instance.peek('vid_secret_1', isLocked: true),
        isNotNull,
      );

      svc.lock();
      expect(svc.cachedDecryptedEntryCount, 0);
      expect(svc.cachedDecryptedBytesTotal, 0);
      expect(
        VideoThumbnailCache.instance.peek('vid_secret_1', isLocked: true),
        isNull,
      );
      expect(
        VideoThumbnailCache.instance.peek('vid_open_1', isLocked: false),
        isNotNull,
      );
      VideoThumbnailCache.instance.clearAll();
    });

    test('batch lockAssets writes index ONCE and updateLockedAsset avoids re-encrypting photo bytes', () async {
      final storage = _CountingLucidaStorage();
      final svc = LockedFolderService(
        storage: storage,
        lockedClock: fixedClock,
        pbkdf2Iterations: 256,
      );
      await svc.setupPassphrase(pin);

      final baseTime = fixedClock.now().toUtc();
      final assets = <PhotoAsset>[];
      for (var i = 0; i < 10; i++) {
        final asset = _syntheticAsset(i, 16384, baseTime);
        storage.putVirtualFile(asset.sourcePath, _makeSizedPng(16384, i));
        assets.add(asset);
      }

      storage.resetCounters();
      await svc.lockAssets(assets, removeOpenBytes: true);
      // 10 asset blobs + 1 index write = 11 total writes (NOT 20!).
      expect(storage.lockedBlobWrites, 11);

      // Newly written KSL2 binary blobs are compact (no +33% base64 bloat).
      final blobBytes = storage.lockedBlobs[LockedFolderService.blobStorageKey(assets.first.id)]!;
      expect(blobBytes.sublist(0, 4), [0x4B, 0x53, 0x4C, 0x32]);
      expect(blobBytes.length, lessThan(18000));

      // Metadata-only update (favorite + rating) writes ONLY index.lclock (1 write, 0 reads).
      storage.resetCounters();
      final updated = await svc.updateLockedAsset(
        assets.first.copyWith(isFavorite: true, rating: 5),
      );
      expect(updated.asset.isFavorite, isTrue);
      expect(updated.asset.rating, 5);
      expect(storage.lockedBlobReads, 0);
      expect(storage.lockedBlobWrites, 1);

      // Restoring still returns updated metadata + intact original bytes!
      final restored = await svc.unlockAndRestoreAsset(assets.first.id);
      expect(restored.asset.isFavorite, isTrue);
      expect(restored.asset.rating, 5);
      expect(restored.bytes?.length, 16384);
    });
  });

  group('Thumbnail Preview Mode (Sharp Key Frames vs. Blurred Previews)', () {
    test('thumbnailPreviewMode persists across catalog reload', () async {
      final storage = _CountingLucidaStorage();
      final lib = LucidaLibraryService(storage: storage, libraryClock: fixedClock);
      expect(lib.thumbnailPreviewMode, ThumbnailPreviewMode.sharpKeyFrames);

      await lib.setThumbnailPreviewMode(ThumbnailPreviewMode.blurredPreviews);
      expect(lib.thumbnailPreviewMode, ThumbnailPreviewMode.blurredPreviews);

      final reloaded = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      await reloaded.load();
      expect(reloaded.thumbnailPreviewMode, ThumbnailPreviewMode.blurredPreviews);
    });

    testWidgets(
      'Vault Settings toggle switches photo & video thumbnails between sharp key frames and blurred previews in both Library and Locked Folder',
      (tester) async {
        VideoThumbnailCache.instance.clearAll();
        addTearDown(VideoThumbnailCache.instance.clearAll);

        final storage = _CountingLucidaStorage();
        final lib = LucidaLibraryService(storage: storage, libraryClock: fixedClock);

        final photoBytes = _makeSizedPng(512, 1);
        final openPhoto = (await lib.ingestInPlace(
          sourcePath: '/storage/emulated/0/DCIM/open_1.png',
          fileBytes: photoBytes,
          title: 'Porch Sunrise',
          capturedAt: DateTime.utc(2026, 6, 15, 9, 0),
        ))
            .asset;

        final openVideo = (await lib.ingestInPlace(
          sourcePath: '/storage/emulated/0/DCIM/clip_1.mp4',
          fileBytes: Uint8List.fromList(utf8.encode('FAKE_MP4_BYTES')),
          title: 'Garden Swing',
          mediaType: MediaType.video,
          durationMs: 8000,
          capturedAt: DateTime.utc(2026, 6, 15, 8, 30),
        ))
            .asset;
        // Pre-seed sharp key-frame JPEG for the video tile.
        VideoThumbnailCache.instance.putForTest(
          openVideo.id,
          _makeSizedPng(256, 2),
          maxWidth: 320,
          isLocked: false,
        );
        VideoThumbnailCache.instance.putForTest(
          openVideo.id,
          _makeSizedPng(256, 2),
          maxWidth: 128,
          isLocked: false,
        );

        final lockedSvc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 256,
        );
        await lockedSvc.setupPassphrase(pin);
        final lockedPhoto = _syntheticAsset(99, photoBytes.length, fixedClock.now().toUtc());
        await lockedSvc.lockAsset(
          lockedPhoto,
          fileBytes: photoBytes,
          removeOpenBytes: false,
        );
        lockedSvc.lock();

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
              lucidaLockedFolderServiceProvider.overrideWith(
                (ref) => LockedFolderService(
                  storage: ref.watch(lucidaStorageProvider),
                  lockedClock: ref.watch(lucidaClockProvider),
                  pbkdf2Iterations: 256,
                ),
              ),
            ],
            child: const LucidaApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Default mode: Sharp key frames -> video key-frame rendered, ZERO blur filters!
        expect(find.byKey(Key('video_keyframe_${openVideo.id}')), findsOneWidget);
        expect(find.byKey(Key('blurred_preview_${openPhoto.id}')), findsNothing);
        expect(find.byKey(Key('blurred_preview_${openVideo.id}')), findsNothing);

        // Open Vault Settings and enable Blurred preview thumbnails.
        await tester.tap(find.text('Vault'));
        await tester.pumpAndSettle();
        final settingsList = find.byKey(const Key('settings_list_view'));
        await tester.dragUntilVisible(
          find.byKey(const Key('settings_thumbnail_preview_blur_toggle')),
          settingsList,
          const Offset(0, -180),
        );
        await tester.ensureVisible(
          find.byKey(const Key('settings_thumbnail_preview_blur_toggle')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_thumbnail_preview_blur_toggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Blurred previews in photo & video grids until opened'),
          findsOneWidget,
        );

        // Return to Photos grid -> BOTH photo and video thumbnails are blurred!
        await tester.tap(find.text('Photos'));
        await tester.pumpAndSettle();
        expect(find.byKey(Key('blurred_preview_${openPhoto.id}')), findsOneWidget);
        expect(find.byKey(Key('blurred_preview_${openVideo.id}')), findsOneWidget);

        // Tapping a blurred photo opens full-screen lightbox SHARP (unblurred)!
        await tester.tap(find.byKey(Key('photo_tile_${openPhoto.id}')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('photo_lightbox_screen')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('photo_lightbox_screen')),
            matching: find.byKey(Key('blurred_preview_${openPhoto.id}')),
          ),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('lightbox_back_button')));
        await tester.pumpAndSettle();

        // Verify Locked Folder grid ALSO respects Blurred preview thumbnails!
        await tester.tap(find.text('Vault'));
        await tester.pumpAndSettle();
        await tester.dragUntilVisible(
          find.byKey(const Key('settings_open_locked_folder')),
          settingsList,
          const Offset(0, -180),
        );
        await tester.ensureVisible(
          find.byKey(const Key('settings_open_locked_folder')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(Key('blurred_preview_${lockedPhoto.id}')),
          findsOneWidget,
        );
      },
    );
  });
}
