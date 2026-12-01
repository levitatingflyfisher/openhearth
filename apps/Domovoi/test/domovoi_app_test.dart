import 'package:domovoi_app/main.dart';
import 'package:domovoi_app/services/domovoi_host_bridge.dart';
import 'package:domovoi_app/state/domovoi_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderScope> _buildApp({
  required MemoryDomovoiHostBridge bridge,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  return ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      domovoiHostBridgeProvider.overrideWithValue(bridge),
    ],
    child: const DomovoiApp(),
  );
}

void main() {
  group('Domovoi companion app', () {
    testWidgets('boots in Local Only mode and lists non-Chinese shared models',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(await _buildApp(bridge: bridge));
      await tester.pumpAndSettle();

      expect(find.text('Local Only'), findsWidgets);
      expect(find.text('0 MB idle'), findsOneWidget);
      expect(find.text('60s LRU unload'), findsOneWidget);
      expect(find.text('onTrimMemory ready'), findsOneWidget);
      expect(find.text('Gemma 4 E2B'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('DocTR'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Moonshine-v2 Small'), findsOneWidget);
      expect(find.text('Piper VITS'), findsOneWidget);
      expect(find.text('DocTR'), findsOneWidget);
    });

    testWidgets('Master Switch physically toggles :airlock relay ON and OFF',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(await _buildApp(bridge: bridge));
      await tester.pumpAndSettle();

      expect(bridge.airlockEnabled, isFalse);
      await tester.tap(find.byKey(const Key('master_airlock_switch')));
      await tester.pumpAndSettle();

      expect(bridge.airlockEnabled, isTrue);
      expect(find.text('Airlock ON'), findsOneWidget);

      await tester.tap(find.byKey(const Key('master_airlock_switch')));
      await tester.pumpAndSettle();

      expect(bridge.airlockEnabled, isFalse);
      expect(find.text('Local Only'), findsWidgets);
    });

    testWidgets(
        'Assist tab previews redaction, shares scrubbed packet, rehydrates reply, and pairs Home Stove',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      await tester.pumpWidget(await _buildApp(bridge: bridge));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Assist'));
      await tester.pumpAndSettle();

      // Path A: Airlock Redaction Preview sheet
      final previewBtn = find.byKey(const Key('preview_airlock_button'));
      await tester.ensureVisible(previewBtn);
      await tester.tap(previewBtn);
      await tester.pumpAndSettle();
      expect(find.text('Airlock Redaction Preview'), findsOneWidget);
      final previewWidget = tester.widget<SelectableText>(
        find.byKey(const Key('airlock_preview_text')),
      );
      expect(previewWidget.data, contains('[CARD_1]'));
      expect(previewWidget.data, isNot(contains('4532 0151')));
      await tester.tap(find.text('Close preview'));
      await tester.pumpAndSettle();

      // Path B: $0 Share-Sheet Bridge + local rehydration
      final shareBtn = find.byKey(const Key('scrub_share_button'));
      await tester.scrollUntilVisible(
        shareBtn,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(shareBtn);
      await tester.pumpAndSettle();
      expect(bridge.sharedPackets, hasLength(1));
      expect(bridge.sharedPackets.single, contains('---OH-JSON---'));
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

    testWidgets('320dp x 2.0x large-text sweep produces zero layout overflow',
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

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
