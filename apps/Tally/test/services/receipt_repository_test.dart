import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tally/main.dart';
import 'package:tally/models/receipt.dart';
import 'package:tally/services/receipt_repository.dart';
import 'package:tally/services/tally_backup_serializer.dart';
import 'package:tally/state/tally_providers.dart';

Receipt _makeReceipt(String id, String merchant, int totalCents) => Receipt(
      id: id,
      merchant: merchant,
      date: DateTime(2026, 11, 18),
      lineItems: [
        ReceiptLineItem(
          id: 'li-$id',
          description: 'Item $id',
          unitPriceCents: totalCents,
          totalCents: totalCents,
          category: ExpenseCategories.groceries,
        ),
      ],
      subtotalCents: totalCents,
      taxCents: 0,
      totalCents: totalCents,
      createdAt: DateTime.utc(2026, 11, 18, 12, 0),
    );

void main() {
  group('ReceiptRepository atomic file-backed storage', () {
    test('atomic save/load round-trip writes JSONL without touching SharedPreferences or leaving temp files', () async {
      final storageDir = await Directory.systemTemp.createTemp('tally_repo_rt_');
      addTearDown(() async {
        if (await storageDir.exists()) {
          await storageDir.delete(recursive: true);
        }
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = ReceiptRepository(
        prefs,
        storageDirectory: storageDir,
        clock: () => DateTime.utc(2026, 11, 20, 14, 30, 0),
      );

      final r1 = _makeReceipt('rcpt-1', 'Green Market', 1245);
      final r2 = _makeReceipt('rcpt-2', 'Corner Hardware', 3890);

      await repo.saveReceipts([r1, r2]);

      // Must NOT persist receipt ledger into SharedPreferences.
      expect(prefs.getString(ReceiptRepository.receiptsKey), isNull);

      // Must write receipts.jsonl cleanly with zero leftover .tmp files.
      final entries = storageDir.listSync().whereType<File>().toList();
      expect(entries.length, 1);
      expect(entries.single.uri.pathSegments.last, ReceiptRepository.ledgerFileName);

      // Fresh repository instance pointing to the same directory reloads identically.
      final reloadedRepo = ReceiptRepository(
        prefs,
        storageDirectory: storageDir,
      );
      final loaded = reloadedRepo.loadReceipts();
      expect(loaded.length, 2);
      expect(loaded[0].id, 'rcpt-1');
      expect(loaded[0].merchant, 'Green Market');
      expect(loaded[0].totalCents, 1245);
      expect(loaded[1].id, 'rcpt-2');
      expect(loaded[1].merchant, 'Corner Hardware');
      expect(loaded[1].totalCents, 3890);
    });

    test('migrates legacy SharedPreferences tally_receipts_v1 in one shot and clears legacy key', () async {
      final storageDir = await Directory.systemTemp.createTemp('tally_repo_mig_');
      addTearDown(() async {
        if (await storageDir.exists()) {
          await storageDir.delete(recursive: true);
        }
      });

      final legacyReceipt = _makeReceipt('rcpt-legacy', 'Old Grocer', 799);
      SharedPreferences.setMockInitialValues({
        ReceiptRepository.receiptsKey: jsonEncode([legacyReceipt.toJson()]),
      });
      final prefs = await SharedPreferences.getInstance();
      final repo = ReceiptRepository(prefs, storageDirectory: storageDir);

      final migrated = await repo.migrateLegacyIfNeeded();
      expect(migrated.length, 1);
      expect(migrated.single.id, 'rcpt-legacy');
      expect(migrated.single.merchant, 'Old Grocer');

      // Legacy key removed and atomic file written on disk.
      expect(prefs.getString(ReceiptRepository.receiptsKey), isNull);
      final ledgerFile = File('${storageDir.path}/${ReceiptRepository.ledgerFileName}');
      expect(ledgerFile.existsSync(), isTrue);

      // Subsequent fresh repo loads directly from file.
      final secondRepo = ReceiptRepository(prefs, storageDirectory: storageDir);
      final reloaded = secondRepo.loadReceipts();
      expect(reloaded.length, 1);
      expect(reloaded.single.id, 'rcpt-legacy');
    });

    test('corrupt ledger fails closed, quarantines to *.corrupt.<ts>, blocks blind overwrite, and recovers via backup or explicit reset', () async {
      final storageDir = await Directory.systemTemp.createTemp('tally_repo_corrupt_');
      addTearDown(() async {
        if (await storageDir.exists()) {
          await storageDir.delete(recursive: true);
        }
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final ledgerFile = File('${storageDir.path}/${ReceiptRepository.ledgerFileName}');
      const corruptBytes = '{"id":"rcpt-1","merchant":"Broken"\n{not-valid-json';
      await ledgerFile.writeAsString(corruptBytes);

      final fixedNow = DateTime.utc(2026, 11, 20, 15, 4, 5);
      final repo = ReceiptRepository(
        prefs,
        storageDirectory: storageDir,
        clock: () => fixedNow,
      );

      // 1. loadReceipts MUST throw ReceiptStorageCorruptionException (never return []).
      ReceiptStorageCorruptionException? caught;
      try {
        repo.loadReceipts();
      } on ReceiptStorageCorruptionException catch (ex) {
        caught = ex;
      }
      expect(caught, isNotNull);
      expect(caught!.quarantinedPath, isNotNull);
      expect(caught.quarantinedPath, contains('.corrupt.20261120T150405Z'));

      // 2. Corrupt file was quarantined intact and original path moved aside.
      expect(ledgerFile.existsSync(), isFalse);
      final quarantinedFile = File(caught.quarantinedPath!);
      expect(quarantinedFile.existsSync(), isTrue);
      expect(quarantinedFile.readAsStringSync(), corruptBytes);

      // 3. Blind saveReceipts([]) MUST fail closed so history cannot be silently wiped.
      await expectLater(
        () => repo.saveReceipts(const []),
        throwsA(isA<ReceiptStorageCorruptionException>()),
      );

      // 4. Even a brand-new repository instance on restart fails closed until recovery.
      final restartedRepo = ReceiptRepository(prefs, storageDirectory: storageDir);
      expect(
        () => restartedRepo.loadReceipts(),
        throwsA(isA<ReceiptStorageCorruptionException>()),
      );
      await expectLater(
        () => restartedRepo.saveReceipts(const []),
        throwsA(isA<ReceiptStorageCorruptionException>()),
      );

      // 5. Restoring from an encrypted backup recovers cleanly while preserving quarantine.
      final backupRepoDir = await Directory.systemTemp.createTemp('tally_repo_bkp_');
      addTearDown(() async {
        if (await backupRepoDir.exists()) {
          await backupRepoDir.delete(recursive: true);
        }
      });
      final cleanRepo = ReceiptRepository(prefs, storageDirectory: backupRepoDir);
      await cleanRepo.saveReceipts([_makeReceipt('rcpt-restored', 'Saved Store', 1500)]);
      final dump = await TallyBackupSerializer(cleanRepo).dumpAll();

      await TallyBackupSerializer(restartedRepo).restoreAll(dump);
      expect(restartedRepo.activeCorruption, isNull);
      expect(restartedRepo.loadReceipts().single.id, 'rcpt-restored');
      expect(quarantinedFile.existsSync(), isTrue);
    });

    test('corrupt legacy SharedPreferences fails closed and quarantines to disk', () async {
      final storageDir = await Directory.systemTemp.createTemp('tally_repo_leg_bad_');
      addTearDown(() async {
        if (await storageDir.exists()) {
          await storageDir.delete(recursive: true);
        }
      });

      const badLegacy = '[{"id":"ok"}, "not-a-receipt-object"]';
      SharedPreferences.setMockInitialValues({
        ReceiptRepository.receiptsKey: badLegacy,
      });
      final prefs = await SharedPreferences.getInstance();
      final repo = ReceiptRepository(
        prefs,
        storageDirectory: storageDir,
        clock: () => DateTime.utc(2026, 11, 20, 16, 0, 0),
      );

      ReceiptStorageCorruptionException? caught;
      try {
        repo.loadReceipts();
      } on ReceiptStorageCorruptionException catch (ex) {
        caught = ex;
      }
      expect(caught, isNotNull);
      expect(caught!.quarantinedPath, isNotNull);
      expect(File(caught.quarantinedPath!).readAsStringSync(), badLegacy);

      // Explicit acknowledgement resets cleanly without deleting the quarantined file.
      await repo.acknowledgeCorruptionAndReset();
      expect(repo.activeCorruption, isNull);
      expect(repo.loadReceipts(), isEmpty);
      expect(File(caught.quarantinedPath!).existsSync(), isTrue);
    });
  });

  group('HomeScreen corruption recovery surface', () {
    testWidgets('shows quarantined recovery banner on corrupt ledger and recovers on explicit reset', (tester) async {
      final storageDir = Directory.systemTemp.createTempSync('tally_ui_corrupt_');
      addTearDown(() {
        if (storageDir.existsSync()) {
          storageDir.deleteSync(recursive: true);
        }
      });
      File('${storageDir.path}/${ReceiptRepository.ledgerFileName}')
          .writeAsStringSync('{corrupt-json');

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            receiptStorageDirectoryProvider.overrideWithValue(storageDir),
            vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
            ...tallyBackupOverrides(
              keyStoreOverride: InMemorySecureKeyStore(),
            ),
          ],
          child: const TallyApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('storage_corruption_banner')), findsOneWidget);
      expect(find.text('Receipt ledger needs recovery'), findsOneWidget);

      final scanBtn = tester.widget<FilledButton>(
        find.byKey(const Key('scan_receipt_primary_button')),
      );
      expect(scanBtn.onPressed, isNull);

      await tester.tap(find.byKey(const Key('corruption_reset_ledger_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('storage_corruption_banner')), findsNothing);
      final enabledScanBtn = tester.widget<FilledButton>(
        find.byKey(const Key('scan_receipt_primary_button')),
      );
      expect(enabledScanBtn.onPressed, isNotNull);
    });
  });
}
