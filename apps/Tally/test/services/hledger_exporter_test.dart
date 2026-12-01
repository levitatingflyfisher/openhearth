import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tally/models/receipt.dart';
import 'package:tally/services/hledger_exporter.dart';
import 'package:tally/services/receipt_repository.dart';
import 'package:tally/services/tally_backup_serializer.dart';

void main() {
  Receipt buildMultiCategoryReceipt({
    String id = 'rcpt-multi',
    int taxCents = 100,
    int tipCents = 0,
    int? overrideTotalCents,
    DateTime? date,
  }) {
    final items = [
      const ReceiptLineItem(
        id: '1',
        description: 'Organic Milk',
        unitPriceCents: 333,
        totalCents: 333,
        category: ExpenseCategories.groceries,
      ),
      const ReceiptLineItem(
        id: '2',
        description: 'Paper Towels',
        unitPriceCents: 333,
        totalCents: 333,
        category: ExpenseCategories.household,
      ),
      const ReceiptLineItem(
        id: '3',
        description: 'Tylenol',
        unitPriceCents: 334,
        totalCents: 334,
        category: ExpenseCategories.pharmacy,
      ),
    ];
    final subtotal = items.fold<int>(0, (a, b) => a + b.totalCents); // 1000
    return Receipt(
      id: id,
      merchant: "Trader Joe's",
      date: date ?? DateTime(2026, 11, 14),
      currency: r'$',
      lineItems: items,
      subtotalCents: subtotal,
      taxCents: taxCents,
      tipCents: tipCents,
      totalCents: overrideTotalCents ?? (subtotal + taxCents + tipCents),
      paymentAccount: PaymentAccounts.creditCard,
      createdAt: DateTime.utc(2026, 11, 14, 18, 0),
    );
  }

  group('HledgerExporter', () {
    test('allocates tax proportionally to the exact cent and balances to 0', () {
      // 101 cents tax across 333 / 333 / 334 -> largest-remainder must sum to 101.
      final receipt = buildMultiCategoryReceipt(taxCents: 101);
      const exporter = HledgerExporter(
        options: HledgerExportOptions(allocateTaxProportionally: true),
      );

      final journal = exporter.exportReceipt(receipt);
      final verification = HledgerExporter.verifyJournal(journal);

      expect(verification.isValid, isTrue, reason: verification.errors.join('\n'));
      expect(verification.transactionCount, 1);
      expect(journal, contains("2026-11-14 * Trader Joe's  ; tally-id:rcpt-multi, source:tally"));
      expect(journal, contains('expenses:groceries'));
      expect(journal, contains('expenses:household'));
      expect(journal, contains('expenses:pharmacy'));
      expect(journal, contains('liabilities:credit-card'));
      expect(journal, contains(r'-$11.01'));
    });

    test('emits separate expenses:taxes:sales line when proportional allocation is disabled', () {
      final receipt = buildMultiCategoryReceipt(taxCents: 85);
      const exporter = HledgerExporter(
        options: HledgerExportOptions(allocateTaxProportionally: false),
      );

      final journal = exporter.exportReceipt(receipt);
      final verification = HledgerExporter.verifyJournal(journal);

      expect(verification.isValid, isTrue);
      expect(journal, contains('expenses:taxes:sales'));
      expect(journal, contains(r'$0.85'));
      expect(journal, contains(r'-$10.85'));
    });

    test('balances receipt with math discrepancy via explicit expenses:unitemized posting', () {
      // Subtotal 1000 + tax 50 = 1050, but recorded total is 1200 (+150 diff).
      final receipt = buildMultiCategoryReceipt(
        taxCents: 50,
        overrideTotalCents: 1200,
      );
      expect(receipt.hasMathDiscrepancy, isTrue);

      const exporter = HledgerExporter();
      final journal = exporter.exportReceipt(receipt);
      final verification = HledgerExporter.verifyJournal(journal);

      expect(verification.isValid, isTrue, reason: verification.errors.join('\n'));
      expect(journal, contains('expenses:unitemized'));
      expect(journal, contains('math discrepancy adjustment'));
      expect(journal, contains(r'-$12.00'));
    });

    test('batch export sorts chronologically, excludes soft-deleted receipts, and verifies every entry', () {
      final older = buildMultiCategoryReceipt(
        id: 'rcpt-older',
        date: DateTime(2026, 10, 5),
      );
      final newer = buildMultiCategoryReceipt(
        id: 'rcpt-newer',
        date: DateTime(2026, 11, 20),
      );
      final deleted = buildMultiCategoryReceipt(
        id: 'rcpt-deleted',
        date: DateTime(2026, 11, 1),
      ).copyWith(deletedAt: DateTime.utc(2026, 11, 2));

      const exporter = HledgerExporter();
      final batch = exporter.exportBatch([newer, deleted, older]);
      final verification = HledgerExporter.verifyJournal(batch);

      expect(verification.isValid, isTrue, reason: verification.errors.join('\n'));
      expect(verification.transactionCount, 2);
      expect(batch, isNot(contains('rcpt-deleted')));
      expect(batch.indexOf('2026-10-05'), lessThan(batch.indexOf('2026-11-20')));
    });
  });

  group('TallyBackupSerializer', () {
    test('roundtrips receipts and settings through BackupEnvelope with preview', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = ReceiptRepository(prefs);

      final r1 = buildMultiCategoryReceipt(id: 'rcpt-b1');
      await repo.saveReceipts([r1]);
      await repo.saveSettings(
        const TallySettings(
          defaultPaymentAccount: PaymentAccounts.checking,
          allocateTaxProportionally: false,
        ),
      );

      final serializer = TallyBackupSerializer(
        repo,
        clock: () => DateTime.utc(2026, 11, 20, 12, 0),
      );

      final dumped = await serializer.dumpAll();
      final manifest = await serializer.describeBackup(dumped);
      expect(manifest.appId, 'tally');
      expect(manifest.schemaVersion, TallyBackupSerializer.currentSchemaVersion);
      expect(manifest.tableCounts['receipts'], 1);

      // Wipe local data and restore.
      await repo.saveReceipts(const []);
      await repo.saveSettings(const TallySettings());
      expect(repo.loadReceipts(), isEmpty);

      await serializer.restoreAll(dumped);
      final restored = repo.loadReceipts();
      final restoredSettings = repo.loadSettings();

      expect(restored.length, 1);
      expect(restored.first.id, 'rcpt-b1');
      expect(restored.first.lineItems.length, 3);
      expect(restoredSettings.defaultPaymentAccount, PaymentAccounts.checking);
      expect(restoredSettings.allocateTaxProportionally, isFalse);
    });

    test('rejects wrong appId and future schemaVersion', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final serializer = TallyBackupSerializer(ReceiptRepository(prefs));

      final wrongApp = Uint8List.fromList(
        utf8.encode(jsonEncode({
          'app': 'furrow',
          'schemaVersion': 1,
          'payload': {'receipts': []},
        })),
      );
      await expectLater(
        () => serializer.describeBackup(wrongApp),
        throwsA(isA<FormatException>()),
      );

      final futureSchema = Uint8List.fromList(
        utf8.encode(jsonEncode({
          'app': 'tally',
          'schemaVersion': 99,
          'payload': {'receipts': []},
        })),
      );
      await expectLater(
        () => serializer.restoreAll(futureSchema),
        throwsA(isA<BackupSchemaException>()),
      );
    });
  });
}
