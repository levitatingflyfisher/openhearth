import 'dart:convert';

/// Serializes JSON values with recursively sorted object keys and no whitespace.
/// Produces byte-for-byte identical UTF-8 output to the JS WebCrypto, Python,
/// and Rust HearthDrop v1 implementations.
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

List<int> hexToBytes(String hex) {
  if (hex.length.isOdd) {
    throw ArgumentError('Hex string must have even length');
  }
  final out = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    out.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return out;
}
