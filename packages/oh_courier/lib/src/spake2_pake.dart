import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'canonical_json.dart';

/// Role in an interactive constant-time X25519 password-authenticated key
/// exchange (X25519-EKE).
enum Spake2Role { initiatorA, responderB }

class Spake2Outcome {
  const Spake2Outcome({
    required this.sharedPointBytes,
    required this.sessionKeyBytes,
    required this.confirmA,
    required this.confirmB,
    required this.sasCode,
  });

  final Uint8List sharedPointBytes;
  final Uint8List sessionKeyBytes;
  final Uint8List confirmA;
  final Uint8List confirmB;
  final String sasCode;
}

class Spake2WrappedPayload {
  const Spake2WrappedPayload({
    required this.sessionId,
    required this.nonceB64,
    required this.ciphertextB64,
  });

  final String sessionId;
  final String nonceB64;
  final String ciphertextB64;

  Map<String, Object?> toJson() => {
    'session_id': sessionId,
    'nonce_b64': nonceB64,
    'ciphertext_b64': ciphertextB64,
  };

  factory Spake2WrappedPayload.fromJson(Map<String, dynamic> json) =>
      Spake2WrappedPayload(
        sessionId: json['session_id'] as String,
        nonceB64: json['nonce_b64'] as String,
        ciphertextB64: json['ciphertext_b64'] as String,
      );
}

/// Interactive password-authenticated key exchange built on constant-time
/// X25519 (`package:cryptography`) with phrase-derived ephemeral public-key
/// blinding (X25519-EKE).
///
/// Why X25519-EKE instead of hand-rolled BigInt P-256:
/// - Zero hand-rolled elliptic-curve math and zero variable-time `BigInt`
///   scalar multiplication.
/// - Every 32-byte string is a valid X25519 Montgomery u-coordinate, so
///   masking the ephemeral public key with a single-use HKDF keystream leaks
///   zero distinguishing bits to an offline eavesdropper testing candidate
///   pairing phrases.
/// - Active online guesses fail mutual HMAC key confirmation (`confirmA` /
///   `confirmB`) and transcript-bound SAS verification.
class Spake2Session {
  Spake2Session._({
    required this.role,
    required this.idA,
    required this.idB,
    required this.sessionId,
    required this.wBytes,
    required Uint8List maskA,
    required Uint8List maskB,
    required SimpleKeyPair keyPair,
    required this.publicPointBytes,
  }) : _maskA = maskA,
       _maskB = maskB,
       _keyPair = keyPair;

  final Spake2Role role;
  final String idA;
  final String idB;
  final String sessionId;
  final Uint8List wBytes;
  final Uint8List _maskA;
  final Uint8List _maskB;
  final SimpleKeyPair _keyPair;

  /// 32-byte phrase-masked ephemeral X25519 public key transmitted to peer.
  final Uint8List publicPointBytes;

  static final _x25519 = X25519();
  static final _hkdf32 = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _hmac = Hmac.sha256();
  static final _sha256 = Sha256();
  static final _aesGcm = AesGcm.with256bits();
  static final _rng = Random.secure();

  static const _saltV3 = 'oh-courier-pake-x25519-v3';

  static Uint8List _le64(int value) {
    final out = Uint8List(8);
    final bd = ByteData.sublistView(out);
    bd.setUint32(0, value & 0xffffffff, Endian.little);
    bd.setUint32(4, (value ~/ 0x100000000) & 0xffffffff, Endian.little);
    return out;
  }

  static Uint8List _xor32(Uint8List a, Uint8List b) {
    if (a.length != 32 || b.length != 32) {
      throw ArgumentError('X25519 mask inputs must be exactly 32 bytes');
    }
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = a[i] ^ b[i];
    }
    return out;
  }

  static bool _isAllZero(List<int> bytes) {
    var acc = 0;
    for (final b in bytes) {
      acc |= b;
    }
    return acc == 0;
  }

  static String normalizePhrase(String phrase) =>
      phrase.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '-');

  /// Derives the 32-byte transcript binding secret `w` and single-use public
  /// key masks for initiator A and responder B from [phrase] and [sessionId].
  static Future<({Uint8List wBytes, Uint8List maskA, Uint8List maskB})>
  deriveMasks(String phrase, String sessionId) async {
    final normalized = normalizePhrase(phrase);
    final ikm = SecretKey(utf8.encode(normalized));
    final salt = utf8.encode(_saltV3);

    final wSk = await _hkdf32.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('w|$sessionId'),
    );
    final maskASk = await _hkdf32.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('maskA|$sessionId'),
    );
    final maskBSk = await _hkdf32.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('maskB|$sessionId'),
    );

    return (
      wBytes: Uint8List.fromList(await wSk.extractBytes()),
      maskA: Uint8List.fromList(await maskASk.extractBytes()),
      maskB: Uint8List.fromList(await maskBSk.extractBytes()),
    );
  }

  /// Starts a constant-time X25519 PAKE session for [role].
  ///
  /// Pass [seedOverride] (32 bytes) only in deterministic unit tests.
  static Future<Spake2Session> start({
    required Spake2Role role,
    required String phrase,
    required String sessionId,
    required String idA,
    required String idB,
    Uint8List? seedOverride,
  }) async {
    final (:wBytes, :maskA, :maskB) = await deriveMasks(phrase, sessionId);
    final SimpleKeyPair keyPair;
    if (seedOverride != null) {
      if (seedOverride.length != 32) {
        throw ArgumentError('seedOverride must be exactly 32 bytes');
      }
      keyPair = await _x25519.newKeyPairFromSeed(seedOverride);
    } else {
      keyPair = await _x25519.newKeyPair();
    }

    final rawPub = Uint8List.fromList((await keyPair.extractPublicKey()).bytes);
    final myMask = role == Spake2Role.initiatorA ? maskA : maskB;
    final maskedPub = _xor32(rawPub, myMask);

    return Spake2Session._(
      role: role,
      idA: idA,
      idB: idB,
      sessionId: sessionId,
      wBytes: wBytes,
      maskA: maskA,
      maskB: maskB,
      keyPair: keyPair,
      publicPointBytes: maskedPub,
    );
  }

  /// Completes the exchange given the peer's 32-byte masked X25519 public key.
  Future<Spake2Outcome> finish(Uint8List peerPointBytes) async {
    if (peerPointBytes.length != 32) {
      throw const FormatException(
        'Invalid peer PAKE public message: expected 32 bytes',
      );
    }

    final peerMask = role == Spake2Role.initiatorA ? _maskB : _maskA;
    final peerRawPub = _xor32(peerPointBytes, peerMask);
    final sharedSecretKey = await _x25519.sharedSecretKey(
      keyPair: _keyPair,
      remotePublicKey: SimplePublicKey(peerRawPub, type: KeyPairType.x25519),
    );
    final sharedBytes = Uint8List.fromList(await sharedSecretKey.extractBytes());
    if (_isAllZero(sharedBytes)) {
      throw StateError('Low-order X25519 peer public key rejected');
    }

    final pABytes = role == Spake2Role.initiatorA
        ? publicPointBytes
        : peerPointBytes;
    final pBBytes = role == Spake2Role.initiatorA
        ? peerPointBytes
        : publicPointBytes;

    final idABytes = utf8.encode(idA);
    final idBBytes = utf8.encode(idB);
    final ttBuilder = BytesBuilder(copy: false)
      ..add(_le64(idABytes.length))
      ..add(idABytes)
      ..add(_le64(idBBytes.length))
      ..add(idBBytes)
      ..add(_le64(pABytes.length))
      ..add(pABytes)
      ..add(_le64(pBBytes.length))
      ..add(pBBytes)
      ..add(_le64(sharedBytes.length))
      ..add(sharedBytes)
      ..add(_le64(wBytes.length))
      ..add(wBytes);
    final tt = ttBuilder.toBytes();

    final masterTt = (await _sha256.hash(tt)).bytes;
    final ikm = SecretKey(masterTt);
    final salt = utf8.encode(_saltV3);

    final keBytes = Uint8List.fromList(
      await (await _hkdf32.deriveKey(
        secretKey: ikm,
        nonce: salt,
        info: utf8.encode('Ke'),
      )).extractBytes(),
    );
    final kcABytes = await (await _hkdf32.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('KcA'),
    )).extractBytes();
    final kcBBytes = await (await _hkdf32.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('KcB'),
    )).extractBytes();

    final confirmA = Uint8List.fromList(
      (await _hmac.calculateMac(tt, secretKey: SecretKey(kcABytes))).bytes,
    );
    final confirmB = Uint8List.fromList(
      (await _hmac.calculateMac(tt, secretKey: SecretKey(kcBBytes))).bytes,
    );

    final sasInput = BytesBuilder(copy: false)
      ..add(utf8.encode('oh-courier-pake-x25519-sas|'))
      ..add(tt);
    final sasDigest = Uint8List.fromList(
      (await _sha256.hash(sasInput.toBytes())).bytes,
    );
    final sasNum =
        ByteData.sublistView(sasDigest).getUint32(0, Endian.big) % 1000000;
    final sasStr = sasNum.toString().padLeft(6, '0');

    return Spake2Outcome(
      sharedPointBytes: sharedBytes,
      sessionKeyBytes: keBytes,
      confirmA: confirmA,
      confirmB: confirmB,
      sasCode: '${sasStr.substring(0, 3)}-${sasStr.substring(3)}',
    );
  }

  static bool verifyConfirmation(Uint8List expected, Uint8List received) =>
      constantTimeEqual(expected, received);

  static Future<Spake2WrappedPayload> wrapPayload({
    required Uint8List sessionKeyBytes,
    required String sessionId,
    required Map<String, Object?> payload,
    Uint8List? nonceOverride,
  }) async {
    final nonce = nonceOverride ?? _randomBytes(12);
    final aad = utf8.encode('oh-courier-spake2-wrap-v2|$sessionId');
    final plain = utf8.encode(canonicalJson(payload));
    final box = await _aesGcm.encrypt(
      plain,
      secretKey: SecretKey(sessionKeyBytes),
      nonce: nonce,
      aad: aad,
    );
    final ctAndTag = Uint8List(box.cipherText.length + box.mac.bytes.length);
    ctAndTag.setRange(0, box.cipherText.length, box.cipherText);
    ctAndTag.setRange(box.cipherText.length, ctAndTag.length, box.mac.bytes);
    return Spake2WrappedPayload(
      sessionId: sessionId,
      nonceB64: base64Encode(nonce),
      ciphertextB64: base64Encode(ctAndTag),
    );
  }

  static Future<Map<String, dynamic>> unwrapPayload({
    required Uint8List sessionKeyBytes,
    required Spake2WrappedPayload wrapped,
  }) async {
    final nonce = base64Decode(wrapped.nonceB64);
    final ctAndTag = base64Decode(wrapped.ciphertextB64);
    if (ctAndTag.length < 16) {
      throw const FormatException('Wrapped SPAKE2 payload too short');
    }
    final ct = ctAndTag.sublist(0, ctAndTag.length - 16);
    final mac = Mac(ctAndTag.sublist(ctAndTag.length - 16));
    final aad = utf8.encode('oh-courier-spake2-wrap-v2|${wrapped.sessionId}');
    final plain = await _aesGcm.decrypt(
      SecretBox(ct, nonce: nonce, mac: mac),
      secretKey: SecretKey(sessionKeyBytes),
      aad: aad,
    );
    return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
  }

  static Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }
}
