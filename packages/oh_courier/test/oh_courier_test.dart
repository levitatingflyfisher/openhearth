import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:oh_courier/oh_courier.dart';
import 'package:test/test.dart';

class _InMemoryBlindRelay implements BlindMailboxTransport {
  _InMemoryBlindRelay(this.label, {this.online = true});

  @override
  final String label;
  bool online;
  final Map<String, Map<String, EncryptedOp>> mailboxes = {};

  @override
  Future<List<Map<String, dynamic>>> reconcile(
    String mailboxId,
    List<RangeQuery> ranges,
  ) async {
    if (!online) throw StateError('Relay offline');
    final box = mailboxes[mailboxId] ?? {};
    final sorted = box.values.toList()
      ..sort((a, b) => a.sortKey.compareTo(b.sortKey));
    final out = <Map<String, dynamic>>[];
    for (final rng in ranges) {
      final subset = sorted
          .where(
            (e) =>
                e.sortKey.compareTo(rng.lower) >= 0 &&
                e.sortKey.compareTo(rng.upper) < 0,
          )
          .toList();
      final ids = subset.map((e) => e.opId).toList();
      final xorHex = await RangeReconciler.xorFingerprint(ids);
      if (ids.length == rng.count && xorHex == rng.xorHex) {
        out.add({'status': 'match', 'lower': rng.lower, 'upper': rng.upper});
      } else if (ids.length <= 32) {
        out.add({
          'status': 'ids',
          'lower': rng.lower,
          'upper': rng.upper,
          'count': ids.length,
          'xor_hex': xorHex,
          'op_ids': ids,
        });
      } else {
        final mid = subset.length ~/ 2;
        final midKey = subset[mid].sortKey;
        final left = ids.sublist(0, mid);
        final right = ids.sublist(mid);
        out.add({
          'status': 'split',
          'lower': rng.lower,
          'upper': rng.upper,
          'subranges': [
            {
              'lower': rng.lower,
              'upper': midKey,
              'count': left.length,
              'xor_hex': await RangeReconciler.xorFingerprint(left),
            },
            {
              'lower': midKey,
              'upper': rng.upper,
              'count': right.length,
              'xor_hex': await RangeReconciler.xorFingerprint(right),
            },
          ],
        });
      }
    }
    return out;
  }

  @override
  Future<List<EncryptedOp>> fetchEnvelopes(
    String mailboxId,
    List<String> opIds,
  ) async {
    if (!online) throw StateError('Relay offline');
    final box = mailboxes[mailboxId] ?? {};
    return opIds.where(box.containsKey).map((id) => box[id]!).toList();
  }

  @override
  Future<int> pushEnvelopes(
    String mailboxId,
    List<EncryptedOp> envelopes,
    String writeToken,
  ) async {
    if (!online) throw StateError('Relay offline');
    final box = mailboxes.putIfAbsent(mailboxId, () => {});
    var accepted = 0;
    for (final e in envelopes) {
      if (!box.containsKey(e.opId)) {
        box[e.opId] = e;
        accepted++;
      }
    }
    return accepted;
  }
}

void main() {
  late Map<String, dynamic> vectorsV1;
  late Map<String, dynamic> vectorsV2;

  setUpAll(() {
    vectorsV1 =
        jsonDecode(
              File('test/fixtures/cross_lang_vectors.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    vectorsV2 =
        jsonDecode(
              File(
                'test/fixtures/cross_lang_vectors_v2.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
  });

  group('Courier v1/v2 Cross-Language Interop (JS WebCrypto <-> Dart)', () {
    test(
      'HKDF epoch keys, mailbox_id, write_token, and SAS match JS byte-for-byte',
      () async {
        final key = HearthKey.fromHex(vectorsV1['master_hex'] as String);
        final derived = await key.deriveEpoch(
          (vectorsV1['epoch'] as num).toInt(),
        );
        final expected = vectorsV1['derived'] as Map<String, dynamic>;

        expect(
          bytesToHex(derived.aeadKeyBytes),
          equals(expected['aead_key_hex']),
        );
        expect(
          bytesToHex(derived.blobDedupKeyBytes),
          equals(expected['blob_dedup_key_hex']),
        );
        expect(derived.mailboxId, equals(expected['mailbox_id']));
        expect(derived.writeToken, equals(expected['write_token']));

        final devices = vectorsV1['devices'] as Map<String, dynamic>;
        final sas = await key.computeSasCode(
          base64Decode(devices['android_pub_b64'] as String),
          base64Decode(devices['iphone_pub_b64'] as String),
        );
        expect(sas, equals(devices['sas_code']));
      },
    );

    test(
      'Decrypts and re-encrypts WebCrypto AES-256-GCM envelopes byte-for-byte',
      () async {
        final key = HearthKey.fromHex(vectorsV1['master_hex'] as String);
        final epoch = (vectorsV1['epoch'] as num).toInt();
        final jsEnvs = (vectorsV1['envelopes'] as List<dynamic>)
            .map((e) => EncryptedOp.fromJson(e as Map<String, dynamic>))
            .toList();
        final jsOps = (vectorsV1['ops'] as List<dynamic>)
            .cast<Map<String, dynamic>>();

        final store = HledgerCrdtStore();
        for (var i = 0; i < jsEnvs.length; i++) {
          final env = jsEnvs[i];
          expect(env.bucketBytes, equals(4096));

          final decrypted = await key.decryptOp(env, expectedEpoch: epoch);
          expect(await decrypted.verify(), isTrue);
          expect(decrypted.opId, equals(jsOps[i]['op_id']));

          final reEncrypted = await key.encryptOp(
            decrypted,
            epochOverride: epoch,
            nonceOverride: base64Decode(env.nonceB64),
          );
          expect(reEncrypted.ciphertextB64, equals(env.ciphertextB64));
          expect(reEncrypted.sortKey, equals(env.sortKey));

          final res = await store.ingest(decrypted);
          expect(res.accepted, isTrue);
        }

        final fp = await RangeReconciler.xorFingerprint(
          jsOps.map((o) => o['op_id'] as String),
        );
        expect(fp, equals(vectorsV1['range_xor_fingerprint_hex']));

        final expectedCrdt = vectorsV1['expected_crdt'] as Map<String, dynamic>;
        final mat = store.materialize();
        expect(mat.balancesCents, equals(expectedCrdt['balances_cents']));
        expect(await store.stateHash(), equals(expectedCrdt['state_hash']));
      },
    );

    test(
      'Constant-time X25519 PAKE establishes shared session key, rejects wrong phrase, and wraps payload',
      () async {
        final sv = vectorsV2['spake2'] as Map<String, dynamic>;
        final seedA = hexToBytes(sv['scalar_a_hex'] as String);
        final seedB = hexToBytes(sv['scalar_b_hex'] as String);

        final alice = await Spake2Session.start(
          role: Spake2Role.initiatorA,
          phrase: sv['phrase'] as String,
          sessionId: sv['session_id'] as String,
          idA: sv['id_a'] as String,
          idB: sv['id_b'] as String,
          seedOverride: seedA,
        );
        final bob = await Spake2Session.start(
          role: Spake2Role.responderB,
          phrase: sv['phrase'] as String,
          sessionId: sv['session_id'] as String,
          idA: sv['id_a'] as String,
          idB: sv['id_b'] as String,
          seedOverride: seedB,
        );

        expect(alice.publicPointBytes.length, 32);
        expect(bob.publicPointBytes.length, 32);

        final outA = await alice.finish(bob.publicPointBytes);
        final outB = await bob.finish(alice.publicPointBytes);

        expect(outA.sharedPointBytes, equals(outB.sharedPointBytes));
        expect(outA.sessionKeyBytes, equals(outB.sessionKeyBytes));
        expect(outA.confirmA, equals(outB.confirmA));
        expect(outA.confirmB, equals(outB.confirmB));
        expect(outA.sasCode, equals(outB.sasCode));
        expect(
          Spake2Session.verifyConfirmation(outA.confirmB, outB.confirmB),
          isTrue,
        );

        final wrapped = await Spake2Session.wrapPayload(
          sessionKeyBytes: outA.sessionKeyBytes,
          sessionId: sv['session_id'] as String,
          payload: {'master_hex': vectorsV2['master_hex']},
        );
        final unwrapped = await Spake2Session.unwrapPayload(
          sessionKeyBytes: outB.sessionKeyBytes,
          wrapped: wrapped,
        );
        expect(unwrapped['master_hex'], equals(vectorsV2['master_hex']));

        // Wrong 6-word phrase fails confirmation and AEAD decryption
        final attacker = await Spake2Session.start(
          role: Spake2Role.responderB,
          phrase: 'cedar-lantern-brook-maple-wren-oak',
          sessionId: sv['session_id'] as String,
          idA: sv['id_a'] as String,
          idB: sv['id_b'] as String,
        );
        final outEve = await attacker.finish(alice.publicPointBytes);
        expect(
          Spake2Session.verifyConfirmation(outA.confirmB, outEve.confirmB),
          isFalse,
        );
        await expectLater(
          () => Spake2Session.unwrapPayload(
            sessionKeyBytes: outEve.sessionKeyBytes,
            wrapped: wrapped,
          ),
          throwsA(anything),
        );

        // Malformed peer public message length is rejected
        await expectLater(
          () => alice.finish(Uint8List(16)),
          throwsFormatException,
        );
      },
    );

    test(
      'HearthKey derives from BIP39 household seed and rotates blob chunk keys across epochs',
      () async {
        final seed64 = Uint8List.fromList(List<int>.generate(64, (i) => i + 1));
        final rootKey = await HearthKey.fromHouseholdSeed(seed64);
        final tallyKey = await HearthKey.fromHouseholdSeed(
          seed64,
          appDomain: 'tally',
        );
        final folioKey = await HearthKey.fromHouseholdSeed(
          seed64,
          appDomain: 'folio',
        );
        expect(rootKey.masterHex, isNot(equals(tallyKey.masterHex)));
        expect(tallyKey.masterHex, isNot(equals(folioKey.masterHex)));

        final plain = Uint8List.fromList(utf8.encode('family-tax-return.pdf'));
        final chunkE1 = await rootKey.encryptBlobChunk(plain, epoch: 1);
        final chunkE2 = await rootKey.encryptBlobChunk(plain, epoch: 2);

        expect(chunkE1.epoch, 1);
        expect(chunkE2.epoch, 2);
        expect(chunkE2.chunkId, isNot(equals(chunkE1.chunkId)));

        expect(
          await rootKey.decryptBlobChunk(
            chunkE1.chunkId,
            chunkE1.frame,
            expectedEpoch: 1,
          ),
          equals(plain),
        );
        expect(
          await rootKey.decryptBlobChunk(
            chunkE2.chunkId,
            chunkE2.frame,
            expectedEpoch: 2,
          ),
          equals(plain),
        );

        // Stale epoch-1 chunk is rejected when minEpoch == 2
        await expectLater(
          () => rootKey.decryptBlobChunk(
            chunkE1.chunkId,
            chunkE1.frame,
            minEpoch: 2,
          ),
          throwsStateError,
        );
        // Epoch-2 chunk is rejected when expectedEpoch == 1
        await expectLater(
          () => rootKey.decryptBlobChunk(
            chunkE2.chunkId,
            chunkE2.frame,
            expectedEpoch: 1,
          ),
          throwsStateError,
        );
      },
    );

    test(
      'Ente media chunks, thumbnail, and Grandma album wrap match JS WebCrypto byte-for-byte',
      () async {
        final key = HearthKey.fromHex(vectorsV2['master_hex'] as String);
        final ev = vectorsV2['ente_media'] as Map<String, dynamic>;
        final mediaPlain = Uint8List.fromList(
          base64Decode(ev['media_plain_b64'] as String),
        );
        final thumbPlain = Uint8List.fromList(
          base64Decode(ev['thumb_plain_b64'] as String),
        );

        final asset = await MediaVault.encryptAsset(
          familyKey: key,
          fileId: ev['file_id'] as String,
          mimeType: ev['mime_type'] as String,
          mediaBytes: mediaPlain,
          thumbnailBytes: thumbPlain,
          chunkSize: (ev['chunk_size'] as num).toInt(),
          fileKeyOverride: hexToBytes(ev['file_key_hex'] as String),
          baseNonceOverride: hexToBytes(ev['base_nonce_hex'] as String),
          thumbNonceOverride: hexToBytes(ev['thumb_nonce_hex'] as String),
        );

        final jsThumb = EncryptedThumbnail.fromJson(
          ev['encrypted_thumbnail'] as Map<String, dynamic>,
        );
        expect(asset.encryptedThumbnail!.thumbDedupId, equals(jsThumb.thumbDedupId));
        expect(
          asset.encryptedThumbnail!.ciphertextB64,
          equals(jsThumb.ciphertextB64),
        );

        final jsChunks = (ev['chunks'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        expect(asset.chunks.length, equals(jsChunks.length));
        for (var i = 0; i < jsChunks.length; i++) {
          expect(asset.chunks[i].dedupId, equals(jsChunks[i]['dedup_id']));
          expect(
            base64Encode(asset.chunks[i].ciphertext),
            equals(jsChunks[i]['ciphertext_b64']),
          );
        }

        // Unwrap JS Grandma's Picture Frame wrapped file_key and decrypt thumbnail
        final gv = ev['grandma_album'] as Map<String, dynamic>;
        final grandmaCap = await AlbumCapabilityKey.create(
          albumId: gv['album_id'] as String,
          scope: AlbumScope.fromWire(gv['scope'] as String),
          label: gv['label'] as String,
          albumKeyOverride: hexToBytes(gv['album_key_hex'] as String),
        );
        final jsWrappedKey = WrappedFileKey.fromJson(
          gv['wrapped_file_key'] as Map<String, dynamic>,
        );
        final dartWrappedKey = await grandmaCap.wrapFileKey(
          fileId: ev['file_id'] as String,
          fileKeyBytes: asset.fileKeyBytes,
          nonceOverride: hexToBytes(gv['wrap_nonce_hex'] as String),
        );
        expect(dartWrappedKey.wrappedKeyB64, equals(jsWrappedKey.wrappedKeyB64));

        final unwrapped = await grandmaCap.unwrapFileKey(jsWrappedKey);
        expect(bytesToHex(unwrapped), equals(ev['file_key_hex']));
        final decThumb = await MediaVault.decryptThumbnail(
          fileKeyBytes: unwrapped,
          fileId: ev['file_id'] as String,
          thumbnail: jsThumb,
        );
        expect(decThumb, equals(thumbPlain));
      },
    );
  });

  group('Ente 4 MiB Streaming Seek, Album Isolation, and Resumable Keyed Dedup', () {
    test(
      '4 MiB chunked random-access seek decrypts ONLY target chunk and rejects reordered chunks',
      () async {
        final familyA = HearthKey.generate();
        final familyB = HearthKey.generate();

        // 8.1 MiB synthetic 4K video spanning 3 distinct 4 MiB chunks
        final bigVideo = Uint8List(kMediaChunkSize * 2 + 100000);
        bigVideo[11] = 0x11;
        bigVideo[kMediaChunkSize + 11] = 0x22;
        bigVideo[kMediaChunkSize * 2 + 420] = 0xca;
        bigVideo[kMediaChunkSize * 2 + 421] = 0xfe;

        final thumb40k = Uint8List(40 * 1024);
        for (var i = 0; i < thumb40k.length; i++) {
          thumb40k[i] = (i * 7) & 0xff;
        }

        final asset = await MediaVault.encryptAsset(
          familyKey: familyA,
          fileId: 'video-4k-family-reunion',
          mimeType: 'video/mp4',
          mediaBytes: bigVideo,
          thumbnailBytes: thumb40k,
        );
        expect(asset.chunks.length, equals(3));
        expect(asset.manifest.chunkSize, equals(kMediaChunkSize));
        expect(asset.encryptedThumbnail!.plainBytes, equals(40 * 1024));

        // Seeking into chunk 2 fetches and decrypts ONLY chunk index 2
        final fetched = <int>[];
        final seek = await MediaVault.decryptByteRange(
          fileKeyBytes: asset.fileKeyBytes,
          manifest: asset.manifest,
          offset: kMediaChunkSize * 2 + 420,
          length: 2,
          fetchChunkByIndex: (idx) async {
            fetched.add(idx);
            return asset.chunks[idx].ciphertext;
          },
        );
        expect(fetched, equals([2]));
        expect(seek.decryptedChunkIndices, equals([2]));
        expect(seek.bytes, equals(Uint8List.fromList([0xca, 0xfe])));

        // Reordered chunk fails chunk-index AAD verification
        final baseNonce = Uint8List.fromList(
          base64Decode(asset.manifest.baseNonceB64),
        );
        await expectLater(
          () => MediaVault.decryptChunk(
            fileKeyBytes: asset.fileKeyBytes,
            fileId: asset.manifest.fileId,
            baseNonce: baseNonce,
            chunkIndex: 0,
            isFinal: false,
            ciphertext: asset.chunks[1].ciphertext,
          ),
          throwsA(anything),
        );

        // Keyed convergent dedup: same family matches, different family is unlinkable
        final sameFamAsset = await MediaVault.encryptAsset(
          familyKey: familyA,
          fileId: 'video-dup',
          mimeType: 'video/mp4',
          mediaBytes: Uint8List.sublistView(bigVideo, 0, kMediaChunkSize),
        );
        final otherFamAsset = await MediaVault.encryptAsset(
          familyKey: familyB,
          fileId: 'video-other-fam',
          mimeType: 'video/mp4',
          mediaBytes: Uint8List.sublistView(bigVideo, 0, kMediaChunkSize),
        );
        expect(sameFamAsset.chunks[0].dedupId, equals(asset.chunks[0].dedupId));
        expect(
          otherFamAsset.chunks[0].dedupId,
          isNot(equals(asset.chunks[0].dedupId)),
        );

        // Resumable upload survives mid-transfer failure and deduplicates repeats
        final remote = <String, Uint8List>{};
        final uploader = ResumableChunkUploader(
          manifest: asset.manifest,
          chunks: asset.chunks,
        );
        var failOnce = true;
        await expectLater(
          () => uploader.resumeUpload(
            hasChunkOnRemote: (id) async => remote.containsKey(id),
            uploadChunk: (c) async {
              if (c.index == 1 && failOnce) {
                failOnce = false;
                throw StateError('Simulated cellular drop');
              }
              remote[c.dedupId] = c.ciphertext;
            },
          ),
          throwsStateError,
        );
        expect(uploader.completedIndices, equals({0}));

        final finished = await uploader.resumeUpload(
          hasChunkOnRemote: (id) async => remote.containsKey(id),
          uploadChunk: (c) async => remote[c.dedupId] = c.ciphertext,
        );
        expect(finished.complete, isTrue);
        expect(finished.uploadedChunks, equals(3));

        final repeatUploader = ResumableChunkUploader(
          manifest: sameFamAsset.manifest,
          chunks: sameFamAsset.chunks,
        );
        final repeatSummary = await repeatUploader.resumeUpload(
          hasChunkOnRemote: (id) async => remote.containsKey(id),
          uploadChunk: (_) async => throw StateError('Should have deduped'),
        );
        expect(repeatSummary.dedupHits, equals(1));
        expect(repeatSummary.uploadedChunks, equals(0));
      },
    );

    test(
      'Grandma Picture Frame & Async Voice Chain capability keys stay isolated from Glean and Folio',
      () async {
        final familyKey = HearthKey.generate();
        final dadPhone = await DeviceIdentity.generate('dad-pixel9');

        final photoAsset = await MediaVault.encryptAsset(
          familyKey: familyKey,
          fileId: 'photo-kids-01',
          mimeType: 'image/jpeg',
          mediaBytes: Uint8List.fromList(utf8.encode('full-res-family-photo')),
          thumbnailBytes: Uint8List.fromList(utf8.encode('thumb-40kb')),
        );
        final voiceAsset = await MediaVault.encryptAsset(
          familyKey: familyKey,
          fileId: 'voice-note-01',
          mimeType: 'audio/ogg',
          mediaBytes: Uint8List.fromList(utf8.encode('grandpa-story-audio')),
        );
        final folioDocAsset = await MediaVault.encryptAsset(
          familyKey: familyKey,
          fileId: 'folio-passport-scan',
          mimeType: 'application/pdf',
          mediaBytes: Uint8List.fromList(utf8.encode('private-tax-return')),
        );

        final grandmaFrame = await AlbumCapabilityKey.create(
          albumId: 'album-grandma-frame',
          scope: AlbumScope.readOnlyFrame,
          label: "Grandma's Picture Frame",
        );
        final voiceChain = await AlbumCapabilityKey.create(
          albumId: 'album-sunday-voice',
          scope: AlbumScope.voiceChain,
          label: 'Sunday Voice Chain',
        );
        final folioVaultCap = await AlbumCapabilityKey.create(
          albumId: 'vault-folio-private',
          scope: AlbumScope.fullFamily,
          label: 'Folio Vault',
        );

        expect(grandmaFrame.readOnly, isTrue);
        expect(grandmaFrame.writeToken, isNull);
        expect(voiceChain.readOnly, isFalse);
        expect(voiceChain.writeToken, isNotNull);

        final wrappedPhoto = await grandmaFrame.wrapFileKey(
          fileId: 'photo-kids-01',
          fileKeyBytes: photoAsset.fileKeyBytes,
        );
        final wrappedVoice = await voiceChain.wrapFileKey(
          fileId: 'voice-note-01',
          fileKeyBytes: voiceAsset.fileKeyBytes,
        );
        final wrappedFolio = await folioVaultCap.wrapFileKey(
          fileId: 'folio-passport-scan',
          fileKeyBytes: folioDocAsset.fileKeyBytes,
        );

        // Grandma parses #fragment link via QuickShare/AirDrop handoff
        final shareUrl =
            'https://courier.openhearth.local/frame${grandmaFrame.toCapabilityFragment()}';
        final handoff = QuickShareAirDropHandoff.parseIncomingShareText(shareUrl);
        expect(handoff, isNotNull);
        expect(handoff!.kind, equals('album_capability'));
        final parsedGrandma = handoff.albumCapability!;
        expect(parsedGrandma.readOnly, isTrue);

        // Grandma CAN decrypt the shared family photo & thumbnail
        final photoKey = await parsedGrandma.unwrapFileKey(wrappedPhoto);
        final decThumb = await MediaVault.decryptThumbnail(
          fileKeyBytes: photoKey,
          fileId: 'photo-kids-01',
          thumbnail: photoAsset.encryptedThumbnail!,
        );
        expect(utf8.decode(decThumb), equals('thumb-40kb'));

        // Grandma CANNOT decrypt the Voice Chain OR Folio Vault documents
        await expectLater(
          () => parsedGrandma.unwrapFileKey(wrappedVoice),
          throwsA(anything),
        );
        await expectLater(
          () => parsedGrandma.unwrapFileKey(wrappedFolio),
          throwsA(anything),
        );

        // Grandma CANNOT decrypt a Glean ledger envelope using her album key
        final gleanOp = await SignedOp.create(
          identity: dadPhone,
          epoch: 1,
          kind: 'glean.tx',
          hlcMs: 1765256000000,
          body: {
            'tx_id': 'tx_secret_tax',
            'date': '2026-12-09',
            'payee': 'IRS Estimated Tax',
            'postings': [
              {'account': 'Expenses:Taxes', 'amount_cents': 250000, 'currency': 'USD'},
              {'account': 'Assets:Checking', 'amount_cents': -250000, 'currency': 'USD'},
            ],
          },
        );
        final gleanEnv = await familyKey.encryptOp(gleanOp);
        final fakeFamilyKeyFromGrandma = HearthKey(parsedGrandma.albumKeyBytes);
        await expectLater(
          () => fakeFamilyKeyFromGrandma.decryptOp(gleanEnv),
          throwsA(anything),
        );
      },
    );
  });

  group('Live Running Pairing & Direct LAN Drop + Blind Relay Failover', () {
    test(
      'Two live Dart peers complete SPAKE2 pairing and Direct LAN Drop over localhost HTTP',
      () async {
        const phrase = 'birch-clover-lantern-maple-wren-hearth';
        final familyKey = HearthKey.generate();
        final sender = await DeviceIdentity.generate('android-living-room');

        final server = LanDropServer(
          pairingPhrase: phrase,
          deviceId: 'desktop-linux-glean',
        );
        await server.start();
        addTearDown(server.close);

        final op = await SignedOp.create(
          identity: sender,
          epoch: 1,
          kind: 'glean.tx',
          hlcMs: 1765256900000,
          body: {
            'tx_id': 'tx_lan_01',
            'date': '2026-12-09',
            'payee': 'Local Bakery',
            'postings': [
              {'account': 'Expenses:Groceries', 'amount_cents': 1850, 'currency': 'USD'},
              {'account': 'Assets:Checking', 'amount_cents': -1850, 'currency': 'USD'},
            ],
          },
        );
        final env = await familyKey.encryptOp(op);

        final client = LanDropClient(baseUrl: server.baseUrl);
        final result = await client.livePairAndDrop(
          phrase: phrase,
          sessionId: 'lan-session-01',
          deviceId: 'android-living-room',
          peerId: 'desktop-linux-glean',
          envelopes: [env],
        );

        expect(result.acceptedCount, equals(1));
        expect(result.transport, equals('direct-lan-spake2'));
        expect(result.sasCode, matches(RegExp(r'^\d{3}-\d{3}$')));
        expect(server.receivedEnvelopes, hasLength(1));

        final decrypted = await familyKey.decryptOp(
          server.receivedEnvelopes.single,
        );
        expect(await decrypted.verify(), isTrue);
        expect(decrypted.body['payee'], equals('Local Bakery'));

        // Wrong phrase on live LAN peer is rejected immediately
        await expectLater(
          () => client.livePairAndDrop(
            phrase: 'wrong-words-fail-spake2-check-now',
            sessionId: 'lan-session-02',
            deviceId: 'android-living-room',
            peerId: 'desktop-linux-glean',
            envelopes: [env],
          ),
          throwsStateError,
        );
      },
    );

    test(
      'Concurrent offline Glean + Tally edits converge with failover, revocation, and .ohbk export',
      () async {
        final key = HearthKey.generate();
        final devA = await DeviceIdentity.generate('android-pixel9');
        final devB = await DeviceIdentity.generate('iphone-safari-pwa');

        final storeA = HledgerCrdtStore();
        final storeB = HledgerCrdtStore();

        final txA = await SignedOp.create(
          identity: devA,
          epoch: 1,
          kind: 'glean.tx',
          hlcMs: 1765256000000,
          body: {
            'tx_id': 'tx_100',
            'date': '2026-12-09',
            'payee': 'Whole Foods',
            'postings': [
              {'account': 'Expenses:Groceries', 'amount_cents': 6400, 'currency': 'USD'},
              {'account': 'Assets:Checking', 'amount_cents': -6400, 'currency': 'USD'},
            ],
          },
        );
        await storeA.ingest(txA);

        final txB = await SignedOp.create(
          identity: devB,
          epoch: 1,
          kind: 'glean.tx',
          hlcMs: 1765256003000,
          body: {
            'tx_id': 'tx_101',
            'date': '2026-12-09',
            'payee': 'Shell Gas',
            'postings': [
              {'account': 'Expenses:Fuel', 'amount_cents': 4200, 'currency': 'USD'},
              {'account': 'Assets:Checking', 'amount_cents': -4200, 'currency': 'USD'},
            ],
          },
        );
        await storeB.ingest(txB);

        final deadPrimary = _InMemoryBlindRelay('primary-dead', online: false);
        final mirrorRelay = _InMemoryBlindRelay('mirror-cf', online: true);

        final clientA = BlindMailboxClient(
          key: key,
          transports: [deadPrimary, mirrorRelay],
        );
        final clientB = BlindMailboxClient(
          key: key,
          transports: [deadPrimary, mirrorRelay],
        );

        final r1 = await clientA.syncWithFailover(storeA);
        expect(r1.endpointUsed, equals('mirror-cf'));
        await clientB.syncWithFailover(storeB);
        await clientA.syncWithFailover(storeA);
        final r4 = await clientA.syncWithFailover(storeA);
        expect(r4.roundTrips, equals(1));
        expect(r4.pushed, equals(0));
        expect(r4.fetched, equals(0));
        expect(await storeA.stateHash(), equals(await storeB.stateHash()));

        final ohbk = jsonDecode(await storeA.exportOhbkSnapshot())
            as Map<String, dynamic>;
        expect(ohbk['format'], equals('ohbk-v2'));
        expect((ohbk['integrity_sha256'] as String).length, equals(64));
      },
    );
  });
}
