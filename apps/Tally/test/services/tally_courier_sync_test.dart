import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oh_courier/oh_courier.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tally/models/receipt.dart';
import 'package:tally/screens/export_journal_sheet.dart';
import 'package:tally/services/tally_courier_sync_service.dart';
import 'package:tally/state/tally_providers.dart';

Receipt _sampleReceipt() => Receipt(
      id: 'rcpt_courier_101',
      merchant: 'Corner Market',
      date: DateTime(2026, 5, 14),
      lineItems: const [
        ReceiptLineItem(
          id: 'li_1',
          description: 'Milk',
          unitPriceCents: 450,
          totalCents: 450,
          category: ExpenseCategories.groceries,
        ),
        ReceiptLineItem(
          id: 'li_2',
          description: 'Dish Soap',
          unitPriceCents: 350,
          totalCents: 350,
          category: ExpenseCategories.household,
        ),
      ],
      subtotalCents: 800,
      taxCents: 64,
      totalCents: 864,
      paymentAccount: PaymentAccounts.creditCard,
      createdAt: DateTime.utc(2026, 5, 14, 18, 0),
    );

void main() {
  group('TallyCourierSyncService HledgerCrdtStore & offline Courier envelopes', () {
    test('signs receipts & balanced zero-sum glean.tx ops, encrypts, drops to FolderBridge, and converges deterministically', () async {
      final familyKey = HearthKey.generate();
      final dropDir = await Directory.systemTemp.createTemp('tally_courier_');
      addTearDown(() async {
        if (await dropDir.exists()) {
          await dropDir.delete(recursive: true);
        }
      });

      final receipt = _sampleReceipt();
      final bundle = await TallyCourierSyncService.buildEncryptedBundle(
        receipts: [receipt],
        familyKey: familyKey,
        dropDirectory: dropDir,
      );

      expect(bundle.receiptCount, 1);
      expect(bundle.signedOpCount, 2); // 1 tally.receipt + 1 glean.tx
      expect(bundle.envelopes.length, 2);
      expect(bundle.stateHash.length, 64);
      expect(bundle.ohbkSnapshotJson, contains('"format": "ohbk-v2"'));

      // Decrypt & replay into a fresh Glean / spouse PWA HledgerCrdtStore
      final replayed = await TallyCourierSyncService.ingestEncryptedBundle(
        bundleJson: bundle.bundleJson,
        familyKey: familyKey,
      );
      expect(await replayed.stateHash(), bundle.stateHash);

      final mat = replayed.materialize();
      expect(mat.receipts.length, 1);
      expect(mat.transactions.length, 1);
      expect(mat.balancesCents[PaymentAccounts.creditCard], -864);
      final sumBalances =
          mat.balancesCents.values.fold<int>(0, (acc, v) => acc + v);
      expect(sumBalances, 0);

      // Verify offline FolderBridgeTransport wrote both encrypted envelopes
      final bridge = FolderBridgeTransport(rootDirectory: dropDir);
      addTearDown(bridge.close);
      final listing = await bridge.listRange(bundle.mailboxId);
      expect(listing.count, 2);
    });
  });

  group('ExportJournalSheet OpenHearth Courier bundle button', () {
    testWidgets('copies encrypted Courier bundle with signed CRDT op count and state hash', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
          ],
          child: MaterialApp(
            theme: OhTheme.light(),
            home: Scaffold(
              body: ExportJournalSheet(receipts: [_sampleReceipt()]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('export_courier_bundle_button'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Copied encrypted Courier bundle (2 signed CRDT ops'),
        findsOneWidget,
      );
    });
  });
}
