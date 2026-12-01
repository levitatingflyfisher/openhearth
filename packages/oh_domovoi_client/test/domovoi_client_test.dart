import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:oh_domovoi_client/oh_domovoi_client.dart';

void main() {
  group('DomovoiClient and Airlock IPC contract', () {
    test('Brain.complete always routes strictly locally', () async {
      final transport = LoopbackDomovoiTransport();
      final client = DomovoiClient(transport: transport);

      final out = await client.complete('Two eggs and toast');
      expect(out, contains(DomovoiModelIds.gemma4E2b));
      expect(transport.lastRoutePolicy, DomovoiRoutePolicy.localOnly);
      expect(transport.lastZone, ClearanceZone.standard);
    });

    test('AirlockScrubbedPayload rejects Never-Leave zones at construction', () {
      for (final zone in const [
        ClearanceZone.lucidaLockedFolder,
        ClearanceZone.folioEncryptedVault,
        ClearanceZone.bulwarkSecrets,
      ]) {
        expect(
          () => AirlockScrubbedPayload(
            scrubbedText: 'anything',
            zone: zone,
            rehydrationMap: const {},
            approvalToken: 'tok-1',
            withheldSummary: 'none',
          ),
          throwsA(isA<NeverLeaveZoneException>()),
        );
      }
    });

    test('completeViaAirlock scrubs outbound and rehydrates safe tokens only', () async {
      final airlock = FamilyDataAirlock(
        familyNames: const ['Elena'],
        storeAliases: const ['Cornerstone Market #402'],
      );
      final scrub = airlock.scrub(
        'Elena paid VISA 4532 0151 1283 0366 at Cornerstone Market #402',
        zone: ClearanceZone.receipts,
      );
      final payload = AirlockScrubbedPayload.fromScrubResult(
        result: scrub,
        zone: ClearanceZone.receipts,
        approvalToken: 'approve-42',
      );

      final transport = LoopbackDomovoiTransport(
        onComplete: (modelId, prompt, zone, policy, token) {
          expect(prompt, isNot(contains('Elena')));
          expect(prompt, isNot(contains('4532')));
          expect(policy, DomovoiRoutePolicy.airlockCloudOptIn);
          expect(token, 'approve-42');
          return '[PERSON_1] spent at [STORE_1] with [CARD_1].';
        },
      );
      final client = DomovoiClient(transport: transport);

      final reply = await client.completeViaAirlock(
        payload,
        routePolicy: DomovoiRoutePolicy.airlockCloudOptIn,
      );
      expect(reply, contains('Elena'));
      expect(reply, contains('Cornerstone Market #402'));
      expect(reply, contains('[CARD_1]'));
      expect(reply, isNot(contains('4532')));
    });

    test('Path B Share-Sheet bridge emits scrubbed packet and parses reply', () async {
      final airlock = FamilyDataAirlock(
        familyNames: const ['Marcus'],
        storeAliases: const ['Cornerstone Market #402'],
      );
      final scrub = airlock.scrub(
        'Cornerstone Market #402 Cashier: Marcus Card **** **** **** 4421',
        zone: ClearanceZone.receipts,
      );
      final payload = AirlockScrubbedPayload.fromScrubResult(
        result: scrub,
        zone: ClearanceZone.receipts,
        approvalToken: 'share-1',
      );
      final transport = LoopbackDomovoiTransport();
      final client = DomovoiClient(transport: transport);

      await client.shareViaExistingSubscription(
        appName: 'Tally',
        taskInstruction: 'Categorize items.',
        scrubbed: payload,
      );

      expect(transport.sharedPackets, hasLength(1));
      expect(transport.sharedPackets.single, contains('---OH-JSON---'));
      expect(transport.sharedPackets.single, isNot(contains('Marcus')));
      expect(transport.sharedPackets.single, isNot(contains('4421')));

      final parsed = client.extractAndRehydrateShareReply(
        '---OH-JSON---\n{"store":"[STORE_1]","cashier":"[PERSON_1]","card":"[CARD_1]"}\n---END-OH-JSON---',
        payload,
      );
      expect(parsed, contains('Cornerstone Market #402'));
      expect(parsed, contains('Marcus'));
      expect(parsed, contains('[CARD_1]'));
    });

    test('local OCR and local PCM16 STT dispatch through transport', () async {
      final transport = LoopbackDomovoiTransport();
      final client = DomovoiClient(transport: transport);

      final ocr = await client.runLocalOcr(
        imageBytes: Uint8List.fromList([1, 2, 3, 4]),
        width: 640,
        height: 480,
      );
      expect(ocr, contains('640 x 480'));

      final stt = await client.transcribeLocalPcm16(
        pcm16: Int16List.fromList([10, -10, 20, -20]),
      );
      expect(stt, contains('4 samples'));
    });

    test('non-Chinese default model IDs are strictly enforced', () {
      const ids = [
        DomovoiModelIds.gemma4E2b,
        DomovoiModelIds.gemma4E4b,
        DomovoiModelIds.moonshineV2Small,
        DomovoiModelIds.piperLessacMed,
        DomovoiModelIds.siglip2Base,
        DomovoiModelIds.doctrOcrInt8,
      ];
      for (final id in ids) {
        final lower = id.toLowerCase();
        expect(lower, isNot(contains('qwen')));
        expect(lower, isNot(contains('rapidocr')));
        expect(lower, isNot(contains('paddle')));
      }
    });
  });
}
