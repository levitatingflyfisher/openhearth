import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/services/dam_service.dart';
import 'package:lucida/services/lucida_backup_serializer.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/locked_folder_service.dart';
import 'package:lucida/services/memory_search_service.dart';
import 'package:lucida/services/punctum_bridge.dart';

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  group('System 1: Archive (Out of Sight, Non-Destructive Shelf)', () {
    test('archiving hides from Library, default Search, Burst Stacks, and Memories while preserving file in-place', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final bytes = Uint8List.fromList(utf8.encode('RECEIPT_CLUTTER_BYTES'));
      storage.putVirtualFile('/nas/2025/receipt_scan.jpg', bytes);

      final receipt = (await service.ingestInPlace(
        sourcePath: '/nas/2025/receipt_scan.jpg',
        capturedAt: DateTime.utc(2025, 6, 15, 9, 0), // Exact 1-year throwback
        title: 'Hardware Store Receipt',
        caption: 'Lumber receipt for porch repair',
        burstGroupId: 'burst_receipts',
        rating: 5,
        isFavorite: true,
      ))
          .asset;

      final companion = (await service.ingestInPlace(
        sourcePath: '/nas/2025/lumber_stack.jpg',
        fileBytes: Uint8List.fromList(utf8.encode('LUMBER_2')),
        capturedAt: DateTime.utc(2025, 6, 15, 9, 0, 2),
        title: 'Porch Lumber Stack',
        burstGroupId: 'burst_receipts',
        rating: 4,
      ))
          .asset;

      // Before archiving: visible everywhere.
      expect(service.activeAssets.map((a) => a.id), contains(receipt.id));
      expect(
        MemorySearchService.buildBurstStacks(service.activeAssets)
            .first
            .members
            .length,
        2,
      );
      expect(
        MemorySearchService.buildMemories(
          service.activeAssets,
          fixedClock.now(),
        ).expand((m) => m.assets).map((a) => a.id),
        contains(receipt.id),
      );

      // Archive receipt.
      final archived = await service.archiveAsset(receipt.id);
      expect(archived, isNotNull);
      expect(archived!.isArchived, isTrue);
      expect(archived.archivedAt, isNotNull);
      expect(archived.isDeleted, isFalse);

      // File bytes on storage remain completely intact in-place!
      expect(
        await storage.readSourceFileBytes('/nas/2025/receipt_scan.jpg'),
        bytes,
      );

      // Hidden from main Library grid, Burst Stacks, Memories, and default Search.
      expect(service.activeAssets.map((a) => a.id), isNot(contains(receipt.id)));
      expect(service.archivedAssets.map((a) => a.id), contains(receipt.id));
      expect(service.deletedAssets, isEmpty);

      final stacks = MemorySearchService.buildBurstStacks(service.allNonDeletedAssets);
      expect(
        stacks.expand((s) => s.members).map((a) => a.id),
        isNot(contains(receipt.id)),
      );
      expect(
        stacks.expand((s) => s.members).map((a) => a.id),
        contains(companion.id),
      );

      final memories = MemorySearchService.buildMemories(
        service.allNonDeletedAssets,
        fixedClock.now(),
      );
      expect(
        memories.expand((m) => m.assets).map((a) => a.id),
        isNot(contains(receipt.id)),
      );

      final defaultSearch = MemorySearchService.search(
        assets: service.allNonDeletedAssets,
        query: 'Hardware Store Receipt',
      );
      expect(defaultSearch, isEmpty);

      // Found when explicitly enabling Include Archived or querying archived == true.
      final withArchivedSearch = MemorySearchService.search(
        assets: service.allNonDeletedAssets,
        query: 'Hardware Store Receipt',
        includeArchived: true,
      );
      expect(withArchivedSearch.map((h) => h.asset.id), [receipt.id]);

      final damArchivedSearch = MemorySearchService.search(
        assets: service.allNonDeletedAssets,
        query: 'archived == true',
      );
      expect(damArchivedSearch.map((h) => h.asset.id), [receipt.id]);

      // Restore to Library puts it right back.
      final restored = await service.unarchiveAsset(receipt.id);
      expect(restored!.isArchived, isFalse);
      expect(restored.archivedAt, isNull);
      expect(service.activeAssets.map((a) => a.id), contains(receipt.id));
      expect(service.archivedAssets, isEmpty);
    });

    test('deleting and archiving remain strictly separate states', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final photo = (await service.ingestInPlace(
        sourcePath: '/nas/2026/note.jpg',
        fileBytes: Uint8List.fromList([1, 2, 3]),
        title: 'Whiteboard Diagram',
      ))
          .asset;

      await service.archiveAsset(photo.id);
      expect(service.archivedAssets.length, 1);
      expect(service.deletedAssets, isEmpty);

      await service.softDeleteAsset(photo.id);
      expect(service.archivedAssets, isEmpty);
      expect(service.deletedAssets.length, 1);

      // Restoring from Trash preserves its archived status cleanly.
      await service.restoreAsset(photo.id);
      expect(service.deletedAssets, isEmpty);
      expect(service.archivedAssets.length, 1);
      expect(service.activeAssets, isEmpty);
    });
  });

  group('System 2: Memory Mutes (Suppress from Throwbacks Only)', () {
    test('muting a person suppresses ONLY Memories while keeping photos in Library & Search', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      await service.seedSampleHouseholdLibrary();

      // Before mute: Leo appears in "1 Year Ago Today" & "2 Years Ago Today".
      final before = MemorySearchService.buildMemories(
        service.activeAssets,
        fixedClock.now(),
        muteConfig: service.memoryMutes,
      );
      expect(
        before.expand((m) => m.assets).any((a) => a.people.contains('Leo')),
        isTrue,
      );

      await service.setPersonMutedInMemories('leo', true); // case-insensitive

      // After mute: zero Leo photos in Memories, but ALL Leo photos remain in Library & Search!
      final after = MemorySearchService.buildMemories(
        service.activeAssets,
        fixedClock.now(),
        muteConfig: service.memoryMutes,
      );
      expect(
        after.expand((m) => m.assets).any((a) => a.people.contains('Leo')),
        isFalse,
      );
      expect(
        service.activeAssets.any((a) => a.people.contains('Leo')),
        isTrue,
      );
      final searchHits = MemorySearchService.search(
        assets: service.allNonDeletedAssets,
        query: 'Leo',
      );
      expect(searchHits, isNotEmpty);
    });

    test('muting a date range suppresses exact dates AND yearly anniversaries when enabled', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final novClock = Clock.fixed(DateTime.utc(2026, 11, 12, 10, 0));

      final nov2024 = (await service.ingestInPlace(
        sourcePath: '/nas/2024/nov12.jpg',
        fileBytes: Uint8List.fromList([11]),
        capturedAt: DateTime.utc(2024, 11, 12, 15, 0),
        title: 'Painful Week 2024',
        rating: 5,
      ))
          .asset;

      final nov2023 = (await service.ingestInPlace(
        sourcePath: '/nas/2023/nov12.jpg',
        fileBytes: Uint8List.fromList([12]),
        capturedAt: DateTime.utc(2023, 11, 12, 15, 0),
        title: 'Earlier Year Same Calendar Week',
        rating: 5,
      ))
          .asset;

      final nov2025Safe = (await service.ingestInPlace(
        sourcePath: '/nas/2025/nov15.jpg',
        fileBytes: Uint8List.fromList([13]),
        capturedAt: DateTime.utc(2025, 11, 15, 15, 0), // within +-3 days
        title: 'This Week Past Safe',
        rating: 4,
      ))
          .asset;

      // 1. Mute Nov 10-14, 2024 with muteAnniversaries = false (exact dates only).
      final exactRange = await service.addMutedDateRange(
        label: 'Nov 2024 Exact',
        startDay: '2024-11-10',
        endDay: '2024-11-14',
        muteAnniversaries: false,
      );

      final exactMemories = MemorySearchService.buildMemories(
        service.activeAssets,
        novClock.now(),
        muteConfig: service.memoryMutes,
      );
      final exactIds = exactMemories.expand((m) => m.assets).map((a) => a.id).toSet();
      expect(exactIds, isNot(contains(nov2024.id)));
      expect(exactIds, contains(nov2023.id)); // Different year still surfaces
      expect(exactIds, contains(nov2025Safe.id));

      // 2. Replace with muteAnniversaries = true -> suppresses 2024 AND 2023 MM-DD anniversary!
      await service.removeMutedDateRange(exactRange.id);
      await service.addMutedDateRange(
        label: 'Hard Week + Anniversaries',
        startDay: '2024-11-10',
        endDay: '2024-11-14',
        muteAnniversaries: true,
      );

      final annivMemories = MemorySearchService.buildMemories(
        service.activeAssets,
        novClock.now(),
        muteConfig: service.memoryMutes,
      );
      final annivIds = annivMemories.expand((m) => m.assets).map((a) => a.id).toSet();
      expect(annivIds, isNot(contains(nov2024.id)));
      expect(annivIds, isNot(contains(nov2023.id)));
      expect(annivIds, contains(nov2025Safe.id));

      // Still completely browsable in Library and Search!
      expect(service.activeAssets.map((a) => a.id), containsAll([nov2024.id, nov2023.id]));
    });

    test('muting an individual photo suppresses ONLY Memories and survives .ohbk backup roundtrip', () async {
      final storageA = InMemoryLucidaStorage();
      final serviceA = LucidaLibraryService(
        storage: storageA,
        libraryClock: fixedClock,
      );
      final throwbackPhoto = (await serviceA.ingestInPlace(
        sourcePath: '/nas/2025/t.jpg',
        fileBytes: Uint8List.fromList([42]),
        capturedAt: DateTime.utc(2025, 6, 15, 11, 0),
        title: 'Garden Bench',
        rating: 5,
      ))
          .asset;

      await serviceA.setAssetMutedInMemories(throwbackPhoto.id, true);
      await serviceA.setPersonMutedInMemories('Jordan', true);
      await serviceA.addMutedDateRange(
        label: 'Winter Move',
        startDay: '2024-12-28',
        endDay: '2025-01-03',
        muteAnniversaries: true,
      );

      // Verify year-wrapping anniversary range works cleanly too.
      expect(
        serviceA.memoryMutes.mutedDateRanges.first
            .matchesDate(DateTime.utc(2026, 1, 2)),
        isTrue,
      );
      expect(
        serviceA.memoryMutes.mutedDateRanges.first
            .matchesDate(DateTime.utc(2026, 7, 1)),
        isFalse,
      );

      expect(
        MemorySearchService.buildMemories(
          serviceA.activeAssets,
          fixedClock.now(),
          muteConfig: serviceA.memoryMutes,
        ),
        isEmpty,
      );
      expect(serviceA.activeAssets.map((a) => a.id), contains(throwbackPhoto.id));

      // Backup & restore roundtrip preserves all Memory Mutes!
      final serializerA = LucidaBackupSerializer(serviceA, backupClock: fixedClock);
      final wrapped = await serializerA.dumpAll();

      final storageB = InMemoryLucidaStorage();
      final serviceB = LucidaLibraryService(
        storage: storageB,
        libraryClock: fixedClock,
      );
      final serializerB = LucidaBackupSerializer(serviceB, backupClock: fixedClock);
      await serializerB.restoreAll(wrapped);

      expect(serviceB.memoryMutes.isAssetDirectlyMuted(throwbackPhoto.id), isTrue);
      expect(serviceB.memoryMutes.isPersonMuted('Jordan'), isTrue);
      expect(serviceB.memoryMutes.mutedDateRanges.length, 1);
      expect(serviceB.memoryMutes.mutedDateRanges.first.label, 'Winter Move');
    });
  });

  group('System 3: Locked Folder (AEAD Crypto, Zero Leakage & 6-Surface Isolation)', () {
    test('PIN setup validates length, wrong PIN rejected, AEAD roundtrip, 1-bit tamper rejected, zero plaintext leak', () async {
      final storage = InMemoryLucidaStorage();
      final lib = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final locked = LockedFolderService(
        storage: storage,
        lockedClock: fixedClock,
      );

      // Rejects PIN shorter than 4 chars.
      await expectLater(
        () => locked.setupPassphrase('123'),
        throwsArgumentError,
      );

      const secretPin = '8492-hearth-secret';
      await locked.setupPassphrase(secretPin);
      expect(locked.isConfigured, isTrue);
      expect(locked.isUnlocked, isTrue);

      // Lock and verify wrong PIN returns false cleanly without unlocking.
      locked.lock();
      expect(locked.isUnlocked, isFalse);
      expect(await locked.unlock('0000-wrong'), isFalse);
      expect(locked.isUnlocked, isFalse);

      // Unlock with right PIN.
      expect(await locked.unlock(secretPin), isTrue);
      expect(locked.isUnlocked, isTrue);

      // Ingest a sensitive passport photo with real bytes and rich metadata.
      final secretBytes = Uint8List.fromList(
        utf8.encode('RAW_PASSPORT_SCAN_PAYLOAD_XY998877'),
      );
      storage.putVirtualFile('/nas/private/passport_2026.jpg', secretBytes);

      final passport = (await lib.ingestInPlace(
        sourcePath: '/nas/private/passport_2026.jpg',
        capturedAt: DateTime.utc(2025, 6, 15, 10, 0),
        title: 'US Passport Scan SecretTitle',
        caption: 'Passport number 998877665 SecretCaption',
        people: const ['SecretPerson'],
        tags: const ['identity/passport_secret'],
        rating: 5,
        isFavorite: true,
        clearance: PhotoClearance.privateVault,
        punctumHighlight: true,
        ocrText: 'PASSPORT_OCR_TOKEN_Z123',
        exif: const PhotoExifMetadata(
          placeLabel: 'SecretConsulate',
          latitude: 45.5,
          longitude: -122.6,
        ),
      ))
          .asset;

      // Move into Locked Folder and scrub from open catalog.
      await locked.lockAsset(passport, removeOpenBytes: true);
      await lib.removeAssetForLockedFolder(passport.id);

      // Open source bytes were removed from open storage!
      expect(
        await storage.readSourceFileBytes('/nas/private/passport_2026.jpg'),
        isNull,
      );

      // ZERO PLAINTEXT LEAKAGE ON DISK: scan catalog.json AND every locked blob!
      final catalogText = (await storage.readCatalogJson()) ?? '';
      final allRawBuffers = <String>[
        catalogText,
        for (final b in storage.lockedBlobs.values)
          String.fromCharCodes(b),
      ];
      final combinedOnDisk = allRawBuffers.join('\n');
      for (final sensitive in [
        secretPin,
        'SecretTitle',
        'SecretCaption',
        'SecretPerson',
        'passport_secret',
        'PASSPORT_OCR_TOKEN_Z123',
        'SecretConsulate',
        'RAW_PASSPORT_SCAN_PAYLOAD_XY998877',
      ]) {
        expect(
          combinedOnDisk.contains(sensitive),
          isFalse,
          reason: 'Sensitive token "$sensitive" must never appear in plaintext on disk!',
        );
      }

      // 1-TAP FOLIO VITAL HANDOFF works cleanly when unlocked.
      final folioExport = await locked.buildFolioVitalExport(passport.id);
      expect(folioExport.schema, FolioVitalHandoff.handoffSchema);
      expect(folioExport.suggestedCategory, 'identity');
      expect(folioExport.suggestedTitle, 'US Passport Scan SecretTitle');
      expect(
        folioExport.sha256Hex,
        LucidaLibraryService.computeSha256(secretBytes),
      );
      expect(folioExport.contentBytes, secretBytes);

      // 1-BIT TAMPER REJECTION: flip 1 bit in the encrypted .lclock blob!
      final blobKey = LockedFolderService.blobStorageKey(passport.id);
      final originalBlob = Uint8List.fromList(storage.lockedBlobs[blobKey]!);
      final tamperedBlob = Uint8List.fromList(originalBlob);
      tamperedBlob[tamperedBlob.length - 1] ^= 0x01;
      storage.lockedBlobs[blobKey] = tamperedBlob;

      await expectLater(
        () => locked.decryptLockedAsset(passport.id),
        throwsA(isA<LockedFolderIntegrityException>()),
      );

      // AAD SWAP REJECTION: put original valid blob under a different asset ID!
      storage.lockedBlobs[blobKey] = originalBlob;
      storage.lockedBlobs[LockedFolderService.blobStorageKey('swapped-id')] =
          Uint8List.fromList(originalBlob);
      await expectLater(
        () => locked.decryptLockedAsset('swapped-id'),
        throwsA(isA<LockedFolderIntegrityException>()),
      );
      storage.lockedBlobs.remove(LockedFolderService.blobStorageKey('swapped-id'));

      // RESTORE TO LIBRARY decrypts, restores open bytes, and shreds .lclock blob!
      final restored = await locked.unlockAndRestoreAsset(
        passport.id,
        restoreOpenBytes: true,
      );
      expect(restored.asset.title, 'US Passport Scan SecretTitle');
      expect(restored.bytes, secretBytes);
      expect(storage.lockedBlobs.containsKey(blobKey), isFalse);
      expect(
        await storage.readSourceFileBytes('/nas/private/passport_2026.jpg'),
        secretBytes,
      );

      await lib.restoreAssetFromLockedFolder(
        restored.asset,
        bytes: restored.bytes,
      );
      expect(lib.activeAssets.map((a) => a.id), contains(passport.id));
    });

    test('HARD ISOLATION INVARIANT: locked items NEVER appear across ALL 6 open surfaces', () async {
      final storage = InMemoryLucidaStorage();
      final lib = LucidaLibraryService(
        storage: storage,
        libraryClock: fixedClock,
      );
      final locked = LockedFolderService(
        storage: storage,
        lockedClock: fixedClock,
      );

      await lib.seedSampleHouseholdLibrary();
      await locked.setupPassphrase('7744');

      // Ingest a photo with Private clearance, people, GPS, Punctum flag, and exact throwback date.
      final sensitive = (await lib.ingestInPlace(
        sourcePath: '/nas/private/medical_card.jpg',
        fileBytes: Uint8List.fromList(utf8.encode('MEDICAL_RECORD_BYTES')),
        capturedAt: DateTime.utc(2025, 6, 15, 10, 0),
        title: 'Secret Medical Record',
        caption: 'Confidential card',
        people: const ['SecretPatient'],
        tags: const ['medical/private'],
        rating: 5,
        isFavorite: true,
        clearance: PhotoClearance.privateVault,
        punctumHighlight: true,
        exif: const PhotoExifMetadata(
          placeLabel: 'Secret Clinic',
          latitude: 40.0,
          longitude: -105.0,
        ),
      ))
          .asset;

      await locked.lockAsset(sensitive, removeOpenBytes: true);
      await lib.removeAssetForLockedFolder(sensitive.id);
      locked.lock();

      // Also build a defense-in-depth list containing a direct `isLocked: true` copy!
      final poisonedInput = [
        ...lib.allNonDeletedAssets,
        sensitive.copyWith(isLocked: true),
      ];

      // 1. Main Library grid (timeline + burst stacks)
      expect(lib.activeAssets.any((a) => a.id == sensitive.id), isFalse);
      for (final zoom in TimelineZoomLevel.values) {
        final sections = MemorySearchService.groupTimeline(poisonedInput, zoom);
        expect(
          sections.expand((s) => s.assets).any((a) => a.id == sensitive.id),
          isFalse,
        );
      }
      final stacks = MemorySearchService.buildBurstStacks(poisonedInput);
      expect(
        stacks.expand((s) => s.members).any((a) => a.id == sensitive.id),
        isFalse,
      );

      // 2. Search results (even with includeArchived: true!)
      final searchDefault = MemorySearchService.search(
        assets: poisonedInput,
        query: 'Secret Medical Record',
        includeArchived: false,
      );
      expect(searchDefault.any((h) => h.asset.id == sensitive.id), isFalse);
      final searchWithArchived = MemorySearchService.search(
        assets: poisonedInput,
        query: 'Secret Medical Record',
        includeArchived: true,
      );
      expect(searchWithArchived.any((h) => h.asset.id == sensitive.id), isFalse);
      final searchUnique = MemorySearchService.search(
        assets: poisonedInput,
        query: 'SecretPatient',
        includeArchived: true,
      );
      expect(searchUnique, isEmpty);

      // 3. Dynamic Smart Albums (including Private Vault Only!)
      for (final album in lib.smartAlbums) {
        final matches = DamService.filterByQuery(
          poisonedInput,
          album.queryExpression,
        );
        expect(
          matches.any((a) => a.id == sensitive.id),
          isFalse,
          reason: 'Locked item must NEVER match Smart Album "${album.name}"',
        );
      }
      expect(
        DamService.matches(
          sensitive.copyWith(isLocked: true),
          'clearance == privateVault',
        ),
        isFalse,
      );

      // 4. People & Pets clusters AND Offline Places clusters
      final people = MemorySearchService.buildPeopleClusters(poisonedInput);
      expect(people.any((p) => p.name == 'SecretPatient'), isFalse);
      final places = MemorySearchService.buildPlaceClusters(poisonedInput);
      expect(places.any((p) => p.label == 'Secret Clinic'), isFalse);

      // 5. "On This Day" / Throwback Memories
      final memories = MemorySearchService.buildMemories(
        poisonedInput,
        fixedClock.now(),
      );
      expect(
        memories.expand((m) => m.assets).any((a) => a.id == sensitive.id),
        isFalse,
      );

      // 6. PunctumTemporis handoff exports & month coverage
      final punctumJson = PunctumBridge.exportHandoffJson(
        poisonedInput,
        exportedAt: fixedClock.now(),
      );
      expect(punctumJson, isNot(contains(sensitive.id)));
      expect(punctumJson, isNot(contains('Secret Medical Record')));
      final coverage = PunctumBridge.monthCoverage(
        assets: [sensitive.copyWith(isLocked: true)],
        importedPunctumDays: const {},
        year: 2025,
        month: 6,
      );
      expect(coverage.coveredDayKeys, isEmpty);
    });

    test('.ohbk backup roundtrip preserves encrypted Locked Folder blobs even while locked', () async {
      final storageA = InMemoryLucidaStorage();
      final libA = LucidaLibraryService(
        storage: storageA,
        libraryClock: fixedClock,
      );
      final lockedA = LockedFolderService(
        storage: storageA,
        lockedClock: fixedClock,
      );

      await lockedA.setupPassphrase('4242');
      final secretBytes = Uint8List.fromList(utf8.encode('SURPRISE_GIFT_PHOTO'));
      storageA.putVirtualFile('/nas/gift.jpg', secretBytes);
      final gift = (await libA.ingestInPlace(
        sourcePath: '/nas/gift.jpg',
        title: 'Anniversary Gift Box',
      ))
          .asset;

      await lockedA.lockAsset(gift, removeOpenBytes: true);
      await libA.removeAssetForLockedFolder(gift.id);
      lockedA.lock(); // Lock before backup!

      final serializerA = LucidaBackupSerializer(
        libA,
        lockedFolder: lockedA,
        backupClock: fixedClock,
      );
      final backupBytes = await serializerA.dumpAll();

      // Restore onto fresh storage B!
      final storageB = InMemoryLucidaStorage();
      final libB = LucidaLibraryService(
        storage: storageB,
        libraryClock: fixedClock,
      );
      final lockedB = LockedFolderService(
        storage: storageB,
        lockedClock: fixedClock,
      );
      final serializerB = LucidaBackupSerializer(
        libB,
        lockedFolder: lockedB,
        backupClock: fixedClock,
      );

      await serializerB.restoreAll(backupBytes);
      expect(lockedB.isConfigured, isTrue);
      expect(lockedB.isUnlocked, isFalse);
      expect(lockedB.lockedItemCount, 1);

      expect(await lockedB.unlock('9999'), isFalse);
      expect(await lockedB.unlock('4242'), isTrue);
      expect(lockedB.lockedEntries.length, 1);
      expect(lockedB.lockedEntries.first.asset.title, 'Anniversary Gift Box');

      final decrypted = await lockedB.decryptLockedAsset(gift.id);
      expect(decrypted.bytes, secretBytes);
    });
  });

  group('Brand Firewall & Banned Tokens Audit', () {
    test('lib/ contains ZERO reserved brand words and ZERO banned tokens', () {
      final dartFiles = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();
      expect(dartFiles, isNotEmpty);

      final bannedPatterns = <String, RegExp>{
        'Heirloom': RegExp(r'\bHeirloom\b', caseSensitive: false),
        'Heritage': RegExp(r'\bHeritage\b', caseSensitive: false),
        'em-dash': RegExp('—'),
        'quiet/quietly': RegExp(r'\bquiet(ly)?\b', caseSensitive: false),
        'seam': RegExp(r'\bseam\b', caseSensitive: false),
        'smoke test': RegExp(r'smoke\s+test', caseSensitive: false),
      };

      for (final file in dartFiles) {
        final content = file.readAsStringSync();
        for (final entry in bannedPatterns.entries) {
          expect(
            entry.value.hasMatch(content),
            isFalse,
            reason: 'Found banned token (${entry.key}) in ${file.path}',
          );
        }
      }
    });
  });
}
