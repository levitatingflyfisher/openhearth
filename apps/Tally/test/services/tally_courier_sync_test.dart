import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oh_courier/oh_courier.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tally/main.dart';
import 'package:tally/models/receipt.dart';
import 'package:tally/screens/export_journal_sheet.dart';
import 'package:tally/services/hledger_exporter.dart';
import 'package:tally/services/tally_courier_sync_service.dart';
import 'package:tally/state/tally_providers.dart';

Receipt _sampleReceipt({
  int tipCents = 0,
  int? overrideTotalCents,
}) =>
    Receipt(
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
      tipCents: tipCents,
      totalCents: overrideTotalCents ?? (864 + tipCents),
      paymentAccount: PaymentAccounts.creditCard,
      createdAt: DateTime.utc(2026, 5, 14, 18, 0),
    );

void main() {
  group('TallyCourierSyncService persistent keys & canonical postings', () {
    test(
      'derives persistent HearthKey + DeviceIdentity from household recovery phrase, drops to FolderBridge, and replays deterministically',
      () async {
        final keyStore = InMemorySecureKeyStore();
        final phrase = OpenHearthMnemonic.generate();
        await keyStore.writeMnemonic(phrase);

        final creds1 = await TallyCourierSyncService.resolvePersistentCredentials(
          keyStore: keyStore,
        );
        final creds2 = await TallyCourierSyncService.resolvePersistentCredentials(
          keyStore: keyStore,
        );
        expect(creds1.familyKey.masterHex, creds2.familyKey.masterHex);
        expect(creds1.identity.pubB64, creds2.identity.pubB64);
        expect(creds1.identity.label, creds2.identity.label);

        final dropDir = await Directory.systemTemp.createTemp('tally_courier_');
        addTearDown(() async {
          if (await dropDir.exists()) {
            await dropDir.delete(recursive: true);
          }
        });

        final receipt = _sampleReceipt();
        final bundle1 = await TallyCourierSyncService.buildEncryptedBundle(
          receipts: [receipt],
          familyKey: creds1.familyKey,
          identity: creds1.identity,
          dropDirectory: dropDir,
        );
        final bundle2 = await TallyCourierSyncService.buildEncryptedBundle(
          receipts: [receipt],
          familyKey: creds2.familyKey,
          identity: creds2.identity,
        );

        expect(bundle1.receiptCount, 1);
        expect(bundle1.signedOpCount, 2);
        expect(bundle1.envelopes.length, 2);
        expect(bundle1.stateHash.length, 64);
        expect(bundle1.mailboxId, bundle2.mailboxId);
        expect(bundle1.devicePubB64, bundle2.devicePubB64);
        expect(bundle1.stateHash, bundle2.stateHash);
        expect(bundle1.ohbkSnapshotJson, contains('"format": "ohbk-v2"'));

        // Decrypt and replay into a fresh HledgerCrdtStore with the same household key.
        final replayed = await TallyCourierSyncService.ingestEncryptedBundle(
          bundleJson: bundle1.bundleJson,
          familyKey: creds1.familyKey,
        );
        expect(await replayed.stateHash(), bundle1.stateHash);

        final mat = replayed.materialize();
        expect(mat.receipts.length, 1);
        expect(mat.transactions.length, 1);
        expect(mat.balancesCents[PaymentAccounts.creditCard], -864);
        final sumBalances =
            mat.balancesCents.values.fold<int>(0, (acc, v) => acc + v);
        expect(sumBalances, 0);

        // Verify offline FolderBridgeTransport wrote both encrypted envelopes.
        final bridge = FolderBridgeTransport(rootDirectory: dropDir);
        addTearDown(bridge.close);
        final listing = await bridge.listRange(bundle1.mailboxId);
        expect(listing.count, 2);
      },
    );

    test(
      'fails closed when no household recovery phrase or master key is configured',
      () async {
        final emptyStore = InMemorySecureKeyStore();
        await expectLater(
          () => TallyCourierSyncService.resolvePersistentCredentials(
            keyStore: emptyStore,
          ),
          throwsA(isA<CourierIdentityUnavailableException>()),
        );
      },
    );

    test(
      'uses HledgerExporter.buildBalancedPostings identically for proportional tax, separate tax, tip, and discrepancy',
      () async {
        final keyStore = InMemorySecureKeyStore();
        await keyStore.writeMnemonic(OpenHearthMnemonic.generate());
        final creds = await TallyCourierSyncService.resolvePersistentCredentials(
          keyStore: keyStore,
        );

        final receipt = _sampleReceipt(tipCents: 120, overrideTotalCents: 1050);

        for (final allocateTax in const [true, false]) {
          final options = HledgerExportOptions(
            allocateTaxProportionally: allocateTax,
          );
          final canonicalPostings = HledgerExporter.buildBalancedPostings(
            receipt,
            options: options,
          );
          final sum = canonicalPostings.fold<int>(
            0,
            (acc, p) => acc + p.amountCents,
          );
          expect(sum, 0);

          final bundle = await TallyCourierSyncService.buildEncryptedBundle(
            receipts: [receipt],
            familyKey: creds.familyKey,
            identity: creds.identity,
            options: options,
          );
          final replayed = await TallyCourierSyncService.ingestEncryptedBundle(
            bundleJson: bundle.bundleJson,
            familyKey: creds.familyKey,
          );
          final tx = replayed.materialize().transactions.single;
          final courierPostings = tx['postings'] as List<dynamic>;

          expect(
            courierPostings,
            [for (final p in canonicalPostings) p.toCourierMap()],
          );
        }
      },
    );
  });

  group('ExportJournalSheet Courier handoff and honest Glean contract', () {
    testWidgets(
      'fails closed and prompts for household recovery phrase when unconfigured',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final keyStore = InMemorySecureKeyStore();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              ...tallyBackupOverrides(keyStoreOverride: keyStore),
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

        expect(
          find.textContaining('ready for Glean .journal import'),
          findsOneWidget,
        );

        final btn = find.byKey(const Key('export_courier_bundle_button'));
        expect(btn, findsOneWidget);
        await tester.tap(btn);
        await tester.pumpAndSettle();

        expect(
          find.textContaining('12-word household recovery phrase'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'copies encrypted Courier bundle with persistent household key and points Glean users to .journal',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final keyStore = InMemorySecureKeyStore();
        await keyStore.writeMnemonic(OpenHearthMnemonic.generate());

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              ...tallyBackupOverrides(keyStoreOverride: keyStore),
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
        expect(
          find.textContaining('Use Save .journal above to import directly into Glean.'),
          findsOneWidget,
        );
        expect(find.textContaining('for Glean sync'), findsNothing);
      },
    );
  });
}
