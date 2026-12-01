import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:domovoi/domovoi.dart';
import 'package:domovoi_app/main.dart';
import 'package:domovoi_app/services/domovoi_host_bridge.dart';
import 'package:domovoi_app/services/model_vault_storage.dart';
import 'package:domovoi_app/services/model_zoo_catalog.dart';
import 'package:domovoi_app/state/domovoi_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Standard BIP39 test vector (12 words, valid checksum).
const String _kTestMnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const String _kOtherMnemonic =
    'legal winner thank year wave sausage worth useful legal winner thank yellow';

List<ModelZooEntry> _loadBundledCatalog() {
  final raw = File('assets/model_zoo_manifest.json').readAsStringSync();
  return ModelZooCatalog.parseManifestJson(raw);
}

Future<ProviderScope> _buildApp({
  required MemoryDomovoiHostBridge bridge,
  Locale? locale,
  StovePairingVerifier? stoveVerifier,
  ModelVaultStorage? storage,
  DomovoiHostSnapshot? snapshot,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  final catalog = _loadBundledCatalog();
  return ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      domovoiHostBridgeProvider.overrideWithValue(bridge),
      modelZooEntriesProvider.overrideWithValue(catalog),
      if (snapshot != null)
        domovoiHostSnapshotProvider.overrideWithValue(snapshot),
      if (storage != null) modelVaultStorageProvider.overrideWithValue(storage),
      if (stoveVerifier != null)
        stovePairingVerifierProvider.overrideWithValue(stoveVerifier),
    ],
    child: DomovoiApp(locale: locale),
  );
}

// Allows loopback HttpServer / StoveServer tests inside a file that also runs
// testWidgets (TestWidgetsFlutterBinding overrides global HttpOverrides to 400).
Future<T> _withRealLoopbackHttp<T>(Future<T> Function() action) async {
  final previous = HttpOverrides.current;
  HttpOverrides.global = null;
  try {
    return await action();
  } finally {
    HttpOverrides.global = previous;
  }
}

void main() {
  group('Domovoi companion app', () {
    testWidgets(
        'boots in On-Device Only mode with honest Not installed status and zero Airlock strings',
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
      expect(find.text('Not installed'), findsWidgets);
      expect(find.text('Ready'), findsNothing);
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
        'Master Switch toggles On-Device Only <-> Cloud Assist via host bridge',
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
        'Assist tab shows Always On-Device, editable Review Before Sending sheet, share rehydration, and verified Stove pair',
        (tester) async {
      final bridge = MemoryDomovoiHostBridge();
      String? verifiedHost;
      int? verifiedPort;
      await tester.pumpWidget(
        await _buildApp(
          bridge: bridge,
          stoveVerifier: ({
            required String host,
            required int port,
            required List<int> seed,
          }) async {
            expect(seed.length, 64);
            verifiedHost = host;
            verifiedPort = port;
          },
        ),
      );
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

      // Path C: Home Stove QR Pair on port 4663 requires valid BIP39 phrase
      final hostField = find.byKey(const Key('stove_host_field'));
      await tester.scrollUntilVisible(
        hostField,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(hostField, 'stove://stove.local:4663');
      final phraseField = find.byKey(const Key('stove_phrase_field'));
      await tester.ensureVisible(phraseField);
      await tester.enterText(phraseField, _kTestMnemonic);
      final pairBtn = find.byKey(const Key('pair_stove_button'));
      await tester.ensureVisible(pairBtn);
      await tester.tap(pairBtn);
      await tester.pumpAndSettle();

      expect(verifiedHost, 'stove.local');
      expect(verifiedPort, 4663);
      expect(bridge.stovePaired, isTrue);
      expect(bridge.stoveDerivedKeyBase64, isNotNull);
      expect(base64Decode(bridge.stoveDerivedKeyBase64!).length, 32);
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

    test(
        'Model Zoo manifest matches bundled asset byte-for-byte with zero duplicate SHA-256 aliases and zero Chinese provenance',
        () {
      final canonical = File('../../model-zoo/manifest.json').readAsStringSync();
      final bundled =
          File('assets/model_zoo_manifest.json').readAsStringSync();
      expect(bundled, canonical);

      final entries = ModelZooCatalog.parseManifestJson(canonical);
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

      for (final e in entries) {
        expect(allowedLicenses.contains(e.license), isTrue, reason: e.id);
        expect(
          bannedOrigin.hasMatch('${e.name} ${e.vendor} ${e.originCountry}'),
          isFalse,
          reason: e.id,
        );
        if (e.sha256 != null) {
          expect(sha64.hasMatch(e.sha256!), isTrue, reason: e.id);
        }
        final seenArtifactShas = <String>{};
        for (final art in e.artifacts) {
          if (art.sha256 != null) {
            expect(
              seenArtifactShas.add(art.sha256!),
              isTrue,
              reason: 'Duplicate SHA-256 alias in ${e.id}: ${art.file}',
            );
          }
        }
      }
    });

    test(
        'ModelVaultStorage downloads with resumableDownload, enforces SHA-256 verification, and removes disk files',
        () => _withRealLoopbackHttp(() async {
      final tempDir = await Directory.systemTemp.createTemp('domovoi_vault_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final validBytes = utf8.encode('verified-onnx-model-weights-v1');
      final validSha = sha256.convert(validBytes).toString();
      final corruptBytes = utf8.encode('tampered-onnx-model-weights');

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        if (request.uri.path == '/good.onnx') {
          request.response.headers.contentLength = validBytes.length;
          request.response.add(validBytes);
        } else if (request.uri.path == '/bad.onnx') {
          request.response.headers.contentLength = corruptBytes.length;
          request.response.add(corruptBytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        request.response.close();
      });

      final goodEntry = ModelZooEntry(
        id: 'test-good-model',
        name: 'Test Good Model',
        vendor: 'Clean-Room OpenHearth',
        originCountry: 'USA',
        originBadge: 'USA',
        license: 'MIT',
        role: 'Test',
        sizeLabel: '1 KB',
        ramFootprint: '1 MB',
        benchmarkSummary: 'Test',
        downloadUrl: 'http://127.0.0.1:${server.port}/good.onnx',
        sharedBy: const ['Domovoi'],
        status: 'ready',
        defaultInstalled: false,
        sha256: validSha,
      );
      final badEntry = ModelZooEntry(
        id: 'test-bad-model',
        name: 'Test Bad Model',
        vendor: 'Clean-Room OpenHearth',
        originCountry: 'USA',
        originBadge: 'USA',
        license: 'MIT',
        role: 'Test',
        sizeLabel: '1 KB',
        ramFootprint: '1 MB',
        benchmarkSummary: 'Test',
        downloadUrl: 'http://127.0.0.1:${server.port}/bad.onnx',
        sharedBy: const ['Domovoi'],
        status: 'ready',
        defaultInstalled: false,
        sha256: validSha,
      );

      final dio = Dio();
      addTearDown(dio.close);
      final storage = ModelVaultStorage(
        resolveModelsDir: () async => tempDir,
        dio: dio,
      );

      // Initially not installed on disk.
      expect(await storage.isModelVerifiedOnDisk(goodEntry), isFalse);

      // Corrupted payload fails closed and leaves zero file on disk.
      await expectLater(
        () => storage.installModel(badEntry),
        throwsA(isA<ModelVaultException>()),
      );
      expect(await storage.isModelVerifiedOnDisk(badEntry), isFalse);
      expect(File('${tempDir.path}/bad.onnx').existsSync(), isFalse);

      // Valid payload downloads, verifies SHA-256, and promotes cleanly.
      final outcome = await storage.installModel(goodEntry);
      expect(outcome, TransferOutcome.completed);
      expect(await storage.isModelVerifiedOnDisk(goodEntry), isTrue);
      expect(File('${tempDir.path}/good.onnx').existsSync(), isTrue);

      // Removing deletes the weight file from disk.
      await storage.removeModel(goodEntry);
      expect(await storage.isModelVerifiedOnDisk(goodEntry), isFalse);
      expect(File('${tempDir.path}/good.onnx').existsSync(), isFalse);
    }));

    test(
        'pairStove performs live encrypted StoveServer handshake and refuses wrong phrase or offline host',
        () => _withRealLoopbackHttp(() async {
      final serverSeed = await DomovoiKeys.seedFromPhrase(_kTestMnemonic);
      final expectedKey = await DomovoiKeys.stoveKey(serverSeed);
      final fakeUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => fakeUpstream.close(force: true));
      fakeUpstream.listen((req) async {
        await req.drain<void>();
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'pong'},
              },
            ],
          }),
        );
        await req.response.close();
      });

      final stoveServer = StoveServer(
        0,
        expectedKey,
        Uri.parse('http://127.0.0.1:${fakeUpstream.port}/v1'),
        'test-model',
      );
      await stoveServer.start();
      addTearDown(stoveServer.stop);

      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = MemoryDomovoiHostBridge();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          domovoiHostBridgeProvider.overrideWithValue(bridge),
          modelZooEntriesProvider.overrideWithValue(const <ModelZooEntry>[]),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(domovoiControllerProvider.notifier);

      // Empty phrase is rejected.
      final emptyErr = await controller.pairStove(
        hostOrUri: 'stove://127.0.0.1:${stoveServer.port}',
        phrase: '',
      );
      expect(emptyErr, isNotNull);
      expect(bridge.stovePaired, isFalse);

      // Wrong BIP39 phrase is rejected cryptographically by StoveServer.
      final wrongErr = await controller.pairStove(
        hostOrUri: 'stove://127.0.0.1:${stoveServer.port}',
        phrase: _kOtherMnemonic,
      );
      expect(wrongErr, isNotNull);
      expect(bridge.stovePaired, isFalse);

      // Matching BIP39 phrase completes encrypted Stove handshake and seals exact HKDF key.
      final okErr = await controller.pairStove(
        hostOrUri: 'stove://127.0.0.1:${stoveServer.port}',
        phrase: _kTestMnemonic,
      );
      expect(okErr, isNull);
      expect(bridge.stovePaired, isTrue);
      expect(bridge.stoveHost, '127.0.0.1');
      expect(bridge.stovePort, stoveServer.port);
      expect(bridge.stoveDerivedKeyBase64, base64Encode(expectedKey));

      // Unpair clears credentials.
      await controller.unpairStove();
      expect(bridge.stovePaired, isFalse);
      expect(bridge.stoveDerivedKeyBase64, isNull);
    }));

    test(
        'Android services eliminate cross-process MODE_PRIVATE SharedPreferences and hardcoded ready stubs',
        () {
      final mainActivity = File(
        'android/app/src/main/kotlin/com/openhearth/domovoi/MainActivity.kt',
      ).readAsStringSync();
      final localService = File(
        'android/app/src/main/kotlin/com/openhearth/domovoi/service/DomovoiLocalService.kt',
      ).readAsStringSync();
      final airlockService = File(
        'android/app/src/main/kotlin/com/openhearth/domovoi/service/DomovoiAirlockRelayService.kt',
      ).readAsStringSync();
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();

      for (final src in [mainActivity, localService, airlockService]) {
        expect(src, isNot(contains('getSharedPreferences')));
        expect(src, isNot(contains('MODE_PRIVATE')));
        expect(src, contains('DomovoiStateStore'));
      }
      expect(mainActivity, contains('decryptWithKeystore'));
      expect(mainActivity, contains('hintUnloadIdleModels'));
      expect(localService, isNot(contains('DocTR local OCR ready')));
      expect(localService, isNot(contains('Moonshine-v2 local STT ready')));
      expect(localService, isNot(contains('Piper VITS TTS ready')));
      expect(localService, contains('MODEL_NOT_INSTALLED'));
      expect(airlockService, isNot(contains('Cloud Assist relay verified request')));
      expect(manifest, contains('.state.DomovoiStateProvider'));
    });
  });
}
