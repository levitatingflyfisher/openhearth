import 'dart:convert';
import 'dart:typed_data';

/// Serializes JSON values with recursively sorted object keys and no whitespace.
/// Produces byte-for-byte identical UTF-8 output to JS WebCrypto, Python,
/// and Rust OpenHearth Courier implementations.
String canonicalJson(Object? value) {
  if (value == null || value is bool || value is num || value is String) {
    return jsonEncode(value);
  }
  if (value is List) {
    final buf = StringBuffer('[');
    for (var i = 0; i < value.length; i++) {
      if (i > 0) buf.write(',');
      buf.write(canonicalJson(value[i]));
    }
    buf.write(']');
    return buf.toString();
  }
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    final buf = StringBuffer('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) buf.write(',');
      final k = keys[i];
      buf.write(jsonEncode(k));
      buf.write(':');
      buf.write(canonicalJson(value[k]));
    }
    buf.write('}');
    return buf.toString();
  }
  throw ArgumentError('Unsupported JSON value type: ${value.runtimeType}');
}

String bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

Uint8List hexToBytes(String hex) {
  if (hex.length.isOdd) {
    throw ArgumentError('Hex string must have even length');
  }
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

bool constantTimeEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

String bytesToBase64UrlNoPad(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');

Uint8List base64UrlDecodeNoPad(String str) {
  var s = str.replaceAll('-', '+').replaceAll('_', '/');
  while (s.length % 4 != 0) {
    s += '=';
  }
  return Uint8List.fromList(base64Decode(s));
}
