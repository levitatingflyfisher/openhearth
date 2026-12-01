import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oh_fleet_conformance/oh_fleet_conformance.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tally/main.dart';
import 'package:tally/models/receipt.dart';
import 'package:tally/screens/capture_screen.dart';
import 'package:tally/screens/export_journal_sheet.dart';
import 'package:tally/screens/home_screen.dart';
import 'package:tally/screens/settings_screen.dart';
import 'package:tally/state/tally_providers.dart';
import 'package:tally/theme/tally_theme.dart';

const kNarrow = Size(320, 640);
const kMaxScale = 2.0;

/// Approximates Android 14+ non-linear font scaling where small text scales
/// faster than large headings.
class NonLinearTextScaler extends TextScaler {
  const NonLinearTextScaler(this.factor);

  final double factor;

  @override
  double scale(double fontSize) {
    final taper = (fontSize / 30.0).clamp(0.0, 1.0);
    final effective = factor - (factor - 1.0) * 0.3 * taper;
    return fontSize * effective;
  }

  @override
  double get textScaleFactor => factor;
}

void main() {
  final sampleReceipt = Receipt(
    id: 'a11y-1',
    merchant: "Trader Joe's",
    date: DateTime(2026, 11, 14),
    lineItems: const [
      ReceiptLineItem(
        id: 'i1',
        description: 'Organic Whole Milk 1gal',
        unitPriceCents: 499,
        totalCents: 499,
        category: ExpenseCategories.groceries,
      ),
      ReceiptLineItem(
        id: 'i2',
        description: 'Paper Towels 2pk',
        unitPriceCents: 649,
        totalCents: 649,
        category: ExpenseCategories.household,
      ),
    ],
    subtotalCents: 1148,
    taxCents: 52,
    totalCents: 1200,
    createdAt: DateTime.utc(2026, 11, 14),
  );

  Future<SharedPreferences> createPrefsWithSample() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    return prefs;
  }

  Widget wrapScreen(SharedPreferences prefs, Widget screen, {TextScaler? scaler}) {
    final child = MaterialApp(
      theme: TallyTheme.light,
      home: screen,
    );
    return ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
        ...tallyBackupOverrides(
          keyStoreOverride: InMemorySecureKeyStore(),
        ),
      ],
      child: scaler == null
          ? child
          : MediaQuery(
              data: MediaQueryData(size: kNarrow, textScaler: scaler),
              child: child,
            ),
    );
  }

  final screens = <String, Widget>{
    'HomeScreen': const HomeScreen(),
    'CaptureScreen': CaptureScreen(existingReceipt: sampleReceipt),
    'ExportJournalSheet': Scaffold(
      body: ExportJournalSheet(receipts: [sampleReceipt]),
    ),
    'SettingsScreen': const SettingsScreen(),
  };

  final curves = <String, TextScaler>{
    'linear': const TextScaler.linear(kMaxScale),
    'android14-nonlinear': const NonLinearTextScaler(kMaxScale),
  };

  for (final screen in screens.entries) {
    for (final curve in curves.entries) {
      testWidgets('${screen.key} survives 320dp at 2x (${curve.key})',
          (tester) async {
        final prefs = await createPrefsWithSample();
        tester.view.physicalSize = kNarrow;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          wrapScreen(prefs, screen.value, scaler: curve.value),
        );
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason: '${screen.key} overflowed at 320dp under ${curve.key}',
        );
      });
    }
  }

  testWidgets('HomeScreen primary action sweep (360dp x 1.3 and 320dp x 3.0)',
      (tester) async {
    final prefs = await createPrefsWithSample();
    await runPrimaryActionSweep(
      tester,
      pumpScreen: () => tester.pumpWidget(wrapScreen(prefs, const HomeScreen())),
      primaryAction: find.byKey(const Key('scan_receipt_primary_button')),
    );
  });

  testWidgets('CaptureScreen primary action sweep (360dp x 1.3 and 320dp x 3.0)',
      (tester) async {
    final prefs = await createPrefsWithSample();
    await runPrimaryActionSweep(
      tester,
      pumpScreen: () => tester.pumpWidget(
        wrapScreen(prefs, CaptureScreen(existingReceipt: sampleReceipt)),
      ),
      primaryAction: find.byKey(const Key('save_receipt_button')),
    );
  });
}
