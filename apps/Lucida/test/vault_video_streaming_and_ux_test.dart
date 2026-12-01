import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/screens/library_screen.dart';
import 'package:lucida/screens/locked_folder_screen.dart';
import 'package:lucida/services/chunked_vault_cipher.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/locked_folder_service.dart';
import 'package:lucida/services/video_thumbnail_cache.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// Minimal valid 1x1 PNG so `Image.memory` decodes cleanly in widget tests.
final Uint8List _kTinyThumbImage = Uint8List.fromList(const [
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

Uint8List _deterministicVideoPayload(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = ((i * 31) + (i >> 8) + 17) & 0xFF;
  }
  return out;
}

PhotoAsset _videoAsset(String id, {int byteSize = 22500, String? sourcePath}) {
  final now = DateTime.utc(2026, 6, 15, 10, 0);
  return PhotoAsset(
    id: id,
    sourcePath: sourcePath ?? '/storage/emulated/0/DCIM/Camera/$id.mp4',
    folderName: 'Camera',
    fileName: '$id.mp4',
    byteSize: byteSize,
    sha256Hex: 'sha_$id',
    capturedAt: now,
    importedAt: now,
    dayKey: '2026-06-15',
    title: 'Vault Video $id',
    mediaType: MediaType.video,
    durationMs: 14000,
  );
}

class _NoFullSourceReadFileStorage extends FileLucidaStorage {
  _NoFullSourceReadFileStorage({super.overrideRootDir});

  int fullSourceReadCount = 0;

  @override
  Future<Uint8List?> readSourceFileBytes(String sourcePath) {
    fullSourceReadCount++;
    return super.readSourceFileBytes(sourcePath);
  }
}

class _TrackingStorage extends InMemoryLucidaStorage {
  final List<String> fullBlobReads = <String>[];
  final List<String> rangeReads = <String>[];
  Completer<void>? gateIndexRead;

  void resetTracking() {
    fullBlobReads.clear();
    rangeReads.clear();
  }

  @override
  Future<Uint8List?> readLockedBlob(String blobKey) async {
    fullBlobReads.add(blobKey);
    if (blobKey == LockedFolderService.indexBlobKey && gateIndexRead != null) {
      await gateIndexRead!.future;
    }
    return super.readLockedBlob(blobKey);
  }

  @override
  Future<Uint8List?> readLockedBlobRange(
    String blobKey,
    int offset,
    int length,
  ) async {
    rangeReads.add('$blobKey@$offset+$length');
    return super.readLockedBlobRange(blobKey, offset, length);
  }
}

class _LoopbackHttpOverrides extends HttpOverrides {}

Future<({int statusCode, HttpHeaders headers, Uint8List body})> _httpRequest(
  String method,
  Uri uri, {
  Map<String, String> headers = const {},
}) {
  return HttpOverrides.runWithHttpOverrides(() async {
    final client = HttpClient();
    try {
      final req = await client.openUrl(method, uri);
      for (final entry in headers.entries) {
        req.headers.set(entry.key, entry.value);
      }
      final res = await req.close();
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        builder.add(chunk);
      }
      return (
        statusCode: res.statusCode,
        headers: res.headers,
        body: builder.takeBytes(),
      );
    } finally {
      client.close(force: true);
    }
  }, _LoopbackHttpOverrides());
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));
  const pin = '4829';

  group('KSL3 Seekable Chunked AEAD Format', () {
    test(
      'encrypts and decrypts arbitrary byte ranges across chunk boundaries and rejects MAC/header/chunk-swap tampering',
      () async {
        final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 7));
        const chunkSize = 4096;
        final payload = _deterministicVideoPayload((chunkSize * 5) + 1234);
        final asset = _videoAsset('vid_chunk_1', byteSize: payload.length);

        final sealed = await ChunkedVaultCipher.sealBytes(
          assetId: asset.id,
          metaMap: {
            'lockedAt': fixedClock.now().toUtc().toIso8601String(),
            'asset': asset.toJson(),
            'hasEncryptedBytes': true,
            'openBytesRemoved': true,
            'folderName': 'Camera',
          },
          plaintextBytes: payload,
          key: key,
          mimeType: 'video/mp4',
          chunkSize: chunkSize,
        );
        expect(ChunkedVaultCipher.hasKsl3Magic(sealed), isTrue);

        final storage = InMemoryLucidaStorage();
        final blobKey = LockedFolderService.blobStorageKey(asset.id);
        await storage.writeLockedBlob(blobKey, sealed);

        final reader = await ChunkedVaultBlobReader.open(
          storage: storage,
          blobKey: blobKey,
          assetId: asset.id,
          key: key,
        );
        expect(reader.totalSize, payload.length);
        expect(reader.chunkSize, chunkSize);
        expect(reader.header.chunkCount, 6);
        expect(reader.mimeType, 'video/mp4');

        // 1. Single-chunk head range
        expect(
          await reader.readRange(0, 127),
          Uint8List.sublistView(payload, 0, 128),
        );
        // 2. Exact chunk boundary (last byte of chunk 0 + first byte of chunk 1)
        expect(
          await reader.readRange(chunkSize - 1, chunkSize),
          Uint8List.sublistView(payload, chunkSize - 1, chunkSize + 1),
        );
        // 3. Multi-chunk range spanning chunks 0, 1, and 2
        expect(
          await reader.readRange(3900, 9100),
          Uint8List.sublistView(payload, 3900, 9101),
        );
        // 4. Tail partial chunk
        expect(
          await reader.readRange(payload.length - 500, payload.length - 1),
          Uint8List.sublistView(payload, payload.length - 500, payload.length),
        );
        // 5. Full payload roundtrip
        expect(await reader.readAllBytes(), payload);
        await reader.close();

        // Tamper 1: 1-bit flip in chunk 2 ciphertext -> chunk 0 still reads, chunk 2 rejected!
        final chunk2Offset = reader.header.chunkDiskOffset(2);
        final tamperedChunk2 = Uint8List.fromList(sealed);
        tamperedChunk2[chunk2Offset + 10] ^= 0x01;
        await storage.writeLockedBlob(blobKey, tamperedChunk2);
        final readerTampered = await ChunkedVaultBlobReader.open(
          storage: storage,
          blobKey: blobKey,
          assetId: asset.id,
          key: key,
        );
        expect(
          await readerTampered.readRange(0, 31),
          Uint8List.sublistView(payload, 0, 32),
        );
        await expectLater(
          () => readerTampered.readRange(chunkSize * 2, chunkSize * 2 + 32),
          throwsA(isA<ChunkedVaultIntegrityException>()),
        );
        await readerTampered.close();

        // Tamper 2: Swap chunk 1 and chunk 2 records -> rejected by chunk-index AAD!
        final swapped = Uint8List.fromList(sealed);
        final stride = reader.header.fullChunkDiskStride;
        final off1 = reader.header.chunkDiskOffset(1);
        final off2 = reader.header.chunkDiskOffset(2);
        final copy1 = Uint8List.fromList(swapped.sublist(off1, off1 + stride));
        final copy2 = Uint8List.fromList(swapped.sublist(off2, off2 + stride));
        swapped.setRange(off1, off1 + stride, copy2);
        swapped.setRange(off2, off2 + stride, copy1);
        await storage.writeLockedBlob(blobKey, swapped);
        final readerSwapped = await ChunkedVaultBlobReader.open(
          storage: storage,
          blobKey: blobKey,
          assetId: asset.id,
          key: key,
        );
        await expectLater(
          () => readerSwapped.readRange(chunkSize, chunkSize + 16),
          throwsA(isA<ChunkedVaultIntegrityException>()),
        );
        await readerSwapped.close();

        // Tamper 3: 1-bit flip in header fixed prefix -> rejected immediately on open!
        final tamperedHeader = Uint8List.fromList(sealed);
        tamperedHeader[24] ^= 0x80; // flip noncePrefix bit
        await storage.writeLockedBlob(blobKey, tamperedHeader);
        await expectLater(
          () => ChunkedVaultBlobReader.open(
            storage: storage,
            blobKey: blobKey,
            assetId: asset.id,
            key: key,
          ),
          throwsA(isA<ChunkedVaultIntegrityException>()),
        );

        // Tamper 4: Wrong assetId AAD -> rejected!
        await storage.writeLockedBlob(blobKey, sealed);
        await expectLater(
          () => ChunkedVaultBlobReader.open(
            storage: storage,
            blobKey: blobKey,
            assetId: 'different_video_id',
            key: key,
          ),
          throwsA(isA<ChunkedVaultIntegrityException>()),
        );

        // Tamper 5: Wrong key -> rejected!
        final wrongKey = Uint8List.fromList(key)..[0] ^= 0xFF;
        await expectLater(
          () => ChunkedVaultBlobReader.open(
            storage: storage,
            blobKey: blobKey,
            assetId: asset.id,
            key: wrongKey,
          ),
          throwsA(isA<ChunkedVaultIntegrityException>()),
        );
      },
    );

    test(
      'FileLucidaStorage streams KSL3 sealing and restoring directly on disk with real RandomAccessFile range reads',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lucida_ksl3_test_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final storage = FileLucidaStorage(overrideRootDir: tempDir);
        final svc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          videoChunkSize: 4096,
          videoThumbnailExtractor: ({
            required PhotoAsset asset,
            String? sourcePath,
            Uint8List? videoBytes,
            String? ksl3FilePath,
            Uint8List? ksl3Key,
            int maxWidth = 320,
          }) async =>
              _kTinyThumbImage,
          useBackgroundIsolates: false,
        );
        await svc.setupPassphrase(pin);

        final videoPath = '${tempDir.path}/camera_clip.mp4';
        final rawVideo = _deterministicVideoPayload(4096 * 4 + 777);
        await File(videoPath).writeAsBytes(rawVideo, flush: true);

        final asset = _videoAsset(
          'disk_vid_1',
          byteSize: rawVideo.length,
          sourcePath: videoPath,
        );
        await svc.lockAsset(asset, removeOpenBytes: true);

        // Original open file was shredded; KSL3 .lclock and .lcthumb exist on disk.
        expect(await File(videoPath).exists(), isFalse);
        final blobFile = await storage.resolveLockedBlobFile(
          LockedFolderService.blobStorageKey(asset.id),
        );
        expect(blobFile, isNotNull);
        final magic = await storage.readLockedBlobRange(
          LockedFolderService.blobStorageKey(asset.id),
          0,
          4,
        );
        expect(ChunkedVaultCipher.hasKsl3Magic(magic!), isTrue);

        // Restore streams KSL3 back to disk identically and cleans up .lclock + .lcthumb.
        final restored = await svc.unlockAndRestoreAsset(asset.id);
        expect(restored.asset.id, asset.id);
        expect(await File(videoPath).readAsBytes(), rawVideo);
        expect(
          await storage.readLockedBlob(LockedFolderService.blobStorageKey(asset.id)),
          isNull,
        );
        expect(
          await storage.readLockedBlob(LockedFolderService.thumbStorageKey(asset.id)),
          isNull,
        );
      },
    );

    test(
      'concurrent HTTP 206 Range requests against a real disk KSL3 FileLucidaStorage succeed without RandomAccessFile races and close() mid-read stays safe',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lucida_concurrent_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final storage = FileLucidaStorage(overrideRootDir: tempDir);
        final svc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          videoChunkSize: 4096,
          useBackgroundIsolates: false,
        );
        await svc.setupPassphrase(pin);

        final rawVideo = _deterministicVideoPayload(4096 * 8 + 513);
        final videoPath = '${tempDir.path}/concurrent_clip.mp4';
        await File(videoPath).writeAsBytes(rawVideo, flush: true);

        final asset = _videoAsset(
          'concurrent_vid_1',
          byteSize: rawVideo.length,
          sourcePath: videoPath,
        );
        await svc.lockAsset(asset, removeOpenBytes: true);

        final handle = await svc.openLoopbackVideoStream(asset.id);
        final uri = handle.streamUrl!;

        // Fire 6 simultaneous overlapping & disjoint Range requests on one shared RandomAccessFile.
        final ranges = <(int, int)>[
          (0, 4500),
          (4000, 12500),
          (16000, 25000),
          (rawVideo.length - 600, rawVideo.length - 1),
          (100, 8200),
          (20000, 32000),
        ];
        final responses = await Future.wait([
          for (final (start, end) in ranges)
            _httpRequest(
              'GET',
              uri,
              headers: {'Range': 'bytes=$start-$end'},
            ),
        ]);

        for (var i = 0; i < ranges.length; i++) {
          final (start, end) = ranges[i];
          expect(
            responses[i].statusCode,
            HttpStatus.partialContent,
            reason: 'Range $i ($start-$end) failed with status ${responses[i].statusCode}',
          );
          expect(
            responses[i].body,
            Uint8List.sublistView(rawVideo, start, end + 1),
          );
        }

        // Also exercise closing a disk ChunkedVaultBlobReader concurrently with in-flight reads.
        final blobKey = LockedFolderService.blobStorageKey(asset.id);
        final metaJson = jsonDecode(
          utf8.decode((await storage.readLockedBlob(LockedFolderService.metaBlobKey))!),
        ) as Map<String, dynamic>;
        final salt = Uint8List.fromList(base64Decode(metaJson['saltB64'] as String));
        final iterations = (metaJson['iterations'] as num).toInt();
        final rootSecret = await _deriveTestRootSecret(pin, salt, iterations);
        final blobKeyBytes = await KeyDerivation.deriveKey(
          rootSecret,
          domain: 'openhearth.lucida_locked.blob-key.v1',
        );

        final reader = await ChunkedVaultBlobReader.open(
          storage: storage,
          blobKey: blobKey,
          assetId: asset.id,
          key: blobKeyBytes,
        );
        final readFuture = reader.readRange(0, rawVideo.length - 1).catchError(
              (_) => Uint8List(0),
            );
        await reader.close();
        await readFuture;
        expect(reader.isClosed, isTrue);

        await handle.dispose();
        svc.lock();
      },
    );

    test(
      'disk ingestInPlace (in-place and managedVersioned) + lockAsset + restore stays O(1) streaming without calling readSourceFileBytes',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lucida_stream_ingest_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final storage = _NoFullSourceReadFileStorage(overrideRootDir: tempDir);
        final lib = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        final rawVideo = _deterministicVideoPayload(4096 * 3 + 321);
        final expectedSha = LucidaLibraryService.computeSha256(rawVideo);

        // 1. In-place ingest hashes via disk stream without readSourceFileBytes.
        final path1 = '${tempDir.path}/in_place_clip.mp4';
        await File(path1).writeAsBytes(rawVideo, flush: true);
        final res1 = await lib.ingestInPlace(
          sourcePath: path1,
          mediaType: MediaType.video,
          title: 'Streamed In Place',
        );
        expect(res1.asset.byteSize, rawVideo.length);
        expect(res1.asset.sha256Hex, expectedSha);
        expect(storage.fullSourceReadCount, 0);

        // 2. ManagedVersioned ingest streams both SHA-256 and vault copy without readSourceFileBytes.
        final path2 = '${tempDir.path}/managed_clip.mp4';
        final rawVideo2 = _deterministicVideoPayload(4096 * 3 + 555);
        await File(path2).writeAsBytes(rawVideo2, flush: true);
        final res2 = await lib.ingestInPlace(
          sourcePath: path2,
          mediaType: MediaType.video,
          title: 'Streamed Managed',
          storageModeOverride: LibraryStorageMode.managedVersioned,
        );
        expect(res2.asset.byteSize, rawVideo2.length);
        expect(res2.asset.sha256Hex, LucidaLibraryService.computeSha256(rawVideo2));
        expect(await File(res2.asset.sourcePath).readAsBytes(), rawVideo2);
        expect(storage.fullSourceReadCount, 0);

        // 3. Locking res1 streams directly from disk into KSL3 without readSourceFileBytes.
        final locked = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          videoChunkSize: 4096,
          useBackgroundIsolates: false,
        );
        await locked.setupPassphrase(pin);
        await locked.lockAsset(res1.asset, removeOpenBytes: true);
        expect(storage.fullSourceReadCount, 0);
        expect(await File(path1).exists(), isFalse);

        // 4. Restoring streams back identically!
        await locked.unlockAndRestoreAsset(res1.asset.id);
        expect(await File(path1).readAsBytes(), rawVideo);
        locked.lock();
      },
    );
  });

  group('Loopback 127.0.0.1 HTTP 206 Partial Content Streaming & Auth', () {
    test(
      'serves HEAD, 200 GET, 206 cross-chunk & suffix Range requests, 416 invalid range, 403 bad token, and revokes on lock',
      () async {
        final storage = _TrackingStorage();
        final svc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          videoChunkSize: 4096,
          videoThumbnailExtractor: ({
            required PhotoAsset asset,
            String? sourcePath,
            Uint8List? videoBytes,
            String? ksl3FilePath,
            Uint8List? ksl3Key,
            int maxWidth = 320,
          }) async =>
              _kTinyThumbImage,
          useBackgroundIsolates: false,
        );
        await svc.setupPassphrase(pin);

        final rawVideo = _deterministicVideoPayload(4096 * 4 + 911);
        final asset = _videoAsset('stream_vid_1', byteSize: rawVideo.length);
        await svc.lockAsset(asset, fileBytes: rawVideo, removeOpenBytes: false);

        final handle = await svc.openLoopbackVideoStream(asset.id);
        final uri = handle.streamUrl!;
        expect(uri.host, '127.0.0.1');
        expect(handle.totalSize, rawVideo.length);
        expect(handle.mimeType, 'video/mp4');
        expect(svc.isVideoStreamServerRunning, isTrue);

        // 1. HEAD request returns metadata headers & empty body
        final headRes = await _httpRequest('HEAD', uri);
        expect(headRes.statusCode, HttpStatus.ok);
        expect(headRes.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
        expect(headRes.headers.contentType?.mimeType, 'video/mp4');
        expect(headRes.headers.contentLength, rawVideo.length);
        expect(headRes.body, isEmpty);

        // 2. Partial Content across chunk boundary (chunks 0 -> 2)
        final rangeRes = await _httpRequest(
          'GET',
          uri,
          headers: {'Range': 'bytes=3900-8350'},
        );
        expect(rangeRes.statusCode, HttpStatus.partialContent);
        expect(
          rangeRes.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 3900-8350/${rawVideo.length}',
        );
        expect(rangeRes.body, Uint8List.sublistView(rawVideo, 3900, 8351));

        // 3. Suffix range (e.g. MP4 moov atom at tail of file!)
        final tailRes = await _httpRequest(
          'GET',
          uri,
          headers: {'Range': 'bytes=-300'},
        );
        expect(tailRes.statusCode, HttpStatus.partialContent);
        expect(
          tailRes.headers.value(HttpHeaders.contentRangeHeader),
          'bytes ${rawVideo.length - 300}-${rawVideo.length - 1}/${rawVideo.length}',
        );
        expect(
          tailRes.body,
          Uint8List.sublistView(rawVideo, rawVideo.length - 300),
        );

        // 4. Out-of-bounds range -> 416 Range Not Satisfiable
        final oobRes = await _httpRequest(
          'GET',
          uri,
          headers: {'Range': 'bytes=${rawVideo.length + 50}-'},
        );
        expect(oobRes.statusCode, HttpStatus.requestedRangeNotSatisfiable);

        // 5. Invalid bearer token -> 403 Forbidden
        final badTokenUri = uri.replace(path: '/v/0000badtoken/${asset.id}');
        final badRes = await _httpRequest('GET', badTokenUri);
        expect(badRes.statusCode, HttpStatus.forbidden);

        // 6. Disallowed method -> 405 Method Not Allowed
        final postRes = await _httpRequest('POST', uri);
        expect(postRes.statusCode, HttpStatus.methodNotAllowed);

        // 7. Unknown asset -> 404 Not Found
        final missingUri = uri.replace(
          path: '/v/${uri.pathSegments[1]}/missing_id',
        );
        final missingRes = await _httpRequest('GET', missingUri);
        expect(missingRes.statusCode, HttpStatus.notFound);

        // 8. Locking vault immediately revokes server and disposes handle!
        svc.lock();
        expect(handle.isDisposed, isTrue);
        expect(svc.isVideoStreamServerRunning, isFalse);
        await expectLater(
          () => _httpRequest('GET', uri),
          throwsA(isA<SocketException>()),
        );
      },
    );

    test(
      'legacy single-blob KSL1 video remains playable via 206 Partial Content loopback stream',
      () async {
        final storage = _TrackingStorage();
        final svc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          useBackgroundIsolates: false,
        );
        await svc.setupPassphrase(pin);

        final rawVideo = _deterministicVideoPayload(9500);
        final asset = _videoAsset('legacy_ksl1_vid', byteSize: rawVideo.length);
        await svc.lockAsset(asset, fileBytes: rawVideo, removeOpenBytes: false);

        // Overwrite with a legacy KSL1 single-blob JSON+base64 payload
        final metaJson = jsonDecode(
          utf8.decode((await storage.readLockedBlob(LockedFolderService.metaBlobKey))!),
        ) as Map<String, dynamic>;
        final salt = Uint8List.fromList(base64Decode(metaJson['saltB64'] as String));
        final iterations = (metaJson['iterations'] as num).toInt();

        // Derive the exact same blobKey using standard PBKDF2-HMAC-SHA512 + HKDF
        final rootSecret = await _deriveTestRootSecret(pin, salt, iterations);
        final blobKey = await KeyDerivation.deriveKey(
          rootSecret,
          domain: 'openhearth.lucida_locked.blob-key.v1',
        );
        final legacyPlain = Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'version': 1,
              'lockedAt': fixedClock.now().toUtc().toIso8601String(),
              'asset': asset.toJson(),
              'hasEncryptedBytes': true,
              'openBytesRemoved': false,
              'contentBytesB64': base64Encode(rawVideo),
            }),
          ),
        );
        final env = await EnvelopeCipher().encrypt(
          legacyPlain,
          blobKey,
          additionalData: Uint8List.fromList(
            utf8.encode(LockedFolderService.blobAad(asset.id)),
          ),
        );
        final ksl1Blob = (BytesBuilder(copy: false)
              ..add(const [0x4B, 0x53, 0x4C, 0x31])
              ..add(env.nonce)
              ..add(env.mac)
              ..add(env.ciphertext))
            .takeBytes();
        await storage.writeLockedBlob(
          LockedFolderService.blobStorageKey(asset.id),
          ksl1Blob,
        );
        await storage.deleteLockedBlob(
          LockedFolderService.thumbStorageKey(asset.id),
        );

        final handle = await svc.openLoopbackVideoStream(asset.id);
        final res = await _httpRequest(
          'GET',
          handle.streamUrl!,
          headers: {'Range': 'bytes=1000-2999'},
        );
        expect(res.statusCode, HttpStatus.partialContent);
        expect(res.body, Uint8List.sublistView(rawVideo, 1000, 3000));
        await handle.dispose();
        svc.lock();
      },
    );
  });

  group('Encrypted Video Thumbnail Sidecars (.lcthumb)', () {
    test(
      'vault video grid reads ONLY .lcthumb sidecar and NEVER decrypts multi-MB .lclock video blobs; legacy videos lazily backfill once',
      () async {
        VideoThumbnailCache.instance.clearAll();
        addTearDown(VideoThumbnailCache.instance.clearAll);

        final storage = _TrackingStorage();
        var extractCalls = 0;
        final svc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          videoChunkSize: 4096,
          videoThumbnailExtractor: ({
            required PhotoAsset asset,
            String? sourcePath,
            Uint8List? videoBytes,
            String? ksl3FilePath,
            Uint8List? ksl3Key,
            int maxWidth = 320,
          }) async {
            extractCalls++;
            return _kTinyThumbImage;
          },
          useBackgroundIsolates: false,
        );
        await svc.setupPassphrase(pin);

        final vid = _videoAsset('sidecar_vid_1', byteSize: 40000);
        await svc.lockAsset(
          vid,
          fileBytes: _deterministicVideoPayload(40000),
          removeOpenBytes: false,
        );

        // .lcthumb was sealed at lock time & does not count as an extra vault item
        final thumbKey = LockedFolderService.thumbStorageKey(vid.id);
        final videoKey = LockedFolderService.blobStorageKey(vid.id);
        expect(storage.lockedBlobs.containsKey(thumbKey), isTrue);
        expect(extractCalls, 1);

        svc.lock();
        await svc.loadStatus();
        expect(svc.lockedItemCount, 1);
        expect(VideoThumbnailCache.instance.peek(vid.id, isLocked: true), isNull);

        // Re-unlock and request video thumbnail -> MUST read ONLY .lcthumb, ZERO .lclock reads!
        expect(await svc.unlock(pin), isTrue);
        storage.resetTracking();

        final thumb = await svc.requestVideoThumbnailBytes(vid.id).future;
        expect(thumb, _kTinyThumbImage);
        expect(storage.fullBlobReads, contains(thumbKey));
        expect(storage.fullBlobReads, isNot(contains(videoKey)));
        expect(storage.rangeReads, isEmpty);

        // Now simulate a legacy video missing .lcthumb: lazily extracts ONCE and seals .lcthumb!
        await storage.deleteLockedBlob(thumbKey);
        VideoThumbnailCache.instance.evictLockedEntries();
        storage.resetTracking();
        extractCalls = 0;

        final backfilled = await svc.requestVideoThumbnailBytes(vid.id).future;
        expect(backfilled, _kTinyThumbImage);
        expect(extractCalls, 1);
        expect(storage.lockedBlobs.containsKey(thumbKey), isTrue);

        // Subsequent unlock reads ONLY the newly sealed .lcthumb!
        svc.lock();
        expect(await svc.unlock(pin), isTrue);
        storage.resetTracking();
        extractCalls = 0;
        final cachedAgain = await svc.requestVideoThumbnailBytes(vid.id).future;
        expect(cachedAgain, _kTinyThumbImage);
        expect(extractCalls, 0);
        expect(storage.fullBlobReads, isNot(contains(videoKey)));
      },
    );
  });

  group('Soft-Lock Resilience, Atomic Index Recovery & Close/Reopen Lifecycle', () {
    test(
      'recovering from truncated/corrupt index.lclock uses .bak fallback AND header reconstruction without soft-locking',
      () async {
        final storage = _TrackingStorage();
        final svc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          videoChunkSize: 4096,
          useBackgroundIsolates: false,
        );
        await svc.setupPassphrase(pin);

        final v1 = _videoAsset('rec_vid_1', byteSize: 9000);
        await svc.lockAsset(
          v1,
          fileBytes: _deterministicVideoPayload(9000),
          removeOpenBytes: false,
        );
        final v2 = _videoAsset('rec_vid_2', byteSize: 9000);
        await svc.lockAsset(
          v2,
          fileBytes: _deterministicVideoPayload(9000),
          removeOpenBytes: false,
        );
        svc.lock();

        // 1. Corrupt primary index.lclock (simulating abrupt OS kill mid-write) while .bak exists.
        storage.lockedBlobs[LockedFolderService.indexBlobKey] =
            Uint8List.fromList([0x00, 0x01, 0x02]);
        expect(await svc.unlock(pin), isTrue);
        expect(svc.lockedEntries, isNotEmpty);
        svc.lock();

        // 2. Corrupt BOTH primary index.lclock AND index.lclock.bak -> reconstructs from KSL3 headers!
        storage.lockedBlobs[LockedFolderService.indexBlobKey] = Uint8List(0);
        storage.lockedBlobBackups.remove(LockedFolderService.indexBlobKey);
        expect(await svc.unlock(pin), isTrue);
        expect(
          svc.lockedEntries.map((e) => e.asset.id).toSet(),
          containsAll([v1.id, v2.id]),
        );
      },
    );

    testWidgets(
      'closing/reopening mid-unlock and mid-video-load never soft-locks the Private Vault gate',
      (tester) async {
        final storage = _TrackingStorage();
        final seedSvc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          videoChunkSize: 4096,
          videoThumbnailExtractor: ({
            required PhotoAsset asset,
            String? sourcePath,
            Uint8List? videoBytes,
            String? ksl3FilePath,
            Uint8List? ksl3Key,
            int maxWidth = 320,
          }) async =>
              _kTinyThumbImage,
          useBackgroundIsolates: false,
        );
        await seedSvc.setupPassphrase(pin);
        final vid = _videoAsset('lifecycle_vid_1', byteSize: 10000);
        await seedSvc.lockAsset(
          vid,
          fileBytes: _deterministicVideoPayload(10000),
          removeOpenBytes: false,
        );
        seedSvc.lock();

        late LockedFolderService liveSvc;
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
                liveSvc = LockedFolderService(
                  storage: ref.watch(lucidaStorageProvider),
                  lockedClock: ref.watch(lucidaClockProvider),
                  pbkdf2Iterations: 128,
                  videoChunkSize: 4096,
                  useBackgroundIsolates: false,
                );
                return liveSvc;
              }),
            ],
            child: const LucidaApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Navigate to Settings -> Private Vault
        await tester.tap(find.byKey(const Key('open_settings_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
        await tester.pumpAndSettle();

        // Gate index read to simulate app backgrounding MID-UNLOCK!
        storage.gateIndexRead = Completer<void>();
        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pump();

        // Background while unlock is still in-flight!
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        // Release gate -> stale unlock MUST discard keys and NOT race back to unlocked!
        storage.gateIndexRead!.complete();
        storage.gateIndexRead = null;
        await tester.pumpAndSettle();
        expect(liveSvc.isUnlocked, isFalse);

        // Resume app -> unlock button MUST be enabled (not stuck _busy!) and accept valid PIN!
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();

        final unlockBtn = tester.widget<FilledButton>(
          find.byKey(const Key('locked_unlock_submit_button')),
        );
        expect(unlockBtn.onPressed, isNotNull);

        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();
        expect(liveSvc.isUnlocked, isTrue);

        // Open video detail screen, then background mid-video-load -> auto-locks cleanly!
        await tester.tap(find.byKey(Key('locked_photo_tap_${vid.id}')));
        await tester.pumpAndSettle();
        expect(find.byKey(Key('video_player_${vid.id}')), findsOneWidget);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        expect(liveSvc.isUnlocked, isFalse);
        expect(liveSvc.activeVideoPlaybackHandleCount, 0);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        // Pop back to gate and unlock cleanly again!
        await tester.tap(find.text('Back'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('locked_unlock_pin_field')),
          pin,
        );
        await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
        await tester.pumpAndSettle();
        expect(liveSvc.isUnlocked, isTrue);
        expect(find.byKey(Key('locked_photo_tap_${vid.id}')), findsOneWidget);
      },
    );
  });

  group('3-Column Grid Layout & Password-Manager / Recovery UX', () {
    testWidgets(
      'Private Vault normalizes file_picker timestamp cache folders and renders a crisp 3-column photo grid (3 tiles on the same y row)',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final storage = InMemoryLucidaStorage();
        final seedSvc = LockedFolderService(
          storage: storage,
          lockedClock: fixedClock,
          pbkdf2Iterations: 128,
          useBackgroundIsolates: false,
        );
        await seedSvc.setupPassphrase(pin);

        final now = fixedClock.now().toUtc();
        final ids = <String>[];
        for (var i = 0; i < 6; i++) {
          final id = 'picker_photo_$i';
          ids.add(id);
          final asset = PhotoAsset(
            id: id,
            sourcePath:
                '/data/user/0/com.openhearth.lucida/cache/file_picker/173456789000$i/IMG_$i.png',
            folderName: '173456789000$i',
            fileName: 'IMG_$i.png',
            byteSize: _kTinyThumbImage.length,
            sha256Hex: 'sha_p_$i',
            capturedAt: now.subtract(Duration(minutes: i)),
            importedAt: now,
            dayKey: '2026-06-15',
            title: 'Picked $i',
          );
          await seedSvc.lockAsset(
            asset,
            fileBytes: _kTinyThumbImage,
            removeOpenBytes: false,
            persistIndex: i == 5,
          );
        }
        seedSvc.lock();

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

        // Must NOT create 6 numeric timestamp folders!
        expect(find.textContaining('1734567890'), findsNothing);

        // Actual rendered coordinates prove 3 columns on row 0!
        final rects = [
          for (final id in ids)
            tester.getRect(find.byKey(Key('locked_entry_card_$id'))),
        ];
        final firstRowY = rects.first.top;
        final row0Tiles =
            rects.where((r) => (r.top - firstRowY).abs() < 2.0).toList();
        expect(
          row0Tiles.length,
          equals(3),
          reason: 'LockedFolderScreen must render 3 tiles per row (got ${row0Tiles.length})',
        );
        expect(
          row0Tiles.map((r) => r.left.round()).toSet().length,
          equals(3),
        );
      },
    );

    testWidgets(
      'LibraryScreen renders a crisp 3-column edge-to-edge photo grid (3 tiles sharing the same y row)',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final storage = InMemoryLucidaStorage();
        final lib = LucidaLibraryService(
          storage: storage,
          libraryClock: fixedClock,
        );
        final ids = <String>[];
        for (var i = 0; i < 6; i++) {
          final res = await lib.ingestInPlace(
            sourcePath: '/storage/emulated/0/DCIM/Camera/GRID_$i.png',
            fileBytes: Uint8List.fromList([..._kTinyThumbImage, i]),
            title: 'Grid Shot $i',
            capturedAt: DateTime.utc(2026, 6, 15, 10, 0).subtract(
              Duration(minutes: i),
            ),
            persist: i == 5,
          );
          ids.add(res.asset.id);
        }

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
              home: const LibraryScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final rects = [
          for (final id in ids)
            tester.getRect(find.byKey(Key('photo_tile_$id'))),
        ];
        final firstRowY = rects.first.top;
        final row0Tiles =
            rects.where((r) => (r.top - firstRowY).abs() < 2.0).toList();
        expect(
          row0Tiles.length,
          equals(3),
          reason: 'LibraryScreen must render 3 tiles per row (got ${row0Tiles.length})',
        );
      },
    );

    testWidgets(
      'Private Vault setup & unlock expose AutofillGroup + password autofillHints + short PIN strength hint, and SeedPhraseModal supports 1-tap copy & selectable text',
      (tester) async {
        final storage = InMemoryLucidaStorage();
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

        // Setup gate: AutofillGroup + newPassword hint + non-blocking strength hint
        expect(find.byType(AutofillGroup), findsOneWidget);
        final setupField = tester.widget<TextField>(
          find.byKey(const Key('locked_setup_pin_field')),
        );
        expect(setupField.autofillHints, contains(AutofillHints.newPassword));
        final confirmField = tester.widget<TextField>(
          find.byKey(const Key('locked_setup_confirm_field')),
        );
        expect(confirmField.autofillHints, contains(AutofillHints.newPassword));
        expect(confirmField.textInputAction, TextInputAction.done);
        expect(find.byKey(const Key('vault_passphrase_hint')), findsOneWidget);
        expect(
          find.textContaining('Short PINs are quick to type'),
          findsOneWidget,
        );

        // Short 4-char PIN works cleanly without blocking!
        await tester.enterText(
          find.byKey(const Key('locked_setup_pin_field')),
          '1234',
        );
        await tester.enterText(
          find.byKey(const Key('locked_setup_confirm_field')),
          '1234',
        );
        await tester.tap(find.byKey(const Key('locked_setup_submit_button')));
        await tester.pumpAndSettle();

        // Lock -> unlock gate uses AutofillHints.password + TextInputAction.done
        await tester.tap(find.byKey(const Key('locked_lock_now_button')));
        await tester.pumpAndSettle();
        expect(find.byType(AutofillGroup), findsOneWidget);
        final unlockField = tester.widget<TextField>(
          find.byKey(const Key('locked_unlock_pin_field')),
        );
        expect(unlockField.autofillHints, contains(AutofillHints.password));
        expect(unlockField.textInputAction, TextInputAction.done);

        // SeedPhraseModal 1-tap Copy button + SelectableText
        const phrase =
            'abandon ability able about above absent absorb abstract absurd abuse access accident';
        String? copiedClipboard;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedClipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: OhTheme.light(),
            home: Scaffold(
              body: SeedPhraseModal(phrase: phrase, onAcknowledged: () {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('seed_phrase_selectable_text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('copy_seed_phrase_button')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('copy_seed_phrase_button')));
        await tester.pumpAndSettle();

        expect(copiedClipboard, phrase);
        expect(find.text('Copied 12 words'), findsOneWidget);
      },
    );
  });
}

Future<Uint8List> _deriveTestRootSecret(
  String passphrase,
  Uint8List salt,
  int iterations,
) async {
  final hmac = Hmac(sha512, utf8.encode(passphrase));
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
  return Uint8List.fromList(t.sublist(0, 32));
}
