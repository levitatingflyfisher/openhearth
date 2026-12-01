import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/app.dart';
import 'package:folio/models/signature_model.dart';
import 'package:folio/models/vault_document.dart';
import 'package:folio/screens/pdf_reader_screen.dart';
import 'package:folio/screens/scan_assembler_screen.dart';
import 'package:folio/services/pdf_parser.dart';
import 'package:folio/services/pdf_signer.dart';
import 'package:folio/services/vault_service.dart';
import 'package:folio/services/vault_storage.dart';
import 'package:folio/state/folio_providers.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

Widget _wrapWithProviders({
  required InMemoryVaultStorage storage,
  required Widget home,
  required Uint8List masterKey,
  Clock? clock,
}) {
  final fixedClock = clock ?? Clock.fixed(DateTime.utc(2026, 6, 15));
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
      folioClockProvider.overrideWithValue(fixedClock),
      initialVaultMasterKeyProvider.overrideWithValue(masterKey),
    ],
    child: MaterialApp(
      theme: OhTheme.light(),
      darkTheme: OhTheme.hearthDark(),
      home: home,
    ),
  );
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15));
  final testKey = Uint8List.fromList(List.filled(32, 77));

  testWidgets('PdfReaderScreen supports multi-page nav, search, bookmarking, tap-to-place stamps, and flatten revision', (tester) async {
    tester.view.physicalSize = const Size(480, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final storage = InMemoryVaultStorage();
    const signer = PureDartPdfSigner();
    final pdfBytes = signer.assembleMultiPagePdf(
      documentTitle: 'School Field Trip Packet',
      pages: const [
        ScannedPageInput(
          title: 'Page 1 Overview',
          bodyText: 'Permission consent for Autumn Observatory Trip.',
        ),
        ScannedPageInput(
          title: 'Page 2 Signature',
          bodyText: 'Guardian consent signature and emergency phone required.',
        ),
      ],
    );

    final seedVault = VaultService(storage: storage, vaultClock: fixedClock);
    await seedVault.unlockWithMasterKey(testKey);
    await seedVault.saveSignature(
      label: 'Morgan Primary',
      signerName: 'Morgan Ellis',
      strokes: const [
        SignatureStroke(
          points: [
            SignaturePoint(0.1, 0.7),
            SignaturePoint(0.5, 0.3),
            SignaturePoint(0.9, 0.6),
          ],
        ),
      ],
    );
    final doc = await seedVault.addDocument(
      title: 'School Field Trip Packet',
      category: DocumentCategory.medicalSchool,
      contentBytes: pdfBytes,
      fileName: 'field_trip.pdf',
      mimeType: 'application/pdf',
    );
    seedVault.lock();

    await tester.pumpWidget(
      _wrapWithProviders(
        storage: storage,
        masterKey: testKey,
        clock: fixedClock,
        home: PdfReaderScreen(documentId: doc.id),
      ),
    );
    await tester.pumpAndSettle();

    // Verify 2-page PDF opened on page 1 at 100% zoom
    expect(find.text('Page 1 of 2'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);

    // Zoom in to 125%
    await tester.tap(find.byKey(const Key('pdf_zoom_in_button')));
    await tester.pumpAndSettle();
    expect(find.text('125%'), findsOneWidget);

    // Navigate to page 2 via Next button
    await tester.tap(find.byKey(const Key('pdf_next_page_button')));
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 2'), findsOneWidget);

    // Bookmark page 2
    await tester.tap(find.byKey(const Key('pdf_bookmark_action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pdf_bookmarked_chip')), findsOneWidget);

    // Jump back to page 1 via horizontal thumbnail scrubber rail
    final readerScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    final thumb0 = find.byKey(const Key('pdf_thumb_0'));
    await tester.scrollUntilVisible(thumb0, 220, scrollable: readerScrollable);
    await tester.ensureVisible(thumb0);
    await tester.pumpAndSettle();
    await tester.tap(thumb0);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('pdf_page_indicator')),
      -250,
      scrollable: readerScrollable,
    );
    await tester.ensureVisible(find.byKey(const Key('pdf_page_indicator')));
    await tester.pumpAndSettle();
    expect(find.text('Page 1 of 2'), findsOneWidget);

    // Open in-document search and jump across matches on both pages
    await tester.tap(find.byKey(const Key('pdf_search_toggle_action')));
    await tester.pumpAndSettle();
    final searchField = find.byKey(const Key('pdf_search_field'));
    await tester.scrollUntilVisible(searchField, -250, scrollable: readerScrollable);
    await tester.enterText(searchField, 'consent');
    await tester.pumpAndSettle();
    expect(find.textContaining('Match 1 of 2'), findsOneWidget);

    await tester.tap(find.byKey(const Key('pdf_search_next_button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Match 2 of 2'), findsOneWidget);
    expect(find.text('Page 2 of 2'), findsOneWidget);

    // Close search, open interactive Stamp Mode
    await tester.tap(find.byKey(const Key('pdf_search_toggle_action')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pdf_stamp_mode_action')));
    await tester.pumpAndSettle();

    // Place Signature stamp by tapping on the PDF page canvas
    final canvasFinder = find.byKey(const Key('pdf_page_canvas'));
    await tester.scrollUntilVisible(canvasFinder, 180, scrollable: readerScrollable);
    await tester.ensureVisible(canvasFinder);
    await tester.pumpAndSettle();
    final canvasRect = tester.getRect(canvasFinder);
    await tester.tapAt(Offset(canvasRect.left + 80, canvasRect.top + 80));
    await tester.pumpAndSettle();

    // Switch tool to Date and tap canvas
    final dateTool = find.byKey(const Key('stamp_tool_date'));
    await tester.scrollUntilVisible(dateTool, -200, scrollable: readerScrollable);
    await tester.ensureVisible(dateTool);
    await tester.pumpAndSettle();
    await tester.tap(dateTool);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(canvasFinder, 180, scrollable: readerScrollable);
    await tester.ensureVisible(canvasFinder);
    await tester.pumpAndSettle();
    final rect2 = tester.getRect(canvasFinder);
    await tester.tapAt(Offset(rect2.left + 140, rect2.top + 120));
    await tester.pumpAndSettle();

    // Switch tool to Checkmark and tap canvas
    final checkTool = find.byKey(const Key('stamp_tool_checkmark'));
    await tester.scrollUntilVisible(checkTool, -200, scrollable: readerScrollable);
    await tester.ensureVisible(checkTool);
    await tester.pumpAndSettle();
    await tester.tap(checkTool);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(canvasFinder, 180, scrollable: readerScrollable);
    await tester.ensureVisible(canvasFinder);
    await tester.pumpAndSettle();
    final rect3 = tester.getRect(canvasFinder);
    await tester.tapAt(Offset(rect3.left + 60, rect3.top + 140));
    await tester.pumpAndSettle();

    // Flatten & Save Signed Revision button shows 3 stamps
    final flattenBtn = find.byKey(const Key('pdf_flatten_save_button'));
    expect(flattenBtn, findsOneWidget);
    expect(find.textContaining('(3)'), findsOneWidget);
    await tester.tap(flattenBtn);
    await tester.pumpAndSettle();

    expect(find.textContaining('Saved Signed Revision #1'), findsOneWidget);

    // Verify encrypted vault persisted bookmark + linked signed revision while preserving original
    final verifyVault = VaultService(storage: storage, vaultClock: fixedClock);
    await verifyVault.unlockWithMasterKey(testKey);
    final updated = verifyVault.documentById(doc.id)!;
    expect(updated.bookmarkedPages, contains(1));
    expect(updated.signedRevisions, hasLength(1));
    expect(updated.signedRevisions.first.originalDocumentSha256Hex, doc.sha256Hex);
    final signedBytes = await verifyVault.readSignedPdfBytes(doc.id);
    expect(signedBytes, isNotNull);
    expect(PureDartPdfSigner.verifyPdfStructure(signedBytes!), isTrue);
  });

  testWidgets('ScanAssemblerScreen stages pages, reorders, rotates, toggles Crisp B&W, applies OCR suggestions, and compiles multi-page PDF', (tester) async {
    tester.view.physicalSize = const Size(480, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final storage = InMemoryVaultStorage();
    await tester.pumpWidget(
      _wrapWithProviders(
        storage: storage,
        masterKey: testKey,
        clock: fixedClock,
        home: const ScanAssemblerScreen(),
      ),
    );
    await tester.pumpAndSettle();

    final scanScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;

    // Stage Page 1 with structured OCR text
    await tester.enterText(
      find.byKey(const Key('scan_page_text_field')),
      'Auto Insurance Policy\nPolicy #AUTO-7741\nExpires: 2028-06-15',
    );
    await tester.tap(find.byKey(const Key('scan_add_page_button')));
    await tester.pumpAndSettle();

    // OCR Auto-Suggestions banner appears and applies metadata on tap
    final applyBtn = find.byKey(const Key('scan_apply_suggestions_button'));
    await tester.scrollUntilVisible(applyBtn, 150, scrollable: scanScrollable);
    expect(find.byKey(const Key('scan_ocr_suggestion_banner')), findsOneWidget);
    await tester.tap(applyBtn);
    await tester.pumpAndSettle();

    // Scroll back up to add Page 2
    final pageTextField = find.byKey(const Key('scan_page_text_field'));
    await tester.scrollUntilVisible(pageTextField, -200, scrollable: scanScrollable);
    await tester.enterText(pageTextField, 'Vehicle VIN coverage schedule page two.');
    await tester.tap(find.byKey(const Key('scan_add_page_button')));
    await tester.pumpAndSettle();

    // Rotate Page 1 by 90 degrees and toggle Crisp B&W
    final rotate0 = find.byKey(const Key('scan_page_rotate_0'));
    await tester.scrollUntilVisible(rotate0, 180, scrollable: scanScrollable);
    await tester.tap(rotate0);
    await tester.pumpAndSettle();
    expect(find.text('90 deg'), findsWidgets);

    final bw0 = find.byKey(const Key('scan_page_bw_0'));
    await tester.scrollUntilVisible(bw0, 150, scrollable: scanScrollable);
    await tester.tap(bw0);
    await tester.pumpAndSettle();

    // Move Page 2 up to position 0
    final up1 = find.byKey(const Key('scan_page_up_1'));
    await tester.scrollUntilVisible(up1, 180, scrollable: scanScrollable);
    await tester.tap(up1);
    await tester.pumpAndSettle();

    // Compile & Save 2-page PDF into encrypted vault
    await tester.tap(find.byKey(const Key('scan_compile_save_button')));
    await tester.pumpAndSettle();

    final verifyVault = VaultService(storage: storage, vaultClock: fixedClock);
    await verifyVault.unlockWithMasterKey(testKey);
    expect(verifyVault.activeDocuments, hasLength(1));
    final savedDoc = verifyVault.activeDocuments.first;
    expect(savedDoc.title, 'Auto Insurance Policy');
    expect(savedDoc.category, DocumentCategory.insuranceLegal);
    expect(savedDoc.expiresAt, DateTime.utc(2028, 6, 15));
    expect(savedDoc.vitalNumber, 'AUTO-7741');
    expect(savedDoc.isPinnedVital, isTrue);

    final rawPdf = await verifyVault.readDocumentBytes(savedDoc.id);
    expect(PureDartPdfSigner.verifyPdfStructure(rawPdf), isTrue);
    final parsed = const PureDartPdfParser().parse(rawPdf);
    expect(parsed.pageCount, 2);
  });

  testWidgets('VaultHomeScreen displays Pinned Vital Cards with masked reveal/copy and 30/60/90-day Expiration Radar', (tester) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map<dynamic, dynamic>?;
        copiedText = args?['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final storage = InMemoryVaultStorage();
    final seedVault = VaultService(storage: storage, vaultClock: fixedClock);
    await seedVault.unlockWithMasterKey(testKey);
    final passport = await seedVault.addDocument(
      title: 'Family Passport',
      category: DocumentCategory.identityPassports,
      contentBytes: Uint8List.fromList(utf8.encode('Passport bio page')),
      fileName: 'passport.txt',
      expiresAt: DateTime.utc(2026, 6, 30), // +15 days -> 0-30d bucket
      isPinnedVital: true,
      vitalNumber: 'X99887766',
      vitalSubtitle: 'Holder: Alex Mercer',
    );
    await seedVault.addDocument(
      title: 'Health Insurance Policy',
      category: DocumentCategory.insuranceLegal,
      contentBytes: Uint8List.fromList(utf8.encode('Policy details')),
      fileName: 'health.txt',
      expiresAt: DateTime.utc(2026, 7, 30), // +45 days -> 31-60d bucket
    );
    await seedVault.addDocument(
      title: 'Home HVAC Warranty',
      category: DocumentCategory.homeWarranties,
      contentBytes: Uint8List.fromList(utf8.encode('Warranty details')),
      fileName: 'hvac.txt',
      expiresAt: DateTime.utc(2026, 8, 29), // +75 days -> 61-90d bucket
    );
    seedVault.lock();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sanctuaryAppDomainProvider.overrideWithValue(VaultService.appDomain),
          sanctuaryBackupConfigProvider.overrideWithValue(folioBackupConfig),
          backupSerializerProvider.overrideWith(
            (ref) => ref.watch(folioBackupSerializerProvider),
          ),
          secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
          vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
          vaultStorageProvider.overrideWithValue(storage),
          folioClockProvider.overrideWithValue(fixedClock),
          initialVaultMasterKeyProvider.overrideWithValue(testKey),
        ],
        child: const FolioApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Pinned Vital Cards strip is visible and masks the sensitive number by default
    expect(find.byKey(const Key('vital_cards_strip')), findsOneWidget);
    expect(find.text('*****7766'), findsOneWidget);
    expect(find.text('X99887766'), findsNothing);

    // Tap the pinned vital card -> opens Vital Card Sheet
    await tester.tap(find.byKey(Key('vital_card_${passport.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('vital_card_sheet')), findsOneWidget);
    expect(find.text('*****7766'), findsWidgets);
    expect(find.text('X99887766'), findsNothing);

    // Reveal sensitive number
    await tester.tap(find.byKey(const Key('vital_card_reveal_button')));
    await tester.pumpAndSettle();
    expect(find.text('X99887766'), findsOneWidget);

    // Copy sensitive number in 1 tap
    await tester.tap(find.byKey(const Key('vital_card_copy_button')));
    await tester.pumpAndSettle();
    expect(copiedText, 'X99887766');
    expect(find.text('Copied'), findsOneWidget);

    // Dismiss sheet and open 30/60/90-day Expiration Radar
    Navigator.of(tester.element(find.byKey(const Key('vital_card_sheet')))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('open_expiration_radar_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('expiration_radar_sheet')), findsOneWidget);
    expect(find.text('0-30d: 1'), findsOneWidget);
    expect(find.text('31-60d: 1'), findsOneWidget);
    expect(find.text('61-90d: 1'), findsOneWidget);
  });

  testWidgets(
    'PdfReaderScreen renders decrypted image documents via Image.memory with InteractiveViewer pinch and double-tap zoom',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Minimal valid 1x1 transparent PNG.
      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
      );

      final storage = InMemoryVaultStorage();
      final seedVault = VaultService(storage: storage, vaultClock: fixedClock);
      await seedVault.unlockWithMasterKey(testKey);
      final doc = await seedVault.addDocument(
        title: 'Passport Photo Page',
        category: DocumentCategory.identityPassports,
        contentBytes: Uint8List.fromList(pngBytes),
        fileName: 'passport.png',
        mimeType: 'image/png',
      );
      seedVault.lock();

      await tester.pumpWidget(
        _wrapWithProviders(
          storage: storage,
          masterKey: testKey,
          clock: fixedClock,
          home: PdfReaderScreen(documentId: doc.id),
        ),
      );
      await tester.pumpAndSettle();

      // Decrypted image renders directly via Image.memory inside InteractiveViewer.
      expect(find.byKey(const Key('pdf_interactive_viewer')), findsOneWidget);
      expect(find.byKey(const Key('folio_decrypted_image')), findsOneWidget);
      expect(find.textContaining('no extractable text'), findsNothing);
      expect(find.text('100%'), findsOneWidget);

      // Double-tap zooms to 200% and a second double-tap resets to 100%.
      final zoomTarget = find.byKey(const Key('pdf_double_tap_zoom_target'));
      final center = tester.getCenter(zoomTarget);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(find.text('200%'), findsOneWidget);

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
    },
  );
}
