import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/services/dam_service.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 12, 0));

  group('Sovereign In-Place Engine: SHA-256 Dedup & Bit-Rot Audit', () {
    test('indexes in-place, detects SHA-256 duplicates, and respects skipIfDuplicate', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );

      final bytes = Uint8List.fromList(utf8.encode('RAW_JPEG_FRAME_BYTES_001'));
      storage.putVirtualFile('/nas/2026/a.jpg', bytes);
      storage.putVirtualFile('/nas/2026/copy_of_a.jpg', bytes);

      final first = await service.ingestInPlace(
        sourcePath: '/nas/2026/a.jpg',
        title: 'Original Frame',
      );
      expect(first.isExactDuplicate, isFalse);
      expect(first.asset.sourcePath, '/nas/2026/a.jpg');
      expect(first.asset.sha256Hex, LucidaLibraryService.computeSha256(bytes));

      final skipped = await service.ingestInPlace(
        sourcePath: '/nas/2026/copy_of_a.jpg',
        skipIfDuplicate: true,
      );
      expect(skipped.isExactDuplicate, isTrue);
      expect(skipped.duplicateOfId, first.asset.id);
      expect(service.activeAssets.length, 1);

      final flagged = await service.ingestInPlace(
        sourcePath: '/nas/2026/copy_of_a.jpg',
        skipIfDuplicate: false,
      );
      expect(flagged.isExactDuplicate, isTrue);
      expect(service.activeAssets.length, 2);

      final dupGroups = service.findDuplicates();
      expect(dupGroups.length, 1);
      expect(dupGroups.first.assets.length, 2);
      expect(dupGroups.first.duplicateByteSavings, bytes.length);
    });

    test('bit-rot audit catches corrupted bytes and missing source files', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );

      final goodBytes = Uint8List.fromList(utf8.encode('HEALTHY_IMAGE_1'));
      final rotBytes = Uint8List.fromList(utf8.encode('ROT_IMAGE_2'));
      final goneBytes = Uint8List.fromList(utf8.encode('MISSING_IMAGE_3'));

      storage.putVirtualFile('/nas/good.jpg', goodBytes);
      storage.putVirtualFile('/nas/rot.jpg', rotBytes);
      storage.putVirtualFile('/nas/gone.jpg', goneBytes);

      final a1 = (await service.ingestInPlace(sourcePath: '/nas/good.jpg')).asset;
      final a2 = (await service.ingestInPlace(sourcePath: '/nas/rot.jpg')).asset;
      final a3 = (await service.ingestInPlace(sourcePath: '/nas/gone.jpg')).asset;

      // Simulate silent bit-rot on a2 and deleted NAS file on a3.
      storage.putVirtualFile(
        '/nas/rot.jpg',
        Uint8List.fromList(utf8.encode('ROT_IMAGE_2_FLIPPED_BIT')),
      );
      storage.deleteVirtualFile('/nas/gone.jpg');

      final report = await service.verifyIntegrity();
      expect(report.isHealthy, isFalse);
      expect(report.totalScanned, 3);
      expect(report.verifiedCount, 1);
      expect(report.corruptedIds, [a2.id]);
      expect(report.missingFileIds, [a3.id]);
      expect(service.getAsset(a1.id)!.bitRotDetected, isFalse);
      expect(service.getAsset(a2.id)!.bitRotDetected, isTrue);
    });

    test('XMP and JSON sidecar roundtrip preserves DAM metadata and edit recipe', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );

      final original = (await service.ingestInPlace(
        sourcePath: '/nas/portrait.jpg',
        fileBytes: Uint8List.fromList(utf8.encode('PORTRAIT_BYTES')),
        title: 'Porch Portrait',
        caption: 'Golden hour on the front steps',
        people: const ['Leo', 'Grandma Ruth'],
        tags: const ['family/kids', 'events/birthday'],
        rating: 5,
        cullFlag: CullFlag.pick,
        colorLabel: ColorLabel.purple,
        clearance: PhotoClearance.printReady,
        isFavorite: true,
        punctumHighlight: true,
        exif: const PhotoExifMetadata(placeLabel: 'Portland, OR'),
        editRecipe: const PhotoEditRecipe(
          filmPreset: FilmPreset.goldenKodachrome,
          cropAspect: CropAspect.portrait4x5,
          exposure: 0.25,
          warmth: 0.3,
          contrast: 0.15,
          quickCaption: 'Best birthday yet',
          showDateStamp: true,
        ),
      ))
          .asset;

      final xmpXml = await service.exportSidecarXmp(original);
      expect(xmpXml, contains('xmp:Rating="5"'));
      expect(xmpXml, contains('lucida:Clearance="printReady"'));
      expect(xmpXml, contains('family/kids'));

      // Reset asset metadata, then restore from XMP sidecar.
      final blanked = await service.updateAsset(
        original.copyWith(
          title: 'Reset',
          rating: 0,
          cullFlag: CullFlag.unflagged,
          clearance: PhotoClearance.privateVault,
          tags: const [],
          people: const [],
          editRecipe: const PhotoEditRecipe(),
          punctumHighlight: false,
        ),
      );
      final fromXmp = await service.importSidecarXmp(blanked.id, xmpXml);
      expect(fromXmp.title, 'Porch Portrait');
      expect(fromXmp.rating, 5);
      expect(fromXmp.cullFlag, CullFlag.pick);
      expect(fromXmp.clearance, PhotoClearance.printReady);
      expect(fromXmp.tags, containsAll(['family/kids', 'events/birthday']));
      expect(fromXmp.people, containsAll(['Leo', 'Grandma Ruth']));
      expect(fromXmp.editRecipe.filmPreset, FilmPreset.goldenKodachrome);
      expect(fromXmp.editRecipe.showDateStamp, isTrue);
      expect(fromXmp.punctumHighlight, isTrue);

      final jsonSidecar = await service.exportSidecarJson(fromXmp);
      final fromJson = await service.importSidecarJson(blanked.id, jsonSidecar);
      expect(fromJson.caption, 'Golden hour on the front steps');
      expect(fromJson.editRecipe.quickCaption, 'Best birthday yet');
    });
  });

  group('Corporate Photo DAM: Boolean Queries, Batch Ops & Share Guard', () {
    test('evaluates compound AND/OR/NOT, parentheses, hierarchical tags, and clearances', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      await service.seedSampleHouseholdLibrary();
      final all = service.activeAssets;

      // Exact prompt query pattern: rating >= 4 AND clearance == grandparentsOk AND person == "Leo"
      final q1 = DamService.filterByQuery(
        all,
        'rating >= 4 AND clearance == grandparentsOk AND person == "Leo"',
      );
      expect(q1.length, 1);
      expect(q1.first.title, 'Dock Jump Burst 1');

      // Compound OR + parentheses + hierarchical tag prefix (`tag:family` matches `family/kids`, `family/pets`, etc.)
      final q2 = DamService.filterByQuery(
        all,
        '(clearance == printReady OR clearance == grandparentsOk) AND tag:family AND NOT flag == reject',
      );
      expect(q2.length, greaterThanOrEqualTo(4));
      expect(q2.every((a) => a.cullFlag != CullFlag.reject), isTrue);

      // Private vault isolation check
      final priv = DamService.filterByQuery(all, 'clearance == privateVault');
      expect(priv.length, 1);
      expect(priv.first.title, 'Pediatric Immunization Chart');
    });

    test('applies atomic batch tag, rating, pick, and clearance edits', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final a = (await service.ingestInPlace(
        sourcePath: '/nas/b1.jpg',
        fileBytes: Uint8List.fromList([1, 2, 3]),
      ))
          .asset;
      final b = (await service.ingestInPlace(
        sourcePath: '/nas/b2.jpg',
        fileBytes: Uint8List.fromList([4, 5, 6]),
      ))
          .asset;

      final edited = await service.applyBatchEdit(
        [a.id, b.id],
        const DamBatchEdit(
          rating: 5,
          cullFlag: CullFlag.pick,
          colorLabel: ColorLabel.green,
          clearance: PhotoClearance.grandparentsOk,
          addTags: ['events/reunion', 'family/kids'],
          addPeople: ['Leo'],
        ),
      );
      expect(edited.length, 2);
      for (final item in edited) {
        expect(item.rating, 5);
        expect(item.cullFlag, CullFlag.pick);
        expect(item.clearance, PhotoClearance.grandparentsOk);
        expect(item.tags, containsAll(['events/reunion', 'family/kids']));
        expect(item.people, contains('Leo'));
      }
    });

    test('EXIF-strip & Private clearance guard blocks unconfirmed private shares and strips GPS', () {
      final privateAsset = PhotoAsset(
        id: 'p1',
        sourcePath: '/nas/private/doc.jpg',
        folderName: 'private',
        fileName: 'doc.jpg',
        byteSize: 1024,
        sha256Hex: 'abc',
        capturedAt: DateTime.utc(2026, 6, 1),
        importedAt: DateTime.utc(2026, 6, 1),
        dayKey: '2026-06-01',
        clearance: PhotoClearance.privateVault,
        exif: const PhotoExifMetadata(
          cameraMake: 'Apple',
          cameraModel: 'iPhone 15 Pro',
          iso: 100,
          latitude: 45.5152,
          longitude: -122.6784,
          placeLabel: 'Home',
        ),
      );

      final stripped = DamService.prepareForShare(
        privateAsset,
        stripExifAndGps: true,
      );
      expect(stripped.requiresClearanceConfirmation, isTrue);
      expect(stripped.clearanceWarning, isNotNull);
      expect(stripped.exportedExif.hasGps, isFalse);
      expect(stripped.exportedExif.cameraMake, isEmpty);
      expect(stripped.exportedExif.placeLabel, isEmpty);
      expect(
        stripped.strippedFields,
        containsAll(['GPS Coordinates', 'Location Label', 'Camera Make & Model']),
      );

      final safeAsset = privateAsset.copyWith(
        clearance: PhotoClearance.grandparentsOk,
      );
      final safePrep = DamService.prepareForShare(
        safeAsset,
        stripExifAndGps: false,
      );
      expect(safePrep.requiresClearanceConfirmation, isFalse);
      expect(safePrep.exportedExif.hasGps, isTrue);
    });
  });
}
