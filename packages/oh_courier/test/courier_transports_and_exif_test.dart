import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:oh_courier/oh_courier.dart';
import 'package:test/test.dart';

/// In-memory [BlindMailboxTransport] double for testing
/// [BlindMailboxCourierTransport] without external network dependencies.
class _MemoryBlindMailbox implements BlindMailboxTransport {
  final Map<String, Map<String, EncryptedOp>> _mailboxes = {};

  @override
  String get label => 'memory-blind-mailbox';

  @override
  Future<List<EncryptedOp>> fetchEnvelopes(
    String mailboxId,
    List<String> opIds,
  ) async {
    final box = _mailboxes[mailboxId] ?? const <String, EncryptedOp>{};
    return [for (final id in opIds) ?box[id]];
  }

  @override
  Future<int> pushEnvelopes(
    String mailboxId,
    List<EncryptedOp> envelopes,
    String writeToken,
  ) async {
    final box = _mailboxes.putIfAbsent(mailboxId, () => {});
    var added = 0;
    for (final env in envelopes) {
      if (!box.containsKey(env.opId)) {
        box[env.opId] = env;
        added++;
      }
    }
    return added;
  }

  @override
  Future<List<Map<String, dynamic>>> reconcile(
    String mailboxId,
    List<RangeQuery> ranges,
  ) async {
    final box = _mailboxes[mailboxId] ?? const <String, EncryptedOp>{};
    final out = <Map<String, dynamic>>[];
    for (final range in ranges) {
      final matched =
          box.keys
              .where(
                (id) =>
                    id.compareTo(range.lower) >= 0 &&
                    id.compareTo(range.upper) <= 0,
              )
              .toList()
            ..sort();
      final xor = await RangeReconciler.xorFingerprint(matched);
      if (matched.length == range.count && xor == range.xorHex) {
        out.add({'status': 'equal'});
      } else {
        out.add({'status': 'send_ids', 'op_ids': matched});
      }
    }
    return out;
  }
}

/// Builds a structurally valid JPEG containing JFIF APP0, TIFF EXIF APP1 with
/// GPSInfoIFDPointer (0x8825), XMP APP1, IPTC APP13, COM comment, DQT, SOS
/// scan data, and EOI.
Uint8List _buildJpegWithExifAndGps({required Uint8List scanPayload}) {
  final b = BytesBuilder(copy: false);
  // SOI
  b.add([0xFF, 0xD8]);

  // APP0 JFIF (16 bytes total length = 0x0010)
  final jfif = [
    ...ascii.encode('JFIF\x00'),
    0x01, 0x01, // v1.1
    0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  ];
  _addSegment(b, 0xE0, Uint8List.fromList(jfif));

  // APP1 EXIF with little-endian TIFF header + IFD0 containing DateTime (0x0132)
  // and GPSInfoIFDPointer (0x8825).
  final exif = BytesBuilder(copy: false);
  exif.add(ascii.encode('Exif\x00\x00'));
  final tiff = ByteData(8 + 2 + (2 * 12) + 4);
  // "II" little-endian
  tiff.setUint8(0, 0x49);
  tiff.setUint8(1, 0x49);
  tiff.setUint16(2, 42, Endian.little);
  tiff.setUint32(4, 8, Endian.little); // IFD0 offset = 8
  tiff.setUint16(8, 2, Endian.little); // 2 entries
  // Entry 0: DateTime tag 0x0132
  tiff.setUint16(10, 0x0132, Endian.little);
  tiff.setUint16(12, 2, Endian.little);
  tiff.setUint32(14, 0, Endian.little);
  tiff.setUint32(18, 0, Endian.little);
  // Entry 1: GPSInfoIFDPointer tag 0x8825
  tiff.setUint16(22, 0x8825, Endian.little);
  tiff.setUint16(24, 4, Endian.little);
  tiff.setUint32(26, 1, Endian.little);
  tiff.setUint32(30, 38, Endian.little);
  // Next IFD offset = 0
  tiff.setUint32(34, 0, Endian.little);
  exif.add(tiff.buffer.asUint8List());
  _addSegment(b, 0xE1, exif.toBytes());

  // APP1 XMP
  _addSegment(
    b,
    0xE1,
    Uint8List.fromList(
      utf8.encode('http://ns.adobe.com/xap/1.0/\x00<x:xmpmeta>home</x:xmpmeta>'),
    ),
  );

  // APP13 IPTC
  _addSegment(
    b,
    0xED,
    Uint8List.fromList(utf8.encode('Photoshop 3.0\x00IPTC')),
  );

  // COM comment
  _addSegment(b, 0xFE, Uint8List.fromList(utf8.encode('camera-serial-42')));

  // DQT (must survive stripping)
  _addSegment(b, 0xDB, Uint8List.fromList([0x00, 0x10, 0x11, 0x12]));

  // SOS + scan payload + EOI (must survive byte-for-byte)
  _addSegment(b, 0xDA, Uint8List.fromList([0x01, 0x01, 0x00, 0x00, 0x3F, 0x00]));
  b.add(scanPayload);
  b.add([0xFF, 0xD9]);
  return b.toBytes();
}

void _addSegment(BytesBuilder b, int marker, Uint8List payload) {
  final len = payload.length + 2;
  b.add([0xFF, marker, (len >> 8) & 0xFF, len & 0xFF]);
  b.add(payload);
}

Future<void> _verifyTransportContract(
  CourierTransport transport, {
  required String namespace,
}) async {
  final watchEvents = <CourierWatchEvent>[];
  final sub = transport.watch(namespace).listen(watchEvents.add);

  final objA = CourierObject(
    key: 'op-0001',
    bytes: Uint8List.fromList(utf8.encode('encrypted-ciphertext-alpha')),
    createdAtMs: 1700000001000,
  );
  final objB = CourierObject(
    key: 'op-0002',
    bytes: Uint8List.fromList(utf8.encode('encrypted-ciphertext-beta')),
    createdAtMs: 1700000002000,
  );
  final objC = CourierObject(
    key: 'op-0009',
    bytes: Uint8List.fromList(utf8.encode('encrypted-ciphertext-omega')),
    createdAtMs: 1700000009000,
  );

  final putA = await transport.put(namespace, objA);
  expect(putA.key, 'op-0001');
  expect(putA.bytesWritten, objA.bytes.length);
  expect(putA.sha256Hex.length, 64);

  await transport.put(namespace, objB);
  await transport.put(namespace, objC);

  final gotA = await transport.get(namespace, 'op-0001');
  expect(gotA, isNotNull);
  expect(gotA!.bytes, equals(objA.bytes));
  expect(await transport.get(namespace, 'op-missing'), isNull);

  final range = await transport.listRange(
    namespace,
    lower: 'op-0001',
    upper: 'op-0005',
  );
  expect(range.keys, equals(['op-0001', 'op-0002']));
  final expectedXor = await RangeReconciler.xorFingerprint([
    'op-0001',
    'op-0002',
  ]);
  expect(range.xorFingerprintHex, expectedXor);

  final limited = await transport.listRange(namespace, limit: 2);
  expect(limited.keys, equals(['op-0001', 'op-0002']));
  expect(limited.truncated, isTrue);

  await Future<void>.delayed(const Duration(milliseconds: 25));
  expect(watchEvents.map((e) => e.key), containsAll(['op-0001', 'op-0002']));
  await sub.cancel();
}

void main() {
  group('Universal 4-method CourierTransport adapters', () {
    test('1. BlindMailboxCourierTransport implements put/get/listRange/watch + dedup', () async {
      final mailbox = _MemoryBlindMailbox();
      final transport = BlindMailboxCourierTransport(
        mailboxTransport: mailbox,
        writeTokenForNamespace: (ns) => 'write-token-$ns',
      );
      addTearDown(transport.close);

      await _verifyTransportContract(transport, namespace: 'family-mb-1');

      // Re-putting same key hits dedup
      final dup = await transport.put(
        'family-mb-1',
        CourierObject(
          key: 'op-0001',
          bytes: Uint8List.fromList(utf8.encode('encrypted-ciphertext-alpha')),
        ),
      );
      expect(dup.dedupHit, isTrue);
      expect(transport.supportsOfflineGhostMode, isFalse);
    });

    test('2. LocalSendV2Adapter implements strict LocalSend v2.1 PeerTransferTransport push', () async {
      final receiver = LocalSendV2Receiver(
        deviceInfo: const LocalSendDeviceInfo(
          alias: 'Kitchen Tablet',
          fingerprint: 'fp-tablet-01',
          port: 0,
        ),
      );
      await receiver.start();
      addTearDown(receiver.close);

      final receivedEvents = <LocalSendReceivedFile>[];
      final sub = receiver.incomingFiles.listen(receivedEvents.add);
      addTearDown(sub.cancel);

      final adapter = LocalSendV2Adapter(
        peerBaseUrl: receiver.baseUrl,
        localDeviceInfo: const LocalSendDeviceInfo(
          alias: 'Mom Pixel',
          fingerprint: 'fp-pixel-02',
          port: 53317,
        ),
      );
      addTearDown(adapter.close);

      expect(adapter, isA<PeerTransferTransport>());
      expect(adapter, isNot(isA<CourierTransport>()));

      final peer = await adapter.discoverPeerInfo();
      expect(peer.alias, 'Kitchen Tablet');
      expect(peer.version, '2.1');
      expect(peer.port, receiver.port);

      final payload = Uint8List.fromList(utf8.encode('encrypted-ohbk-bundle'));
      final res = await adapter.pushBundle(
        fileId: 'bundle-01',
        fileName: 'family-backup.ohbk',
        bytes: payload,
      );
      expect(res.fileId, 'bundle-01');
      expect(res.fileName, 'family-backup.ohbk');
      expect(res.bytesSent, payload.length);
      expect(res.sha256Hex.length, 64);

      final stored = receiver.getReceivedFile('bundle-01');
      expect(stored, isNotNull);
      expect(stored!.bytes, equals(payload));
      expect(stored.fileName, 'family-backup.ohbk');

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(receivedEvents.map((e) => e.fileId), contains('bundle-01'));

      // Rejects non-standard namespace path smuggling in fileName
      await expectLater(
        () => adapter.pushBundle(
          fileId: 'bad-01',
          fileName: 'ns/smuggled.ohbin',
          bytes: payload,
        ),
        throwsArgumentError,
      );
    });

    test('3. BlossomRelayAdapter implements strict BUD-01/02 ContentBlobStore without custom routes', () async {
      final server = BlossomTestServer();
      await server.start();
      addTearDown(server.close);

      final pubkey = 'npub-family-vault';
      final authPayload = base64UrlEncode(
        utf8.encode(jsonEncode({'pubkey': pubkey})),
      ).replaceAll('=', '');

      final adapter = BlossomRelayAdapter(
        baseUrl: server.baseUrl,
        authHeaderBuilder: (action, sha) => 'Nostr $authPayload',
      );
      addTearDown(adapter.close);

      expect(adapter, isA<ContentBlobStore>());
      expect(adapter, isNot(isA<CourierTransport>()));

      final blobBytes = Uint8List.fromList(utf8.encode('encrypted-blob-alpha'));
      final put1 = await adapter.putBlob(blobBytes);
      expect(put1.sha256Hex.length, 64);
      expect(put1.bytesWritten, blobBytes.length);
      expect(put1.dedupHit, isFalse);

      // Content-addressed dedup when uploading identical encrypted bytes
      final put2 = await adapter.putBlob(blobBytes);
      expect(put2.sha256Hex, put1.sha256Hex);
      expect(put2.dedupHit, isTrue);

      // Direct BUD-01 GET /<sha256> lookup succeeds and verifies SHA-256
      final fetched = await adapter.getBlob(put1.sha256Hex);
      expect(fetched, equals(blobBytes));

      // Missing SHA-256 returns null; non-SHA256 key is rejected
      expect(await adapter.getBlob('0' * 64), isNull);
      await expectLater(
        () => adapter.getBlob('logical-key-not-sha256'),
        throwsArgumentError,
      );

      // Standard BUD-02 GET /list/<pubkey> lists uploaded descriptors
      final listed = await adapter.listBlobs(pubkey);
      expect(listed.map((d) => d.sha256), contains(put1.sha256Hex));
    });

    test('4. FolderBridgeTransport implements atomic dumb-folder drop-box with zero network sockets', () async {
      final tmp = await Directory.systemTemp.createTemp('oh_courier_folder_');
      addTearDown(() async {
        if (await tmp.exists()) {
          await tmp.delete(recursive: true);
        }
      });

      final transport = FolderBridgeTransport(
        rootDirectory: tmp,
        label: 'Stove Syncthing Drop',
      );
      addTearDown(transport.close);

      expect(transport.supportsOfflineGhostMode, isTrue);
      await _verifyTransportContract(transport, namespace: 'stove-ns-01');

      // Dedup when writing identical ciphertext again
      final second = await transport.put(
        'stove-ns-01',
        CourierObject(
          key: 'op-0001',
          bytes: Uint8List.fromList(utf8.encode('encrypted-ciphertext-alpha')),
        ),
      );
      expect(second.dedupHit, isTrue);

      // Tampering with an on-disk ciphertext blob is caught on read
      final nsDir = tmp.listSync().whereType<Directory>().first;
      final ohbin = nsDir
          .listSync()
          .whereType<File>()
          .firstWhere((f) => f.path.endsWith('.ohbin'));
      final raw = await ohbin.readAsBytes();
      raw[0] ^= 0xFF;
      await ohbin.writeAsBytes(raw, flush: true);

      expect(
        () async {
          await transport.get('stove-ns-01', 'op-0001');
          await transport.get('stove-ns-01', 'op-0002');
          await transport.get('stove-ns-01', 'op-0009');
        },
        throwsStateError,
      );
    });
  });

  group('1-Tap ExifSharePolicy & JPEG APP1/GPS processing', () {
    test('defaults to keepFullExif for Family Courier sync and stripGpsAndExif for external shares', () {
      expect(
        ExifSharePolicy.defaultForRecipient(isFamilyCourier: true),
        ExifSharePolicy.keepFullExif,
      );
      expect(
        ExifSharePolicy.defaultForRecipient(isFamilyCourier: false),
        ExifSharePolicy.stripGpsAndExif,
      );
    });

    test('keepFullExif preserves GPS and EXIF byte-for-byte; stripGpsAndExif removes APP1/APP13/COM while keeping image scan', () {
      final scanData = Uint8List.fromList([0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC]);
      final original = _buildJpegWithExifAndGps(scanPayload: scanData);

      final before = ExifPolicyProcessor.inspect(original);
      expect(before.isJpeg, isTrue);
      expect(before.hasApp1Exif, isTrue);
      expect(before.hasGpsIfd, isTrue);
      expect(before.hasXmp, isTrue);
      expect(before.hasIptc, isTrue);
      expect(before.hasComment, isTrue);
      expect(before.metadataSegmentCount, 4);

      // Spouse/family sync: Keep EXIF
      final kept = ExifPolicyProcessor.apply(
        original,
        ExifSharePolicy.keepFullExif,
      );
      expect(kept.bytes, equals(original));
      expect(kept.strippedSegmentCount, 0);
      expect(kept.bytesRemoved, 0);
      expect(ExifPolicyProcessor.inspect(kept.bytes).hasGpsIfd, isTrue);

      // External share: Strip GPS & EXIF
      final stripped = ExifPolicyProcessor.apply(
        original,
        ExifSharePolicy.stripGpsAndExif,
      );
      expect(stripped.isJpeg, isTrue);
      expect(stripped.hadExif, isTrue);
      expect(stripped.hadGps, isTrue);
      expect(stripped.strippedSegmentCount, 4);
      expect(stripped.bytesRemoved, greaterThan(40));

      final after = ExifPolicyProcessor.inspect(stripped.bytes);
      expect(after.isJpeg, isTrue);
      expect(after.hasAnySensitiveMetadata, isFalse);
      expect(after.hasApp1Exif, isFalse);
      expect(after.hasGpsIfd, isFalse);

      // Image SOI, EOI, and scan bytes remain intact
      expect(stripped.bytes[0], 0xFF);
      expect(stripped.bytes[1], 0xD8);
      expect(stripped.bytes[stripped.bytes.length - 2], 0xFF);
      expect(stripped.bytes[stripped.bytes.length - 1], 0xD9);
      final tail = stripped.bytes.sublist(
        stripped.bytes.length - 2 - scanData.length,
        stripped.bytes.length - 2,
      );
      expect(tail, equals(scanData));
    });

    test('non-JPEG payload passes through untouched', () {
      final pngBytes = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01,
      ]);
      final res = ExifPolicyProcessor.apply(
        pngBytes,
        ExifSharePolicy.stripGpsAndExif,
      );
      expect(res.isJpeg, isFalse);
      expect(res.bytes, equals(pngBytes));
      expect(res.strippedSegmentCount, 0);
    });
  });
}
