/// Optional on-device `TrellisPrereq-DAG` INT8 ONNX prerequisite classifier
/// (23.72 MB + 711 KB WordPiece tokenizer, Apache-2.0) paired with the
/// deterministic Stage 1-3 Tarjan SCC + Feedback Arc Set + Hasse reduction
/// DAG solver.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ml_runtime/ml_runtime.dart';
import 'package:study_core/study_core.dart';

import 'src/study_ort_runner.dart'
    if (dart.library.js_interop) 'src/study_ort_runner_unsupported.dart';
import 'study_onnx_types.dart';

/// Packed pair tensors matching `PairTokenizer.encode_pair` in training.
class PrereqPairTensors {
  const PrereqPairTensors({
    required this.inputIds,
    required this.attentionMask,
    required this.maskA,
    required this.maskB,
  });

  final Int64List inputIds;
  final Int64List attentionMask;
  final Float32List maskA;
  final Float32List maskB;
}

/// Packs `[CLS] conceptA [SEP] conceptB [SEP]` with segment masks `mask_a` and
/// `mask_b`.
PrereqPairTensors packPrereqPair({
  required StudyHfTokenizer tokenizer,
  required String conceptA,
  required String conceptB,
  int maxLen = 160,
}) {
  final (idsAAll, _) = tokenizer.encodeWithOffsets(conceptA);
  final (idsBAll, _) = tokenizer.encodeWithOffsets(conceptB);

  final budget = maxLen - 3;
  final half = budget ~/ 2;
  var idsA = idsAAll;
  var idsB = idsBAll;
  if (idsA.length + idsB.length > budget) {
    if (idsA.length > half && idsB.length > budget - half) {
      idsA = idsA.sublist(0, half);
      idsB = idsB.sublist(0, budget - half);
    } else if (idsA.length > half) {
      idsA = idsA.sublist(0, math.max(0, budget - idsB.length));
    } else {
      idsB = idsB.sublist(0, math.max(0, budget - idsA.length));
    }
  }

  final ids = <int>[
    tokenizer.clsId,
    ...idsA,
    tokenizer.sepId,
    ...idsB,
    tokenizer.sepId,
  ];
  final seqLen = ids.length;
  final att = Int64List(seqLen);
  final maskA = Float32List(seqLen);
  final maskB = Float32List(seqLen);

  final aStart = 1;
  final aEnd = aStart + idsA.length;
  final bStart = aEnd + 1;
  final bEnd = bStart + idsB.length;

  for (var i = 0; i < seqLen; i++) {
    att[i] = 1;
    if (i >= aStart && i < aEnd) maskA[i] = 1.0;
    if (i >= bStart && i < bEnd) maskB[i] = 1.0;
  }

  return PrereqPairTensors(
    inputIds: Int64List.fromList(ids),
    attentionMask: att,
    maskA: maskA,
    maskB: maskB,
  );
}

/// Optional on-device prerequisite DAG inference engine.
class PrereqDagEngine {
  PrereqDagEngine({
    StudyModelLocator? locator,
    StudyOnnxSessionFactory? sessionFactory,
    this.explicitModelDir,
  })  : _locator = locator ?? StudyModelLocator(),
        _sessionFactory = sessionFactory ?? openDefaultStudyOnnxSession;

  final StudyModelLocator _locator;
  final StudyOnnxSessionFactory _sessionFactory;
  final Directory? explicitModelDir;

  StudyOnnxSession? _session;
  StudyHfTokenizer? _tokenizer;
  VerifiedStudyModelPaths? _verifiedPaths;
  bool _initialized = false;

  VerifiedStudyModelPaths? get verifiedPaths => _verifiedPaths;
  bool get hasLiveOnnxSession => _session != null && _tokenizer != null;

  /// Verifies optional `trellis_prereq_dag_int8.onnx` and `tokenizer.json`
  /// when present on device; throws [StudyModelVerificationException] on any
  /// size or SHA-256 mismatch.
  Future<void> initialize() async {
    if (_initialized) return;
    _verifiedPaths = await _locator.resolveVerified(
      StudyModelCatalog.trellisPrereqDag,
      explicitDir: explicitModelDir,
    );
    final paths = _verifiedPaths;
    if (paths != null && paths.tokenizerPath != null) {
      _tokenizer = await StudyHfTokenizer.fromFile(paths.tokenizerPath!);
      _session = await _sessionFactory(paths.modelPath);
    }
    _initialized = true;
  }

  /// Reconstructs an acyclic Hasse prerequisite DAG over [nodes]. Uses the
  /// ONNX cross-encoder when verified weights and ORT are present, falling
  /// back deterministically to [scorePrereqPairsHeuristic] otherwise.
  Future<PrereqDagResult> inferDag(
    List<KnowledgeNode> nodes, {
    double tauEdge = 0.50,
    double tauMargin = 0.15,
    int maxInDegree = 3,
  }) async {
    if (!_initialized) {
      await initialize();
    }

    final session = _session;
    final tokenizer = _tokenizer;
    if (session == null || tokenizer == null) {
      final heuristicProbs = scorePrereqPairsHeuristic(nodes);
      return reconstructPrereqDag(
        nodeCount: nodes.length,
        pairProbs: heuristicProbs,
        tauEdge: tauEdge,
        tauMargin: tauMargin,
        maxInDegree: maxInDegree,
        usedNeuralModel: false,
      );
    }

    String describe(KnowledgeNode n) =>
        '${n.title}. ${n.summary.isNotEmpty ? n.summary : n.intake}'.trim();

    final texts = [for (final n in nodes) describe(n)];
    final pairProbs = <(int, int), PrereqPairProbs>{};

    for (var i = 0; i < nodes.length; i++) {
      for (var j = 0; j < nodes.length; j++) {
        if (i == j) continue;
        final packed = packPrereqPair(
          tokenizer: tokenizer,
          conceptA: texts[i],
          conceptB: texts[j],
        );
        final seqLen = packed.inputIds.length;
        final out = await session.run({
          'input_ids': StudyTensor.int64(packed.inputIds, [1, seqLen]),
          'attention_mask': StudyTensor.int64(packed.attentionMask, [1, seqLen]),
          'mask_a': StudyTensor.float32(packed.maskA, [1, seqLen]),
          'mask_b': StudyTensor.float32(packed.maskB, [1, seqLen]),
        });
        final p = out['probs']!.asDoubleList();
        pairProbs[(i, j)] = PrereqPairProbs(
          none: p[0],
          aBeforeB: p[1],
          bBeforeA: p[2],
        );
      }
    }

    return reconstructPrereqDag(
      nodeCount: nodes.length,
      pairProbs: pairProbs,
      tauEdge: tauEdge,
      tauMargin: tauMargin,
      maxInDegree: maxInDegree,
      usedNeuralModel: true,
    );
  }

  Future<void> dispose() async {
    final s = _session;
    _session = null;
    _tokenizer = null;
    _initialized = false;
    if (s != null) {
      await s.close();
    }
  }
}
