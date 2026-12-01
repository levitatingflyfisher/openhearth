import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'canonical_json.dart';
import 'signed_op.dart';

const int kBucketSmall = 4096;
const int kBucketLarge = 65536;

class EpochKeys {
  EpochKeys({
    required this.epoch,
    required this.aeadKeyBytes,
    required this.blobDedupKeyBytes,
    required this.mailboxId,
    required this.writeToken,
  });

  final int epoch;
  final Uint8List aeadKeyBytes;
  final Uint8List blobDedupKeyBytes;
  final String mailboxId;
  final String writeToken;
}

class EncryptedOp {
  EncryptedOp({
    required this.mailboxId,
    required this.opId,
    required this.epoch,
    required this.sortKey,
    required this.hlcMs,
    required this.bucketBytes,
    required this.nonceB64,
    required this.ciphertextB64,
  });

  final String mailboxId;
  final String opId;
  final int epoch;
  final String sortKey;
  final int hlcMs;
  final int bucketBytes;
  final String nonceB64;
  final String ciphertextB64;

  Map<String, Object?> toJson() => {
    'mailbox_id': mailboxId,
    'op_id': opId,
    'epoch': epoch,
    'sort_key': sortKey,
    'hlc_ms': hlcMs,
    'bucket_bytes': bucketBytes,
    'nonce_b64': nonceB64,
    'ciphertext_b64': ciphertextB64,
  };

  factory EncryptedOp.fromJson(Map<String, dynamic> json) => EncryptedOp(
    mailboxId: json['mailbox_id'] as String,
    opId: json['op_id'] as String,
    epoch: (json['epoch'] as num).toInt(),
    sortKey: json['sort_key'] as String,
    hlcMs: (json['hlc_ms'] as num).toInt(),
    bucketBytes: (json['bucket_bytes'] as num).toInt(),
    nonceB64: json['nonce_b64'] as String,
    ciphertextB64: json['ciphertext_b64'] as String,
  );
}

class EncryptedBlobChunk {
  EncryptedBlobChunk({
    required this.chunkId,
    required this.bucketBytes,
    required this.frame,
  });

  final String chunkId;
  final int bucketBytes;
  final Uint8List frame;
}

class HearthKey {
  HearthKey(Uint8List masterBytes)
    : masterBytes = Uint8List.fromList(masterBytes) {
    if (masterBytes.length != 32) {
      throw ArgumentError('Family master secret must be exactly 32 bytes');
    }
  }

  final Uint8List masterBytes;

  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _hmac = Hmac.sha256();
  static final _aesGcm = AesGcm.with256bits();
  static final _sha256 = Sha256();
  static final _rng = Random.secure();

  factory HearthKey.generate() {
    final bytes = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      bytes[i] = _rng.nextInt(256);
    }
    return HearthKey(bytes);
  }

  factory HearthKey.fromHex(String hex) => HearthKey(hexToBytes(hex));

  String get masterHex => bytesToHex(masterBytes);

  static String makeSortKey(int hlcMs, String opId) =>
      '${hlcMs.toRadixString(16).padLeft(16, '0')}:$opId';

  static Uint8List makeAadBytes(
    String mailboxId,
    int epoch,
    String opId,
    int hlcMs,
  ) => Uint8List.fromList(
    utf8.encode('hearthdrop-v1|$mailboxId|$epoch|$opId|$hlcMs'),
  );

  static int chooseBucketSize(int plaintextLength) {
    final needed = plaintextLength + 4;
    if (needed <= kBucketSmall) return kBucketSmall;
    if (needed <= kBucketLarge) return kBucketLarge;
    return ((needed + kBucketLarge - 1) ~/ kBucketLarge) * kBucketLarge;
  }

  static ({Uint8List padded, int bucketBytes}) padToBucket(
    Uint8List plaintext,
  ) {
    final bucket = chooseBucketSize(plaintext.length);
    final out = Uint8List(bucket);
    final bd = ByteData.sublistView(out);
    bd.setUint32(0, plaintext.length, Endian.big);
    out.setRange(4, 4 + plaintext.length, plaintext);
    return (padded: out, bucketBytes: bucket);
  }

  static Uint8List unpadFromBucket(Uint8List padded) {
    if (padded.length < 4) {
      throw const FormatException('Corrupt padded bucket');
    }
    final bd = ByteData.sublistView(padded);
    final len = bd.getUint32(0, Endian.big);
    if (4 + len > padded.length) {
      throw const FormatException('Invalid unpad length');
    }
    return Uint8List.sublistView(padded, 4, 4 + len);
  }

  String buildQrFragment({
    required int epoch,
    required String relayUrl,
    String? lanUrl,
  }) {
    final params = <String, String>{
      'v': '2',
      'k': bytesToBase64UrlNoPad(masterBytes),
      'e': '$epoch',
      'r': relayUrl,
      if (lanUrl != null && lanUrl.isNotEmpty) 'lan': lanUrl,
    };
    return '#${Uri(queryParameters: params).query}';
  }

  static ({HearthKey key, int epoch, String relayUrl, String lanUrl})?
  parseQrFragment(String hashStr) {
    final clean = hashStr.startsWith('#') ? hashStr.substring(1) : hashStr;
    final params = Uri.splitQueryString(clean);
    final ver = params['v'];
    final k = params['k'];
    if ((ver != '1' && ver != '2') || k == null || k.isEmpty) return null;
    return (
      key: HearthKey(base64UrlDecodeNoPad(k)),
      epoch: int.tryParse(params['e'] ?? '1') ?? 1,
      relayUrl: params['r'] ?? '',
      lanUrl: params['lan'] ?? '',
    );
  }

  Future<EpochKeys> deriveEpoch(int epoch) async {
    final ikm = SecretKey(masterBytes);
    final salt = utf8.encode('hearthdrop-v1');

    final aeadSk = await _hkdf.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('hearthdrop-aead-epoch-$epoch'),
    );
    final dedupSk = await _hkdf.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('hearthdrop-blob-dedup-v1'),
    );
    final mailboxMac = await _hmac.calculateMac(
      utf8.encode('hearthdrop-mailbox-v1:$epoch'),
      secretKey: ikm,
    );
    final writeMac = await _hmac.calculateMac(
      utf8.encode('hearthdrop-write-v1:$epoch'),
      secretKey: ikm,
    );

    return EpochKeys(
      epoch: epoch,
      aeadKeyBytes: Uint8List.fromList(await aeadSk.extractBytes()),
      blobDedupKeyBytes: Uint8List.fromList(await dedupSk.extractBytes()),
      mailboxId: bytesToHex(mailboxMac.bytes),
      writeToken: bytesToHex(writeMac.bytes),
    );
  }

  Future<EncryptedOp> encryptOp(
    SignedOp op, {
    int? epochOverride,
    Uint8List? nonceOverride,
  }) async {
    final epoch = epochOverride ?? op.epoch;
    final keys = await deriveEpoch(epoch);
    final plainBytes = Uint8List.fromList(
      utf8.encode(canonicalJson(op.toJson())),
    );
    final (:padded, :bucketBytes) = padToBucket(plainBytes);
    final nonce = nonceOverride ?? _randomBytes(12);
    final aad = makeAadBytes(keys.mailboxId, epoch, op.opId, op.hlcMs);

    final box = await _aesGcm.encrypt(
      padded,
      secretKey: SecretKey(keys.aeadKeyBytes),
      nonce: nonce,
      aad: aad,
    );
    final ctAndTag = Uint8List(box.cipherText.length + box.mac.bytes.length);
    ctAndTag.setRange(0, box.cipherText.length, box.cipherText);
    ctAndTag.setRange(box.cipherText.length, ctAndTag.length, box.mac.bytes);

    return EncryptedOp(
      mailboxId: keys.mailboxId,
      opId: op.opId,
      epoch: epoch,
      sortKey: makeSortKey(op.hlcMs, op.opId),
      hlcMs: op.hlcMs,
      bucketBytes: bucketBytes,
      nonceB64: base64Encode(nonce),
      ciphertextB64: base64Encode(ctAndTag),
    );
  }

  Future<SignedOp> decryptOp(EncryptedOp env, {int? expectedEpoch}) async {
    final epoch = expectedEpoch ?? env.epoch;
    final keys = await deriveEpoch(epoch);
    if (env.mailboxId != keys.mailboxId) {
      throw StateError('Mailbox ID mismatch for epoch $epoch');
    }
    final nonce = base64Decode(env.nonceB64);
    final ctAndTag = base64Decode(env.ciphertextB64);
    if (ctAndTag.length < 16) {
      throw const FormatException('Ciphertext shorter than 16-byte GCM tag');
    }
    final cipherText = ctAndTag.sublist(0, ctAndTag.length - 16);
    final mac = Mac(ctAndTag.sublist(ctAndTag.length - 16));
    final aad = makeAadBytes(env.mailboxId, env.epoch, env.opId, env.hlcMs);

    final padded = await _aesGcm.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: mac),
      secretKey: SecretKey(keys.aeadKeyBytes),
      aad: aad,
    );
    final plain = unpadFromBucket(Uint8List.fromList(padded));
    final parsed = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    return SignedOp.fromJson(parsed);
  }

  Future<EncryptedBlobChunk> encryptBlobChunk(
    Uint8List chunkBytes, {
    Uint8List? nonceOverride,
  }) async {
    final keys = await deriveEpoch(1);
    final mac = await _hmac.calculateMac(
      chunkBytes,
      secretKey: SecretKey(keys.blobDedupKeyBytes),
    );
    final chunkId = bytesToHex(mac.bytes);
    final (:padded, :bucketBytes) = padToBucket(chunkBytes);
    final nonce = nonceOverride ?? _randomBytes(12);
    final aad = utf8.encode('hearthdrop-blob-v1|$chunkId');

    final box = await _aesGcm.encrypt(
      padded,
      secretKey: SecretKey(keys.aeadKeyBytes),
      nonce: nonce,
      aad: aad,
    );
    final frame = Uint8List(12 + box.cipherText.length + box.mac.bytes.length);
    frame.setRange(0, 12, nonce);
    frame.setRange(12, 12 + box.cipherText.length, box.cipherText);
    frame.setRange(12 + box.cipherText.length, frame.length, box.mac.bytes);
    return EncryptedBlobChunk(
      chunkId: chunkId,
      bucketBytes: bucketBytes,
      frame: frame,
    );
  }

  Future<Uint8List> decryptBlobChunk(String chunkId, Uint8List frame) async {
    final keys = await deriveEpoch(1);
    if (frame.length < 28) {
      throw const FormatException('Blob frame too short');
    }
    final nonce = frame.sublist(0, 12);
    final cipherText = frame.sublist(12, frame.length - 16);
    final mac = Mac(frame.sublist(frame.length - 16));
    final aad = utf8.encode('hearthdrop-blob-v1|$chunkId');

    final padded = await _aesGcm.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: mac),
      secretKey: SecretKey(keys.aeadKeyBytes),
      aad: aad,
    );
    return unpadFromBucket(Uint8List.fromList(padded));
  }

  Future<String> computeSasCode(Uint8List pubA, Uint8List pubB) async {
    final hexA = bytesToHex(pubA);
    final hexB = bytesToHex(pubB);
    final first = hexA.compareTo(hexB) <= 0 ? pubA : pubB;
    final second = hexA.compareTo(hexB) <= 0 ? pubB : pubA;

    final prefix = utf8.encode('hearthdrop-sas-v1:');
    final buf = Uint8List(
      prefix.length + masterBytes.length + first.length + second.length,
    );
    buf.setRange(0, prefix.length, prefix);
    buf.setRange(prefix.length, prefix.length + masterBytes.length, masterBytes);
    buf.setRange(
      prefix.length + masterBytes.length,
      prefix.length + masterBytes.length + first.length,
      first,
    );
    buf.setRange(
      prefix.length + masterBytes.length + first.length,
      buf.length,
      second,
    );
    final digest = await _sha256.hash(buf);
    final bd = ByteData.sublistView(Uint8List.fromList(digest.bytes));
    final num = bd.getUint32(0, Endian.big) % 1000000;
    final s = num.toString().padLeft(6, '0');
    return '${s.substring(0, 3)}-${s.substring(3)}';
  }

  static Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }
}
