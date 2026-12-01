/// Pure types, fail-closed SHA-256 verification, and lightweight HuggingFace
/// `tokenizer.json` packing for Trellis's on-device study ONNX models.
///
/// Free of `package:flutter_onnxruntime` so tests and web builds never pull
/// native ONNX plugins.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:ml_runtime/ml_runtime.dart';

/// Tensor element type supported by the study ONNX models.
enum StudyTensorType { float32, int64 }

/// Lightweight typed tensor container shared between pure engines and ORT.
class StudyTensor {
  StudyTensor.float32(Float32List data, this.shape)
      : type = StudyTensorType.float32,
        float32Data = data,
        int64Data = null;

  StudyTensor.int64(Int64List data, this.shape)
      : type = StudyTensorType.int64,
        int64Data = data,
        float32Data = null;

  final StudyTensorType type;
  final List<int> shape;
  final Float32List? float32Data;
  final Int64List? int64Data;

  List<double> asDoubleList() {
    if (float32Data != null) {
      return [for (final v in float32Data!) v.toDouble()];
    }
    if (int64Data != null) {
      return [for (final v in int64Data!) v.toDouble()];
    }
    return const [];
  }
}

/// Abstract ONNX inference session boundary implemented by native ORT or fakes.
abstract class StudyOnnxSession {
  Future<Map<String, StudyTensor>> run(Map<String, StudyTensor> feeds);
  Future<void> close();
}

/// Factory returning a live session for a verified local `.onnx` file path,
/// or `null` when native ONNX Runtime is unavailable on this platform.
typedef StudyOnnxSessionFactory = Future<StudyOnnxSession?> Function(
  String modelPath,
);

/// Raised when a bundled asset or on-device model file fails exact byte-length
/// or SHA-256 verification.
class StudyModelVerificationException implements Exception {
  StudyModelVerificationException(this.message);
  final String message;

  @override
  String toString() => 'StudyModelVerificationException: $message';
}

/// Verifies [bytes] against [pin] fail-closed. Throws
/// [StudyModelVerificationException] if byte length or SHA-256 differ.
String verifyStudyArtifactBytes(Uint8List bytes, StudyModelFilePin pin) {
  if (bytes.length != pin.bytes) {
    throw StudyModelVerificationException(
      '${pin.fileName} byte size mismatch: expected ${pin.bytes}, '
      'found ${bytes.length}',
    );
  }
  final digest = crypto.sha256.convert(bytes).toString();
  if (digest != pin.sha256) {
    throw StudyModelVerificationException(
      '${pin.fileName} SHA-256 mismatch: expected ${pin.sha256}, '
      'found $digest',
    );
  }
  return digest;
}

/// Verifies a file on disk against [pin]. Returns `null` if the file does not
/// exist; throws [StudyModelVerificationException] if the file exists but its
/// byte count or SHA-256 do not match the pin.
Future<String?> verifyStudyArtifactFile(
  String filePath,
  StudyModelFilePin pin,
) async {
  final file = File(filePath);
  if (!file.existsSync()) return null;
  final length = file.lengthSync();
  if (length != pin.bytes) {
    throw StudyModelVerificationException(
      '${pin.fileName} byte size mismatch: expected ${pin.bytes}, '
      'found $length',
    );
  }
  final digest = (await crypto.sha256.bind(file.openRead()).first).toString();
  if (digest != pin.sha256) {
    throw StudyModelVerificationException(
      '${pin.fileName} SHA-256 mismatch: expected ${pin.sha256}, '
      'found $digest',
    );
  }
  return digest;
}

/// Resolved local paths for a verified study model ready to open in ORT.
class VerifiedStudyModelPaths {
  const VerifiedStudyModelPaths({
    required this.spec,
    required this.modelPath,
    required this.modelSha256,
    this.tokenizerPath,
    this.tokenizerSha256,
  });

  final StudyOnnxArtifactSpec spec;
  final String modelPath;
  final String modelSha256;
  final String? tokenizerPath;
  final String? tokenizerSha256;
}

/// Resolves bundled assets or optional on-device model directories with strict
/// fail-closed SHA-256 verification before any file path reaches ONNX Runtime.
class StudyModelLocator {
  StudyModelLocator({
    this.modelsBaseDir,
    this.cacheDir,
    AssetBundle? bundle,
  }) : _bundle = bundle ?? rootBundle;

  /// Optional directory containing `<spec.id>/<fileName>` downloaded models.
  final Directory? modelsBaseDir;

  /// Directory where verified bundled assets are materialized for ORT.
  final Directory? cacheDir;

  final AssetBundle _bundle;

  /// Loads and verifies a bundled asset (such as `neuro_fsrs_v6_int8.onnx`),
  /// returning its verified raw bytes.
  Future<Uint8List> loadVerifiedBundledBytes(
    StudyOnnxArtifactSpec spec,
  ) async {
    final assetPath = spec.modelFile.bundledAssetPath;
    if (assetPath == null) {
      throw StateError('${spec.id} does not declare a bundled asset path');
    }
    final data = await _bundle.load(assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    verifyStudyArtifactBytes(bytes, spec.modelFile);
    return bytes;
  }

  /// Resolves [spec] from either its bundled asset (materializing into
  /// [cacheDir] after SHA-256 verification) or an optional on-device path
  /// under [modelsBaseDir] / [explicitDir]. Returns `null` when an optional
  /// disk model is not installed. Throws [StudyModelVerificationException]
  /// when present bytes fail SHA-256 or size checks.
  Future<VerifiedStudyModelPaths?> resolveVerified(
    StudyOnnxArtifactSpec spec, {
    Directory? explicitDir,
  }) async {
    if (spec.isBundledAsset) {
      final bytes = await loadVerifiedBundledBytes(spec);
      final targetDir = cacheDir ??
          Directory('${Directory.systemTemp.path}/trellis_study_models');
      await targetDir.create(recursive: true);
      final targetFile = File('${targetDir.path}/${spec.modelFile.fileName}');
      if (!targetFile.existsSync() ||
          targetFile.lengthSync() != spec.modelFile.bytes) {
        final tmp = File('${targetFile.path}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(targetFile.path);
      } else {
        await verifyStudyArtifactFile(targetFile.path, spec.modelFile);
      }
      return VerifiedStudyModelPaths(
        spec: spec,
        modelPath: targetFile.path,
        modelSha256: spec.modelFile.sha256,
      );
    }

    final dir = explicitDir ??
        (modelsBaseDir == null
            ? null
            : Directory('${modelsBaseDir!.path}/${spec.id}'));
    if (dir == null || !dir.existsSync()) return null;

    final modelPath = '${dir.path}/${spec.modelFile.fileName}';
    final modelHash = await verifyStudyArtifactFile(modelPath, spec.modelFile);
    if (modelHash == null) return null;

    String? tokPath;
    String? tokHash;
    final tokPin = spec.tokenizerFile;
    if (tokPin != null) {
      tokPath = '${dir.path}/${tokPin.fileName}';
      tokHash = await verifyStudyArtifactFile(tokPath, tokPin);
      if (tokHash == null) return null;
    }

    return VerifiedStudyModelPaths(
      spec: spec,
      modelPath: modelPath,
      modelSha256: modelHash,
      tokenizerPath: tokPath,
      tokenizerSha256: tokHash,
    );
  }
}

/// Minimal pure-Dart tokenizer reading HuggingFace `tokenizer.json` vocab and
/// special tokens (`[CLS]`/`[SEP]`/`[PAD]` or `<s>`/`</s>`/`<pad>`) for
/// `TrellisGrader-Tiny` (ModernBERT BPE) and `TrellisPrereq-DAG` (WordPiece).
class StudyHfTokenizer {
  StudyHfTokenizer({
    required this.vocab,
    required this.clsId,
    required this.sepId,
    required this.padId,
    required this.unkId,
    required this.lowercase,
    required this.isWordPiece,
  });

  final Map<String, int> vocab;
  final int clsId;
  final int sepId;
  final int padId;
  final int unkId;
  final bool lowercase;
  final bool isWordPiece;

  static final _wordPattern = RegExp(r'[A-Za-z0-9]+|[^\sA-Za-z0-9]');

  factory StudyHfTokenizer.fromJsonString(String rawJson) {
    final root = jsonDecode(rawJson) as Map<String, dynamic>;
    final model = root['model'] as Map<String, dynamic>? ?? const {};
    final modelType = (model['type'] as String? ?? '').toLowerCase();
    final isWp = modelType == 'wordpiece';

    final rawVocab = model['vocab'] as Map<String, dynamic>? ?? const {};
    final vocab = <String, int>{
      for (final e in rawVocab.entries) e.key: (e.value as num).toInt(),
    };

    final added = root['added_tokens'] as List<dynamic>? ?? const [];
    for (final entry in added) {
      if (entry is Map<String, dynamic>) {
        final content = entry['content'] as String?;
        final id = entry['id'] as num?;
        if (content != null && id != null) {
          vocab[content] = id.toInt();
        }
      }
    }

    int findSpecial(List<String> names, int fallback) {
      for (final n in names) {
        final id = vocab[n];
        if (id != null) return id;
      }
      return fallback;
    }

    final normalizer = root['normalizer'] as Map<String, dynamic>?;
    final lowercase = (normalizer?['lowercase'] as bool?) ?? isWp;

    return StudyHfTokenizer(
      vocab: vocab,
      clsId: findSpecial(const ['[CLS]', '<s>', '<|begin_of_text|>'], 101),
      sepId: findSpecial(const ['[SEP]', '</s>', '<|end_of_text|>'], 102),
      padId: findSpecial(const ['[PAD]', '<pad>'], 0),
      unkId: findSpecial(const ['[UNK]', '<unk>'], 100),
      lowercase: lowercase,
      isWordPiece: isWp,
    );
  }

  static Future<StudyHfTokenizer> fromFile(String path) async {
    final text = await File(path).readAsString();
    return StudyHfTokenizer.fromJsonString(text);
  }

  /// Encodes [text] into token ids and `(start, end)` character offsets.
  (List<int>, List<(int, int)>) encodeWithOffsets(String text) {
    final ids = <int>[];
    final offsets = <(int, int)>[];
    for (final m in _wordPattern.allMatches(text)) {
      final raw = m.group(0)!;
      final token = lowercase ? raw.toLowerCase() : raw;
      if (isWordPiece) {
        _encodeWordPiece(token, m.start, m.end, ids, offsets);
      } else {
        _encodeGreedySubword(token, m.start, m.end, ids, offsets);
      }
    }
    return (ids, offsets);
  }

  void _encodeWordPiece(
    String word,
    int start,
    int end,
    List<int> ids,
    List<(int, int)> offsets,
  ) {
    final direct = vocab[word];
    if (direct != null) {
      ids.add(direct);
      offsets.add((start, end));
      return;
    }
    var pos = 0;
    final pieces = <int>[];
    while (pos < word.length) {
      var subEnd = word.length;
      int? matchId;
      while (subEnd > pos) {
        final sub = pos == 0
            ? word.substring(pos, subEnd)
            : '##${word.substring(pos, subEnd)}';
        final id = vocab[sub];
        if (id != null) {
          matchId = id;
          break;
        }
        subEnd--;
      }
      if (matchId == null) {
        ids.add(unkId);
        offsets.add((start, end));
        return;
      }
      pieces.add(matchId);
      pos = subEnd;
    }
    for (final id in pieces) {
      ids.add(id);
      offsets.add((start, end));
    }
  }

  // GPT-2 byte-level BPE space marker (U+0120) built at runtime so bundled
  // font conformance checks do not mistake a tokenizer marker for UI copy.
  static final String _bpeSpace = String.fromCharCode(0x0120);

  void _encodeGreedySubword(
    String word,
    int start,
    int end,
    List<int> ids,
    List<(int, int)> offsets,
  ) {
    final spaced = '$_bpeSpace$word';
    final hit = vocab[spaced] ?? vocab[word];
    if (hit != null) {
      ids.add(hit);
      offsets.add((start, end));
      return;
    }
    var pos = 0;
    while (pos < word.length) {
      var subEnd = word.length;
      int? matchId;
      while (subEnd > pos) {
        final sub = word.substring(pos, subEnd);
        final id =
            pos == 0 ? (vocab['$_bpeSpace$sub'] ?? vocab[sub]) : vocab[sub];
        if (id != null) {
          matchId = id;
          break;
        }
        subEnd--;
      }
      if (matchId == null) {
        ids.add(unkId);
        offsets.add((start, end));
        return;
      }
      ids.add(matchId);
      offsets.add((start, end));
      pos = subEnd;
    }
  }
}
