import 'dart:io';

import 'package:domovoi_app/main.dart';
import 'package:domovoi_app/services/domovoi_host_bridge.dart';
import 'package:domovoi_app/services/model_zoo_catalog.dart';
import 'package:domovoi_app/state/domovoi_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderScope> _buildApp({
  required MemoryDomovoiHostBridge bridge,
  Locale? locale,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  return ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      domovoiHostBridgeProvider.overrideWithValue(bridge),
      modelZooEntriesProvider.overrideWithValue(
        ModelZooCatalog.bundledDefaults,
      ),
    ],
    child: DomovoiApp(locale: locale),
  );
}

void main() {
  group('Domovoi companion app', () {
    testWidgets(
        'boots in On-Device Only mode and displays Model Zoo metadata with zero Airlock strings',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(await _buildApp(bridge: bridge));
      await tester.pumpAndSettle();

      expect(find.text('On-Device Only'), findsWidgets);
      expect(
        find.text('Nothing leaves this device. All AI runs locally.'),
        findsOneWidget,
      );
      expect(find.textContaining('Airlock'), findsNothing);
      expect(find.text('0 MB idle'), findsOneWidget);
      expect(find.text('60s LRU unload'), findsOneWidget);
      expect(find.text('onTrimMemory ready'), findsOneWidget);
      expect(find.text('Gemma 4 E2B'), findsOneWidget);
      expect(find.text('USA / UK'), findsWidgets);
      expect(find.text('Gemma'), findsWidgets);

      await tester.scrollUntilVisible(
        find.text('KitchenGTCRN-Lite Dereverb'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Earprint Hybrid Diarizer'), findsOneWidget);
      expect(find.text('SHA-256 e5d40e6f282f'), findsOneWidget);
      expect(find.text('KitchenGTCRN-Lite Dereverb'), findsOneWidget);
      expect(find.text('SHA-256 9901fed4074d'), findsOneWidget);
      expect(find.text('Clean-Room USA'), findsWidgets);
    });

    testWidgets(
        'Master Switch toggles On-Device Only <-> Cloud Assist with honest status copy',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(await _buildApp(bridge: bridge));
      await tester.pumpAndSettle();

      expect(bridge.airlockEnabled, isFalse);
      await tester.tap(find.byKey(const Key('cloud_assist_switch')));
      await tester.pumpAndSettle();

      expect(bridge.airlockEnabled, isTrue);
      expect(find.text('Cloud Assist'), findsWidgets);
      expect(
        find.text(
          'Cloud Assist sends prompts to your chosen AI provider. Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), but cannot catch everything.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Airlock'), findsNothing);

      await tester.tap(find.byKey(const Key('cloud_assist_switch')));
      await tester.pumpAndSettle();

      expect(bridge.airlockEnabled, isFalse);
      expect(find.text('On-Device Only'), findsWidgets);
      expect(
        find.text('Nothing leaves this device. All AI runs locally.'),
        findsOneWidget,
      );
    });

    testWidgets(
        'Assist tab shows Always On-Device, editable Review Before Sending sheet, share rehydration, and Stove pair',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(await _buildApp(bridge: bridge));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Assist'));
      await tester.pumpAndSettle();

      expect(find.text('Always On-Device'), findsOneWidget);
      expect(
        find.text('Locked folders and vaults never leave this device.'),
        findsOneWidget,
      );
      expect(find.textContaining('Airlock'), findsNothing);

      // Path A: Review Before Sending sheet highlights tokens and allows editing
      final reviewBtn = find.byKey(const Key('review_before_sending_button'));
      await tester.ensureVisible(reviewBtn);
      await tester.tap(reviewBtn);
      await tester.pumpAndSettle();

      expect(find.text('Review Before Sending'), findsWidgets);
      final highlightedWidget = tester.widget<Text>(
        find.byKey(const Key('outbound_highlighted_preview')),
      );
      final previewPlain = highlightedWidget.textSpan!.toPlainText();
      expect(previewPlain, contains('[CARD_1]'));
      expect(previewPlain, contains('[PERSON_1]'));
      expect(previewPlain, isNot(contains('4532 0151')));

      // User trims outbound text right inside the sheet before approving
      final editField = find.byKey(const Key('outbound_edit_field'));
      await tester.enterText(
        editField,
        '[STORE_1]\nWhole Milk \$4.29\nTotal \$4.29',
      );
      await tester.pumpAndSettle();
      final updatedPreview = tester
          .widget<Text>(find.byKey(const Key('outbound_highlighted_preview')))
          .textSpan!
          .toPlainText();
      expect(updatedPreview, '[STORE_1]\nWhole Milk \$4.29\nTotal \$4.29');

      final approveBtn = find.byKey(const Key('approve_send_outbound_button'));
      await tester.ensureVisible(approveBtn);
      await tester.tap(approveBtn);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('approved_outbound_summary')),
        findsOneWidget,
      );

      // Path B: Review & Share opens editable sheet and shares edited outbound text
      final shareBtn = find.byKey(const Key('review_share_button'));
      await tester.scrollUntilVisible(
        shareBtn,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(shareBtn);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('outbound_edit_field')),
        '[STORE_1] | Cashier: [PERSON_1] | Card [CARD_1]\nWhole Milk \$4.29',
      );
      await tester.pumpAndSettle();
      final shareApprove =
          find.byKey(const Key('approve_send_outbound_button'));
      await tester.ensureVisible(shareApprove);
      await tester.tap(shareApprove);
      await tester.pumpAndSettle();

      expect(bridge.sharedPackets, hasLength(1));
      expect(bridge.sharedPackets.single, contains('---OH-JSON---'));
      expect(bridge.sharedPackets.single, contains('[STORE_1]'));
      expect(bridge.sharedPackets.single, isNot(contains('4532')));
      expect(bridge.sharedPackets.single, isNot(contains('Marcus')));

      final pasteField = find.byKey(const Key('paste_reply_field'));
      await tester.scrollUntilVisible(
        pasteField,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(
        pasteField,
        '---OH-JSON---\n{"store":"[STORE_1]","cashier":"[PERSON_1]","card":"[CARD_1]"}\n---END-OH-JSON---',
      );
      final restoreBtn = find.byKey(const Key('restore_reply_button'));
      await tester.ensureVisible(restoreBtn);
      await tester.tap(restoreBtn);
      await tester.pumpAndSettle();
      expect(find.textContaining('Cornerstone Market #402'), findsWidgets);
      expect(find.textContaining('Marcus'), findsWidgets);
      expect(find.textContaining('[CARD_1]'), findsWidgets);

      // Path C: Home Stove QR Pair on port 4663
      final hostField = find.byKey(const Key('stove_host_field'));
      await tester.scrollUntilVisible(
        hostField,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(hostField, 'stove://192.168.1.99:4663');
      final pairBtn = find.byKey(const Key('pair_stove_button'));
      await tester.ensureVisible(pairBtn);
      await tester.tap(pairBtn);
      await tester.pumpAndSettle();
      expect(find.text('Paired'), findsOneWidget);
      expect(find.text('Port 4663'), findsOneWidget);
    });

    testWidgets(
        '320dp x 2.0x large-text sweep produces zero layout overflow across all tabs and preview sheet',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(2.0),
          ),
          child: await _buildApp(bridge: bridge),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Assist'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final reviewBtn = find.byKey(const Key('review_before_sending_button'));
      await tester.scrollUntilVisible(
        reviewBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(reviewBtn);
      await tester.pumpAndSettle();
      await tester.tap(reviewBtn);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final cancelBtn = find.text('Cancel');
      await tester.ensureVisible(cancelBtn);
      await tester.pumpAndSettle();
      await tester.tap(cancelBtn);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'gen-l10n Spanish locale (es) renders typed AppLocalizations copy across Vault and Assist',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(
        await _buildApp(bridge: bridge, locale: const Locale('es')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Solo en el dispositivo'), findsWidgets);
      expect(
        find.text('Nada sale de este dispositivo. Toda la IA funciona localmente.'),
        findsOneWidget,
      );
      expect(find.textContaining('Airlock'), findsNothing);

      await tester.tap(find.byKey(const Key('cloud_assist_switch')));
      await tester.pumpAndSettle();
      expect(find.text('Asistencia en la nube'), findsWidgets);

      await tester.tap(find.text('Asistencia'));
      await tester.pumpAndSettle();
      expect(find.text('Siempre en el dispositivo'), findsOneWidget);
      expect(find.text('Revisar antes de enviar'), findsOneWidget);
    });

    test('Model Zoo manifest matches bundled asset and enforces zero Chinese provenance',
        () {
      final canonical = File('../../model-zoo/manifest.json').readAsStringSync();
      final bundled =
          File('assets/model_zoo_manifest.json').readAsStringSync();
      expect(bundled, canonical);

      final entries = ModelZooCatalog.parseManifestJson(canonical);
      expect(entries.length, ModelZooCatalog.bundledDefaults.length);
      expect(entries.length, greaterThanOrEqualTo(8));

      final bannedOrigin = RegExp(
        r'\b(china|chinese|qwen|deepseek|baidu|alibaba|tencent|bytedance|zhipu|minimax|sensevoice|funasr)\b',
        caseSensitive: false,
      );
      final allowedLicenses = {
        'MIT',
        'Apache-2.0',
        'Gemma',
        'Clean-Room OpenHearth',
      };
      final sha64 = RegExp(r'^[0-9a-f]{64}$');

      for (var i = 0; i < entries.length; i++) {
        final e = entries[i];
        final d = ModelZooCatalog.bundledDefaults[i];
        expect(e.id, d.id);
        expect(e.sha256, d.sha256);
        expect(allowedLicenses.contains(e.license), isTrue, reason: e.id);
        expect(bannedOrigin.hasMatch('${e.name} ${e.vendor} ${e.originCountry}'),
            isFalse,
            reason: e.id);
        if (e.sha256 != null) {
          expect(sha64.hasMatch(e.sha256!), isTrue, reason: e.id);
        }
      }
    });
  });
}
