/// Optional on-device `TrellisGrader-Tiny` v1 INT8 ONNX free-recall grader
/// (24.42 MB + 3.58 MB tokenizer, MIT) with deterministic keyword-coverage
/// fallback so the APK stays lean while local ONNX inference works whenever
/// the verified model directory is present on device.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ml_runtime/ml_runtime.dart';
import 'package:study_core/study_core.dart';

import 'src/study_ort_runner.dart'
    if (dart.library.js_interop) 'src/study_ort_runner_unsupported.dart';
import 'study_onnx_types.dart';

/// Packed triplet tensors for `trellis_grader_int8.onnx`.
class GraderTripletTensors {
  const GraderTripletTensors({
    required this.inputIds,
    required this.attentionMask,
    required this.rubricMask,
    required this.recallMask,
    required this.rubricStart,
    required this.rubricOffsets,
  });

  final Int64List inputIds;
  final Int64List attentionMask;
  final Float32List rubricMask;
  final Float32List recallMask;
  final int rubricStart;
  final List<(int, int)> rubricOffsets;
}

/// Packs `[CLS] prompt [SEP] rubric [SEP] recall [SEP]` with explicit
/// `rubric_mask` and `recall_mask`, matching `HfTripletTokenizer.pack_triplet`.
GraderTripletTensors packGraderTriplet({
  required StudyHfTokenizer tokenizer,
  required String prompt,
  required String rubric,
  required String recall,
  int maxLen = 256,
}) {
  final (pIdsAll, _) = tokenizer.encodeWithOffsets(prompt);
  final (rIdsAll, rOffsAll) = tokenizer.encodeWithOffsets(rubric);
  final (recIdsAll, _) = tokenizer.encodeWithOffsets(recall);

  final budget = maxLen - 4;
  final pCap = math.min(pIdsAll.length, budget ~/ 4);
  final rCap = math.min(rIdsAll.length, (budget - pCap) ~/ 2);
  final recCap = math.min(recIdsAll.length, budget - pCap - rCap);

  final pIds = pIdsAll.sublist(0, pCap);
  final rIds = rIdsAll.sublist(0, rCap);
  final rOffs = rOffsAll.sublist(0, rCap);
  final recIds = recIdsAll.sublist(0, recCap);

  final ids = <int>[
    tokenizer.clsId,
    ...pIds,
    tokenizer.sepId,
    ...rIds,
    tokenizer.sepId,
    ...recIds,
    tokenizer.sepId,
  ];
  final seqLen = ids.length;
  final rubricStart = 1 + pIds.length + 1;
  final rubricEnd = rubricStart + rIds.length;
  final recallStart = rubricEnd + 1;
  final recallEnd = recallStart + recIds.length;

  final att = Int64List(seqLen);
  final rMask = Float32List(seqLen);
  final recMask = Float32List(seqLen);
  for (var i = 0; i < seqLen; i++) {
    att[i] = 1;
    if (i >= rubricStart && i < rubricEnd) rMask[i] = 1.0;
    if (i >= recallStart && i < recallEnd) recMask[i] = 1.0;
  }

  return GraderTripletTensors(
    inputIds: Int64List.fromList(ids),
    attentionMask: att,
    rubricMask: rMask,
    recallMask: recMask,
    rubricStart: rubricStart,
    rubricOffsets: rOffs,
  );
}

/// Optional on-device free-recall grader engine (suggestion-only per ADR-0003).
class RecallGraderEngine {
  RecallGraderEngine({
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

  /// Verifies optional on-device `trellis_grader_int8.onnx` and
  /// `tokenizer.json` if present. Leaves the engine in fallback mode when
  /// files are absent, and throws [StudyModelVerificationException] on tamper.
  Future<void> initialize() async {
    if (_initialized) return;
    _verifiedPaths = await _locator.resolveVerified(
      StudyModelCatalog.trellisGraderTinyV1,
      explicitDir: explicitModelDir,
    );
    final paths = _verifiedPaths;
    if (paths != null && paths.tokenizerPath != null) {
      _tokenizer = await StudyHfTokenizer.fromFile(paths.tokenizerPath!);
      _session = await _sessionFactory(paths.modelPath);
    }
    _initialized = true;
  }

  /// Evaluates a learner's free-recall response and returns a suggestion-only
  /// [RecallGraderOutput]. Uses ONNX when verified weights and native ORT are
  /// available, falling back deterministically to keyword coverage otherwise.
  Future<RecallGraderOutput> gradeRecall({
    required String prompt,
    required String rubric,
    required String recall,
    List<String> acceptableAnchors = const [],
    bool expandedHints = false,
  }) async {
    if (!_initialized) {
      await initialize();
    }

    final session = _session;
    final tokenizer = _tokenizer;
    if (session == null || tokenizer == null) {
      return fallbackHeuristicRecallGrade(
        acceptableAnchors: acceptableAnchors,
        rubric: rubric,
        recall: recall,
      );
    }

    final packed = packGraderTriplet(
      tokenizer: tokenizer,
      prompt: prompt,
      rubric: rubric,
      recall: recall,
    );
    final seqLen = packed.inputIds.length;
    final out = await session.run({
      'input_ids': StudyTensor.int64(packed.inputIds, [1, seqLen]),
      'attention_mask': StudyTensor.int64(packed.attentionMask, [1, seqLen]),
      'rubric_mask': StudyTensor.float32(packed.rubricMask, [1, seqLen]),
      'recall_mask': StudyTensor.float32(packed.recallMask, [1, seqLen]),
    });

    final gradeProbs = out['grade_probs']!.asDoubleList().sublist(0, 3);
    final contraProb = out['contra_prob']!.asDoubleList().first;
    final coverage = out['coverage']!.asDoubleList().first;
    final spanFlat = out['span_probs']?.asDoubleList() ?? const <double>[];

    final spans = <RecallRubricSpan>[];
    for (var i = 0; i < packed.rubricOffsets.length; i++) {
      final tokIdx = packed.rubricStart + i;
      final base = tokIdx * 3;
      if (base + 2 >= spanFlat.length) break;
      final p0 = spanFlat[base];
      final p1 = spanFlat[base + 1];
      final p2 = spanFlat[base + 2];
      var bestIdx = 0;
      var bestVal = p0;
      if (p1 > bestVal) {
        bestIdx = 1;
        bestVal = p1;
      }
      if (p2 > bestVal) {
        bestIdx = 2;
        bestVal = p2;
      }
      final (start, end) = packed.rubricOffsets[i];
      if (start < 0 || end <= start || end > rubric.length) continue;
      spans.add(RecallRubricSpan(
        text: rubric.substring(start, end),
        start: start,
        end: end,
        tag: RecallSpanTag.values[bestIdx],
        confidence: bestVal.clamp(0.0, 1.0),
      ));
    }

    return mapGraderProbsToSuggestion(
      gradeProbs: gradeProbs,
      contraProb: contraProb,
      coverage: coverage,
      spans: spans,
      expandedHints: expandedHints,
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
