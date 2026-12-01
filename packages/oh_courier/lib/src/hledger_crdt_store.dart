import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'canonical_json.dart';
import 'signed_op.dart';

class IngestResult {
  const IngestResult({required this.accepted, this.reason});
  final bool accepted;
  final String? reason;
}

class MaterializedLedger {
  MaterializedLedger({
    required this.transactions,
    required this.receipts,
    required this.balancesCents,
    required this.revokedPubs,
  });

  final List<Map<String, Object?>> transactions;
  final List<Map<String, Object?>> receipts;
  final Map<String, int> balancesCents;
  final Map<String, int> revokedPubs;

  Map<String, Object?> toJson() => {
    'balancesCents': balancesCents,
    'receipts': receipts,
    'revokedPubs': revokedPubs,
    'transactions': transactions,
  };
}

/// Deterministic Glean hledger + Tally Receipt CRDT Store.
/// - Causal Hash-DAG with Ed25519 signature verification
/// - Keyhive-style epoch revocation enforcement
/// - Integer-cent double-entry zero-sum invariant validation
/// - Field-level LWW-Element-Map merge (highest (hlc_ms, op_id) wins)
class HledgerCrdtStore {
  final Map<String, SignedOp> ops = {};
  final Map<String, int> revokedPubs = {};
  static final _sha256 = Sha256();

  List<String> heads() {
    final referenced = <String>{};
    for (final op in ops.values) {
      referenced.addAll(op.parents);
    }
    return ops.keys.where((id) => !referenced.contains(id)).toList()..sort();
  }

  Future<IngestResult> ingest(
    SignedOp op, {
    bool verifySignature = true,
  }) async {
    if (ops.containsKey(op.opId)) {
      return const IngestResult(accepted: false, reason: 'duplicate');
    }
    if (verifySignature) {
      final valid = await op.verify();
      if (!valid) {
        return const IngestResult(accepted: false, reason: 'invalid_signature');
      }
    }
    final revokedAt = revokedPubs[op.devicePub];
    if (revokedAt != null && op.epoch >= revokedAt) {
      return const IngestResult(accepted: false, reason: 'device_revoked');
    }
    if (op.kind == 'glean.tx' && op.body['postings'] is List) {
      final postings = op.body['postings'] as List<dynamic>;
      var sum = 0;
      for (final p in postings) {
        final m = p as Map<dynamic, dynamic>;
        sum += (m['amount_cents'] as num).toInt();
      }
      if (sum != 0) {
        return const IngestResult(
          accepted: false,
          reason: 'unbalanced_postings',
        );
      }
    }

    ops[op.opId] = op;
    if (op.kind == 'device.revoke' && op.body['revoked_pub'] is String) {
      final revokedPub = op.body['revoked_pub'] as String;
      final targetEpoch =
          (op.body['effective_epoch'] as num?)?.toInt() ?? (op.epoch + 1);
      final prev = revokedPubs[revokedPub];
      if (prev == null || targetEpoch < prev) {
        revokedPubs[revokedPub] = targetEpoch;
      }
      ops.removeWhere(
        (_, existing) =>
            existing.devicePub == revokedPub && existing.epoch >= targetEpoch,
      );
    }
    return const IngestResult(accepted: true);
  }

  List<SignedOp> _sortedOps() {
    final list = ops.values.toList();
    list.sort((a, b) {
      final cmp = a.hlcMs.compareTo(b.hlcMs);
      if (cmp != 0) return cmp;
      return a.opId.compareTo(b.opId);
    });
    return list;
  }

  static bool _isNewer((int, String)? prev, int hlcMs, String opId) {
    if (prev == null) return true;
    if (hlcMs != prev.$1) return hlcMs > prev.$1;
    return opId.compareTo(prev.$2) > 0;
  }

  MaterializedLedger materialize() {
    final txRecords = <String, Map<String, Object?>>{};
    final txMeta = <String, Map<String, (int, String)>>{};
    final rcptRecords = <String, Map<String, Object?>>{};
    final rcptMeta = <String, Map<String, (int, String)>>{};

    for (final op in _sortedOps()) {
      if (op.kind == 'glean.tx') {
        final id = op.body['tx_id'] as String;
        final rec = txRecords.putIfAbsent(id, () => {'tx_id': id});
        final meta = txMeta.putIfAbsent(id, () => {});
        for (final entry in op.body.entries) {
          if (entry.key == 'tx_id') continue;
          if (_isNewer(meta[entry.key], op.hlcMs, op.opId)) {
            rec[entry.key] = entry.value;
            meta[entry.key] = (op.hlcMs, op.opId);
          }
        }
      } else if (op.kind == 'tally.receipt') {
        final id = op.body['receipt_id'] as String;
        final rec = rcptRecords.putIfAbsent(id, () => {'receipt_id': id});
        final meta = rcptMeta.putIfAbsent(id, () => {});
        for (final entry in op.body.entries) {
          if (entry.key == 'receipt_id') continue;
          if (_isNewer(meta[entry.key], op.hlcMs, op.opId)) {
            rec[entry.key] = entry.value;
            meta[entry.key] = (op.hlcMs, op.opId);
          }
        }
      }
    }

    final cleanTxs = txRecords.values
        .where((t) => t['deleted'] != true)
        .toList()
      ..sort((a, b) {
        final dc = ((a['date'] as String?) ?? '').compareTo(
          (b['date'] as String?) ?? '',
        );
        if (dc != 0) return dc;
        return (a['tx_id'] as String).compareTo(b['tx_id'] as String);
      });

    final cleanReceipts = rcptRecords.values
        .where((r) => r['deleted'] != true)
        .toList()
      ..sort((a, b) {
        final dc = ((a['date'] as String?) ?? '').compareTo(
          (b['date'] as String?) ?? '',
        );
        if (dc != 0) return dc;
        return (a['receipt_id'] as String).compareTo(b['receipt_id'] as String);
      });

    final balances = <String, int>{};
    for (final tx in cleanTxs) {
      final postings = (tx['postings'] as List<dynamic>?) ?? const [];
      for (final p in postings) {
        final m = p as Map<dynamic, dynamic>;
        final acct = m['account'] as String;
        final cents = (m['amount_cents'] as num).toInt();
        balances[acct] = (balances[acct] ?? 0) + cents;
      }
    }

    return MaterializedLedger(
      transactions: cleanTxs,
      receipts: cleanReceipts,
      balancesCents: balances,
      revokedPubs: Map<String, int>.from(revokedPubs),
    );
  }

  String exportHledgerText() {
    final state = materialize();
    final sb = StringBuffer()
      ..writeln(
        '; OpenHearth Glean Archival Export (hledger plain text, 50-year readable)',
      )
      ..writeln();
    for (final tx in state.transactions) {
      sb.writeln('${tx['date']} ${tx['payee']}  ; id:${tx['tx_id']}');
      final postings = (tx['postings'] as List<dynamic>?) ?? const [];
      for (final p in postings) {
        final m = p as Map<dynamic, dynamic>;
        final dollars = ((m['amount_cents'] as num).toInt() / 100.0)
            .toStringAsFixed(2);
        sb.writeln('    ${m['account']}    \$$dollars');
      }
      sb.writeln();
    }
    return sb.toString();
  }

  Future<String> exportOhbkSnapshot({
    int epoch = 1,
    List<Map<String, Object?>> albumManifests = const [],
  }) async {
    final payload = <String, Object?>{
      'format': 'ohbk-v2',
      'generator': 'OpenHearth Courier v2',
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'epoch': epoch,
      'ops': _sortedOps().map((o) => o.toJson()).toList(),
      'hledger_journal': exportHledgerText(),
      'album_manifests': albumManifests,
    };
    final sha = bytesToHex(
      (await _sha256.hash(utf8.encode(canonicalJson(payload)))).bytes,
    );
    return const JsonEncoder.withIndent('  ').convert({
      ...payload,
      'integrity_sha256': sha,
    });
  }

  Future<String> stateHash() async {
    final raw = utf8.encode(canonicalJson(materialize().toJson()));
    return bytesToHex((await _sha256.hash(raw)).bytes);
  }
}
