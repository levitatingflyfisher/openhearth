import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/services/lucida_backup_serializer.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/memory_search_service.dart';
import 'package:lucida/services/punctum_bridge.dart';

class _MockSigLipEmbedder implements SemanticEmbedder {
  @override
  String get modelName => 'SigLIP-2-test';

  @override
  List<double> embedText(String text) {
    if (text.toLowerCase().contains('golden retriever')) {
      return const [0.0, 1.0, 0.0];
    }
    return const [1.0, 0.0, 0.0];
  }

  @override
  List<double> embedAssetMetadata(PhotoAsset asset) {
    if (asset.people.any((p) => p.contains('Barnaby'))) {
      return const [0.0, 0.98, 0.19];
    }
    return const [1.0, 0.0, 0.0];
  }
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  group('Apple + Google + Snapchat Intelligence', () {
    test('stepped timeline zoom groups cleanly across Years, Months, Days, and All', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      await service.seedSampleHouseholdLibrary();
      final all = service.activeAssets;

      final years = MemorySearchService.groupTimeline(all, TimelineZoomLevel.years);
      expect(years.map((s) => s.key), containsAll(['2026', '2025', '2024']));

      final months = MemorySearchService.groupTimeline(all, TimelineZoomLevel.months);
      expect(months.length, greaterThanOrEqualTo(3));

      final days = MemorySearchService.groupTimeline(all, TimelineZoomLevel.days);
      expect(days.first.key, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));

      final flat = MemorySearchService.groupTimeline(all, TimelineZoomLevel.all);
      expect(flat.length, 1);
      expect(flat.first.assets.length, all.length);
    });

    test('burst stack grouping picks highest-sharpness non-rejected best shot', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final t0 = DateTime.utc(2026, 6, 10, 14, 0, 0);

      await service.ingestInPlace(
        sourcePath: '/nas/burst/b1.jpg',
        fileBytes: Uint8List.fromList([1]),
        capturedAt: t0,
        title: 'Blurry 1',
        sharpnessScore: 42.0,
      );
      final crisp = (await service.ingestInPlace(
        sourcePath: '/nas/burst/b2.jpg',
        fileBytes: Uint8List.fromList([2]),
        capturedAt: t0.add(const Duration(seconds: 3)),
        title: 'Crisp Peak',
        sharpnessScore: 95.5,
      ))
          .asset;
      await service.ingestInPlace(
        sourcePath: '/nas/burst/b3.jpg',
        fileBytes: Uint8List.fromList([3]),
        capturedAt: t0.add(const Duration(seconds: 6)),
        title: 'Rejected Super Sharp',
        sharpnessScore: 99.0,
        cullFlag: CullFlag.reject,
      );
      await service.ingestInPlace(
        sourcePath: '/nas/burst/later.jpg',
        fileBytes: Uint8List.fromList([4]),
        capturedAt: t0.add(const Duration(minutes: 5)),
        title: 'Separate Shot',
        sharpnessScore: 70.0,
      );

      final stacks = MemorySearchService.buildBurstStacks(service.activeAssets);
      expect(stacks.length, 2);
      final multi = stacks.firstWhere((s) => s.isMultiShot);
      expect(multi.count, 3);
      expect(multi.bestShot.id, crisp.id);
    });

    test('generates local On This Day throwbacks, People clusters, and Offline Places', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      await service.seedSampleHouseholdLibrary();
      final all = service.activeAssets;

      final throwbacks = MemorySearchService.generateThrowbacks(
        all,
        fixedClock.now(),
      );
      expect(
        throwbacks.map((t) => t.headline),
        containsAll(['1 Year Ago Today', '2 Years Ago Today', 'Recent Top Selects']),
      );

      final people = MemorySearchService.buildPeopleClusters(all);
      expect(people.first.name, 'Leo');
      expect(people.any((p) => p.name == 'Barnaby (Dog)'), isTrue);

      // Add a GPS-only photo with no place label to test offline grid bucketing.
      await service.ingestInPlace(
        sourcePath: '/nas/gps_only.jpg',
        fileBytes: Uint8List.fromList([9, 8, 7]),
        exif: const PhotoExifMetadata(latitude: 37.7749, longitude: -122.4194),
      );
      final places = MemorySearchService.buildPlaceClusters(service.activeAssets);
      expect(places.any((p) => p.label == 'Lake Tahoe, CA'), isTrue);
      expect(places.any((p) => p.gridKey == 'geo:37.8,-122.4'), isTrue);
    });

    test('BM25 lexical search + pluggable SigLIP 2 cosine-similarity semantic hook', () async {
      final storage = InMemoryLucidaStorage();
      final embedder = _MockSigLipEmbedder();
      final service = LucidaLibraryService(
        storage: storage,
        embedder: embedder,
        libraryClock: fixedClock,
      );
      await service.seedSampleHouseholdLibrary();

      // Natural language lexical BM25 over OCR + caption
      final ocrHits = MemorySearchService.search(
        assets: service.activeAssets,
        query: 'sourdough flour',
        embedder: embedder,
      );
      expect(ocrHits, isNotEmpty);
      expect(ocrHits.first.asset.title, 'Sourdough Loaf Morning');

      // Pure semantic SigLIP 2 match ("golden retriever" is not in metadata text)
      final semHits = MemorySearchService.search(
        assets: service.activeAssets,
        query: 'golden retriever',
        embedder: embedder,
      );
      expect(semHits, isNotEmpty);
      expect(semHits.first.asset.title, 'Barnaby in the Sunflowers');
      expect(semHits.first.semanticScore, greaterThan(0.95));
    });

    test('non-destructive Film LUT color matrix & edit recipe serialize cleanly', () {
      const recipe = PhotoEditRecipe(
        filmPreset: FilmPreset.ilfordBw,
        cropAspect: CropAspect.square1x1,
        quarterTurns: 5,
        exposure: 0.2,
        warmth: -0.1,
        contrast: 0.3,
        quickCaption: 'Rainy afternoon',
        showDateStamp: true,
      );
      final matrix = recipe.toColorMatrix();
      expect(matrix.length, 20);
      expect(recipe.isDefault, isFalse);

      final roundtrip = PhotoEditRecipe.fromJson(recipe.toJson());
      expect(roundtrip.filmPreset, FilmPreset.ilfordBw);
      expect(roundtrip.cropAspect, CropAspect.square1x1);
      expect(roundtrip.quarterTurns, 1);
      expect(roundtrip.quickCaption, 'Rainy afternoon');
      expect(roundtrip.showDateStamp, isTrue);
    });
  });

  group('Decoupled PunctumTemporis Bridge & .ohbk Backup Serializer', () {
    test('exports lucida_punctum_handoff.v1.json and imports both handoff & native metadata.json', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      await service.seedSampleHouseholdLibrary();

      final exported = PunctumBridge.exportHandoffJson(
        service.activeAssets,
        exportedAt: fixedClock.now(),
        includeGps: false,
      );
      final parsed = jsonDecode(exported) as Map<String, dynamic>;
      expect(parsed['schema'], PunctumBridge.handoffSchema);
      expect(parsed['dayCount'], 3);

      final byDay = parsed['highlightsByDay'] as Map<String, dynamic>;
      expect(byDay.containsKey('2026-06-13'), isTrue);
      // Verify GPS is stripped by default in handoff.
      expect((byDay['2026-06-13'] as Map)['latitude'], isNull);

      // Roundtrip import of Lucida handoff bundle.
      final importedHandoff = PunctumBridge.importSnapshotJson(exported);
      expect(importedHandoff.length, 3);

      // Import of a native PunctumTemporis metadata.json snapshot (`clips` map).
      const nativePunctumJson = '''
{
  "clips": {
    "2026-06-01": [
      {
        "id": "clip-1",
        "date": "2026-06-01",
        "filePath": "/storage/clips/clip-1.mp4",
        "type": "video",
        "createdAt": "2026-06-01T18:00:00.000Z",
        "notes": "Evening porch guitar",
        "locationLabel": "Portland, OR",
        "tags": ["music"],
        "detectedFaces": ["Maya"]
      }
    ],
    "2026-06-02": [
      {
        "id": "clip-2",
        "date": "2026-06-02",
        "filePath": "/storage/clips/clip-2.mp4",
        "type": "photo",
        "createdAt": "2026-06-02T09:00:00.000Z"
      }
    ]
  }
}
''';
      final importedNative = PunctumBridge.importSnapshotJson(nativePunctumJson);
      expect(importedNative.map((d) => d.dayKey), ['2026-06-01', '2026-06-02']);
      expect(importedNative.first.notes, 'Evening porch guitar');

      // Month coverage counts both Lucida highlights (2026-06-13) and imported Punctum days (01, 02).
      final coverage = PunctumBridge.monthCoverage(
        assets: service.activeAssets,
        importedPunctumDays: importedNative.map((d) => d.dayKey).toSet(),
        year: 2026,
        month: 6,
      );
      expect(coverage.totalDays, 30);
      expect(coverage.coveredDayKeys, ['2026-06-01', '2026-06-02', '2026-06-13']);
      expect(coverage.gapDayKeys.length, 27);
    });

    test('LucidaBackupSerializer wraps, describes, and restores full catalog', () async {
      final storageA = InMemoryLucidaStorage();
      final serviceA = LucidaLibraryService(
        storage: storageA,
        libraryClock: fixedClock,
      );
      await serviceA.seedSampleHouseholdLibrary();
      await serviceA.addSmartAlbum(
        name: 'Tahoe Picks',
        queryExpression: 'place == "Lake Tahoe" AND flag == pick',
      );

      final serializerA = LucidaBackupSerializer(
        serviceA,
        backupClock: fixedClock,
      );
      final wrapped = await serializerA.dumpAll();
      final manifest = await serializerA.describeBackup(wrapped);
      expect(manifest.appId, 'lucida');
      expect(manifest.schemaVersion, 1);

      final storageB = InMemoryLucidaStorage();
      final serviceB = LucidaLibraryService(
        storage: storageB,
        libraryClock: fixedClock,
      );
      final serializerB = LucidaBackupSerializer(
        serviceB,
        backupClock: fixedClock,
      );
      await serializerB.restoreAll(wrapped);

      expect(serviceB.activeAssets.length, serviceA.activeAssets.length);
      expect(
        serviceB.smartAlbums.any((a) => a.name == 'Tahoe Picks'),
        isTrue,
      );
    });
  });
}
