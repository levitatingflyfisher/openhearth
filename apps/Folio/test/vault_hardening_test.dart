import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models/vault_document.dart';
import 'package:folio/services/folio_backup_serializer.dart';
import 'package:folio/services/ocr_extractor.dart';
import 'package:folio/services/vault_key_store.dart';
import 'package:folio/services/vault_service.dart';
import 'package:folio/services/vault_storage.dart';
import 'package:folio/state/folio_providers.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 12, 0, 0));

  group('OH-P03: Two-tier envelope key model & zero SharedPreferences plaintext key', () {
    test(
      'fresh vault adds docs without recovery words, writes zero key to SharedPreferences, configures 12-word phrase, restarts, and decrypts all docs',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final storage = InMemoryVaultStorage();
        final vaultKeyStore = InMemoryVaultKeyStore();
        final secureKeyStore = InMemorySecureKeyStore();

        ProviderContainer buildContainer({VaultKeyStore? keyStoreOverride}) {
          return ProviderContainer(
            overrides: [
              sanctuaryAppDomainProvider.overrideWithValue(VaultService.appDomain),
              sanctuaryBackupConfigProvider.overrideWithValue(folioBackupConfig),
              backupSerializerProvider.overrideWith(
                (ref) => ref.watch(folioBackupSerializerProvider),
              ),
              secureKeyStoreProvider.overrideWithValue(secureKeyStore),
              vaultKeyStoreProvider.overrideWithValue(
                keyStoreOverride ?? vaultKeyStore,
              ),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              vaultStorageProvider.overrideWithValue(storage),
              folioClockProvider.overrideWithValue(fixedClock),
            ],
          );
        }

        // (a) Fresh launch WITHOUT recovery words: add two documents.
        final container1 = buildContainer();
        addTearDown(container1.dispose);

        await container1.read(folioVaultProvider.notifier).initialize();
        final initialState = container1.read(folioVaultProvider);
        expect(initialState.isUnlocked, isTrue);
        expect(initialState.error, isNull);

        final pdfPayload = Uint8List.fromList(
          latin1.encode('%PDF-1.4\n% Original Passport Scan Binary\n%%EOF\n'),
        );
        final doc1 = await container1.read(folioVaultProvider.notifier).addDocument(
              title: 'Family Passport',
              category: DocumentCategory.identityPassports,
              contentBytes: pdfPayload,
              fileName: 'passport.pdf',
              mimeType: 'application/pdf',
              ocrText: 'Passport No X99887766 valid through 2032',
            );
        final notePayload = Uint8List.fromList(utf8.encode('Home policy #HO-8812'));
        final doc2 = await container1.read(folioVaultProvider.notifier).addDocument(
              title: 'Home Insurance Policy',
              category: DocumentCategory.insuranceLegal,
              contentBytes: notePayload,
              fileName: 'home_policy.txt',
              mimeType: 'text/plain',
            );

        // (b) Assert zero plaintext key was written to SharedPreferences, and DEK lives in VaultKeyStore.
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('folio.local_vault_key.v1'), isFalse);
        expect(prefs.getKeys(), isEmpty);
        final storedDek = await vaultKeyStore.readVaultDek();
        expect(storedDek, isNotNull);
        expect(storedDek!.length, 32);

        // (c) User sets up a 12-word recovery phrase via sanctuary_auth_core.
        final phrase =
            await container1.read(authNotifierProvider.notifier).generateSeedPhrase();
        await container1
            .read(authNotifierProvider.notifier)
            .confirmSeedAcknowledged(reEntryPhrase: phrase);
        await container1.read(folioVaultProvider.notifier).syncRecoveryKeyWrap();

        // Wrapped DEK envelope is now persisted on vault storage.
        expect(storage.debugRawBytes(VaultService.dekWrapStorageKey), isNotNull);
        expect(prefs.containsKey('folio.local_vault_key.v1'), isFalse);

        // (d) Simulate full app restart (new ProviderContainer, same storage + keystores).
        container1.dispose();
        final container2 = buildContainer();
        addTearDown(container2.dispose);

        await container2.read(folioVaultProvider.notifier).initialize();
        final restartedState = container2.read(folioVaultProvider);

        // (e) Existing vault unlocks cleanly and decrypts all documents with zero error.
        expect(restartedState.isUnlocked, isTrue);
        expect(restartedState.error, isNull);
        expect(restartedState.documents, hasLength(2));
        expect(
          await container2.read(folioVaultProvider.notifier).readDocumentBytes(doc1.id),
          equals(pdfPayload),
        );
        expect(
          await container2.read(folioVaultProvider.notifier).readDocumentBytes(doc2.id),
          equals(notePayload),
        );
        expect(
          container2.read(vaultServiceProvider).documentById(doc1.id)!.ocrText,
          contains('X99887766'),
        );

        // (f) Bonus: even if local VaultKeyStore is empty, recovery phrase unwraps dek_wrap.flv1.
        container2.dispose();
        final emptyLocalKeyStore = InMemoryVaultKeyStore();
        final container3 = buildContainer(keyStoreOverride: emptyLocalKeyStore);
        addTearDown(container3.dispose);

        await container3.read(folioVaultProvider.notifier).initialize();
        expect(container3.read(folioVaultProvider).isUnlocked, isTrue);
        expect(
          await container3.read(folioVaultProvider.notifier).readDocumentBytes(doc1.id),
          equals(pdfPayload),
        );
        expect(await emptyLocalKeyStore.readVaultDek(), equals(storedDek));
      },
    );

    test(
      'migrates legacy SharedPreferences key into VaultKeyStore and immediately deletes plaintext entry',
      () async {
        final legacyKey = Uint8List.fromList(List<int>.generate(32, (i) => i + 10));
        SharedPreferences.setMockInitialValues(<String, Object>{
          'folio.local_vault_key.v1': base64Encode(legacyKey),
        });

        final storage = InMemoryVaultStorage();
        final seedVault = VaultService(storage: storage, vaultClock: fixedClock);
        await seedVault.unlockWithDek(legacyKey);
        final legacyPayload = Uint8List.fromList(utf8.encode('Legacy deed record'));
        final legacyDoc = await seedVault.addDocument(
          title: 'Property Deed',
          category: DocumentCategory.homeWarranties,
          contentBytes: legacyPayload,
          fileName: 'deed.txt',
          mimeType: 'text/plain',
        );
        seedVault.lock();

        final vaultKeyStore = InMemoryVaultKeyStore();
        final container = ProviderContainer(
          overrides: [
            sanctuaryAppDomainProvider.overrideWithValue(VaultService.appDomain),
            sanctuaryBackupConfigProvider.overrideWithValue(folioBackupConfig),
            backupSerializerProvider.overrideWith(
              (ref) => ref.watch(folioBackupSerializerProvider),
            ),
            secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
            vaultKeyStoreProvider.overrideWithValue(vaultKeyStore),
            vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
            vaultStorageProvider.overrideWithValue(storage),
            folioClockProvider.overrideWithValue(fixedClock),
          ],
        );
        addTearDown(container.dispose);

        await container.read(folioVaultProvider.notifier).initialize();

        // Plaintext key is migrated to secure storage and deleted from SharedPreferences.
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('folio.local_vault_key.v1'), isFalse);
        expect(await vaultKeyStore.readVaultDek(), equals(legacyKey));
        expect(container.read(folioVaultProvider).isUnlocked, isTrue);
        expect(
          await container.read(folioVaultProvider.notifier).readDocumentBytes(legacyDoc.id),
          equals(legacyPayload),
        );
      },
    );

    test('re-wrapping DEK under rotated recovery words preserves document access and rejects old words', () async {
      final storage = InMemoryVaultStorage();
      final vault = VaultService(storage: storage, vaultClock: fixedClock);
      final dek = Uint8List.fromList(List<int>.generate(32, (i) => 200 - i));
      await vault.unlockWithDek(dek);

      final payload = Uint8List.fromList(utf8.encode('Family trust schedule'));
      final doc = await vault.addDocument(
        title: 'Family Trust',
        category: DocumentCategory.insuranceLegal,
        contentBytes: payload,
        fileName: 'trust.txt',
        mimeType: 'text/plain',
      );

      final phrase1 = OpenHearthMnemonic.generate();
      final seed1 = await OpenHearthMnemonic.deriveSeed(phrase1);
      final kek1 = (await KeyDerivation.fromSeed(seed1, appDomain: VaultService.appDomain))
          .masterEncryptionKey;
      await vault.wrapActiveDekWithKek(kek1);

      final phrase2 = OpenHearthMnemonic.generate();
      final seed2 = await OpenHearthMnemonic.deriveSeed(phrase2);
      final kek2 = (await KeyDerivation.fromSeed(seed2, appDomain: VaultService.appDomain))
          .masterEncryptionKey;
      await vault.wrapActiveDekWithKek(kek2);
      vault.lock();

      // Old phrase is rejected.
      final wrongReopen = VaultService(storage: storage, vaultClock: fixedClock);
      await expectLater(
        wrongReopen.unlockWithRecoveryWords(phrase1),
        throwsA(isA<VaultIntegrityException>()),
      );

      // New phrase unlocks and decrypts existing document cleanly.
      final validReopen = VaultService(storage: storage, vaultClock: fixedClock);
      await validReopen.unlockWithRecoveryWords(phrase2);
      expect(await validReopen.readDocumentBytes(doc.id), equals(payload));
    });
  });

  group('OH-P04: >10 MiB chunked OHBK v3 binary archive & atomic staged restore', () {
    test(
      'exports and restores >10 MiB raw PDF binary vault via ChunkedGhostBackup + VaultArchiveCodec with zero base64 inflation',
      () async {
        final tempRoot = await Directory.systemTemp.createTemp('folio_p04_large_');
        addTearDown(() async {
          if (await tempRoot.exists()) {
            await tempRoot.delete(recursive: true);
          }
        });

        final srcDir = Directory('${tempRoot.path}${Platform.pathSeparator}src_vault');
        final dstDir = Directory('${tempRoot.path}${Platform.pathSeparator}dst_vault');
        final srcStorage = FileVaultStorage(directoryProvider: () async => srcDir);
        final dstStorage = FileVaultStorage(directoryProvider: () async => dstDir);

        final srcVault = VaultService(storage: srcStorage, vaultClock: fixedClock);
        await srcVault.unlockWithDek(Uint8List.fromList(List.filled(32, 17)));

        // Create two raw binary PDFs totaling >11 MiB (exceeding GhostBackup's 10 MiB hard cap).
        Uint8List makeLargeBinaryPdf(int totalBytes, int seedByte) {
          final header = latin1.encode('%PDF-1.4\n% Large binary scan payload\n');
          final footer = latin1.encode('\n%%EOF\n');
          final out = Uint8List(totalBytes);
          out.setRange(0, header.length, header);
          for (var i = header.length; i < totalBytes - footer.length; i++) {
            out[i] = (seedByte + (i * 31)) & 0xFF;
          }
          out.setRange(totalBytes - footer.length, totalBytes, footer);
          return out;
        }

        final pdfA = makeLargeBinaryPdf(6 * 1024 * 1024, 0x2A); // 6 MiB
        final pdfB = makeLargeBinaryPdf(5 * 1024 * 1024 + 512 * 1024, 0x5C); // 5.5 MiB
        const totalRawBytes = 6 * 1024 * 1024 + 5 * 1024 * 1024 + 512 * 1024;

        final docA = await srcVault.addDocument(
          title: 'Full Mortgage Packet',
          category: DocumentCategory.homeWarranties,
          contentBytes: pdfA,
          fileName: 'mortgage_packet.pdf',
          mimeType: 'application/pdf',
          ocrText: 'Closing disclosure and deed of trust',
        );
        final docB = await srcVault.addDocument(
          title: 'Medical Imaging Archive',
          category: DocumentCategory.medicalSchool,
          contentBytes: pdfB,
          fileName: 'imaging_archive.pdf',
          mimeType: 'application/pdf',
          ocrText: 'Annual physical imaging summary',
        );

        final backupKey = Uint8List.fromList(List<int>.generate(32, (i) => i + 3));
        final cipher = EnvelopeCipher();
        final srcSerializer = FolioBackupSerializer(srcVault, backupClock: fixedClock);

        // 1. Canonical streaming OHBK v3 export via ChunkedGhostBackup + VaultArchiveCodec.
        final encryptedOhbk = await srcSerializer.exportChunkedOhbkBytes(
          backupKey,
          cipher,
        );
        expect(ChunkedGhostBackup.isChunkedOhbk(encryptedOhbk), isTrue);
        expect(encryptedOhbk.length, greaterThan(10 * 1024 * 1024));
        // Confirm zero 33% base64 inflation (overhead is tiny chunk framing + manifest).
        expect(encryptedOhbk.length, lessThan(totalRawBytes + 512 * 1024));

        // 2. Also confirm BackupRepository automatically uses OHBK v3 above 10 MiB.
        final repo = BackupRepository(
          srcSerializer,
          cipher,
          aadContext: FolioBackupSerializer.defaultAadContext,
        );
        final repoBlob = await repo.export(backupKey);
        expect(ChunkedGhostBackup.isChunkedOhbk(repoBlob), isTrue);
        final openedPlain = await repo.open(repoBlob, backupKey);
        final manifest = await srcSerializer.describeBackup(openedPlain);
        expect(manifest.appId, 'folio');
        expect(manifest.schemaVersion, 1);
        expect(manifest.tableCounts['documents'], 2);

        // 3. Stream-restore into a fresh vault directory and verify byte-for-byte integrity.
        final dstVault = VaultService(storage: dstStorage, vaultClock: fixedClock);
        await dstVault.unlockWithDek(Uint8List.fromList(List.filled(32, 83)));
        final dstSerializer = FolioBackupSerializer(dstVault, backupClock: fixedClock);

        await dstSerializer.importChunkedOhbkStream(
          Stream<List<int>>.value(encryptedOhbk),
          backupKey,
          cipher,
        );

        expect(dstVault.activeDocuments, hasLength(2));
        expect(await dstVault.readDocumentBytes(docA.id), equals(pdfA));
        expect(await dstVault.readDocumentBytes(docB.id), equals(pdfB));
        expect(
          await dstVault.readDocumentOcrText(docA.id),
          'Closing disclosure and deed of trust',
        );
      },
    );

    test(
      'corrupt or truncated mid-restore failure leaves live FileVaultStorage directory 100% intact',
      () async {
        final tempRoot = await Directory.systemTemp.createTemp('folio_p04_atomic_');
        addTearDown(() async {
          if (await tempRoot.exists()) {
            await tempRoot.delete(recursive: true);
          }
        });

        final liveDir = Directory('${tempRoot.path}${Platform.pathSeparator}live_vault');
        final liveStorage = FileVaultStorage(directoryProvider: () async => liveDir);
        final liveDek = Uint8List.fromList(List.filled(32, 41));
        final liveVault = VaultService(storage: liveStorage, vaultClock: fixedClock);
        await liveVault.unlockWithDek(liveDek);

        final liveBytes1 = Uint8List.fromList(utf8.encode('LIVE PASSPORT ORIGINAL DATA'));
        final liveBytes2 = Uint8List.fromList(utf8.encode('LIVE TAX RETURN 2025'));
        final liveDoc1 = await liveVault.addDocument(
          title: 'Live Passport',
          category: DocumentCategory.identityPassports,
          contentBytes: liveBytes1,
          fileName: 'live_passport.txt',
          mimeType: 'text/plain',
        );
        final liveDoc2 = await liveVault.addDocument(
          title: 'Live Tax Return',
          category: DocumentCategory.taxFinance,
          contentBytes: liveBytes2,
          fileName: 'live_tax.txt',
          mimeType: 'text/plain',
        );

        // Build a valid backup from a separate vault, then truncate it mid-stream.
        final otherVault = VaultService(
          storage: InMemoryVaultStorage(),
          vaultClock: fixedClock,
        );
        await otherVault.unlockWithDek(Uint8List.fromList(List.filled(32, 99)));
        await otherVault.addDocument(
          title: 'Replacement Doc 1',
          category: DocumentCategory.signedForms,
          contentBytes: Uint8List.fromList(List<int>.filled(32 * 1024, 0x42)),
          fileName: 'rep1.bin',
          mimeType: 'application/octet-stream',
        );
        await otherVault.addDocument(
          title: 'Replacement Doc 2',
          category: DocumentCategory.signedForms,
          contentBytes: Uint8List.fromList(List<int>.filled(32 * 1024, 0x43)),
          fileName: 'rep2.bin',
          mimeType: 'application/octet-stream',
        );

        final backupKey = Uint8List.fromList(List.filled(32, 55));
        final cipher = EnvelopeCipher();
        final validBackup = await FolioBackupSerializer(
          otherVault,
          backupClock: fixedClock,
        ).exportChunkedOhbkBytes(
          backupKey,
          cipher,
          chunkSize: 8 * 1024,
        );

        // 1. Truncated stream mid-way through encrypted chunks.
        final truncated = Uint8List.sublistView(validBackup, 0, validBackup.length ~/ 2);
        final liveSerializer = FolioBackupSerializer(liveVault, backupClock: fixedClock);
        await expectLater(
          liveSerializer.importChunkedOhbkBytes(truncated, backupKey, cipher),
          throwsA(isA<BackupFormatException>()),
        );

        // 2. Corrupt OHVA archive where a blob fails SHA-256 verification against manifest.
        final badArchiveBytes = BytesBuilder(copy: false);
        await for (final chunk in VaultArchiveCodec.encodeStream(
          manifest: <String, Object?>{
            'app': FolioBackupSerializer.appId,
            'schemaVersion': 1,
            'createdAt': fixedClock.now().toUtc().toIso8601String(),
            'documents': [
              VaultDocument(
                id: 'tampered-doc',
                title: 'Tampered Doc',
                category: DocumentCategory.identityPassports,
                fileName: 'tampered.txt',
                mimeType: 'text/plain',
                byteLength: 5,
                sha256Hex: '0000000000000000000000000000000000000000000000000000000000000000',
                createdAt: fixedClock.now().toUtc(),
                updatedAt: fixedClock.now().toUtc(),
              ).toJson(),
            ],
            'signatures': const <Object?>[],
          },
          entries: [
            VaultArchiveEntry.fromBytes(
              name: 'tampered-doc',
              bytes: Uint8List.fromList(utf8.encode('hello')),
            ),
          ],
        )) {
          badArchiveBytes.add(chunk);
        }
        await expectLater(
          liveSerializer.restoreAll(badArchiveBytes.takeBytes()),
          throwsA(isA<VaultIntegrityException>()),
        );

        // Live vault in-memory AND on-disk state must be 100% untouched.
        expect(liveVault.activeDocuments, hasLength(2));
        expect(await liveVault.readDocumentBytes(liveDoc1.id), equals(liveBytes1));
        expect(await liveVault.readDocumentBytes(liveDoc2.id), equals(liveBytes2));

        // Fresh VaultService reopened from the live directory verifies disk integrity.
        final reopened = VaultService(storage: liveStorage, vaultClock: fixedClock);
        await reopened.unlockWithDek(liveDek);
        expect(reopened.activeDocuments, hasLength(2));
        expect(await reopened.readDocumentBytes(liveDoc1.id), equals(liveBytes1));
        expect(await reopened.readDocumentBytes(liveDoc2.id), equals(liveBytes2));

        // Zero leftover staging directories in parent temp folder.
        final siblings = await tempRoot.list().toList();
        expect(
          siblings.where((e) => e.path.contains('_staging_')),
          isEmpty,
        );
      },
    );

    test('retains read-only restore and preview compatibility for legacy JSON BackupEnvelope payloads', () async {
      final storage = InMemoryVaultStorage();
      final vault = VaultService(storage: storage, vaultClock: fixedClock);
      await vault.unlockWithDek(Uint8List.fromList(List.filled(32, 62)));

      final rawDoc = Uint8List.fromList(utf8.encode('Legacy JSON backup payload'));
      final doc = VaultDocument(
        id: 'legacy-doc-1',
        title: 'Legacy Record',
        category: DocumentCategory.taxFinance,
        fileName: 'legacy.txt',
        mimeType: 'text/plain',
        byteLength: rawDoc.length,
        sha256Hex: VaultService.sha256Hex(rawDoc),
        createdAt: fixedClock.now().toUtc(),
        updatedAt: fixedClock.now().toUtc(),
        ocrText: 'Legacy OCR searchable contents',
      );
      final legacyPlain = BackupEnvelope.wrap(
        appId: 'folio',
        schemaVersion: 1,
        createdAt: fixedClock.now().toUtc(),
        payload: <String, Object?>{
          'documents': [doc.toJson()],
          'signatures': const <Object?>[],
          'blobs': <String, String>{doc.id: base64Encode(rawDoc)},
        },
      );

      final serializer = FolioBackupSerializer(vault, backupClock: fixedClock);
      final manifest = await serializer.describeBackup(legacyPlain);
      expect(manifest.appId, 'folio');
      expect(manifest.tableCounts['documents'], 1);

      await serializer.restoreAll(legacyPlain);
      expect(await vault.readDocumentBytes(doc.id), equals(rawDoc));
      expect(await vault.readDocumentOcrText(doc.id), 'Legacy OCR searchable contents');
      // OCR sidecar was written separately on restore.
      expect(storage.debugRawBytes(VaultService.ocrStorageKey(doc.id)), isNotNull);
    });
  });

  group('OH-P12: Per-document encrypted OCR sidecars & fail-closed catalog integrity', () {
    test(
      'keeps catalog.flv1 compact, stores OCR in ocr_<id>.flv1, skips OCR rewrites on metadata mutations, and deletes sidecar on purge',
      () async {
        final storage = InMemoryVaultStorage();
        final dek = Uint8List.fromList(List.filled(32, 71));
        final vault = VaultService(storage: storage, vaultClock: fixedClock);
        await vault.unlockWithDek(dek);

        final heavyOcr = List<String>.generate(
          2000,
          (i) => 'Line $i: Detailed scanned household insurance endorsement text.',
        ).join('\n');
        expect(heavyOcr.length, greaterThan(64 * 1024));

        final doc = await vault.addDocument(
          title: 'Umbrella Policy Full Book',
          category: DocumentCategory.insuranceLegal,
          contentBytes: Uint8List.fromList(utf8.encode('policy-binary')),
          fileName: 'umbrella.pdf',
          mimeType: 'application/pdf',
          ocrText: heavyOcr,
        );

        // catalog.flv1 stays compact metadata-only; heavy OCR lives in ocr_<id>.flv1.
        final catalogRaw = storage.debugRawBytes(VaultService.catalogStorageKey)!;
        final ocrSidecarKey = VaultService.ocrStorageKey(doc.id);
        final ocrRawBefore = Uint8List.fromList(storage.debugRawBytes(ocrSidecarKey)!);

        expect(catalogRaw.length, lessThan(4 * 1024));
        expect(ocrRawBefore.length, greaterThan(64 * 1024));
        expect(
          latin1.decode(ocrRawBefore, allowInvalid: true),
          isNot(contains('endorsement')),
        );

        // Non-OCR mutations must NOT rewrite ocr_<id>.flv1.
        await vault.togglePageBookmark(doc.id, 0);
        await vault.updateVitalCard(
          documentId: doc.id,
          isPinnedVital: true,
          vitalNumber: 'UMB-994411',
        );
        await vault.softDeleteDocument(doc.id);
        await vault.restoreDocument(doc.id);
        await vault.updateDocument(
          vault.documentById(doc.id)!.copyWith(notes: 'Updated notes only'),
        );

        final ocrRawAfterNonOcrMutations = storage.debugRawBytes(ocrSidecarKey)!;
        expect(ocrRawAfterNonOcrMutations, equals(ocrRawBefore));

        // Updating ocrText rewrites ocr_<id>.flv1 and persists across unlock.
        await vault.updateDocument(
          vault.documentById(doc.id)!.copyWith(ocrText: 'Revised short OCR text'),
        );
        final ocrRawUpdated = storage.debugRawBytes(ocrSidecarKey)!;
        expect(ocrRawUpdated.length, lessThan(256));

        vault.lock();
        final reopened = VaultService(storage: storage, vaultClock: fixedClock);
        await reopened.unlockWithDek(dek);
        expect(reopened.documentById(doc.id)!.ocrText, 'Revised short OCR text');
        expect(await reopened.readDocumentOcrText(doc.id), 'Revised short OCR text');

        // Purging document cleans up ocr_<id>.flv1.
        await reopened.purgeDocument(doc.id);
        expect(storage.debugRawBytes(ocrSidecarKey), isNull);
      },
    );

    test('fails closed on catalog or OCR sidecar corruption without wiping vault data', () async {
      final storage = InMemoryVaultStorage();
      final dek = Uint8List.fromList(List.filled(32, 33));
      final vault = VaultService(storage: storage, vaultClock: fixedClock);
      await vault.unlockWithDek(dek);

      final doc = await vault.addDocument(
        title: 'Birth Certificate',
        category: DocumentCategory.identityPassports,
        contentBytes: Uint8List.fromList(utf8.encode('official-cert')),
        fileName: 'birth.txt',
        mimeType: 'text/plain',
        ocrText: 'State vital records certificate',
      );
      vault.lock();

      final originalCatalog = Uint8List.fromList(
        storage.debugRawBytes(VaultService.catalogStorageKey)!,
      );
      final tamperedCatalog = Uint8List.fromList(originalCatalog);
      tamperedCatalog[tamperedCatalog.length - 1] ^= 0xFF;
      storage.debugOverwriteRawBytes(VaultService.catalogStorageKey, tamperedCatalog);

      final reopenCorruptCatalog = VaultService(storage: storage, vaultClock: fixedClock);
      await expectLater(
        reopenCorruptCatalog.unlockWithDek(dek),
        throwsA(isA<VaultIntegrityException>()),
      );
      // Catalog and document blob were NOT wiped on failure.
      expect(storage.debugRawBytes(VaultService.catalogStorageKey), isNotNull);
      expect(storage.debugRawBytes('blob_${doc.id}.flv1'), isNotNull);

      // Restore valid catalog, corrupt OCR sidecar -> also fails closed.
      storage.debugOverwriteRawBytes(VaultService.catalogStorageKey, originalCatalog);
      final ocrKey = VaultService.ocrStorageKey(doc.id);
      final tamperedOcr = Uint8List.fromList(storage.debugRawBytes(ocrKey)!);
      tamperedOcr[tamperedOcr.length - 1] ^= 0x01;
      storage.debugOverwriteRawBytes(ocrKey, tamperedOcr);

      final reopenCorruptOcr = VaultService(storage: storage, vaultClock: fixedClock);
      await expectLater(
        reopenCorruptOcr.unlockWithDek(dek),
        throwsA(isA<VaultIntegrityException>()),
      );
    });
  });

  group('OH-P07 & OH-P10: Honest OCR capability reporting & web appDomain scoping', () {
    test('LocalOcrExtractor honestly reports image OCR unavailable when delegate is null', () async {
      const extractor = LocalOcrExtractor();
      expect(extractor.supportsImageOcr, isFalse);
      expect(extractor.imageOcrCapability, OcrCapabilityStatus.unavailable);
      expect(extractor.engineName.toLowerCase(), contains('unavailable'));
      expect(extractor.capabilityStatusMessage.toLowerCase(), contains('unavailable'));

      // Image extraction returns empty string without pretending neural OCR ran.
      final imageResult = await extractor.extractText(
        Uint8List.fromList(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
        mimeType: 'image/png',
        fileName: 'scan.png',
      );
      expect(imageResult, isEmpty);

      final wired = LocalOcrExtractor(
        docTrOcrDelegate: (bytes, {required mimeType}) async => 'EXTRACTED',
      );
      expect(wired.supportsImageOcr, isTrue);
      expect(wired.imageOcrCapability, OcrCapabilityStatus.available);
    });

    test('main.dart overrides sanctuaryAppDomainProvider with VaultService.appDomain', () {
      final mainSource = File('lib/main.dart').readAsStringSync();
      expect(
        mainSource,
        contains('sanctuaryAppDomainProvider.overrideWithValue(VaultService.appDomain)'),
      );
      expect(VaultService.appDomain, 'folio');
    });
  });
}
