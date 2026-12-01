import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/screens/photo_detail_screen.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/lucida_courier_service.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:oh_courier/oh_courier.dart';
import 'package:openhearth_design/openhearth_design.dart';

Uint8List _syntheticJpegWithGps() {
  final b = BytesBuilder(copy: false);
  b.add([0xFF, 0xD8]); // SOI

  // APP1 EXIF with GPSInfoIFDPointer (0x8825)
  final exif = BytesBuilder(copy: false);
  exif.add(ascii.encode('Exif\x00\x00'));
  final tiff = ByteData(8 + 2 + 12 + 4);
  tiff.setUint8(0, 0x49);
  tiff.setUint8(1, 0x49);
  tiff.setUint16(2, 42, Endian.little);
  tiff.setUint32(4, 8, Endian.little);
  tiff.setUint16(8, 1, Endian.little);
  tiff.setUint16(10, 0x8825, Endian.little);
  tiff.setUint16(12, 4, Endian.little);
  tiff.setUint32(14, 1, Endian.little);
  tiff.setUint32(18, 26, Endian.little);
  tiff.setUint32(22, 0, Endian.little);
  exif.add(tiff.buffer.asUint8List());
  final exifBytes = exif.toBytes();
  final len = exifBytes.length + 2;
  b.add([0xFF, 0xE1, (len >> 8) & 0xFF, len & 0xFF]);
  b.add(exifBytes);

  // SOS + scan bytes + EOI
  b.add([0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00]);
  b.add([0xAA, 0xBB, 0xCC, 0xDD]);
  b.add([0xFF, 0xD9]);
  return b.toBytes();
}

PhotoAsset _samplePhoto() => PhotoAsset(
      id: 'photo_courier_1',
      title: 'Backyard Picnic',
      fileName: 'IMG_2026_0501.jpg',
      sourcePath: '',
      folderName: 'Camera',
      dayKey: '2026-05-01',
      capturedAt: DateTime.utc(2026, 5, 1, 14, 30),
      importedAt: DateTime.utc(2026, 5, 1, 14, 31),
      byteSize: 2400000,
      sha256Hex:
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      clearance: PhotoClearance.household,
      exif: const PhotoExifMetadata(
        cameraMake: 'Google',
        cameraModel: 'Pixel 9',
        latitude: 37.7749,
        longitude: -122.4194,
        placeLabel: 'Home Garden',
      ),
    );

void main() {
  group('LucidaCourierService offline E2EE handoff & 1-tap EXIF policy', () {
    test('Family Courier Sync keeps full EXIF/GPS by default and decrypts via AlbumCapabilityKey', () async {
      final jpeg = _syntheticJpegWithGps();
      final familyKey = HearthKey.generate();
      final dropDir = await Directory.systemTemp.createTemp('lucida_courier_');
      addTearDown(() async {
        if (await dropDir.exists()) {
          await dropDir.delete(recursive: true);
        }
      });

      final pkg = await LucidaCourierService.preparePhotoHandoff(
        asset: _samplePhoto(),
        mode: LucidaCourierRecipientMode.familyCourierSync,
        sourceBytes: jpeg,
        familyKey: familyKey,
        dropDirectory: dropDir,
      );

      expect(pkg.exifPolicy, ExifSharePolicy.keepFullExif);
      expect(pkg.exifReport.hadGps, isTrue);
      expect(pkg.exifReport.strippedSegmentCount, 0);
      expect(pkg.exifReport.bytes, equals(jpeg));
      expect(pkg.capabilityFragment, startsWith('#v=2&cap=album'));

      // Recipient parses capability fragment, unwraps file_key, and decrypts chunk 0
      final parsedCap =
          AlbumCapabilityKey.parseCapabilityFragment(pkg.capabilityFragment);
      expect(parsedCap, isNotNull);
      final unwrappedKey = await parsedCap!.unwrapFileKey(pkg.wrappedFileKey);
      final decodedEnv = jsonDecode(pkg.envelopeJson) as Map<String, dynamic>;
      final chunk0Ct = base64Decode(
        (decodedEnv['encrypted_chunks_b64'] as List<dynamic>).first as String,
      );
      final decrypted = await MediaVault.decryptChunk(
        fileKeyBytes: unwrappedKey,
        fileId: pkg.manifest.fileId,
        baseNonce: Uint8List.fromList(base64Decode(pkg.manifest.baseNonceB64)),
        chunkIndex: 0,
        isFinal: true,
        ciphertext: Uint8List.fromList(chunk0Ct),
      );
      expect(decrypted, equals(jpeg));
      expect(ExifPolicyProcessor.inspect(decrypted).hasGpsIfd, isTrue);

      // Verify offline FolderBridgeTransport received the encrypted envelope
      final bridge = FolderBridgeTransport(rootDirectory: dropDir);
      addTearDown(bridge.close);
      final listing = await bridge.listRange(pkg.albumCapability.albumId);
      expect(listing.keys, contains('photo_courier_1'));
    });

    test('External Share strips GPS & APP1 EXIF by default before encrypting', () async {
      final jpeg = _syntheticJpegWithGps();
      final pkg = await LucidaCourierService.preparePhotoHandoff(
        asset: _samplePhoto(),
        mode: LucidaCourierRecipientMode.externalShare,
        sourceBytes: jpeg,
      );

      expect(pkg.exifPolicy, ExifSharePolicy.stripGpsAndExif);
      expect(pkg.exifReport.hadExif, isTrue);
      expect(pkg.exifReport.hadGps, isTrue);
      expect(pkg.exifReport.strippedSegmentCount, 1);
      expect(ExifPolicyProcessor.inspect(pkg.exifReport.bytes).hasGpsIfd, isFalse);
      expect(ExifPolicyProcessor.inspect(pkg.exifReport.bytes).hasApp1Exif, isFalse);
      expect(pkg.albumCapability.scope, AlbumScope.readOnlyFrame);
    });
  });

  group('Lucida PhotoDetailScreen 1-tap Keep EXIF / Strip GPS Courier sheet', () {
    testWidgets('toggling Family Courier Sync flips Keep EXIF (Date & GPS) ON and builds encrypted handoff', (tester) async {
      final storage = InMemoryLucidaStorage();
      final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      await service.seedSampleHouseholdLibrary();
      final seeded = service.activeAssets;
      final asset = seeded.firstWhere(
        (a) => !a.isLocked && !a.isDeleted && a.clearance != PhotoClearance.privateVault,
        orElse: () => seeded.first,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            lucidaStorageProvider.overrideWithValue(storage),
            lucidaClockProvider.overrideWithValue(fixedClock),
          ],
          child: MaterialApp(
            theme: OhTheme.light(),
            home: PhotoDetailScreen(assetId: asset.id, assetIds: [asset.id]),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('privacy_share_button')));
      await tester.pumpAndSettle();

      // Default External Share mode keeps constant toggle title with switch OFF
      // while subtitle explains that EXIF & GPS are stripped.
      final exifSwitchFinder = find.byKey(const Key('courier_keep_exif_switch'));
      expect(
        find.descendant(
          of: exifSwitchFinder,
          matching: find.text('Keep EXIF (Date & GPS)'),
        ),
        findsOneWidget,
      );
      expect(tester.widget<SwitchListTile>(exifSwitchFinder).value, isFalse);
      expect(
        find.text('Removes JPEG APP1 EXIF, GPS coordinates, and comments'),
        findsOneWidget,
      );
      expect(find.textContaining('EXIF & GPS Stripped:'), findsOneWidget);

      // 1-tap switch to Family Courier Sync -> Keep EXIF (Date & GPS) ON
      await tester.tap(find.byKey(const Key('courier_family_sync_switch')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: exifSwitchFinder,
          matching: find.text('Keep EXIF (Date & GPS)'),
        ),
        findsOneWidget,
      );
      expect(tester.widget<SwitchListTile>(exifSwitchFinder).value, isTrue);
      expect(
        find.textContaining('Original capture date, camera, and GPS preserved.'),
        findsOneWidget,
      );

      // Prepare encrypted Courier handoff offline
      await tester.tap(find.byKey(const Key('prepare_courier_handoff_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('courier_handoff_ready_banner')), findsOneWidget);
      expect(find.textContaining('#v=2&cap=album'), findsOneWidget);
    });
  });
}
