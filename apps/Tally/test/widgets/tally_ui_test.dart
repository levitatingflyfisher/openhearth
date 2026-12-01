import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tally/main.dart';
import 'package:tally/screens/capture_screen.dart';
import 'package:tally/screens/settings_screen.dart';
import 'package:tally/services/receipt_repository.dart';
import 'package:tally/state/tally_providers.dart';

class _MemoryJournalFileWriter implements JournalFileWriter {
  String? lastFileName;
  String? lastContent;

  @override
  Future<String> writeJournal({
    required String fileName,
    required String content,
    bool append = false,
  }) async {
    lastFileName = fileName;
    lastContent = content;
    return '/memory/$fileName';
  }
}

void main() {
  Future<SharedPreferences> createPrefs([
    Map<String, Object> values = const {},
  ]) async {
    SharedPreferences.setMockInitialValues(values);
    return SharedPreferences.getInstance();
  }

  group('Tally UI flows', () {
    testWidgets(
      'empty home -> scan sample receipt -> edit split -> save -> export -> delete & undo',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final prefs = await createPrefs();
        final writer = _MemoryJournalFileWriter();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              journalFileWriterProvider.overrideWithValue(writer),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              ...tallyBackupOverrides(
                keyStoreOverride: InMemorySecureKeyStore(),
              ),
            ],
            child: const TallyApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Empty state invitation is visible and hides status/category filter clutter.
        expect(find.text('No receipts scanned yet'), findsOneWidget);
        expect(find.text('All categories'), findsNothing);
        expect(find.text('To export'), findsNothing);

        // Tap primary thumb-reachable Scan receipt button.
        await tester.tap(find.byKey(const Key('scan_receipt_primary_button')));
        await tester.pumpAndSettle();

        expect(find.byType(CaptureScreen), findsOneWidget);

        // Load sample grocery receipt from the AppBar action and verify math banner immediately.
        await tester.tap(find.text('Sample'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Math balanced'), findsOneWidget);

        // Scroll to parsed items and verify category split edit dialog works.
        final captureList = find.byType(ListView);
        await tester.dragFrom(const Offset(16, 650), const Offset(0, -500));
        await tester.pumpAndSettle();
        await tester.dragFrom(const Offset(16, 650), const Offset(0, -500));
        await tester.pumpAndSettle();
        expect(captureList, findsOneWidget);
        await tester.ensureVisible(find.text('Organic Whole Milk 1gal'));
        await tester.pumpAndSettle();
        expect(find.text('Organic Whole Milk 1gal'), findsOneWidget);
        await tester.tap(find.text('Organic Whole Milk 1gal'));
        await tester.pumpAndSettle();
        expect(find.text('Edit line item'), findsOneWidget);
        await tester.tap(find.byKey(const Key('line_item_save_button')));
        await tester.pumpAndSettle();

        // Save the parsed receipt back to home ledger.
        await tester.tap(find.byKey(const Key('save_receipt_button')));
        await tester.pumpAndSettle();

        expect(find.text("Trader Joe's"), findsOneWidget);
        expect(find.text(r'$27.19'), findsWidgets);

        // Search filter narrows the ledger cleanly.
        await tester.enterText(
          find.byKey(const Key('home_search_field')),
          'Walgreens',
        );
        await tester.pumpAndSettle();
        expect(find.text('No receipts match those filters'), findsOneWidget);

        await tester.tap(find.text('Clear filters'));
        await tester.pumpAndSettle();
        expect(find.text("Trader Joe's"), findsOneWidget);

        // Open Glean journal export sheet from the receipt card.
        final homeScroll = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Journal'),
          200,
          scrollable: homeScroll,
        );
        await tester.ensureVisible(find.text('Journal'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Journal'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Double-entry verified'), findsOneWidget);
        expect(find.byKey(const Key('journal_preview_text')), findsOneWidget);

        // Save .journal file and mark exported.
        await tester.tap(find.byKey(const Key('export_save_journal_button')));
        await tester.pumpAndSettle();

        expect(writer.lastFileName, 'tally-receipts.journal');
        expect(writer.lastContent, contains("Trader Joe's"));
        expect(writer.lastContent, contains('expenses:groceries'));
        expect(writer.lastContent, contains('liabilities:credit-card'));

        // Close sheet and confirm receipt now shows Exported badge.
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(find.text('Exported'), findsWidgets);

        // Deliberate delete offers persistent OhUndoBar; Undo restores receipt.
        await tester.scrollUntilVisible(
          find.text('Delete'),
          200,
          scrollable: homeScroll,
        );
        await tester.ensureVisible(find.text('Delete'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Deleted "Trader Joe\'s"'), findsOneWidget);
        expect(find.text('No receipts scanned yet'), findsOneWidget);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();

        expect(find.text("Trader Joe's"), findsOneWidget);
      },
    );

    testWidgets(
      'CaptureScreen detects math mismatch and offers one-tap sync recovery',
      (tester) async {
        final prefs = await createPrefs();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              ...tallyBackupOverrides(
                keyStoreOverride: InMemorySecureKeyStore(),
              ),
            ],
            child: const TallyApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('scan_receipt_primary_button')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.byKey(const Key('ocr_text_input')));
        await tester.enterText(
          find.byKey(const Key('ocr_text_input')),
          'CORNER GROCER\n2026-11-15\nMILK 4.00\nBREAD 3.00\nTAX 0.50\nTOTAL 9.50\n',
        );
        await tester.ensureVisible(find.byKey(const Key('parse_receipt_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('parse_receipt_button')));
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(const Key('sync_total_button')),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.byKey(const Key('sync_total_button')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Math mismatch'), findsOneWidget);
        expect(find.byKey(const Key('sync_total_button')), findsOneWidget);

        await tester.tap(find.byKey(const Key('sync_total_button')));
        await tester.pumpAndSettle();

        expect(find.textContaining('Math balanced'), findsOneWidget);
      },
    );

    testWidgets(
      'SettingsScreen renders Glean defaults, encrypted backup section, and privacy card',
      (tester) async {
        final prefs = await createPrefs();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              ...tallyBackupOverrides(
                keyStoreOverride: InMemorySecureKeyStore(),
              ),
            ],
            child: const TallyApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();

        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(find.text('Glean export defaults'), findsOneWidget);
        expect(find.byType(BackupSettingsSection), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Ghost-tier privacy'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Ghost-tier privacy'), findsOneWidget);
      },
    );

    test(
      'AndroidManifest declares ZERO INTERNET and ZERO uses-permission entries',
      () {
        final manifest = File('android/app/src/main/AndroidManifest.xml');
        expect(manifest.existsSync(), isTrue);
        final content = manifest.readAsStringSync();
        expect(content.contains('android.permission.INTERNET'), isFalse);
        expect(content.contains('<uses-permission'), isFalse);
      },
    );

    testWidgets(
      'phone-first Pick file imports receipt, hides Sample when editing, and supports 1-tap sample cleanup & line-item Undo',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final prefs = await createPrefs();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              receiptFilePickerProvider.overrideWithValue(
                () async => const PickedReceiptFile(
                  name: 'bakery_receipt.txt',
                  textContent:
                      'SUNRISE BAKERY\n2026-11-20\nCROISSANT 4.50\nESPRESSO 3.50\nTOTAL 8.00\n',
                ),
              ),
              ...tallyBackupOverrides(
                keyStoreOverride: InMemorySecureKeyStore(),
              ),
            ],
            child: const TallyApp(),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Add a real receipt via the phone-first Pick file button.
        await tester.tap(find.byKey(const Key('scan_receipt_primary_button')));
        await tester.pumpAndSettle();

        // Manual desktop path field is collapsed inside Advanced tile.
        expect(find.byKey(const Key('ocr_image_path_input')), findsNothing);
        expect(find.textContaining('/path/to/receipt.txt'), findsNothing);

        await tester.ensureVisible(
          find.byKey(const Key('pick_receipt_file_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pick_receipt_file_button')));
        await tester.pumpAndSettle();

        final captureScroll = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.byKey(const Key('math_check_banner')),
          -200,
          scrollable: captureScroll,
        );
        expect(find.textContaining('Math balanced'), findsOneWidget);

        // Remove a line item and restore it with persistent OhUndoBar.
        await tester.scrollUntilVisible(
          find.text('Remove'),
          200,
          scrollable: captureScroll,
        );
        await tester.ensureVisible(find.text('Remove').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove').first);
        await tester.pumpAndSettle();
        expect(find.textContaining('Removed "'), findsOneWidget);
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.text('Croissant'), findsOneWidget);

        // Save user receipt.
        await tester.tap(find.byKey(const Key('save_receipt_button')));
        await tester.pumpAndSettle();
        expect(find.text('Sunrise Bakery'), findsOneWidget);
        expect(
          find.byKey(const Key('remove_example_receipts_banner')),
          findsNothing,
        );

        // Editing an existing receipt hides the Sample AppBar action.
        await tester.tap(find.text('Sunrise Bakery'));
        await tester.pumpAndSettle();
        expect(find.text('Edit receipt'), findsOneWidget);
        expect(find.text('Sample'), findsNothing);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // 2. Load and save a Sample receipt; verify 1-tap Remove sample deletes
        // ONLY the sample receipt while preserving Sunrise Bakery.
        await tester.tap(find.byKey(const Key('scan_receipt_primary_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sample'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('save_receipt_button')));
        await tester.pumpAndSettle();

        expect(find.text("Trader Joe's"), findsOneWidget);
        expect(find.text('Sunrise Bakery'), findsOneWidget);
        expect(
          find.byKey(const Key('remove_example_receipts_banner')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('remove_example_receipts_button')),
        );
        await tester.pumpAndSettle();

        expect(find.text("Trader Joe's"), findsNothing);
        expect(find.text('Sunrise Bakery'), findsOneWidget);
        expect(find.text('Removed sample receipt'), findsOneWidget);
      },
    );

    testWidgets(
      'CaptureScreen reports honest image OCR unavailability when picking a photo without native ONNX runtime',
      (tester) async {
        final prefs = await createPrefs();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
              receiptFilePickerProvider.overrideWithValue(
                () async => const PickedReceiptFile(
                  name: 'grocery_photo.jpg',
                  path: '/nonexistent/grocery_photo.jpg',
                ),
              ),
              ...tallyBackupOverrides(
                keyStoreOverride: InMemorySecureKeyStore(),
              ),
            ],
            child: const TallyApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('scan_receipt_primary_button')));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('On-device image OCR is not linked in this build'),
          findsOneWidget,
        );

        await tester.ensureVisible(
          find.byKey(const Key('pick_receipt_file_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pick_receipt_file_button')));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('On-device image OCR is not available in this build for grocery_photo.jpg'),
          findsOneWidget,
        );
      },
    );
  });
}
