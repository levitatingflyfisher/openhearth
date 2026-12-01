/// On-device `NeuroFSRS-v6+` INT8 ONNX scheduler engine with fail-closed
/// SHA-256 verification and deterministic analytical FSRS-6 fallback.
library;

import 'package:ml_runtime/ml_runtime.dart';
import 'package:study_core/study_core.dart';

import 'src/study_ort_runner.dart'
    if (dart.library.js_interop) 'src/study_ort_runner_unsupported.dart';
import 'study_onnx_types.dart';

/// Runs `assets/models/neuro_fsrs_v6_int8.onnx` (137.3 KB, MIT) via ONNX
/// Runtime when available on device, falling back to pure-Dart analytical
/// FSRS-6 in headless test environments or on the web.
class NeuroFsrsEngine {
  NeuroFsrsEngine({
    StudyModelLocator? locator,
    StudyOnnxSessionFactory? sessionFactory,
  })  : _locator = locator ?? StudyModelLocator(),
        _sessionFactory = sessionFactory ?? openDefaultStudyOnnxSession;

  final StudyModelLocator _locator;
  final StudyOnnxSessionFactory _sessionFactory;

  StudyOnnxSession? _session;
  VerifiedStudyModelPaths? _verifiedPaths;
  bool _initialized = false;

  /// Verified paths & SHA-256 once [initialize] completes.
  VerifiedStudyModelPaths? get verifiedPaths => _verifiedPaths;

  /// True when a live ONNX Runtime session is backing [schedule].
  bool get hasLiveOnnxSession => _session != null;

  /// Verifies the bundled `neuro_fsrs_v6_int8.onnx` asset against its pinned
  /// SHA-256 (`9a134642...`, `140,601` bytes) and opens an ORT session if the
  /// native plugin is available. Throws [StudyModelVerificationException] if
  /// the bundled bytes are corrupted.
  Future<void> initialize() async {
    if (_initialized) return;
    _verifiedPaths =
        await _locator.resolveVerified(StudyModelCatalog.neuroFsrsV6);
    if (_verifiedPaths != null) {
      _session = await _sessionFactory(_verifiedPaths!.modelPath);
    }
    _initialized = true;
  }

  /// Advances [state] by one graded review, using the live INT8 ONNX session
  /// when available and falling back deterministically to analytical FSRS-6
  /// otherwise. Enforces Laws 1-4 unconditionally.
  Future<NeuroFsrsStepResult> schedule({
    required NeuroFsrsCardState state,
    required Grade grade,
    required int todayEpochDay,
    double desiredRetention = 0.9,
    double? elapsedHoursOverride,
    int rung = 2,
    ItemType itemType = ItemType.qa,
    double prereqAvgRetrievability = 0.0,
    double durationSeconds = 0.0,
    List<double>? userEmbedding,
  }) async {
    if (!_initialized) {
      await initialize();
    }

    final session = _session;
    if (session == null) {
      return scheduleNeuroFsrsAnalyticalFallback(
        state: state,
        grade: grade,
        todayEpochDay: todayEpochDay,
        desiredRetention: desiredRetention,
      );
    }

    final inputs = buildNeuroFsrsTensorInputs(
      state: state,
      grade: grade,
      todayEpochDay: todayEpochDay,
      elapsedHoursOverride: elapsedHoursOverride,
      rung: rung,
      itemType: itemType,
      prereqAvgRetrievability: prereqAvgRetrievability,
      durationSeconds: durationSeconds,
      userEmbedding: userEmbedding,
    );

    final out = await session.run({
      'input_x': StudyTensor.float32(inputs.inputX, [1, kNeuroFsrsFeatureDim]),
      'prev_h': StudyTensor.float32(inputs.prevH, [1, kNeuroFsrsHiddenSize]),
      'prev_s': StudyTensor.float32(inputs.prevS, [1, 1]),
      'prev_d': StudyTensor.float32(inputs.prevD, [1, 1]),
      'user_u': StudyTensor.float32(inputs.userU, [1, kNeuroFsrsUserEmbedDim]),
    });

    final nextS = out['next_s']!.asDoubleList().first;
    final nextD = out['next_d']!.asDoubleList().first;
    final nextAlpha = out['next_alpha']!.asDoubleList().first;
    final nextH = out['next_h']!.asDoubleList();

    return finalizeNeuroFsrsStep(
      state: state,
      grade: grade,
      todayEpochDay: todayEpochDay,
      rawNextStability: nextS,
      rawNextDifficulty: nextD,
      rawNextAlpha: nextAlpha,
      rawNextHidden: nextH,
      predictedRetrievability: inputs.predictedRetrievability,
      usedNeuralModel: true,
      desiredRetention: desiredRetention,
    );
  }

  Future<void> dispose() async {
    final s = _session;
    _session = null;
    _initialized = false;
    if (s != null) {
      await s.close();
    }
  }
}
