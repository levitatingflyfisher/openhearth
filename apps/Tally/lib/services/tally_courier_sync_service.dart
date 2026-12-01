import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:oh_courier/oh_courier.dart';

import '../models/receipt.dart';
import 'hledger_exporter.dart';

/// Offline encrypted OpenHearth Courier bundle built from Tally receipts using
/// [HledgerCrdtStore] + Ed25519 [SignedOp] + AES-256-GCM [EncryptedOp].
class TallyCourierBundle {
  const TallyCourierBundle({
    required this.receiptCount,
    required this.signedOpCount,
    required this.stateHash,
    required this.mailboxId,
    required this.envelopes,
    required this.ohbkSnapshotJson,
    required this.bundleJson,
  });

  final int receiptCount;
  final int signedOpCount;
  final String stateHash;
  final String mailboxId;
  final List<EncryptedOp> envelopes;
  final String ohbkSnapshotJson;
  final String bundleJson;

  String get shortStateHash =>
      stateHash.length >= 12 ? stateHash.substring(0, 12) : stateHash;
}

/// Ghost-tier OpenHearth Courier CRDT exporter for Tally.
///
/// Converts scanned [Receipt] records into Ed25519-signed `tally.receipt` and
/// balanced zero-sum `glean.tx` causal operations inside [HledgerCrdtStore],
/// encrypts each op with [HearthKey] (AES-256-GCM), and exports a self-contained
/// `.ohbk` + Courier envelope bundle for deterministic sync into Glean and
/// spouse iPhone Safari PWAs with ZERO `android.permission.INTERNET`.
class TallyCourierSyncService {
  const TallyCourierSyncService._();

  /// Builds a deterministic [HledgerCrdtStore] and AES-256-GCM encrypted
  /// Courier bundle from [receipts].
  ///
  /// Every `glean.tx` posting list is verified zero-sum by [HledgerCrdtStore.ingest]
  /// before encryption. When [dropDirectory] is supplied, writes every encrypted
  /// envelope atomically through [FolderBridgeTransport] (zero network sockets).
  static Future<TallyCourierBundle> buildEncryptedBundle({
    required List<Receipt> receipts,
    HledgerExportOptions options = const HledgerExportOptions(),
    HearthKey? familyKey,
    DeviceIdentity? identity,
    int epoch = 1,
    Directory? dropDirectory,
  }) async {
    final active = receipts.where((r) => !r.isDeleted).toList()
      ..sort((a, b) {
        final cmp = a.date.compareTo(b.date);
        if (cmp != 0) return cmp;
        return a.id.compareTo(b.id);
      });

    final activeKey = familyKey ?? HearthKey.generate();
    final activeIdentity = identity ?? await DeviceIdentity.generate('Tally');
    final epochKeys = await activeKey.deriveEpoch(epoch);
    final store = HledgerCrdtStore();
    final signedOps = <SignedOp>[];

    var logicalClock = 1700000000000;
    for (final receipt in active) {
      final dateStr = _isoDate(receipt.date);
      final receiptHlc = receipt.createdAt.millisecondsSinceEpoch > 0
          ? receipt.createdAt.millisecondsSinceEpoch
          : ++logicalClock;

      // 1. Signed tally.receipt CRDT operation
      final rcptOp = await SignedOp.create(
        identity: activeIdentity,
        epoch: epoch,
        kind: 'tally.receipt',
        hlcMs: receiptHlc,
        parents: store.heads(),
        body: {
          'receipt_id': receipt.id,
          'date': dateStr,
          'merchant': receipt.merchant,
          'currency': receipt.currency,
          'subtotal_cents': receipt.subtotalCents,
          'tax_cents': receipt.taxCents,
          'tip_cents': receipt.tipCents,
          'total_cents': receipt.totalCents,
          'payment_account': receipt.paymentAccount,
          'item_count': receipt.lineItems.length,
        },
      );
      final rcptIngest = await store.ingest(rcptOp);
      if (!rcptIngest.accepted) {
        throw StateError('Rejected tally.receipt op: ${rcptIngest.reason}');
      }
      signedOps.add(rcptOp);

      // 2. Signed balanced zero-sum glean.tx CRDT operation
      final postings = _balancedPostingsForReceipt(receipt, options: options);
      final txOp = await SignedOp.create(
        identity: activeIdentity,
        epoch: epoch,
        kind: 'glean.tx',
        hlcMs: receiptHlc + 1,
        parents: store.heads(),
        body: {
          'tx_id': 'tally-${receipt.id}',
          'receipt_id': receipt.id,
          'date': dateStr,
          'payee': receipt.merchant,
          'postings': postings,
        },
      );
      final txIngest = await store.ingest(txOp);
      if (!txIngest.accepted) {
        throw StateError('Rejected glean.tx op: ${txIngest.reason}');
      }
      signedOps.add(txOp);
    }

    final envelopes = <EncryptedOp>[];
    for (final op in signedOps) {
      envelopes.add(await activeKey.encryptOp(op, epochOverride: epoch));
    }

    final stateHash = await store.stateHash();
    final ohbkSnapshot = await store.exportOhbkSnapshot(epoch: epoch);

    final bundleMap = <String, Object?>{
      'format': 'openhearth-courier-tally-bundle-v2',
      'generator': 'OpenHearth Tally Courier',
      'epoch': epoch,
      'mailbox_id': epochKeys.mailboxId,
      'receipt_count': active.length,
      'signed_op_count': signedOps.length,
      'state_hash': stateHash,
      'envelopes': [for (final env in envelopes) env.toJson()],
    };
    final bundleJson = const JsonEncoder.withIndent('  ').convert(bundleMap);

    if (dropDirectory != null) {
      final bridge = FolderBridgeTransport(
        rootDirectory: dropDirectory,
        label: 'Tally Offline Courier Bridge',
      );
      try {
        for (final env in envelopes) {
          final bytes = Uint8List.fromList(utf8.encode(jsonEncode(env.toJson())));
          await bridge.put(
            epochKeys.mailboxId,
            CourierObject(
              key: env.opId,
              sortKey: env.sortKey,
              bytes: bytes,
              contentType: 'application/vnd.openhearth.courier-op+json',
              createdAtMs: env.hlcMs,
              metadata: {'epoch': '${env.epoch}'},
            ),
          );
        }
      } finally {
        await bridge.close();
      }
    }

    return TallyCourierBundle(
      receiptCount: active.length,
      signedOpCount: signedOps.length,
      stateHash: stateHash,
      mailboxId: epochKeys.mailboxId,
      envelopes: List.unmodifiable(envelopes),
      ohbkSnapshotJson: ohbkSnapshot,
      bundleJson: bundleJson,
    );
  }

  /// Decrypts and replays an encrypted Courier bundle into a fresh
  /// [HledgerCrdtStore] (used by Glean / spouse PWA ingest & unit verification).
  static Future<HledgerCrdtStore> ingestEncryptedBundle({
    required String bundleJson,
    required HearthKey familyKey,
  }) async {
    final decoded = jsonDecode(bundleJson) as Map<String, dynamic>;
    final epoch = (decoded['epoch'] as num?)?.toInt() ?? 1;
    final rawEnvs = (decoded['envelopes'] as List<dynamic>? ?? const []);
    final store = HledgerCrdtStore();
    for (final raw in rawEnvs) {
      final env = EncryptedOp.fromJson(raw as Map<String, dynamic>);
      final op = await familyKey.decryptOp(env, expectedEpoch: epoch);
      final res = await store.ingest(op);
      if (!res.accepted && res.reason != 'duplicate') {
        throw StateError('Courier ingest rejected op ${op.opId}: ${res.reason}');
      }
    }
    return store;
  }

  static List<Map<String, Object?>> _balancedPostingsForReceipt(
    Receipt receipt, {
    required HledgerExportOptions options,
  }) {
    final postings = <Map<String, Object?>>[];
    if (receipt.lineItems.isEmpty) {
      final base = receipt.totalCents - receipt.taxCents - receipt.tipCents;
      if (!options.allocateTaxProportionally && receipt.taxCents != 0) {
        if (base != 0) {
          postings.add({
            'account': receipt.primaryCategory,
            'amount_cents': base,
          });
        }
        postings.add({
          'account': ExpenseCategories.salesTax,
          'amount_cents': receipt.taxCents,
        });
        if (receipt.tipCents != 0) {
          postings.add({
            'account': receipt.primaryCategory,
            'amount_cents': receipt.tipCents,
          });
        }
      } else {
        postings.add({
          'account': receipt.primaryCategory,
          'amount_cents': receipt.totalCents,
        });
      }
      postings.add({
        'account': receipt.paymentAccount,
        'amount_cents': -receipt.totalCents,
      });
      return postings;
    }

    final byCategory = <String, int>{};
    for (final item in receipt.lineItems) {
      byCategory.update(
        item.category,
        (prev) => prev + item.totalCents,
        ifAbsent: () => item.totalCents,
      );
    }
    final sortedCategories = byCategory.keys.toList()..sort();
    var runningDebits = 0;

    if (options.allocateTaxProportionally && receipt.taxCents != 0) {
      final taxMap = _allocateTax(receipt.taxCents, byCategory, sortedCategories);
      for (final cat in sortedCategories) {
        final combined = byCategory[cat]! + (taxMap[cat] ?? 0);
        runningDebits += combined;
        postings.add({'account': cat, 'amount_cents': combined});
      }
    } else {
      for (final cat in sortedCategories) {
        final amount = byCategory[cat]!;
        runningDebits += amount;
        postings.add({'account': cat, 'amount_cents': amount});
      }
      if (receipt.taxCents != 0) {
        runningDebits += receipt.taxCents;
        postings.add({
          'account': ExpenseCategories.salesTax,
          'amount_cents': receipt.taxCents,
        });
      }
    }

    if (receipt.tipCents != 0) {
      runningDebits += receipt.tipCents;
      postings.add({
        'account': receipt.primaryCategory,
        'amount_cents': receipt.tipCents,
      });
    }

    final discrepancy = receipt.totalCents - runningDebits;
    if (discrepancy != 0) {
      runningDebits += discrepancy;
      postings.add({
        'account': ExpenseCategories.unitemized,
        'amount_cents': discrepancy,
      });
    }

    postings.add({
      'account': receipt.paymentAccount,
      'amount_cents': -runningDebits,
    });
    return postings;
  }

  static Map<String, int> _allocateTax(
    int taxCents,
    Map<String, int> weights,
    List<String> keys,
  ) {
    final eligible = [
      for (final k in keys)
        if ((weights[k] ?? 0) > 0) k,
    ];
    if (eligible.isEmpty) {
      return keys.isEmpty ? const {} : {keys.first: taxCents};
    }
    final totalWeight =
        eligible.fold<int>(0, (acc, k) => acc + (weights[k] ?? 0));
    if (totalWeight <= 0) {
      return {eligible.first: taxCents};
    }
    final floors = <String, int>{};
    final remainders = <String, double>{};
    var allocated = 0;
    for (final k in eligible) {
      final exact = taxCents * (weights[k]! / totalWeight);
      final floored = exact.truncate();
      floors[k] = floored;
      remainders[k] = (exact - floored).abs();
      allocated += floored;
    }
    var leftover = taxCents - allocated;
    final step = leftover >= 0 ? 1 : -1;
    final byRem = List<String>.from(eligible)
      ..sort((a, b) {
        final cmp = remainders[b]!.compareTo(remainders[a]!);
        return cmp != 0 ? cmp : a.compareTo(b);
      });
    var i = 0;
    while (leftover != 0) {
      final k = byRem[i % byRem.length];
      floors[k] = floors[k]! + step;
      leftover -= step;
      i++;
    }
    return floors;
  }

  static String _isoDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }
}
