import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../canonical_json.dart';
import '../hearth_key.dart';
import '../range_reconciler.dart';
import 'courier_transport.dart';

/// Adapts the existing zero-config [BlindMailboxTransport] (HTTP / Cloudflare
/// Worker blind mailbox) into the universal 4-method [CourierTransport] plugin
/// interface so the default Wife-Test path requires zero configuration.
class BlindMailboxCourierTransport implements CourierTransport {
  BlindMailboxCourierTransport({
    required this.mailboxTransport,
    required this.writeTokenForNamespace,
    this.pollInterval,
  });

  final BlindMailboxTransport mailboxTransport;
  final String Function(String namespace) writeTokenForNamespace;
  final Duration? pollInterval;

  static final _sha256 = Sha256();
  final StreamController<CourierWatchEvent> _events =
      StreamController<CourierWatchEvent>.broadcast();

  @override
  String get id => 'blind-mailbox';

  @override
  String get displayName => 'Blind Mailbox (${mailboxTransport.label})';

  @override
  bool get supportsOfflineGhostMode => false;

  @override
  Future<CourierPutResult> put(String namespace, CourierObject object) async {
    final digest = bytesToHex((await _sha256.hash(object.bytes)).bytes);
    final envelope = _objectToEnvelope(namespace, object);
    final accepted = await mailboxTransport.pushEnvelopes(
      namespace,
      [envelope],
      writeTokenForNamespace(namespace),
    );
    if (accepted > 0 && !_events.isClosed) {
      _events.add(
        CourierWatchEvent(
          kind: CourierWatchEventKind.put,
          namespace: namespace,
          key: object.key,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          sha256Hex: digest,
        ),
      );
    }
    return CourierPutResult(
      key: object.key,
      sha256Hex: digest,
      bytesWritten: object.bytes.length,
      dedupHit: accepted == 0,
      transportId: id,
    );
  }

  @override
  Future<CourierObject?> get(String namespace, String key) async {
    final envs = await mailboxTransport.fetchEnvelopes(namespace, [key]);
    if (envs.isEmpty) return null;
    final env = envs.first;
    final raw = Uint8List.fromList(base64Decode(env.ciphertextB64));
    final digest = bytesToHex((await _sha256.hash(raw)).bytes);
    return CourierObject(
      key: env.opId,
      sortKey: env.sortKey,
      bytes: raw,
      sha256Hex: digest,
      createdAtMs: env.hlcMs,
      metadata: {
        'epoch': '${env.epoch}',
        'bucket_bytes': '${env.bucketBytes}',
        'nonce_b64': env.nonceB64,
      },
    );
  }

  @override
  Future<CourierRangeListing> listRange(
    String namespace, {
    String lower = '',
    String upper = '~',
    int? limit,
  }) async {
    // Query with an empty local digest so the blind mailbox returns remote keys
    // inside [lower, upper] for Negentropy reconciliation.
    final emptyXor = await RangeReconciler.xorFingerprint(const []);
    final results = await mailboxTransport.reconcile(namespace, [
      RangeQuery(lower: lower, upper: upper, count: 0, xorHex: emptyXor),
    ]);
    final keys = <String>[];
    for (final row in results) {
      final status = row['status'] as String?;
      if (status == 'send_ids' && row['op_ids'] is List) {
        keys.addAll((row['op_ids'] as List<dynamic>).cast<String>());
      }
    }
    keys.sort();
    var truncated = false;
    var slice = keys;
    if (limit != null && keys.length > limit) {
      slice = keys.sublist(0, limit);
      truncated = true;
    }
    final xorHex = await RangeReconciler.xorFingerprint(slice);
    return CourierRangeListing(
      lower: lower,
      upper: upper,
      keys: slice,
      xorFingerprintHex: xorHex,
      truncated: truncated,
    );
  }

  @override
  Stream<CourierWatchEvent> watch(String namespace) {
    final baseStream = _events.stream.where((e) => e.namespace == namespace);
    final interval = pollInterval;
    if (interval == null) return baseStream;

    late StreamController<CourierWatchEvent> controller;
    StreamSubscription<CourierWatchEvent>? sub;
    Timer? timer;
    String? lastXor;

    controller = StreamController<CourierWatchEvent>(
      onListen: () {
        sub = baseStream.listen(controller.add);
        timer = Timer.periodic(interval, (_) async {
          try {
            final listing = await listRange(namespace);
            if (lastXor != null && lastXor != listing.xorFingerprintHex) {
              controller.add(
                CourierWatchEvent(
                  kind: CourierWatchEventKind.syncHint,
                  namespace: namespace,
                  key: listing.keys.isNotEmpty ? listing.keys.last : '',
                  timestampMs: DateTime.now().millisecondsSinceEpoch,
                ),
              );
            }
            lastXor = listing.xorFingerprintHex;
          } catch (_) {
            // Keep polling across transient network interruptions.
          }
        });
      },
      onCancel: () async {
        timer?.cancel();
        await sub?.cancel();
      },
    );
    return controller.stream;
  }

  @override
  Future<void> close() async {
    await _events.close();
  }

  EncryptedOp _objectToEnvelope(String namespace, CourierObject object) {
    final epoch = int.tryParse(object.metadata['epoch'] ?? '') ?? 1;
    final bucket =
        int.tryParse(object.metadata['bucket_bytes'] ?? '') ??
        object.bytes.length;
    final nonceB64 =
        object.metadata['nonce_b64'] ?? base64Encode(Uint8List(12));
    return EncryptedOp(
      mailboxId: namespace,
      opId: object.key,
      epoch: epoch,
      sortKey: object.sortKey,
      hlcMs: object.createdAtMs,
      bucketBytes: bucket,
      nonceB64: nonceB64,
      ciphertextB64: base64Encode(object.bytes),
    );
  }
}
