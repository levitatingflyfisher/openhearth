import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'canonical_json.dart';
import 'hearth_key.dart';
import 'hledger_crdt_store.dart';
import 'signed_op.dart';

class RangeQuery {
  const RangeQuery({
    required this.lower,
    required this.upper,
    required this.count,
    required this.xorHex,
  });

  final String lower;
  final String upper;
  final int count;
  final String xorHex;

  Map<String, Object?> toJson() => {
    'lower': lower,
    'upper': upper,
    'count': count,
    'xor_hex': xorHex,
  };
}

class SyncReport {
  const SyncReport({
    required this.roundTrips,
    required this.pushed,
    required this.fetched,
    required this.endpointUsed,
  });

  final int roundTrips;
  final int pushed;
  final int fetched;
  final String endpointUsed;
}

class RangeReconciler {
  static final _sha256 = Sha256();

  static Future<String> xorFingerprint(Iterable<String> opIds) async {
    final acc = Uint8List(32);
    for (final id in opIds) {
      final digest = await _sha256.hash(utf8.encode(id));
      for (var i = 0; i < 32; i++) {
        acc[i] ^= digest.bytes[i];
      }
    }
    return bytesToHex(acc);
  }
}

/// Transport abstraction allowing pluggable HTTP Blind Mailbox, Cloudflare Worker,
/// Direct LAN Drop peer, or in-memory mirror relays with automatic failover.
abstract class BlindMailboxTransport {
  String get label;

  Future<List<Map<String, dynamic>>> reconcile(
    String mailboxId,
    List<RangeQuery> ranges,
  );

  Future<List<EncryptedOp>> fetchEnvelopes(
    String mailboxId,
    List<String> opIds,
  );

  Future<int> pushEnvelopes(
    String mailboxId,
    List<EncryptedOp> envelopes,
    String writeToken,
  );
}

class HttpBlindMailboxTransport implements BlindMailboxTransport {
  HttpBlindMailboxTransport({required String baseUrl, http.Client? client})
    : baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
      _client = client ?? http.Client();

  final String baseUrl;
  final http.Client _client;

  @override
  String get label => baseUrl;

  @override
  Future<List<Map<String, dynamic>>> reconcile(
    String mailboxId,
    List<RangeQuery> ranges,
  ) async {
    final resp = await _client.post(
      Uri.parse('$baseUrl/v1/mailbox/$mailboxId/reconcile'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'ranges': ranges.map((r) => r.toJson()).toList()}),
    );
    if (resp.statusCode != 200) {
      throw StateError('Relay reconcile failed: HTTP ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['results'] as List<dynamic>).cast<Map<String, dynamic>>();
  }

  @override
  Future<List<EncryptedOp>> fetchEnvelopes(
    String mailboxId,
    List<String> opIds,
  ) async {
    if (opIds.isEmpty) return const [];
    final resp = await _client.post(
      Uri.parse('$baseUrl/v1/mailbox/$mailboxId/fetch'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'op_ids': opIds}),
    );
    if (resp.statusCode != 200) {
      throw StateError('Relay fetch failed: HTTP ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['envelopes'] as List<dynamic>)
        .map((e) => EncryptedOp.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<int> pushEnvelopes(
    String mailboxId,
    List<EncryptedOp> envelopes,
    String writeToken,
  ) async {
    if (envelopes.isEmpty) return 0;
    final resp = await _client.post(
      Uri.parse('$baseUrl/v1/mailbox/$mailboxId/push'),
      headers: {
        'Content-Type': 'application/json',
        'X-HearthDrop-Write-Token': writeToken,
      },
      body: jsonEncode({'envelopes': envelopes.map((e) => e.toJson()).toList()}),
    );
    if (resp.statusCode != 200) {
      throw StateError('Relay push failed: HTTP ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['accepted'] as num).toInt();
  }
}

/// Multi-relay client supporting Direct LAN fast-path preference and automatic
/// zero-data-loss failover across mirror blind mailboxes.
class BlindMailboxClient {
  BlindMailboxClient({
    required this.key,
    required this.transports,
  });

  final HearthKey key;
  final List<BlindMailboxTransport> transports;

  Future<SyncReport> syncWithFailover(
    HledgerCrdtStore store, {
    int epoch = 1,
  }) async {
    Object? lastError;
    for (final transport in transports) {
      try {
        return await syncSingle(store, transport, epoch: epoch);
      } catch (e) {
        lastError = e;
      }
    }
    throw StateError('All blind mailbox transports failed: $lastError');
  }

  Future<SyncReport> syncSingle(
    HledgerCrdtStore store,
    BlindMailboxTransport transport, {
    int epoch = 1,
  }) async {
    final epochKeys = await key.deriveEpoch(epoch);
    final entries = store.ops.values
        .where((op) => op.epoch == epoch)
        .map((op) => (op: op, sortKey: HearthKey.makeSortKey(op.hlcMs, op.opId)))
        .toList()
      ..sort((a, b) => a.sortKey.compareTo(b.sortKey));

    final localById = <String, SignedOp>{
      for (final e in entries) e.op.opId: e.op,
    };

    final needFetch = <String>{};
    final needPush = <String>{};
    var queue = [(lower: '', upper: '\uffff')];
    var roundTrips = 0;

    while (queue.isNotEmpty) {
      final queries = <RangeQuery>[];
      for (final rng in queue) {
        final inRange = entries
            .where(
              (e) =>
                  e.sortKey.compareTo(rng.lower) >= 0 &&
                  e.sortKey.compareTo(rng.upper) < 0,
            )
            .map((e) => e.op.opId)
            .toList();
        queries.add(
          RangeQuery(
            lower: rng.lower,
            upper: rng.upper,
            count: inRange.length,
            xorHex: await RangeReconciler.xorFingerprint(inRange),
          ),
        );
      }

      roundTrips++;
      final results = await transport.reconcile(epochKeys.mailboxId, queries);
      final nextQueue = <({String lower, String upper})>[];

      for (final res in results) {
        final status = res['status'] as String;
        if (status == 'match') continue;
        if (status == 'ids') {
          final lower = res['lower'] as String;
          final upper = res['upper'] as String;
          final remoteIds =
              (res['op_ids'] as List<dynamic>).cast<String>().toSet();
          final localIds = entries
              .where(
                (e) =>
                    e.sortKey.compareTo(lower) >= 0 &&
                    e.sortKey.compareTo(upper) < 0,
              )
              .map((e) => e.op.opId)
              .toSet();
          for (final rid in remoteIds) {
            if (!localById.containsKey(rid)) needFetch.add(rid);
          }
          for (final lid in localIds) {
            if (!remoteIds.contains(lid)) needPush.add(lid);
          }
        } else if (status == 'split') {
          final subs = (res['subranges'] as List<dynamic>)
              .cast<Map<String, dynamic>>();
          for (final sub in subs) {
            final lower = sub['lower'] as String;
            final upper = sub['upper'] as String;
            final remoteCount = (sub['count'] as num).toInt();
            final remoteXor = sub['xor_hex'] as String;
            final localSub = entries
                .where(
                  (e) =>
                      e.sortKey.compareTo(lower) >= 0 &&
                      e.sortKey.compareTo(upper) < 0,
                )
                .map((e) => e.op.opId)
                .toList();
            final localXor = await RangeReconciler.xorFingerprint(localSub);
            if (localSub.length != remoteCount || localXor != remoteXor) {
              nextQueue.add((lower: lower, upper: upper));
            }
          }
        }
      }
      queue = nextQueue;
    }

    var fetched = 0;
    if (needFetch.isNotEmpty) {
      roundTrips++;
      final envs = await transport.fetchEnvelopes(
        epochKeys.mailboxId,
        needFetch.toList(),
      );
      for (final env in envs) {
        final op = await key.decryptOp(env, expectedEpoch: epoch);
        final res = await store.ingest(op);
        if (res.accepted) fetched++;
      }
    }

    var pushed = 0;
    if (needPush.isNotEmpty) {
      final envs = <EncryptedOp>[];
      for (final lid in needPush) {
        envs.add(await key.encryptOp(localById[lid]!, epochOverride: epoch));
      }
      roundTrips++;
      pushed = await transport.pushEnvelopes(
        epochKeys.mailboxId,
        envs,
        epochKeys.writeToken,
      );
    }

    return SyncReport(
      roundTrips: roundTrips,
      pushed: pushed,
      fetched: fetched,
      endpointUsed: transport.label,
    );
  }
}
