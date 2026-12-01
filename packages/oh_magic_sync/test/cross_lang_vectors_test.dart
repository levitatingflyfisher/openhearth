import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:oh_magic_sync/oh_magic_sync.dart';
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
  late Map<String, dynamic> vectors;

  setUpAll(() {
    final file = File('test/fixtures/cross_lang_vectors.json');
    vectors = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  });

  group('HearthDrop v1 Cross-Language Interop (JS WebCrypto <-> Dart)', () {
    test('HKDF epoch keys, mailbox_id, write_token, and SAS match JS byte-for-byte', () async {
      final key = HearthKey.fromHex(vectors['master_hex'] as String);
      final derived = await key.deriveEpoch((vectors['epoch'] as num).toInt());
      final expected = vectors['derived'] as Map<String, dynamic>;

      expect(bytesToHex(derived.aeadKeyBytes), equals(expected['aead_key_hex']));
      expect(
        bytesToHex(derived.blobDedupKeyBytes),
        equals(expected['blob_dedup_key_hex']),
      );
      expect(derived.mailboxId, equals(expected['mailbox_id']));
      expect(derived.writeToken, equals(expected['write_token']));

      final devices = vectors['devices'] as Map<String, dynamic>;
      final sas = await key.computeSasCode(
        base64Decode(devices['android_pub_b64'] as String),
        base64Decode(devices['iphone_pub_b64'] as String),
      );
      expect(sas, equals(devices['sas_code']));
    });

    test('Decrypts and re-encrypts WebCrypto AES-256-GCM envelopes byte-for-byte', () async {
      final key = HearthKey.fromHex(vectors['master_hex'] as String);
      final epoch = (vectors['epoch'] as num).toInt();
      final jsEnvs = (vectors['envelopes'] as List<dynamic>)
          .map((e) => EncryptedOp.fromJson(e as Map<String, dynamic>))
          .toList();
      final jsOps = (vectors['ops'] as List<dynamic>)
          .cast<Map<String, dynamic>>();

      final store = HledgerCrdtStore();
      for (var i = 0; i < jsEnvs.length; i++) {
        final env = jsEnvs[i];
        expect(env.bucketBytes, equals(4096));

        final decrypted = await key.decryptOp(env, expectedEpoch: epoch);
        expect(await decrypted.verify(), isTrue);
        expect(decrypted.opId, equals(jsOps[i]['op_id']));

        // Re-encrypt with identical nonce and assert exact ciphertext match!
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

      // Range XOR fingerprint matches JS byte-for-byte
      final fp = await RangeReconciler.xorFingerprint(
        jsOps.map((o) => o['op_id'] as String),
      );
      expect(fp, equals(vectors['range_xor_fingerprint_hex']));

      // CRDT balances and deterministic state hash match JS byte-for-byte
      final expectedCrdt = vectors['expected_crdt'] as Map<String, dynamic>;
      final mat = store.materialize();
      expect(mat.balancesCents, equals(expectedCrdt['balances_cents']));
      expect(await store.stateHash(), equals(expectedCrdt['state_hash']));
    });

    test('Keyed convergent blob chunk encryption matches JS WebCrypto byte-for-byte', () async {
      final key = HearthKey.fromHex(vectors['master_hex'] as String);
      final bv = vectors['blob_vector'] as Map<String, dynamic>;
      final plain = base64Decode(bv['plaintext_b64'] as String);
      final nonce = Uint8List.fromList(hexToBytes(bv['nonce_hex'] as String));

      final enc = await key.encryptBlobChunk(plain, nonceOverride: nonce);
      expect(enc.chunkId, equals(bv['chunk_id']));
      expect(enc.bucketBytes, equals(bv['bucket_bytes']));
      expect(base64Encode(enc.frame), equals(bv['frame_b64']));

      final dec = await key.decryptBlobChunk(enc.chunkId, enc.frame);
      expect(dec, equals(plain));
    });
  });

  group('Offline Conflict Convergence, Failover, and Key Revocation', () {
    test('Concurrent offline Glean + Tally edits converge with failover across blind relays', () async {
      final key = HearthKey.generate();
      final devA = await DeviceIdentity.generate('android-pixel9');
      final devB = await DeviceIdentity.generate('iphone-safari-pwa');

      final storeA = HledgerCrdtStore();
      final storeB = HledgerCrdtStore();

      // Offline edits on Device A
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
      final rcptA = await SignedOp.create(
        identity: devA,
        epoch: 1,
        kind: 'tally.receipt',
        hlcMs: 1765256001000,
        parents: [txA.opId],
        body: {
          'receipt_id': 'rcpt_99',
          'merchant': 'Whole Foods',
          'total_cents': 6400,
          'date': '2026-12-09',
          'category': 'Expenses:Groceries',
        },
      );
      await storeA.ingest(txA);
      await storeA.ingest(rcptA);

      // Simultaneous offline edits on Device B (links receipt + adds separate tx)
      final rcptB = await SignedOp.create(
        identity: devB,
        epoch: 1,
        kind: 'tally.receipt',
        hlcMs: 1765256002000,
        body: {
          'receipt_id': 'rcpt_99',
          'linked_tx_id': 'tx_100',
        },
      );
      final txB = await SignedOp.create(
        identity: devB,
        epoch: 1,
        kind: 'glean.tx',
        hlcMs: 1765256003000,
        parents: [rcptB.opId],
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
      await storeB.ingest(rcptB);
      await storeB.ingest(txB);

      // Primary relay dies; automatic failover to mirror relay with zero re-pairing!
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
      expect(r1.pushed, equals(2));

      final r2 = await clientB.syncWithFailover(storeB);
      expect(r2.fetched, equals(2));
      expect(r2.pushed, equals(2));

      final r3 = await clientA.syncWithFailover(storeA);
      expect(r3.fetched, equals(2));

      // Next reconcile takes 1 RTT and transfers 0 ops
      final r4 = await clientA.syncWithFailover(storeA);
      expect(r4.roundTrips, equals(1));
      expect(r4.pushed, equals(0));
      expect(r4.fetched, equals(0));

      // Exact state hash convergence + non-conflicting receipt fields preserved
      expect(await storeA.stateHash(), equals(await storeB.stateHash()));
      final mat = storeA.materialize();
      expect(mat.balancesCents['Assets:Checking'], equals(-10600));
      expect(mat.receipts.single['merchant'], equals('Whole Foods'));
      expect(mat.receipts.single['linked_tx_id'], equals('tx_100'));

      // 50-year hledger plain text archival export contains both entries
      final hledger = storeA.exportHledgerText();
      expect(hledger, contains('Whole Foods'));
      expect(hledger, contains('Shell Gas'));
    });

    test('Lost phone revocation rejects forged epoch-2 ops and preserves epoch-1 history', () async {
      final lostPhone = await DeviceIdentity.generate('lost-android');
      final wifeIphone = await DeviceIdentity.generate('iphone-safari');
      final store = HledgerCrdtStore();

      final legitOp = await SignedOp.create(
        identity: lostPhone,
        epoch: 1,
        kind: 'glean.tx',
        hlcMs: 1765256100000,
        body: {
          'tx_id': 'tx_before_loss',
          'date': '2026-12-08',
          'payee': 'Bakery',
          'postings': [
            {'account': 'Expenses:Food', 'amount_cents': 1200, 'currency': 'USD'},
            {'account': 'Assets:Checking', 'amount_cents': -1200, 'currency': 'USD'},
          ],
        },
      );
      expect((await store.ingest(legitOp)).accepted, isTrue);

      final revokeOp = await SignedOp.create(
        identity: wifeIphone,
        epoch: 1,
        kind: 'device.revoke',
        hlcMs: 1765256200000,
        parents: [legitOp.opId],
        body: {
          'revoked_pub': lostPhone.pubB64,
          'effective_epoch': 2,
          'reason': 'lost_device',
        },
      );
      expect((await store.ingest(revokeOp)).accepted, isTrue);

      final forgedEpoch2 = await SignedOp.create(
        identity: lostPhone,
        epoch: 2,
        kind: 'glean.tx',
        hlcMs: 1765256300000,
        body: {
          'tx_id': 'tx_forged',
          'date': '2026-12-09',
          'payee': 'Attacker',
          'postings': [
            {'account': 'Expenses:Other', 'amount_cents': 99900, 'currency': 'USD'},
            {'account': 'Assets:Checking', 'amount_cents': -99900, 'currency': 'USD'},
          ],
        },
      );
      final forgedRes = await store.ingest(forgedEpoch2);
      expect(forgedRes.accepted, isFalse);
      expect(forgedRes.reason, equals('device_revoked'));

      // Pre-revocation history preserved
      expect(store.materialize().transactions.length, equals(1));
      expect(store.materialize().transactions.single['payee'], equals('Bakery'));
    });

    test('Rejects unbalanced double-entry Glean transactions', () async {
      final dev = await DeviceIdentity.generate('buggy-client');
      final store = HledgerCrdtStore();
      final badTx = await SignedOp.create(
        identity: dev,
        epoch: 1,
        kind: 'glean.tx',
        hlcMs: 1765256400000,
        body: {
          'tx_id': 'tx_bad',
          'date': '2026-12-09',
          'payee': 'Broken',
          'postings': [
            {'account': 'Expenses:Food', 'amount_cents': 500, 'currency': 'USD'},
            {'account': 'Assets:Checking', 'amount_cents': -400, 'currency': 'USD'},
          ],
        },
      );
      final res = await store.ingest(badTx);
      expect(res.accepted, isFalse);
      expect(res.reason, equals('unbalanced_postings'));
    });
  });
}
