import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'canonical_json.dart';

/// Role in an interactive RFC 9382 SPAKE2 pairing exchange.
enum Spake2Role { initiatorA, responderB }

class _P256Point {
  const _P256Point(this.x, this.y);
  final BigInt x;
  final BigInt y;
}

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

/// True interactive RFC 9382 SPAKE2 PAKE over prime-order NIST P-256.
/// Eliminates offline dictionary attacks against 6-word verbal pairing phrases.
/// Byte-for-byte compatible with OpenHearth Courier JS WebCrypto (`courier.js`).
class Spake2Session {
  Spake2Session._({
    required this.role,
    required this.idA,
    required this.idB,
    required this.sessionId,
    required this.w,
    required this.wBytes,
    required this.scalar,
    required this.publicPointBytes,
  });

  final Spake2Role role;
  final String idA;
  final String idB;
  final String sessionId;
  final BigInt w;
  final Uint8List wBytes;
  final BigInt scalar;
  final Uint8List publicPointBytes;

  static final BigInt _p = BigInt.parse(
    'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
    radix: 16,
  );
  static final BigInt _a = _p - BigInt.from(3);
  static final BigInt _b = BigInt.parse(
    '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b',
    radix: 16,
  );
  static final BigInt _n = BigInt.parse(
    'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
    radix: 16,
  );
  static final _P256Point _g = _P256Point(
    BigInt.parse(
      '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
      radix: 16,
    ),
    BigInt.parse(
      '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
      radix: 16,
    ),
  );
  static final _P256Point _m = _decodeCompressed(
    hexToBytes(
      '02886e2f97ace46e55ba9dd7242579f2993b64e16ef3dcab95afd497333d8fa12f',
    ),
  );
  static final _P256Point _nPt = _decodeCompressed(
    hexToBytes(
      '03d8bbd6c639c62937b04d997f38c3770719c629d7014d49a24b4f98baa1292b49',
    ),
  );

  static final _hkdf32 = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _hkdf48 = Hkdf(hmac: Hmac.sha256(), outputLength: 48);
  static final _hmac = Hmac.sha256();
  static final _sha256 = Sha256();
  static final _aesGcm = AesGcm.with256bits();
  static final _rng = Random.secure();

  static BigInt _mod(BigInt v, BigInt m) {
    final r = v % m;
    return r >= BigInt.zero ? r : r + m;
  }

  static BigInt _modInv(BigInt a, BigInt m) {
    final x = _mod(a, m);
    if (x == BigInt.zero) {
      throw StateError('Division by zero in P-256 modular inverse');
    }
    return x.modInverse(m);
  }

  static BigInt _bytesToBigInt(List<int> bytes) {
    var v = BigInt.zero;
    for (final b in bytes) {
      v = (v << 8) | BigInt.from(b);
    }
    return v;
  }

  static Uint8List _bigIntToBytes32(BigInt value) {
    final out = Uint8List(32);
    var v = value;
    for (var i = 31; i >= 0; i--) {
      out[i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
    return out;
  }

  static bool _isOnCurve(_P256Point pt) {
    if (pt.x < BigInt.zero ||
        pt.x >= _p ||
        pt.y < BigInt.zero ||
        pt.y >= _p) {
      return false;
    }
    final lhs = _mod(pt.y * pt.y, _p);
    final rhs = _mod(pt.x * pt.x * pt.x + _a * pt.x + _b, _p);
    return lhs == rhs;
  }

  static _P256Point? _neg(_P256Point? pt) {
    if (pt == null) return null;
    return _P256Point(pt.x, _mod(-pt.y, _p));
  }

  static _P256Point? _add(_P256Point? p1, _P256Point? p2) {
    if (p1 == null) return p2;
    if (p2 == null) return p1;
    if (p1.x == p2.x) {
      if (_mod(p1.y + p2.y, _p) == BigInt.zero) return null;
      final lam = _mod(
        (BigInt.from(3) * p1.x * p1.x + _a) * _modInv(BigInt.two * p1.y, _p),
        _p,
      );
      final x3 = _mod(lam * lam - BigInt.two * p1.x, _p);
      final y3 = _mod(lam * (p1.x - x3) - p1.y, _p);
      return _P256Point(x3, y3);
    }
    final lam = _mod((p2.y - p1.y) * _modInv(p2.x - p1.x, _p), _p);
    final x3 = _mod(lam * lam - p1.x - p2.x, _p);
    final y3 = _mod(lam * (p1.x - x3) - p1.y, _p);
    return _P256Point(x3, y3);
  }

  static _P256Point? _mul(BigInt k, _P256Point? pt) {
    var scalar = _mod(k, _n);
    if (scalar == BigInt.zero || pt == null) return null;
    _P256Point? acc;
    _P256Point? addend = pt;
    while (scalar > BigInt.zero) {
      if ((scalar & BigInt.one) == BigInt.one) {
        acc = _add(acc, addend);
      }
      addend = _add(addend, addend);
      scalar >>= 1;
    }
    return acc;
  }

  static Uint8List _encodeCompressed(_P256Point pt) {
    if (!_isOnCurve(pt)) {
      throw ArgumentError('Point is not on NIST P-256 curve');
    }
    final out = Uint8List(33);
    out[0] = (pt.y & BigInt.one) == BigInt.one ? 0x03 : 0x02;
    out.setRange(1, 33, _bigIntToBytes32(pt.x));
    return out;
  }

  static _P256Point _decodeCompressed(Uint8List bytes) {
    if (bytes.length != 33 || (bytes[0] != 0x02 && bytes[0] != 0x03)) {
      throw const FormatException('Invalid compressed SEC1 P-256 point');
    }
    final x = _bytesToBigInt(bytes.sublist(1));
    if (x >= _p) {
      throw const FormatException('P-256 x-coordinate out of field');
    }
    final rhs = _mod(x * x * x + _a * x + _b, _p);
    var y = rhs.modPow((_p + BigInt.one) >> 2, _p);
    if (_mod(y * y, _p) != rhs) {
      throw const FormatException('Point is not on NIST P-256 curve');
    }
    final wantOdd = bytes[0] == 0x03;
    if (((y & BigInt.one) == BigInt.one) != wantOdd) {
      y = _mod(_p - y, _p);
    }
    return _P256Point(x, y);
  }

  static Uint8List _le64(int value) {
    final out = Uint8List(8);
    final bd = ByteData.sublistView(out);
    bd.setUint32(0, value & 0xffffffff, Endian.little);
    bd.setUint32(4, (value >> 32) & 0xffffffff, Endian.little);
    return out;
  }

  static String normalizePhrase(String phrase) =>
      phrase.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '-');

  static Future<({BigInt w, Uint8List wBytes})> deriveScalarW(
    String phrase,
    String sessionId,
  ) async {
    final normalized = normalizePhrase(phrase);
    final sk = await _hkdf48.deriveKey(
      secretKey: SecretKey(utf8.encode(normalized)),
      nonce: utf8.encode('oh-courier-spake2-v2'),
      info: utf8.encode('w|$sessionId'),
    );
    final wide = await sk.extractBytes();
    final w = (_bytesToBigInt(wide) % (_n - BigInt.one)) + BigInt.one;
    return (w: w, wBytes: _bigIntToBytes32(w));
  }

  static BigInt _randomScalar() {
    final wide = Uint8List(48);
    for (var i = 0; i < 48; i++) {
      wide[i] = _rng.nextInt(256);
    }
    return (_bytesToBigInt(wide) % (_n - BigInt.one)) + BigInt.one;
  }

  static Future<Spake2Session> start({
    required Spake2Role role,
    required String phrase,
    required String sessionId,
    required String idA,
    required String idB,
    BigInt? scalarOverride,
  }) async {
    final (:w, :wBytes) = await deriveScalarW(phrase, sessionId);
    final scalar = scalarOverride ?? _randomScalar();
    final mask = role == Spake2Role.initiatorA ? _m : _nPt;
    final pubPt = _add(_mul(scalar, _g), _mul(w, mask));
    if (pubPt == null) {
      throw StateError('Degenerate SPAKE2 public point');
    }
    return Spake2Session._(
      role: role,
      idA: idA,
      idB: idB,
      sessionId: sessionId,
      w: w,
      wBytes: wBytes,
      scalar: scalar,
      publicPointBytes: _encodeCompressed(pubPt),
    );
  }

  Future<Spake2Outcome> finish(Uint8List peerPointBytes) async {
    final peerPt = _decodeCompressed(peerPointBytes);
    final peerMask = role == Spake2Role.initiatorA ? _nPt : _m;
    final unmasked = _add(peerPt, _neg(_mul(w, peerMask)));
    if (unmasked == null) {
      throw StateError('Degenerate SPAKE2 peer point');
    }
    final kPt = _mul(scalar, unmasked);
    if (kPt == null) {
      throw StateError('Degenerate SPAKE2 shared point');
    }
    final kBytes = _encodeCompressed(kPt);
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
      ..add(_le64(kBytes.length))
      ..add(kBytes)
      ..add(_le64(wBytes.length))
      ..add(wBytes);
    final tt = ttBuilder.toBytes();

    final masterTt = (await _sha256.hash(tt)).bytes;
    final ikm = SecretKey(masterTt);
    final salt = utf8.encode('oh-courier-spake2-v2');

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
      ..add(utf8.encode('oh-courier-spake2-sas|'))
      ..add(tt);
    final sasDigest = Uint8List.fromList(
      (await _sha256.hash(sasInput.toBytes())).bytes,
    );
    final sasNum =
        ByteData.sublistView(sasDigest).getUint32(0, Endian.big) % 1000000;
    final sasStr = sasNum.toString().padLeft(6, '0');

    return Spake2Outcome(
      sharedPointBytes: kBytes,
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
