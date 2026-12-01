import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models/vault_document.dart';
import 'package:folio/screens/add_document_screen.dart';
import 'package:folio/screens/document_detail_screen.dart';
import 'package:folio/screens/pdf_reader_screen.dart';
import 'package:folio/screens/scan_assembler_screen.dart';
import 'package:folio/screens/settings_screen.dart';
import 'package:folio/screens/signature_screen.dart';
import 'package:folio/screens/vault_home_screen.dart';
import 'package:folio/services/pdf_signer.dart';
import 'package:folio/services/vault_service.dart';
import 'package:folio/services/vault_storage.dart';
import 'package:folio/state/folio_providers.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// WCAG SC 1.4.10 Reflow width: 320 CSS px.
const Size _kNarrow = Size(320, 640);

/// WCAG SC 1.4.4 Resize Text maximum: 200%.
const double _kMaxScale = 2.0;

/// Approximates Android 14+ non-linear text scaling curve (small text scales
/// faster than display headings) alongside the linear 2.0x sweep.
class _NonLinearTextScaler extends TextScaler {
  const _NonLinearTextScaler(this.factor);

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
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15));
  final testKey = Uint8List.fromList(List.filled(32, 11));

  final curves = <String, TextScaler>{
    'linear': const TextScaler.linear(_kMaxScale),
    'android14-nonlinear': const _NonLinearTextScaler(_kMaxScale),
  };

  Future<({InMemoryVaultStorage storage, VaultDocument doc})> seedVault() async {
    final storage = InMemoryVaultStorage();
    final vault = VaultService(storage: storage, vaultClock: fixedClock);
    await vault.unlockWithMasterKey(testKey);
    final samplePdf = const PureDartPdfSigner().assembleMultiPagePdf(
      documentTitle: 'Passport & Household Insurance Bundle',
      pages: const [
        ScannedPageInput(
          title: 'Page 1 Summary',
          bodyText: 'Passport renewal record expires soon. Keep inside fireproof drawer.',
        ),
        ScannedPageInput(
          title: 'Page 2 Signature',
          bodyText: 'Household authorization and policy schedule.',
        ),
      ],
    );
    final doc = await vault.addDocument(
      title: 'Passport & Household Insurance Bundle',
      category: DocumentCategory.identityPassports,
      contentBytes: samplePdf,
      fileName: 'passport_bundle.pdf',
      tags: const ['passport', 'renewal'],
      notes: 'Keep inside fireproof drawer',
      ocrText: 'Passport renewal record expires soon.',
      expiresAt: DateTime.utc(2026, 7, 1),
      isPinnedVital: true,
      vitalNumber: 'X99887766',
      vitalSubtitle: 'Holder: Alex Mercer',
    );
    vault.lock();
    return (storage: storage, doc: doc);
  }

  Future<void> pumpScreenAtScale(
    WidgetTester tester, {
    required Widget screen,
    required InMemoryVaultStorage storage,
    required TextScaler scaler,
  }) async {
    tester.view.physicalSize = _kNarrow;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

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
        child: MaterialApp(
          theme: OhTheme.light(),
          darkTheme: OhTheme.hearthDark(),
          home: MediaQuery(
            data: MediaQueryData(size: _kNarrow, textScaler: scaler),
            child: screen,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final curve in curves.entries) {
    testWidgets('VaultHomeScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seedVault();
      await pumpScreenAtScale(
        tester,
        screen: const VaultHomeScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('AddDocumentScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seedVault();
      await pumpScreenAtScale(
        tester,
        screen: const AddDocumentScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('DocumentDetailScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seedVault();
      await pumpScreenAtScale(
        tester,
        screen: DocumentDetailScreen(documentId: seeded.doc.id),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('SignatureScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seedVault();
      await pumpScreenAtScale(
        tester,
        screen: SignatureScreen(document: seeded.doc),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('SettingsScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seedVault();
      await pumpScreenAtScale(
        tester,
        screen: const SettingsScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('PdfReaderScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seedVault();
      await pumpScreenAtScale(
        tester,
        screen: PdfReaderScreen(
          documentId: seeded.doc.id,
          initialStampMode: true,
        ),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('ScanAssemblerScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seedVault();
      await pumpScreenAtScale(
        tester,
        screen: const ScanAssemblerScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
