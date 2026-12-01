// Physics-informed NeuroFSRS-v6+ scheduling contract and pure-Dart fallback.
//
// Matches the ONNX opset 17 tensor contract of `neuro_fsrs_v6_int8.onnx`
// (140,601 bytes, MIT):
//   Inputs:
//     input_x: float32[B, 18]
//     prev_h:  float32[B, 96]
//     prev_s:  float32[B, 1]
//     prev_d:  float32[B, 1]
//     user_u:  float32[B, 16]
//   Outputs:
//     next_s:     float32[B, 1]
//     next_d:     float32[B, 1]
//     next_alpha: float32[B, 1] (bounded in [0.05, 0.80])
//     next_h:     float32[B, 96]
//
// Enforces all four structural monotonicity laws in pure Dart:
//   1. Time decay: dR/dt < 0, R(0, S) = 1.0, R(S, S) = 0.9
//   2. Grade ordering: S'(Again) <= S'(Hard) <= S'(Good) <= S'(Easy)
//   3. Lapse contraction: S'(Again) <= S_prev
//   4. Trellis interval floor: I_next >= I_prev + 1 on Hard/Good/Easy

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:study_core/src/fsrs_scheduler.dart' show kFsrsMaxIntervalDays;
import 'package:study_core/src/models.dart';

/// Canonical FSRS-6 default population weights w_0..w_20.
const List<double> kFsrs6DefaultWeights = [
  0.212, // w0: S0(Again)
  1.2931, // w1: S0(Hard)
  2.3065, // w2: S0(Good)
  8.2956, // w3: S0(Easy)
  6.4133, // w4: D0 base
  0.8334, // w5: D0 grade slope
  3.0194, // w6: D update slope
  0.001, // w7: D mean reversion
  1.8722, // w8: recall growth log-scale
  0.1666, // w9: recall stability decay exponent
  0.796, // w10: recall retrievability boost
  1.4835, // w11: lapse base factor
  0.0614, // w12: lapse difficulty exponent
  0.2629, // w13: lapse stability exponent
  1.6483, // w14: lapse retrievability boost
  0.6014, // w15: hard penalty multiplier in (0, 1]
  1.8729, // w16: easy bonus multiplier >= 1.0
  0.5425, // w17: same-day short-term scale
  0.0912, // w18: same-day grade offset
  0.0658, // w19: same-day stability exponent
  0.1542, // w20: power-law decay exponent alpha in [0.05, 0.80]
];

const int kNeuroFsrsFeatureDim = 18;
const int kNeuroFsrsHiddenSize = 96;
const int kNeuroFsrsUserEmbedDim = 16;
const double kNeuroFsrsMinAlpha = 0.05;
const double kNeuroFsrsMaxAlpha = 0.80;
const double kNeuroFsrsMinStability = 0.05;

/// Scalar encoding of [ItemType] matching `ITEM_TYPE_SCALAR` in training.
double neuroFsrsItemTypeScalar(ItemType type) => switch (type) {
      ItemType.cloze => 0.15,
      ItemType.qa => 0.35,
      ItemType.discrimination => 0.50,
      ItemType.procedure => 0.70,
    };

/// FSRS-6 power-law factor chosen so `fsrs6Retrievability(s, s, alpha) == 0.9`.
double fsrs6Factor(double alpha) {
  final a = alpha.clamp(kNeuroFsrsMinAlpha, kNeuroFsrsMaxAlpha);
  return math.pow(0.9, -1.0 / a).toDouble() - 1.0;
}

/// FSRS-6 generalized power-law retrievability `R(t, S, alpha)`.
double fsrs6Retrievability(double elapsedDays, double stability, double alpha) {
  if (stability <= 0) return 0.0;
  final t = elapsedDays < 0 ? 0.0 : elapsedDays;
  final s = stability < 1e-4 ? 1e-4 : stability;
  final a = alpha.clamp(kNeuroFsrsMinAlpha, kNeuroFsrsMaxAlpha);
  final factor = fsrs6Factor(a);
  return math.pow(1.0 + factor * (t / s), -a).toDouble();
}

/// Exact analytical inverse of [fsrs6Retrievability] for [desiredRetention].
double fsrs6AnalyticInterval(
  double stability,
  double alpha, {
  double desiredRetention = 0.9,
}) {
  final s = stability < 1e-4 ? 1e-4 : stability;
  final a = alpha.clamp(kNeuroFsrsMinAlpha, kNeuroFsrsMaxAlpha);
  final r = desiredRetention.clamp(0.01, 0.999);
  final factor = fsrs6Factor(a);
  return (s / factor) * (math.pow(r, -1.0 / a).toDouble() - 1.0);
}

/// Next whole-day interval with Trellis's Law 4 monotonic floor
/// (`I_next >= I_prev + 1` on Hard/Good/Easy so mastered nodes stay mastered).
int neuroFsrsNextIntervalDays({
  required double nextStability,
  required double nextAlpha,
  required Grade grade,
  required int prevIntervalDays,
  double desiredRetention = 0.9,
  int maxDays = kFsrsMaxIntervalDays,
}) {
  final raw = fsrs6AnalyticInterval(
    nextStability,
    nextAlpha,
    desiredRetention: desiredRetention,
  );
  final rounded = raw.isNaN || raw.isInfinite || raw > maxDays
      ? maxDays
      : raw.round();
  if (grade == Grade.again) {
    return rounded.clamp(1, maxDays);
  }
  final floor = (prevIntervalDays + 1).clamp(1, maxDays);
  return math.max(rounded, floor).clamp(1, maxDays);
}

int _gradeNumber(Grade g) => switch (g) {
      Grade.again => 1,
      Grade.hard => 2,
      Grade.good => 3,
      Grade.easy => 4,
    };

/// Recurrent per-card NeuroFSRS-v6+ state.
class NeuroFsrsCardState {
  NeuroFsrsCardState({
    required this.itemId,
    required this.stability,
    required this.difficulty,
    required this.alpha,
    required this.dueEpochDay,
    required this.lastIntervalDays,
    required this.reps,
    required this.lapses,
    this.lastReviewEpochDay,
    List<double>? hiddenState,
  }) : hiddenState = List<double>.unmodifiable(
          hiddenState ?? List<double>.filled(kNeuroFsrsHiddenSize, 0.0),
        ) {
    if (this.hiddenState.length != kNeuroFsrsHiddenSize) {
      throw ArgumentError(
        'hiddenState must have length $kNeuroFsrsHiddenSize',
      );
    }
  }

  final String itemId;
  final double stability;
  final double difficulty;
  final double alpha;
  final int dueEpochDay;
  final int lastIntervalDays;
  final int reps;
  final int lapses;
  final int? lastReviewEpochDay;
  final List<double> hiddenState;

  factory NeuroFsrsCardState.initial(String itemId, int todayEpochDay) =>
      NeuroFsrsCardState(
        itemId: itemId,
        stability: 0.0,
        difficulty: 5.0,
        alpha: kFsrs6DefaultWeights[20],
        dueEpochDay: todayEpochDay,
        lastIntervalDays: 0,
        reps: 0,
        lapses: 0,
      );

  bool isDue(int todayEpochDay) => dueEpochDay <= todayEpochDay;

  NeuroFsrsCardState copyWith({
    double? stability,
    double? difficulty,
    double? alpha,
    int? dueEpochDay,
    int? lastIntervalDays,
    int? reps,
    int? lapses,
    int? lastReviewEpochDay,
    List<double>? hiddenState,
  }) =>
      NeuroFsrsCardState(
        itemId: itemId,
        stability: stability ?? this.stability,
        difficulty: difficulty ?? this.difficulty,
        alpha: alpha ?? this.alpha,
        dueEpochDay: dueEpochDay ?? this.dueEpochDay,
        lastIntervalDays: lastIntervalDays ?? this.lastIntervalDays,
        reps: reps ?? this.reps,
        lapses: lapses ?? this.lapses,
        lastReviewEpochDay: lastReviewEpochDay ?? this.lastReviewEpochDay,
        hiddenState: hiddenState ?? this.hiddenState,
      );

  Map<String, dynamic> toJson() => {
        'stability': stability,
        'difficulty': difficulty,
        'alpha': alpha,
        'dueEpochDay': dueEpochDay,
        'lastIntervalDays': lastIntervalDays,
        'reps': reps,
        'lapses': lapses,
        if (lastReviewEpochDay != null)
          'lastReviewEpochDay': lastReviewEpochDay,
        'hiddenState': hiddenState,
      };

  factory NeuroFsrsCardState.fromJson(
    String itemId,
    Map<String, dynamic> json,
  ) {
    final rawH = json['hiddenState'] as List<dynamic>?;
    final h = rawH == null
        ? List<double>.filled(kNeuroFsrsHiddenSize, 0.0)
        : rawH.map((e) => (e as num).toDouble()).toList(growable: false);
    return NeuroFsrsCardState(
      itemId: itemId,
      stability: (json['stability'] as num).toDouble(),
      difficulty: (json['difficulty'] as num).toDouble(),
      alpha: (json['alpha'] as num?)?.toDouble() ?? kFsrs6DefaultWeights[20],
      dueEpochDay: json['dueEpochDay'] as int,
      lastIntervalDays: (json['lastIntervalDays'] as int?) ?? 0,
      reps: json['reps'] as int,
      lapses: json['lapses'] as int,
      lastReviewEpochDay: json['lastReviewEpochDay'] as int?,
      hiddenState: h,
    );
  }
}

/// Packed tensor inputs for one NeuroFSRS-v6+ ONNX step call.
class NeuroFsrsTensorInputs {
  const NeuroFsrsTensorInputs({
    required this.inputX,
    required this.prevH,
    required this.prevS,
    required this.prevD,
    required this.userU,
    required this.elapsedDays,
    required this.predictedRetrievability,
  });

  /// Shape `[1, 18]` float32.
  final Float32List inputX;

  /// Shape `[1, 96]` float32.
  final Float32List prevH;

  /// Shape `[1, 1]` float32.
  final Float32List prevS;

  /// Shape `[1, 1]` float32.
  final Float32List prevD;

  /// Shape `[1, 16]` float32.
  final Float32List userU;

  final double elapsedDays;
  final double predictedRetrievability;
}

/// Builds the exact 18-dim `input_x` and recurrent tensor feeds matching
/// `NeuroFsrsTrainerModel.unroll_batch` in training.
NeuroFsrsTensorInputs buildNeuroFsrsTensorInputs({
  required NeuroFsrsCardState state,
  required Grade grade,
  required int todayEpochDay,
  double? elapsedHoursOverride,
  int rung = 2,
  ItemType itemType = ItemType.qa,
  double prereqAvgRetrievability = 0.0,
  double durationSeconds = 0.0,
  List<double>? userEmbedding,
}) {
  final isFirst = state.reps == 0;
  final double dtDays;
  final double dtHours;
  if (isFirst) {
    dtDays = 0.0;
    dtHours = 0.0;
  } else if (elapsedHoursOverride != null) {
    dtHours = elapsedHoursOverride < 0 ? 0.0 : elapsedHoursOverride;
    dtDays = dtHours / 24.0;
  } else {
    final lastDay = state.lastReviewEpochDay ?? todayEpochDay;
    final rawDays = (todayEpochDay - lastDay).toDouble();
    dtDays = rawDays < 0 ? 0.0 : rawDays;
    dtHours = dtDays * 24.0;
  }

  final double rPred = isFirst
      ? 1.0
      : fsrs6Retrievability(dtDays, state.stability, state.alpha);
  final double prevSVal = isFirst ? 0.0 : math.max(0.0, state.stability);
  final double prevDVal = isFirst ? 5.0 : state.difficulty.clamp(1.0, 10.0);
  final double isSameDay = dtDays <= 1e-4 ? 1.0 : 0.0;
  final double schedRatio = dtDays / math.max(prevSVal, 1.0);
  final double repsF = state.reps.toDouble();
  final double lapsesF = state.lapses.toDouble();
  final double lapseRate = lapsesF / (repsF + 1.0);
  final double rungNorm = (rung.clamp(1, 4)) / 4.0;
  final double itemScalar = neuroFsrsItemTypeScalar(itemType);
  final double prereqR = prereqAvgRetrievability.clamp(0.0, 1.0);
  final double durS = durationSeconds < 0 ? 0.0 : durationSeconds;

  final gIdx = _gradeNumber(grade) - 1;
  final x = Float32List(kNeuroFsrsFeatureDim);
  x[0] = math.log(1.0 + dtDays);
  x[1] = math.log(1.0 + dtHours);
  x[2] = isSameDay;
  x[3] = math.log(1.0 + schedRatio);
  x[4] = gIdx == 0 ? 1.0 : 0.0;
  x[5] = gIdx == 1 ? 1.0 : 0.0;
  x[6] = gIdx == 2 ? 1.0 : 0.0;
  x[7] = gIdx == 3 ? 1.0 : 0.0;
  x[8] = math.log(1.0 + prevSVal);
  x[9] = prevDVal / 10.0;
  x[10] = rPred;
  x[11] = math.log(1.0 + repsF);
  x[12] = math.log(1.0 + lapsesF);
  x[13] = lapseRate;
  x[14] = rungNorm;
  x[15] = itemScalar;
  x[16] = prereqR;
  x[17] = math.log(1.0 + durS);

  final h = Float32List(kNeuroFsrsHiddenSize);
  for (var i = 0; i < kNeuroFsrsHiddenSize; i++) {
    h[i] = state.hiddenState[i];
  }

  final u = Float32List(kNeuroFsrsUserEmbedDim);
  if (userEmbedding != null) {
    if (userEmbedding.length != kNeuroFsrsUserEmbedDim) {
      throw ArgumentError(
        'userEmbedding must have length $kNeuroFsrsUserEmbedDim',
      );
    }
    for (var i = 0; i < kNeuroFsrsUserEmbedDim; i++) {
      u[i] = userEmbedding[i];
    }
  }

  return NeuroFsrsTensorInputs(
    inputX: x,
    prevH: h,
    prevS: Float32List.fromList([prevSVal]),
    prevD: Float32List.fromList([prevDVal]),
    userU: u,
    elapsedDays: dtDays,
    predictedRetrievability: rPred,
  );
}

/// Output of one NeuroFSRS-v6+ step (ONNX or analytical fallback).
class NeuroFsrsStepResult {
  const NeuroFsrsStepResult({
    required this.nextState,
    required this.intervalDays,
    required this.predictedRetrievability,
    required this.usedNeuralModel,
  });

  final NeuroFsrsCardState nextState;
  final int intervalDays;
  final double predictedRetrievability;
  final bool usedNeuralModel;
}

/// Builds a [NeuroFsrsStepResult] from raw ONNX step outputs while applying
/// the strict Law 1-4 bounds and Trellis interval floor.
NeuroFsrsStepResult finalizeNeuroFsrsStep({
  required NeuroFsrsCardState state,
  required Grade grade,
  required int todayEpochDay,
  required double rawNextStability,
  required double rawNextDifficulty,
  required double rawNextAlpha,
  required List<double> rawNextHidden,
  required double predictedRetrievability,
  required bool usedNeuralModel,
  double desiredRetention = 0.9,
}) {
  final boundedAlpha =
      rawNextAlpha.clamp(kNeuroFsrsMinAlpha, kNeuroFsrsMaxAlpha);
  final boundedDiff = rawNextDifficulty.clamp(1.0, 10.0);
  double boundedStab = rawNextStability.clamp(
    kNeuroFsrsMinStability,
    kFsrsMaxIntervalDays.toDouble(),
  );
  if (state.reps > 0 && grade == Grade.again && state.stability > 0) {
    boundedStab = math.min(boundedStab, state.stability);
  }

  final interval = neuroFsrsNextIntervalDays(
    nextStability: boundedStab,
    nextAlpha: boundedAlpha,
    grade: grade,
    prevIntervalDays: state.lastIntervalDays,
    desiredRetention: desiredRetention,
  );

  final nextState = state.copyWith(
    stability: boundedStab,
    difficulty: boundedDiff,
    alpha: boundedAlpha,
    dueEpochDay: todayEpochDay + interval,
    lastIntervalDays: interval,
    reps: state.reps + 1,
    lapses: grade == Grade.again ? state.lapses + 1 : state.lapses,
    lastReviewEpochDay: todayEpochDay,
    hiddenState: rawNextHidden,
  );

  return NeuroFsrsStepResult(
    nextState: nextState,
    intervalDays: interval,
    predictedRetrievability: predictedRetrievability,
    usedNeuralModel: usedNeuralModel,
  );
}

/// Pure-Dart analytical FSRS-6 fallback (zero neural residual `z = 0`).
/// Guarantees Laws 1-4 unconditionally when native ONNX Runtime is absent
/// (for example in web builds or headless unit tests).
NeuroFsrsStepResult scheduleNeuroFsrsAnalyticalFallback({
  required NeuroFsrsCardState state,
  required Grade grade,
  required int todayEpochDay,
  double desiredRetention = 0.9,
  List<double> weights = kFsrs6DefaultWeights,
}) {
  final g = _gradeNumber(grade);
  final alpha = weights[20].clamp(kNeuroFsrsMinAlpha, kNeuroFsrsMaxAlpha);
  final isFirst = state.reps == 0;

  double nextS;
  double nextD;
  double rPred;

  if (isFirst) {
    rPred = 1.0;
    nextS = weights[g - 1].clamp(
      kNeuroFsrsMinStability,
      kFsrsMaxIntervalDays.toDouble(),
    );
    nextD = (weights[4] - math.exp(weights[5] * (g - 1)) + 1.0).clamp(1.0, 10.0);
  } else {
    final lastDay = state.lastReviewEpochDay ?? todayEpochDay;
    final dtDays = math.max(0.0, (todayEpochDay - lastDay).toDouble());
    final sPrev = math.max(state.stability, 1e-4);
    final dPrev = state.difficulty.clamp(1.0, 10.0);
    rPred = fsrs6Retrievability(dtDays, sPrev, state.alpha);

    final d0Good =
        (weights[4] - math.exp(weights[5] * 2.0) + 1.0).clamp(1.0, 10.0);
    final dDelta = -weights[6] * (g - 3.0);
    final dRaw = dPrev + dDelta * (10.0 - dPrev) / 9.0;
    nextD = (weights[7] * d0Good + (1.0 - weights[7]) * dRaw).clamp(1.0, 10.0);

    if (grade == Grade.again) {
      final sf = weights[11].abs() *
          math.pow(dPrev, -weights[12].abs()).toDouble() *
          (math.pow(sPrev + 1.0, weights[13].abs()).toDouble() - 1.0) *
          math.exp(weights[14].abs() * (1.0 - rPred));
      nextS = math.min(sPrev, math.max(kNeuroFsrsMinStability, sf));
    } else {
      final w15 = weights[15].clamp(0.05, 1.0);
      final w16 = math.max(1.0, weights[16]);
      final mult = switch (grade) {
        Grade.hard => w15,
        Grade.good => 1.0,
        Grade.easy => w16,
        Grade.again => 1.0,
      };
      final baseGrowth = math.exp(weights[8]) *
          (11.0 - dPrev) *
          math.pow(sPrev, -weights[9].abs()).toDouble() *
          math.max(0.0, math.exp(weights[10] * (1.0 - rPred)) - 1.0);
      nextS = sPrev * (1.0 + baseGrowth * mult);
    }
  }

  return finalizeNeuroFsrsStep(
    state: state,
    grade: grade,
    todayEpochDay: todayEpochDay,
    rawNextStability: nextS,
    rawNextDifficulty: nextD,
    rawNextAlpha: alpha,
    rawNextHidden: state.hiddenState,
    predictedRetrievability: rPred,
    usedNeuralModel: false,
    desiredRetention: desiredRetention,
  );
}
