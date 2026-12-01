import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/app.dart';
import 'package:folio/models/vault_document.dart';
import 'package:folio/services/vault_service.dart';
import 'package:folio/services/vault_storage.dart';
import 'package:folio/state/folio_providers.dart';
import 'package:folio/widgets/signature_pad.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

Widget _buildTestApp({
  required InMemoryVaultStorage storage,
  Clock? testClock,
}) {
  final clock = testClock ?? Clock.fixed(DateTime.utc(2026, 6, 15));
  return ProviderScope(
    overrides: [
      sanctuaryAppDomainProvider.overrideWithValue(VaultService.appDomain),
      sanctuaryBackupConfigProvider.overrideWithValue(folioBackupConfig),
      backupSerializerProvider.overrideWith(
        (ref) => ref.watch(folioBackupSerializerProvider),
      ),
      secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
      vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
      vaultStorageProvider.overrideWithValue(storage),
      folioClockProvider.overrideWithValue(clock),
      initialVaultMasterKeyProvider.overrideWithValue(
        Uint8List.fromList(List.filled(32, 42)),
      ),
    ],
    child: const FolioApp(),
  );
}

void main() {
  testWidgets('full vault flow: add document, search, sign PDF, soft-delete with undo', (tester) async {
    final storage = InMemoryVaultStorage();
    await tester.pumpWidget(_buildTestApp(storage: storage));
    await tester.pumpAndSettle();

    // Empty vault invitation visible
    expect(find.text('Your local household vault is ready'), findsOneWidget);

    // Tap bottom-anchored Add Document button
    await tester.tap(find.byKey(const Key('home_add_document_button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('doc_title_field')),
      'Household Auto Insurance',
    );
    final formScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    final tagsField = find.byKey(const Key('doc_tags_field'));
    await tester.scrollUntilVisible(tagsField, 200, scrollable: formScrollable);
    await tester.enterText(tagsField, 'auto, coverage');

    final ocrField = find.byKey(const Key('doc_ocr_field'));
    await tester.scrollUntilVisible(ocrField, 200, scrollable: formScrollable);
    await tester.enterText(
      ocrField,
      'Policy number AUTO-7741 comprehensive collision',
    );

    await tester.tap(find.byKey(const Key('save_document_button')));
    await tester.pumpAndSettle();

    // Document appears on Vault Home with Encrypted badge
    expect(find.text('Household Auto Insurance'), findsOneWidget);
    expect(find.text('Encrypted'), findsOneWidget);

    // Offline BM25 search finds OCR text
    await tester.enterText(
      find.byKey(const Key('vault_search_field')),
      'AUTO-7741',
    );
    await tester.pumpAndSettle();
    expect(find.text('Household Auto Insurance'), findsOneWidget);

    // Clear search and open Document Detail
    await tester.enterText(find.byKey(const Key('vault_search_field')), '');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Household Auto Insurance'));
    await tester.pumpAndSettle();

    expect(find.text('Vault Metadata'), findsOneWidget);
    expect(find.byKey(const Key('detail_sign_pdf_button')), findsOneWidget);

    // Open Sign & Stamp PDF screen
    await tester.tap(find.byKey(const Key('detail_sign_pdf_button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('signer_name_field')),
      'Morgan Ellis',
    );

    // Draw handwritten stroke on SignaturePad
    final padFinder = find.byKey(const Key('signature_pad_canvas'));
    await tester.ensureVisible(padFinder);
    final padRect = tester.getRect(padFinder);
    final gesture = await tester.startGesture(
      Offset(padRect.left + 30, padRect.top + 80),
    );
    await gesture.moveBy(const Offset(120, -30));
    await gesture.moveBy(const Offset(80, 40));
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('stamp_pdf_button')));
    await tester.pumpAndSettle();

    // Detail screen now shows Signed PDF badge and Signed PDF Record
    expect(find.text('Signed PDF'), findsOneWidget);
    final detailScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Signed PDF Record'),
      200,
      scrollable: detailScrollable,
    );
    expect(find.text('Signed PDF Record'), findsOneWidget);
    expect(find.text('Morgan Ellis'), findsOneWidget);

    // Deliberate delete -> returns to Vault Home with non-expiring OhUndoBar
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Undo'), findsOneWidget);
    expect(find.text('Household Auto Insurance'), findsNothing);

    // Tap Undo -> restores document immediately
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Household Auto Insurance'), findsOneWidget);
  });

  testWidgets('SignaturePad captures strokes, undoes, and clears cleanly', (tester) async {
    final controller = SignaturePadController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: SignaturePad(controller: controller),
          ),
        ),
      ),
    );

    expect(controller.isEmpty, isTrue);

    final padFinder = find.byKey(const Key('signature_pad_canvas'));
    final rect = tester.getRect(padFinder);

    // Stroke 1
    final g1 = await tester.startGesture(Offset(rect.left + 20, rect.top + 60));
    await g1.moveBy(const Offset(80, 20));
    await g1.up();
    await tester.pump();
    expect(controller.strokeCount, 1);

    // Stroke 2
    final g2 = await tester.startGesture(Offset(rect.left + 40, rect.top + 100));
    await g2.moveBy(const Offset(60, -15));
    await g2.up();
    await tester.pump();
    expect(controller.strokeCount, 2);

    // Undo drops stroke 2
    await tester.tap(find.byKey(const Key('signature_undo_button')));
    await tester.pump();
    expect(controller.strokeCount, 1);

    // Clear removes all strokes
    await tester.tap(find.byKey(const Key('signature_clear_button')));
    await tester.pump();
    expect(controller.isEmpty, isTrue);
  });

  testWidgets('displays expiration alert banner when a document is expiring soon', (tester) async {
    final storage = InMemoryVaultStorage();
    final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15));
    final key = Uint8List.fromList(List.filled(32, 42));

    // Pre-seed an expiring passport directly in encrypted storage
    final seedVault = VaultService(storage: storage, vaultClock: fixedClock);
    await seedVault.unlockWithMasterKey(key);
    await seedVault.addDocument(
      title: 'Passport Renewal',
      category: DocumentCategory.identityPassports,
      contentBytes: Uint8List.fromList(utf8.encode('passport scan')),
      fileName: 'passport.txt',
      expiresAt: DateTime.utc(2026, 6, 25),
    );
    seedVault.lock();

    await tester.pumpWidget(_buildTestApp(storage: storage, testClock: fixedClock));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('expiration_alert_banner')), findsOneWidget);
    expect(find.textContaining('Expires in 10 days'), findsWidgets);
  });

  testWidgets('SettingsScreen displays encrypted backup section and supports lock/unlock', (tester) async {
    final storage = InMemoryVaultStorage();
    await tester.pumpWidget(_buildTestApp(storage: storage));
    await tester.pumpAndSettle();

    // Navigate to Vault Settings via top bar OhBarAction
    await tester.tap(find.text('Vault'));
    await tester.pumpAndSettle();

    expect(find.text('Encrypted Local Vault Unlocked'), findsOneWidget);
    expect(find.text('Encrypted Backup (.ohbk)'), findsOneWidget);

    // Lock vault
    await tester.tap(find.byKey(const Key('toggle_vault_lock_button')));
    await tester.pumpAndSettle();
    expect(find.text('Vault Locked'), findsOneWidget);

    // Unlock vault again
    await tester.tap(find.byKey(const Key('toggle_vault_lock_button')));
    await tester.pumpAndSettle();
    expect(find.text('Encrypted Local Vault Unlocked'), findsOneWidget);
  });

  testWidgets('bottom bar buttons never wrap mid-word at 360dp-412dp (1.0x & 1.3x) and empty vault hides category chips', (tester) async {
    for (final width in [360.0, 412.0]) {
      for (final scale in [1.0, 1.3]) {
        tester.view.physicalSize = Size(width, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final storage = InMemoryVaultStorage();
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: Size(width, 840),
              textScaler: TextScaler.linear(scale),
            ),
            child: _buildTestApp(storage: storage),
          ),
        );
        await tester.pumpAndSettle();

        // Category filter strip is hidden when vault has 0 documents
        expect(find.text('All (0)'), findsNothing);
        expect(find.text('Insurance'), findsNothing);

        // Scan and Sign labels must stay single-line (height < 2x single line)
        final scanBtn = find.byKey(const Key('home_scan_pdf_button'));
        final signBtn = find.byKey(const Key('home_sign_form_button'));
        expect(scanBtn, findsOneWidget);
        expect(signBtn, findsOneWidget);

        final scanText = tester.widget<Text>(
          find.descendant(of: scanBtn, matching: find.byType(Text)),
        );
        final signText = tester.widget<Text>(
          find.descendant(of: signBtn, matching: find.byType(Text)),
        );
        expect(scanText.maxLines, 1);
        expect(scanText.softWrap, isFalse);
        expect(signText.maxLines, 1);
        expect(signText.softWrap, isFalse);
        expect(tester.takeException(), isNull);
      }
    }
  });
}
