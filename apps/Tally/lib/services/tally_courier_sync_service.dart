import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:oh_courier/oh_courier.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';

import '../models/receipt.dart';
import 'hledger_exporter.dart';

/// Thrown when an encrypted Courier bundle cannot be built because the user
/// has not configured a persistent household recovery phrase or master key.
class CourierIdentityUnavailableException implements Exception {
  const CourierIdentityUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'CourierIdentityUnavailableException: $message';
}

/// Persistent household encryption key and Ed25519 device signing identity for
/// Tally's offline Courier bundle export.
class TallyCourierCredentials {
  const TallyCourierCredentials({
    required this.familyKey,
    required this.identity,
  });

  final HearthKey familyKey;
  final DeviceIdentity identity;
}

/// Offline encrypted OpenHearth Courier bundle built from Tally receipts using
/// [HledgerCrdtStore] + Ed25519 [SignedOp] + AES-256-GCM [EncryptedOp].
///
/// Note: Glean imports verified plain-text `.journal` files produced by
/// [HledgerExporter]. Courier bundles carry encrypted CRDT operations for
/// household key holders using `TallyCourierSyncService.ingestEncryptedBundle`.
class TallyCourierBundle {
  const TallyCourierBundle({
    required this.receiptCount,
    required this.signedOpCount,
    required this.stateHash,
    required this.mailboxId,
    required this.devicePubB64,
    required this.envelopes,
    required this.ohbkSnapshotJson,
    required this.bundleJson,
  });

  final int receiptCount;
  final int signedOpCount;
  final String stateHash;
  final String mailboxId;
  final String devicePubB64;
  final List<EncryptedOp> envelopes;
  final String ohbkSnapshotJson;
  final String bundleJson;

  String get shortStateHash =>
      stateHash.length >= 12 ? stateHash.substring(0, 12) : stateHash;
}

/// Ghost-tier OpenHearth Courier CRDT exporter for Tally.
///
/// Converts scanned [Receipt] records into Ed25519-signed `tally.receipt` and
/// balanced zero-sum `glean.tx` causal operations inside [HledgerCrdtStore]
/// using [HledgerExporter.buildBalancedPostings], then encrypts each operation
/// under a persistent household [HearthKey] (AES-256-GCM) signed by a
/// persistent [DeviceIdentity].
///
/// Direct Glean ingestion uses verified `.journal` files from
/// [HledgerExporter]; Courier bundles require a configured household recovery
/// phrase and never mint throwaway ephemeral keys.
class TallyCourierSyncService {
  const TallyCourierSyncService._();

  static final Ed25519 _ed25519 = Ed25519();

  /// Resolves the persistent household [HearthKey] and persistent Ed25519
  /// [DeviceIdentity] from [keyStore] (BIP39 recovery phrase via
  /// [HearthKey.fromHouseholdSeed]) or the active [masterEncryptionKey] from
  /// `authNotifierProvider`.
  ///
  /// Fails closed with [CourierIdentityUnavailableException] when no household
  /// key is configured on this device.
  static Future<TallyCourierCredentials> resolvePersistentCredentials({
    required SecureKeyStore keyStore,
    Uint8List? masterEncryptionKey,
    String appDomain = 'tally',
  }) async {
    HearthKey? familyKey;
    final phrase = await keyStore.readMnemonic();
    if (phrase != null && phrase.trim().isNotEmpty) {
      final seed64 = await OpenHearthMnemonic.deriveSeed(phrase.trim());
      familyKey = await HearthKey.fromHouseholdSeed(
        seed64,
        appDomain: appDomain,
      );
    } else if (masterEncryptionKey != null &&
        masterEncryptionKey.length == 32) {
      final derived = await KeyDerivation.deriveKey(
        masterEncryptionKey,
        domain: 'openhearth.$appDomain.courier.v1',
      );
      familyKey = HearthKey(derived);
    }

    if (familyKey == null) {
      throw const CourierIdentityUnavailableException(
        'Set up your 12-word household recovery phrase in Settings > '
        'Encrypted backup before exporting an encrypted Courier bundle.',
      );
    }

    final deviceId = await ensureDeviceId(keyStore);
    final identity = await derivePersistentDeviceIdentity(
      familyKey: familyKey,
      deviceId: deviceId,
    );
    return TallyCourierCredentials(
      familyKey: familyKey,
      identity: identity,
    );
  }

  /// Deterministically derives a persistent Ed25519 [DeviceIdentity] bound to
  /// this device's stored [deviceId] and household [familyKey].
  static Future<DeviceIdentity> derivePersistentDeviceIdentity({
    required HearthKey familyKey,
    required String deviceId,
  }) async {
    if (deviceId.trim().isEmpty) {
      throw ArgumentError.value(deviceId, 'deviceId', 'must not be empty');
    }
    final material = Uint8List.fromList([
      ...familyKey.masterBytes,
      ...utf8.encode('|$deviceId'),
    ]);
    final seed32 = await KeyDerivation.deriveKey(
      material,
      domain: 'openhearth.tally.courier.device-ed25519.v1',
    );
    final keyPair = await _ed25519.newKeyPairFromSeed(seed32);
    final pub = await keyPair.extractPublicKey();
    final shortId = deviceId.length >= 8 ? deviceId.substring(0, 8) : deviceId;
    return DeviceIdentity(
      label: 'Tally-$shortId',
      keyPair: keyPair,
      pubBytes: Uint8List.fromList(pub.bytes),
    );
  }

  /// Builds a deterministic [HledgerCrdtStore] and AES-256-GCM encrypted
  /// Courier bundle from [receipts] using an explicit persistent [familyKey]
  /// and [identity].
  ///
  /// Every `glean.tx` posting list is generated by
  /// [HledgerExporter.buildBalancedPostings] and verified zero-sum by
  /// [HledgerCrdtStore.ingest] before encryption. When [dropDirectory] is
  /// supplied, writes every encrypted envelope atomically through
  /// [FolderBridgeTransport] (zero network sockets).
  static Future<TallyCourierBundle> buildEncryptedBundle({
    required List<Receipt> receipts,
    required HearthKey familyKey,
    required DeviceIdentity identity,
    HledgerExportOptions options = const HledgerExportOptions(),
    int epoch = 1,
    Directory? dropDirectory,
  }) async {
    final active = receipts.where((r) => !r.isDeleted).toList()
      ..sort((a, b) {
        final cmp = a.date.compareTo(b.date);
        if (cmp != 0) return cmp;
        return a.id.compareTo(b.id);
      });

    final epochKeys = await familyKey.deriveEpoch(epoch);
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
        identity: identity,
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

      // 2. Signed balanced zero-sum glean.tx CRDT operation using canonical
      // HledgerExporter posting math.
      final postings = [
        for (final posting in HledgerExporter.buildBalancedPostings(
          receipt,
          options: options,
        ))
          posting.toCourierMap(),
      ];
      final txOp = await SignedOp.create(
        identity: identity,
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
      envelopes.add(await familyKey.encryptOp(op, epochOverride: epoch));
    }

    final stateHash = await store.stateHash();
    final ohbkSnapshot = await store.exportOhbkSnapshot(epoch: epoch);

    final bundleMap = <String, Object?>{
      'format': 'openhearth-courier-tally-bundle-v2',
      'generator': 'OpenHearth Tally Courier',
      'epoch': epoch,
      'mailbox_id': epochKeys.mailboxId,
      'device_pub': identity.pubB64,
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
      devicePubB64: identity.pubB64,
      envelopes: List.unmodifiable(envelopes),
      ohbkSnapshotJson: ohbkSnapshot,
      bundleJson: bundleJson,
    );
  }

  /// Decrypts and replays an encrypted Courier bundle into a fresh
  /// [HledgerCrdtStore] using the household's matching [familyKey].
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

  static String _isoDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }
}
