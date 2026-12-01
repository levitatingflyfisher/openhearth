import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models/signature_model.dart';
import 'package:folio/models/vault_document.dart';
import 'package:folio/services/folio_backup_serializer.dart';
import 'package:folio/services/vault_service.dart';
import 'package:folio/services/vault_storage.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 12, 0, 0));

  group('VaultService AEAD encryption & integrity', () {
    test('encrypts and decrypts documents with recovery words and hides plaintext at rest', () async {
      final storage = InMemoryVaultStorage();
      final phrase = OpenHearthMnemonic.generate();
      final vault = VaultService(storage: storage, vaultClock: fixedClock);

      await vault.unlockWithRecoveryWords(phrase);
      final secretPayload = Uint8List.fromList(
        utf8.encode('CONFIDENTIAL PASSPORT NUMBER X99887766'),
      );
      final doc = await vault.addDocument(
        title: 'Family Passport',
        category: DocumentCategory.identityPassports,
        contentBytes: secretPayload,
        fileName: 'passport.txt',
        mimeType: 'text/plain',
        tags: const ['passport', 'travel'],
        notes: 'Stored in fireproof box',
        expiresAt: DateTime.utc(2026, 7, 10),
      );

      // Raw encrypted bytes on disk must not leak plaintext or title.
      final rawBlob = storage.debugRawBytes('blob_${doc.id}.flv1');
      final rawCatalog = storage.debugRawBytes(VaultService.catalogStorageKey);
      expect(rawBlob, isNotNull);
      expect(rawCatalog, isNotNull);
      expect(latin1.decode(rawBlob!, allowInvalid: true), isNot(contains('X99887766')));
      expect(latin1.decode(rawCatalog!, allowInvalid: true), isNot(contains('Family Passport')));

      // Lock and reopen with a fresh VaultService instance using the same recovery words.
      vault.lock();
      expect(vault.isUnlocked, isFalse);

      final reopened = VaultService(storage: storage, vaultClock: fixedClock);
      await reopened.unlockWithRecoveryWords(phrase);
      expect(reopened.activeDocuments, hasLength(1));
      expect(reopened.activeDocuments.first.title, 'Family Passport');
      expect(reopened.activeDocuments.first.ocrText, contains('X99887766'));

      final decrypted = await reopened.readDocumentBytes(doc.id);
      expect(decrypted, equals(secretPayload));
    });

    test('rejects 1-bit ciphertext tamper, swapped blob AAD, and wrong recovery words', () async {
      final storage = InMemoryVaultStorage();
      final phraseA = OpenHearthMnemonic.generate();
      final phraseB = OpenHearthMnemonic.generate();
      final vault = VaultService(storage: storage, vaultClock: fixedClock);
      await vault.unlockWithRecoveryWords(phraseA);

      final doc1 = await vault.addDocument(
        title: 'Tax Return 2025',
        category: DocumentCategory.taxFinance,
        contentBytes: Uint8List.fromList(utf8.encode('Form 1040 Schedule A')),
        fileName: 'tax2025.txt',
        mimeType: 'text/plain',
      );
      final doc2 = await vault.addDocument(
        title: 'Home Insurance',
        category: DocumentCategory.insuranceLegal,
        contentBytes: Uint8List.fromList(utf8.encode('Policy #HO-4421')),
        fileName: 'home_policy.txt',
        mimeType: 'text/plain',
      );

      // 1. Wrong recovery phrase fails catalog AEAD authentication.
      final wrongVault = VaultService(storage: storage, vaultClock: fixedClock);
      await expectLater(
        wrongVault.unlockWithRecoveryWords(phraseB),
        throwsA(isA<VaultIntegrityException>()),
      );

      // 2. Swapping encrypted blob of doc2 into doc1 slot fails AAD check.
      final doc2Raw = storage.debugRawBytes('blob_${doc2.id}.flv1')!;
      final doc1Original = storage.debugRawBytes('blob_${doc1.id}.flv1')!;
      storage.debugOverwriteRawBytes('blob_${doc1.id}.flv1', doc2Raw);
      await expectLater(
        vault.readDocumentBytes(doc1.id),
        throwsA(isA<VaultIntegrityException>()),
      );

      // 3. Flipping 1 bit of ciphertext fails Poly1305 MAC.
      final tampered = Uint8List.fromList(doc1Original);
      tampered[tampered.length - 1] ^= 0x01;
      storage.debugOverwriteRawBytes('blob_${doc1.id}.flv1', tampered);
      await expectLater(
        vault.readDocumentBytes(doc1.id),
        throwsA(isA<VaultIntegrityException>()),
      );
    });

    test('calculates and sorts expiration alerts accurately against fixed clock', () async {
      final storage = InMemoryVaultStorage();
      final vault = VaultService(storage: storage, vaultClock: fixedClock);
      await vault.unlockWithMasterKey(Uint8List.fromList(List.filled(32, 7)));

      await vault.addDocument(
        title: 'Expired Driver License',
        category: DocumentCategory.identityPassports,
        contentBytes: Uint8List.fromList(utf8.encode('dl')),
        fileName: 'dl.txt',
        expiresAt: DateTime.utc(2026, 6, 10), // -5 days
      );
      await vault.addDocument(
        title: 'Auto Policy Renewal',
        category: DocumentCategory.insuranceLegal,
        contentBytes: Uint8List.fromList(utf8.encode('auto')),
        fileName: 'auto.txt',
        expiresAt: DateTime.utc(2026, 6, 30), // +15 days
      );
      await vault.addDocument(
        title: 'Ten-Year Passport',
        category: DocumentCategory.identityPassports,
        contentBytes: Uint8List.fromList(utf8.encode('pass')),
        fileName: 'pass.txt',
        expiresAt: DateTime.utc(2030, 1, 1), // >60 days -> valid
      );

      final alerts = vault.upcomingExpirations(now: fixedClock.now());
      expect(alerts, hasLength(2));
      expect(alerts[0].document.title, 'Expired Driver License');
      expect(alerts[0].urgency, ExpirationUrgency.expired);
      expect(alerts[0].daysRemaining, -5);
      expect(alerts[0].summaryLabel, 'Expired 5 days ago');

      expect(alerts[1].document.title, 'Auto Policy Renewal');
      expect(alerts[1].urgency, ExpirationUrgency.expiringSoon);
      expect(alerts[1].daysRemaining, 15);
      expect(alerts[1].summaryLabel, 'Expires in 15 days');
    });

    test('supports soft-delete, restore, purge, saved signatures, and BackupEnvelope roundtrip', () async {
      final storage = InMemoryVaultStorage();
      final key = Uint8List.fromList(List.generate(32, (i) => i + 1));
      final vault = VaultService(storage: storage, vaultClock: fixedClock);
      await vault.unlockWithMasterKey(key);

      final doc = await vault.addDocument(
        title: 'Roof Warranty',
        category: DocumentCategory.homeWarranties,
        contentBytes: Uint8List.fromList(utf8.encode('25 year shingle warranty')),
        fileName: 'roof.txt',
      );
      await vault.saveSignature(
        label: 'Alex Primary',
        signerName: 'Alex Mercer',
        strokes: const [
          SignatureStroke(points: [SignaturePoint(0.1, 0.5), SignaturePoint(0.8, 0.4)]),
        ],
      );

      // Soft delete and restore
      await vault.softDeleteDocument(doc.id);
      expect(vault.activeDocuments, isEmpty);
      expect(vault.deletedDocuments, hasLength(1));

      await vault.restoreDocument(doc.id);
      expect(vault.activeDocuments, hasLength(1));
      expect(vault.deletedDocuments, isEmpty);

      // Backup serializer export + preview + restore into fresh vault
      final serializer = FolioBackupSerializer(vault, backupClock: fixedClock);
      final dump = await serializer.dumpAll();
      final manifest = await serializer.describeBackup(dump);
      expect(manifest.appId, 'folio');
      expect(manifest.schemaVersion, 1);
      expect(manifest.tableCounts['documents'], 1);
      expect(manifest.tableCounts['signatures'], 1);

      final targetStorage = InMemoryVaultStorage();
      final targetVault = VaultService(storage: targetStorage, vaultClock: fixedClock);
      await targetVault.unlockWithMasterKey(Uint8List.fromList(List.filled(32, 99)));
      final targetSerializer = FolioBackupSerializer(targetVault, backupClock: fixedClock);
      await targetSerializer.restoreAll(dump);

      expect(targetVault.activeDocuments, hasLength(1));
      expect(targetVault.savedSignatures, hasLength(1));
      expect(
        utf8.decode(await targetVault.readDocumentBytes(doc.id)),
        '25 year shingle warranty',
      );

      // Future schema rejection
      final futureEnvelope = BackupEnvelope.wrap(
        appId: 'folio',
        schemaVersion: 99,
        createdAt: fixedClock.now(),
        payload: const {'documents': [], 'signatures': [], 'blobs': {}},
      );
      await expectLater(
        targetSerializer.restoreAll(futureEnvelope),
        throwsA(isA<BackupSchemaException>()),
      );

      // Purge deletes blob permanently
      await vault.purgeDocument(doc.id);
      expect(vault.allDocuments, isEmpty);
      expect(storage.debugRawBytes('blob_${doc.id}.flv1'), isNull);
    });

    test('maintains linked revision history chain, page bookmarks, and vital card metadata across backup and purge', () async {
      final storage = InMemoryVaultStorage();
      final key = Uint8List.fromList(List.filled(32, 55));
      final vault = VaultService(storage: storage, vaultClock: fixedClock);
      await vault.unlockWithMasterKey(key);

      final originalBytes = Uint8List.fromList(utf8.encode('Original unsigned lease'));
      final doc = await vault.addDocument(
        title: 'Rental Lease',
        category: DocumentCategory.insuranceLegal,
        contentBytes: originalBytes,
        fileName: 'lease.pdf',
        isPinnedVital: true,
        vitalNumber: 'LEASE-4481',
        vitalSubtitle: 'Unit 3B',
      );

      // Attach two distinct signed revisions while keeping original untouched
      final rev1Bytes = Uint8List.fromList(utf8.encode('%PDF-1.4 rev1'));
      final afterRev1 = await vault.attachSignedPdf(
        documentId: doc.id,
        signedPdfBytes: rev1Bytes,
        signerName: 'Alex Mercer',
        signedAt: DateTime.utc(2026, 6, 15, 13, 0),
        signedPdfSha256Hex: VaultService.sha256Hex(rev1Bytes),
        stampSummary: '1 stamp on page 1',
      );
      expect(afterRev1.signedRevisions, hasLength(1));

      final rev2Bytes = Uint8List.fromList(utf8.encode('%PDF-1.4 rev2'));
      final afterRev2 = await vault.attachSignedPdf(
        documentId: doc.id,
        signedPdfBytes: rev2Bytes,
        signerName: 'Jordan Mercer',
        signedAt: DateTime.utc(2026, 6, 15, 14, 0),
        signedPdfSha256Hex: VaultService.sha256Hex(rev2Bytes),
        stampSummary: '3 stamps on pages 1, 2',
        pageCount: 2,
      );
      expect(afterRev2.signedRevisions, hasLength(2));
      expect(afterRev2.signedRevisions[0].revisionNumber, 1);
      expect(afterRev2.signedRevisions[1].revisionNumber, 2);
      expect(
        afterRev2.signedRevisions[1].originalDocumentSha256Hex,
        doc.sha256Hex,
      );

      // Original bytes remain intact and verifiable alongside both revisions
      expect(await vault.readDocumentBytes(doc.id), originalBytes);
      expect(
        await vault.readSignedRevisionBytes(doc.id, afterRev2.signedRevisions[0].id),
        rev1Bytes,
      );
      expect(
        await vault.readSignedRevisionBytes(doc.id, afterRev2.signedRevisions[1].id),
        rev2Bytes,
      );

      // Page bookmarks toggle and persist
      final bookmarked = await vault.togglePageBookmark(doc.id, 2);
      expect(bookmarked.bookmarkedPages, [2]);
      final bookmarkedBoth = await vault.togglePageBookmark(doc.id, 0);
      expect(bookmarkedBoth.bookmarkedPages, [0, 2]);
      final unbookmarked = await vault.togglePageBookmark(doc.id, 2);
      expect(unbookmarked.bookmarkedPages, [0]);

      // Vital card masking and updates
      final updatedVital = await vault.updateVitalCard(
        documentId: doc.id,
        isPinnedVital: true,
        vitalNumber: 'POL-998811',
      );
      expect(updatedVital.maskedVitalNumber, '***-**8811');

      // Full .ohbk backup roundtrip preserves all revisions, bookmarks, and vital card
      final serializer = FolioBackupSerializer(vault, backupClock: fixedClock);
      final dump = await serializer.dumpAll();
      final targetStorage = InMemoryVaultStorage();
      final targetVault = VaultService(storage: targetStorage, vaultClock: fixedClock);
      await targetVault.unlockWithMasterKey(Uint8List.fromList(List.filled(32, 88)));
      await FolioBackupSerializer(targetVault, backupClock: fixedClock).restoreAll(dump);

      final restoredDoc = targetVault.documentById(doc.id)!;
      expect(restoredDoc.signedRevisions, hasLength(2));
      expect(restoredDoc.bookmarkedPages, [0]);
      expect(restoredDoc.isPinnedVital, isTrue);
      expect(restoredDoc.vitalNumber, 'POL-998811');
      expect(
        await targetVault.readSignedRevisionBytes(
          doc.id,
          restoredDoc.signedRevisions[0].id,
        ),
        rev1Bytes,
      );

      // Purging shreds original AND all revision blobs
      final rev1BlobKey = 'blob_${afterRev2.signedRevisions[0].blobId}.flv1';
      final rev2BlobKey = 'blob_${afterRev2.signedRevisions[1].blobId}.flv1';
      expect(storage.debugRawBytes(rev1BlobKey), isNotNull);
      expect(storage.debugRawBytes(rev2BlobKey), isNotNull);
      await vault.purgeDocument(doc.id);
      expect(storage.debugRawBytes(rev1BlobKey), isNull);
      expect(storage.debugRawBytes(rev2BlobKey), isNull);
    });
  });
}
