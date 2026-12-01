import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:peckish/features/food/domain/macro_set.dart';
import 'package:peckish/features/groceries/domain/grocery_item.dart';

/// Prediction produced offline by [PeckishFoodNet] from a single food or
/// grocery line.
class FoodNetPrediction {
  const FoodNetPrediction({
    required this.aisle,
    required this.aisleConfidence,
    required this.aisleLogits,
    required this.macrosPer100g,
  });

  final GroceryAisle aisle;
  final double aisleConfidence;
  final List<double> aisleLogits;
  final MacroSet macrosPer100g;
}

/// Compact offline multi-task neural model loaded directly from Peckish's
/// bundled INT8 ONNX file (`assets/models/peckish_food_net_int8.onnx`).
///
/// Pure Dart, zero FFI, zero network calls: runs identically on Android,
/// Linux desktop, web PWA, and unit tests while matching ONNX Runtime CPU
/// outputs to <1e-4.
class PeckishFoodNet {
  PeckishFoodNet._({
    required this.inputDim,
    required this.h1Dim,
    required this.h2Dim,
    required this.w1,
    required this.b1,
    required this.w2,
    required this.b2,
    required this.wa,
    required this.ba,
    required this.wm,
    required this.bm,
    required this.macroScale,
  });

  /// Parses the standard ONNX protobuf binary (`ModelProto -> GraphProto ->
  /// TensorProto` initializers) and dequantizes its per-channel INT8 weight
  /// matrices into compact Float32 buffers.
  factory PeckishFoodNet.fromOnnxBytes(Uint8List bytes) {
    final tensors = _parseOnnxInitializers(bytes);
    final w1 = _dequantize2d(tensors, 'w1');
    final b1 = _readFloatVector(tensors, 'w1_b');
    final w2 = _dequantize2d(tensors, 'w2');
    final b2 = _readFloatVector(tensors, 'w2_b');
    final wa = _dequantize2d(tensors, 'wa');
    final ba = _readFloatVector(tensors, 'wa_b');
    final wm = _dequantize2d(tensors, 'wm');
    final bm = _readFloatVector(tensors, 'wm_b');
    final macroScale = _readFloatVector(tensors, 'macro_scale');

    if (wa.cols != GroceryAisle.values.length) {
      throw FormatException(
        'Expected ${GroceryAisle.values.length} aisle outputs, got ${wa.cols}',
      );
    }
    if (wm.cols != 4 || macroScale.length != 4) {
      throw FormatException('Expected 4 macro outputs, got ${wm.cols}');
    }

    return PeckishFoodNet._(
      inputDim: w1.rows,
      h1Dim: w1.cols,
      h2Dim: w2.cols,
      w1: w1.data,
      b1: b1,
      w2: w2.data,
      b2: b2,
      wa: wa.data,
      ba: ba,
      wm: wm.data,
      bm: bm,
      macroScale: macroScale,
    );
  }

  final int inputDim;
  final int h1Dim;
  final int h2Dim;
  final Float32List w1;
  final Float32List b1;
  final Float32List w2;
  final Float32List b2;
  final Float32List wa;
  final Float32List ba;
  final Float32List wm;
  final Float32List bm;
  final Float32List macroScale;

  /// Runs a single forward pass for [text] (typically <0.2 ms on CPU).
  FoodNetPrediction predict(String text) {
    final x = featurize(text, dim: inputDim);

    // Layer 1: sparse-accelerated x @ W1 + b1 -> ReLU
    final h1 = Float32List(h1Dim);
    for (var j = 0; j < h1Dim; j++) {
      h1[j] = b1[j];
    }
    for (var i = 0; i < inputDim; i++) {
      final xi = x[i];
      if (xi == 0.0) continue;
      final rowOffset = i * h1Dim;
      for (var j = 0; j < h1Dim; j++) {
        h1[j] += xi * w1[rowOffset + j];
      }
    }
    for (var j = 0; j < h1Dim; j++) {
      if (h1[j] < 0.0) h1[j] = 0.0;
    }

    // Layer 2: h1 @ W2 + b2 -> ReLU
    final h2 = Float32List(h2Dim);
    for (var j = 0; j < h2Dim; j++) {
      h2[j] = b2[j];
    }
    for (var i = 0; i < h1Dim; i++) {
      final hi = h1[i];
      if (hi == 0.0) continue;
      final rowOffset = i * h2Dim;
      for (var j = 0; j < h2Dim; j++) {
        h2[j] += hi * w2[rowOffset + j];
      }
    }
    for (var j = 0; j < h2Dim; j++) {
      if (h2[j] < 0.0) h2[j] = 0.0;
    }

    // Head A: grocery aisle logits + softmax
    final numAisles = GroceryAisle.values.length;
    final logits = List<double>.filled(numAisles, 0.0);
    for (var j = 0; j < numAisles; j++) {
      var acc = ba[j];
      for (var i = 0; i < h2Dim; i++) {
        final hi = h2[i];
        if (hi == 0.0) continue;
        acc += hi * wa[i * numAisles + j];
      }
      logits[j] = acc;
    }

    var bestIdx = 0;
    var maxLogit = logits[0];
    for (var j = 1; j < numAisles; j++) {
      if (logits[j] > maxLogit) {
        maxLogit = logits[j];
        bestIdx = j;
      }
    }
    var sumExp = 0.0;
    for (var j = 0; j < numAisles; j++) {
      sumExp += math.exp(logits[j] - maxLogit);
    }
    final confidence = math.exp(logits[bestIdx] - maxLogit) / sumExp;

    // Head B: per-100g macros (ReLU * macroScale)
    final macros = List<double>.filled(4, 0.0);
    for (var j = 0; j < 4; j++) {
      var acc = bm[j];
      for (var i = 0; i < h2Dim; i++) {
        final hi = h2[i];
        if (hi == 0.0) continue;
        acc += hi * wm[i * 4 + j];
      }
      macros[j] = (acc > 0.0 ? acc : 0.0) * macroScale[j];
    }

    return FoodNetPrediction(
      aisle: GroceryAisle.values[bestIdx],
      aisleConfidence: confidence,
      aisleLogits: logits,
      macrosPer100g: MacroSet(
        kcal: macros[0],
        proteinG: macros[1],
        carbG: macros[2],
        fatG: macros[3],
      ).clamped(),
    );
  }

  /// Classifies a grocery line using [model] when available, falling back
  /// deterministically to [classifyAisle] when the model is unloaded, blank,
  /// or low-confidence.
  static GroceryAisle classifyAisleOrFallback(
    String line, {
    PeckishFoodNet? model,
  }) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return GroceryAisle.other;
    // Frozen keywords always win ("frozen chicken" belongs in frozen).
    final lower = trimmed.toLowerCase();
    if (lower.contains('frozen') ||
        lower.contains('ice cream') ||
        lower.contains('popsicle')) {
      return GroceryAisle.frozen;
    }
    if (model == null) return classifyAisle(trimmed);
    final pred = model.predict(trimmed);
    if (pred.aisleConfidence >= 0.45) return pred.aisle;
    return classifyAisle(trimmed);
  }

  /// Exact bit-identical feature hashing shared with
  /// `tool/food_net/train_peckish_food_net.py`.
  static Float32List featurize(String line, {int dim = 2048}) {
    final vec = Float32List(dim);
    final tokens = _tokenizeClean(line);
    if (tokens.isEmpty) return vec;

    final mask = dim - 1;
    void addFeat(String key, double weight) {
      final h = _fnv1a32(key);
      final idx = h & mask;
      final sign = ((h >> 10) & 1) == 0 ? 1.0 : -1.0;
      vec[idx] = vec[idx] + (sign * weight);
    }

    for (var i = 0; i < tokens.length; i++) {
      final w = tokens[i];
      addFeat('w:$w', 2.0);
      if (i + 1 < tokens.length) {
        addFeat('b:${w}_${tokens[i + 1]}', 1.5);
      }
      if (w.length >= 2) {
        final padded = '^$w\$';
        for (var k = 0; k <= padded.length - 3; k++) {
          addFeat('c3:${padded.substring(k, k + 3)}', 0.7);
        }
        for (var k = 0; k <= padded.length - 4; k++) {
          addFeat('c4:${padded.substring(k, k + 4)}', 0.8);
        }
      }
    }

    var sumSq = 0.0;
    for (var i = 0; i < dim; i++) {
      final v = vec[i];
      sumSq += v * v;
    }
    final norm = math.sqrt(sumSq);
    if (norm > 1e-8) {
      final inv = 1.0 / norm;
      for (var i = 0; i < dim; i++) {
        vec[i] = vec[i] * inv;
      }
    }
    return vec;
  }

  static final RegExp _nonAlnum = RegExp(r'[^a-z0-9]+');
  static final RegExp _qtyToken = RegExp(r'^\d+x?$');

  static const Set<String> _unitStopwords = {
    'lb',
    'lbs',
    'pound',
    'pounds',
    'oz',
    'ounce',
    'ounces',
    'g',
    'kg',
    'ml',
    'l',
    'cup',
    'cups',
    'tbsp',
    'tsp',
    'can',
    'cans',
    'bag',
    'bags',
    'box',
    'boxes',
    'pkg',
    'pack',
    'packs',
    'package',
    'bunch',
    'head',
    'clove',
    'cloves',
    'slice',
    'slices',
    'jar',
    'bottle',
    'stick',
    'sticks',
    'large',
    'medium',
    'small',
    'fresh',
    'organic',
    'whole',
    'raw',
    'unprepared',
    'nfs',
    'ns',
    'of',
    'the',
    'a',
    'an',
    'and',
    'or',
    'with',
    'without',
    'added',
    'regular',
    'style',
    'commercial',
    'prepared',
    'cooked',
  };

  static List<String> _tokenizeClean(String line) {
    final cleaned = line.toLowerCase().replaceAll(_nonAlnum, ' ').trim();
    if (cleaned.isEmpty) return const [];
    final raw = cleaned.split(' ');
    final kept = <String>[];
    for (final t in raw) {
      if (t.isEmpty || _qtyToken.hasMatch(t)) continue;
      if (_unitStopwords.contains(t) && raw.length > 1) continue;
      kept.add(t);
    }
    return kept.isEmpty ? raw : kept;
  }

  static int _fnv1a32(String text) {
    var h = 2166136261;
    final bytes = utf8.encode(text);
    for (final b in bytes) {
      h ^= b;
      h = (h * 16777619) & 0xFFFFFFFF;
    }
    return h;
  }
}

class _OnnxTensor {
  _OnnxTensor({
    required this.name,
    required this.dims,
    required this.dataType,
    required this.rawData,
    required this.floatData,
  });

  final String name;
  final List<int> dims;
  final int dataType;
  final Uint8List? rawData;
  final List<double> floatData;
}

class _Matrix2d {
  _Matrix2d(this.rows, this.cols, this.data);
  final int rows;
  final int cols;
  final Float32List data;
}

_Matrix2d _dequantize2d(Map<String, _OnnxTensor> tensors, String prefix) {
  final qt = tensors['${prefix}_q'];
  final st = tensors['${prefix}_scale'];
  if (qt == null || st == null) {
    throw FormatException('Missing quantized initializer for $prefix');
  }
  if (qt.dims.length != 2) {
    throw FormatException('Expected 2D tensor for ${prefix}_q');
  }
  final rows = qt.dims[0];
  final cols = qt.dims[1];
  final raw = qt.rawData;
  if (raw == null || raw.length != rows * cols) {
    throw FormatException('Unexpected byte length for ${prefix}_q');
  }
  final qBytes = Int8List.sublistView(raw);
  final scales = _tensorAsFloats(st);
  if (scales.length != cols) {
    throw FormatException('Scale length mismatch for $prefix');
  }
  final out = Float32List(rows * cols);
  for (var i = 0; i < rows; i++) {
    final rowOff = i * cols;
    for (var j = 0; j < cols; j++) {
      out[rowOff + j] = qBytes[rowOff + j] * scales[j];
    }
  }
  return _Matrix2d(rows, cols, out);
}

Float32List _readFloatVector(Map<String, _OnnxTensor> tensors, String name) {
  final t = tensors[name];
  if (t == null) throw FormatException('Missing ONNX initializer $name');
  return _tensorAsFloats(t);
}

Float32List _tensorAsFloats(_OnnxTensor t) {
  if (t.rawData != null && t.rawData!.isNotEmpty) {
    final raw = t.rawData!;
    final count = raw.length ~/ 4;
    final bd = ByteData.sublistView(raw);
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      out[i] = bd.getFloat32(i * 4, Endian.little);
    }
    return out;
  }
  return Float32List.fromList(t.floatData);
}

/// Minimal ONNX protobuf wire decoder extracting `ModelProto.graph.initializer`.
Map<String, _OnnxTensor> _parseOnnxInitializers(Uint8List modelBytes) {
  final r = _ProtoReader(modelBytes);
  final tensors = <String, _OnnxTensor>{};
  while (!r.eof) {
    final tag = r.readVarint();
    final field = tag >> 3;
    final wire = tag & 7;
    if (field == 7 && wire == 2) {
      final graphBytes = r.readBytes();
      _parseGraphInitializers(graphBytes, tensors);
    } else {
      r.skip(wire);
    }
  }
  return tensors;
}

void _parseGraphInitializers(
  Uint8List graphBytes,
  Map<String, _OnnxTensor> out,
) {
  final r = _ProtoReader(graphBytes);
  while (!r.eof) {
    final tag = r.readVarint();
    final field = tag >> 3;
    final wire = tag & 7;
    if (field == 5 && wire == 2) {
      final t = _parseTensorProto(r.readBytes());
      if (t.name.isNotEmpty) out[t.name] = t;
    } else {
      r.skip(wire);
    }
  }
}

_OnnxTensor _parseTensorProto(Uint8List bytes) {
  final r = _ProtoReader(bytes);
  final dims = <int>[];
  var dataType = 0;
  var name = '';
  Uint8List? rawData;
  final floatData = <double>[];

  while (!r.eof) {
    final tag = r.readVarint();
    final field = tag >> 3;
    final wire = tag & 7;
    switch (field) {
      case 1:
        if (wire == 0) {
          dims.add(r.readVarint());
        } else if (wire == 2) {
          final packed = _ProtoReader(r.readBytes());
          while (!packed.eof) {
            dims.add(packed.readVarint());
          }
        } else {
          r.skip(wire);
        }
      case 2:
        dataType = r.readVarint();
      case 4:
        if (wire == 5) {
          floatData.add(r.readFloat32());
        } else if (wire == 2) {
          final packed = _ProtoReader(r.readBytes());
          while (!packed.eof) {
            floatData.add(packed.readFloat32());
          }
        } else {
          r.skip(wire);
        }
      case 8:
        name = utf8.decode(r.readBytes());
      case 9:
        rawData = r.readBytes();
      default:
        r.skip(wire);
    }
  }
  return _OnnxTensor(
    name: name,
    dims: dims,
    dataType: dataType,
    rawData: rawData,
    floatData: floatData,
  );
}

class _ProtoReader {
  _ProtoReader(this._bytes);

  final Uint8List _bytes;
  int _pos = 0;

  bool get eof => _pos >= _bytes.length;

  int readVarint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_pos >= _bytes.length) {
        throw const FormatException('Truncated protobuf varint');
      }
      final b = _bytes[_pos++];
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return result;
      shift += 7;
      if (shift > 63) {
        throw const FormatException('Malformed protobuf varint');
      }
    }
  }

  Uint8List readBytes() {
    final len = readVarint();
    if (len < 0 || _pos + len > _bytes.length) {
      throw const FormatException('Truncated protobuf length-delimited field');
    }
    final slice = Uint8List.sublistView(_bytes, _pos, _pos + len);
    _pos += len;
    return slice;
  }

  double readFloat32() {
    if (_pos + 4 > _bytes.length) {
      throw const FormatException('Truncated protobuf fixed32');
    }
    final bd = ByteData.sublistView(_bytes, _pos, _pos + 4);
    _pos += 4;
    return bd.getFloat32(0, Endian.little);
  }

  void skip(int wireType) {
    switch (wireType) {
      case 0:
        readVarint();
      case 1:
        _pos += 8;
      case 2:
        final len = readVarint();
        _pos += len;
      case 5:
        _pos += 4;
      default:
        throw FormatException('Unsupported protobuf wire type $wireType');
    }
    if (_pos > _bytes.length) {
      throw const FormatException('Truncated protobuf payload');
    }
  }
}
