import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'canonical_json.dart';

class DeviceIdentity {
  DeviceIdentity({
    required this.label,
    required this.keyPair,
    required this.pubBytes,
  });

  final String label;
  final SimpleKeyPair keyPair;
  final Uint8List pubBytes;

  String get pubB64 => base64Encode(pubBytes);

  static final _ed25519 = Ed25519();

  static Future<DeviceIdentity> generate(String label) async {
    final kp = await _ed25519.newKeyPair();
    final pub = await kp.extractPublicKey();
    return DeviceIdentity(
      label: label,
      keyPair: kp,
      pubBytes: Uint8List.fromList(pub.bytes),
    );
  }
}

class SignedOp {
  SignedOp({
    required this.v,
    required this.epoch,
    required this.author,
    required this.devicePub,
    required this.hlcMs,
    required this.kind,
    required this.parents,
    required this.body,
    required this.opId,
    required this.sig,
  });

  final int v;
  final int epoch;
  final String author;
  final String devicePub;
  final int hlcMs;
  final String kind;
  final List<String> parents;
  final Map<String, Object?> body;
  final String opId;
  final String sig;

  static final _sha256 = Sha256();
  static final _ed25519 = Ed25519();

  Map<String, Object?> toUnsignedJson() {
    final sortedParents = [...parents]..sort();
    return {
      'author': author,
      'body': body,
      'device_pub': devicePub,
      'epoch': epoch,
      'hlc_ms': hlcMs,
      'kind': kind,
      'parents': sortedParents,
      'v': v,
    };
  }

  Map<String, Object?> toJson() => {
    ...toUnsignedJson(),
    'op_id': opId,
    'sig': sig,
  };

  factory SignedOp.fromJson(Map<String, dynamic> json) => SignedOp(
    v: (json['v'] as num).toInt(),
    epoch: (json['epoch'] as num).toInt(),
    author: json['author'] as String,
    devicePub: json['device_pub'] as String,
    hlcMs: (json['hlc_ms'] as num).toInt(),
    kind: json['kind'] as String,
    parents: (json['parents'] as List<dynamic>).cast<String>().toList()..sort(),
    body: Map<String, Object?>.from(json['body'] as Map),
    opId: json['op_id'] as String,
    sig: json['sig'] as String,
  );

  static Future<SignedOp> create({
    required DeviceIdentity identity,
    required int epoch,
    required String kind,
    required Map<String, Object?> body,
    required int hlcMs,
    List<String> parents = const [],
  }) async {
    final sortedParents = [...parents]..sort();
    final unsigned = {
      'author': identity.label,
      'body': body,
      'device_pub': identity.pubB64,
      'epoch': epoch,
      'hlc_ms': hlcMs,
      'kind': kind,
      'parents': sortedParents,
      'v': 1,
    };
    final canonicalBytes = utf8.encode(canonicalJson(unsigned));
    final opId = bytesToHex((await _sha256.hash(canonicalBytes)).bytes);
    final signature = await _ed25519.sign(
      canonicalBytes,
      keyPair: identity.keyPair,
    );
    return SignedOp(
      v: 1,
      epoch: epoch,
      author: identity.label,
      devicePub: identity.pubB64,
      hlcMs: hlcMs,
      kind: kind,
      parents: sortedParents,
      body: body,
      opId: opId,
      sig: base64Encode(signature.bytes),
    );
  }

  Future<bool> verify() async {
    final canonicalBytes = utf8.encode(canonicalJson(toUnsignedJson()));
    final expectedId = bytesToHex((await _sha256.hash(canonicalBytes)).bytes);
    if (expectedId != opId) return false;
    final pub = SimplePublicKey(
      base64Decode(devicePub),
      type: KeyPairType.ed25519,
    );
    final signature = Signature(base64Decode(sig), publicKey: pub);
    return _ed25519.verify(canonicalBytes, signature: signature);
  }
}
