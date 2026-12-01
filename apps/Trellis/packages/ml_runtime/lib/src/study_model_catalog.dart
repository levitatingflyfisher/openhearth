/// Pinned manifest of Trellis's trained local study ONNX models.
///
/// Every entry pins exact byte size and lowercase 64-hex SHA-256 computed
/// directly from verified INT8 ONNX artifacts. Fail-closed verification
/// rejects any file whose byte count or SHA-256 differs by a single bit.
///
/// Bundling policy:
///  * `neuro-fsrs-v6-int8` (140,601 B / 137.3 KB) ships bundled directly as a
///    Flutter asset (`assets/models/neuro_fsrs_v6_int8.onnx`).
///  * `trellis-grader-tiny-v1-int8` (24.42 MB + 3.58 MB tokenizer) and
///    `trellis-prereq-dag-int8` (23.72 MB + 711 KB tokenizer) load optionally
///    from an on-device model directory or explicit download, keeping the APK
///    lean while enabling zero-network neural inference whenever present.
library;

import 'registry.dart';

/// Task category for Trellis's local study ML models.
enum StudyModelKind { srsPredictor, recallGrader, prereqGraph }

/// One pinned file inside a [StudyOnnxArtifactSpec].
class StudyModelFilePin {
  final String fileName;
  final String sha256;
  final int bytes;

  /// Optional Flutter asset path when the file is bundled inside the app.
  final String? bundledAssetPath;

  /// Optional immutable remote mirror URL for on-demand download.
  final String downloadUrl;

  StudyModelFilePin({
    required this.fileName,
    required this.sha256,
    required this.bytes,
    required this.downloadUrl,
    this.bundledAssetPath,
  }) {
    if (fileName.isEmpty) {
      throw ArgumentError('StudyModelFilePin: fileName must not be empty');
    }
    if (bytes <= 0) {
      throw ArgumentError('StudyModelFilePin: bytes must be positive');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw ArgumentError(
        'StudyModelFilePin: sha256 must be 64 lowercase hex characters',
      );
    }
  }

  ModelFile toModelFile() => ModelFile(
        url: downloadUrl,
        sha256: sha256,
        bytes: bytes,
      );
}

/// Complete pinned specification for one trained Trellis study ONNX model.
class StudyOnnxArtifactSpec {
  final String id;
  final StudyModelKind kind;
  final StudyModelFilePin modelFile;
  final StudyModelFilePin? tokenizerFile;
  final List<String> licenses;
  final DeviceTier minTier;
  final List<String> inputNames;
  final List<String> outputNames;

  const StudyOnnxArtifactSpec({
    required this.id,
    required this.kind,
    required this.modelFile,
    required this.licenses,
    required this.minTier,
    required this.inputNames,
    required this.outputNames,
    this.tokenizerFile,
  });

  bool get isBundledAsset => modelFile.bundledAssetPath != null;

  int get totalBytes => modelFile.bytes + (tokenizerFile?.bytes ?? 0);

  List<StudyModelFilePin> get allFiles => [
        modelFile,
        if (tokenizerFile != null) tokenizerFile!,
      ];
}

/// Verified canonical study models produced by the local RTX 3080 pipeline.
class StudyModelCatalog {
  StudyModelCatalog._();

  static final StudyOnnxArtifactSpec neuroFsrsV6 = StudyOnnxArtifactSpec(
    id: 'neuro-fsrs-v6-int8',
    kind: StudyModelKind.srsPredictor,
    modelFile: StudyModelFilePin(
      fileName: 'neuro_fsrs_v6_int8.onnx',
      sha256:
          '9a134642d0611149f9b726f7a6ad27a9ef416b42f47db02f4198d8cd308db5cb',
      bytes: 140601,
      bundledAssetPath: 'assets/models/neuro_fsrs_v6_int8.onnx',
      downloadUrl:
          'https://huggingface.co/openhearth/neuro-fsrs-v6-onnx/resolve/main/neuro_fsrs_v6_int8.onnx',
    ),
    licenses: const ['MIT'],
    minTier: DeviceTier.t1,
    inputNames: const ['input_x', 'prev_h', 'prev_s', 'prev_d', 'user_u'],
    outputNames: const ['next_s', 'next_d', 'next_alpha', 'next_h'],
  );

  static final StudyOnnxArtifactSpec trellisGraderTinyV1 = StudyOnnxArtifactSpec(
    id: 'trellis-grader-tiny-v1-int8',
    kind: StudyModelKind.recallGrader,
    modelFile: StudyModelFilePin(
      fileName: 'trellis_grader_int8.onnx',
      sha256:
          '44da0fc15dfedee9463ac7bbef0a1ca9f774f5227e848553a67ec68d2e360964',
      bytes: 24418934,
      downloadUrl:
          'https://huggingface.co/openhearth/trellis-grader-tiny-onnx/resolve/main/trellis_grader_int8.onnx',
    ),
    tokenizerFile: StudyModelFilePin(
      fileName: 'tokenizer.json',
      sha256:
          '6c8aaa9a542084f2457eab775d4eeb51f92a70c0fd9de28d5edb0ddec3c08d30',
      bytes: 3583228,
      downloadUrl:
          'https://huggingface.co/openhearth/trellis-grader-tiny-onnx/resolve/main/tokenizer.json',
    ),
    licenses: const ['MIT'],
    minTier: DeviceTier.t1,
    inputNames: const [
      'input_ids',
      'attention_mask',
      'rubric_mask',
      'recall_mask',
    ],
    outputNames: const ['grade_probs', 'span_probs', 'contra_prob', 'coverage'],
  );

  static final StudyOnnxArtifactSpec trellisPrereqDag = StudyOnnxArtifactSpec(
    id: 'trellis-prereq-dag-int8',
    kind: StudyModelKind.prereqGraph,
    modelFile: StudyModelFilePin(
      fileName: 'trellis_prereq_dag_int8.onnx',
      sha256:
          '4721b7486220368ebd51e19431955c88ba86fd945a0685433ef1ad9f99337419',
      bytes: 23718236,
      downloadUrl:
          'https://huggingface.co/openhearth/trellis-prereq-dag-onnx/resolve/main/trellis_prereq_dag_int8.onnx',
    ),
    tokenizerFile: StudyModelFilePin(
      fileName: 'tokenizer.json',
      sha256:
          'd241a60d5e8f04cc1b2b3e9ef7a4921b27bf526d9f6050ab90f9267a1f9e5c66',
      bytes: 711396,
      downloadUrl:
          'https://huggingface.co/openhearth/trellis-prereq-dag-onnx/resolve/main/tokenizer.json',
    ),
    licenses: const ['Apache-2.0'],
    minTier: DeviceTier.t1,
    inputNames: const ['input_ids', 'attention_mask', 'mask_a', 'mask_b'],
    outputNames: const ['probs'],
  );

  static final List<StudyOnnxArtifactSpec> all = List.unmodifiable([
    neuroFsrsV6,
    trellisGraderTinyV1,
    trellisPrereqDag,
  ]);

  static StudyOnnxArtifactSpec? byId(String id) {
    for (final s in all) {
      if (s.id == id) return s;
    }
    return null;
  }

  static StudyOnnxArtifactSpec forKind(StudyModelKind kind) =>
      all.firstWhere((s) => s.kind == kind);
}
