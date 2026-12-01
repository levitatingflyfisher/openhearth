import 'tuning.dart';
import 'views.dart';

/// Rolling estimate of the child's motor (keypress) time, learned from her
/// own fastest reliable production answers, with no calibration mini-game
/// (law 3). The fast threshold is recall budget + this baseline.
class MotorBaseline {
  MotorBaseline(this._tuning);

  final EngineTuning _tuning;

  /// Last N correct production latencies at symbolic rungs (labeled/bare).
  final List<int> samples = [];

  static const _capacity = 30;

  void addSample(int latencyMs) {
    samples.add(latencyMs);
    if (samples.length > _capacity) {
      samples.removeAt(0);
    }
  }

  /// Median of the 5 fastest samples: "fastest reliable" so a single fluke
  /// tap cannot set the baseline and slow deliberation cannot inflate it.
  int baselineMs() {
    if (samples.length < _tuning.motorMinSamples) {
      return _tuning.defaultMotorMs;
    }
    final sorted = [...samples]..sort();
    final fastest = sorted.take(5).toList();
    final median = fastest[fastest.length ~/ 2];
    return median.clamp(_tuning.motorClampMinMs, _tuning.motorClampMaxMs);
  }

  int fastThresholdMs() => (baselineMs() + _tuning.recallBudgetMs).clamp(
    _tuning.fastThresholdMinMs,
    _tuning.fastThresholdMaxMs,
  );

  /// Classifies [latencyMs] against this learner's personalized fast threshold:
  /// - [SpeedTier.fast]: at or below [fastThresholdMs]
  /// - [SpeedTier.medium]: deliberate recall up to 1.6x [fastThresholdMs]
  /// - [SpeedTier.slow]: extended deliberation
  SpeedTier classifyLatency(
    int? latencyMs, {
    SpeedTier untimedFallback = SpeedTier.slow,
  }) {
    if (latencyMs == null) {
      return untimedFallback;
    }
    final fastCut = fastThresholdMs();
    if (latencyMs <= fastCut) {
      return SpeedTier.fast;
    }
    final mediumCut = (fastCut * 1.6).round();
    if (latencyMs <= mediumCut) {
      return SpeedTier.medium;
    }
    return SpeedTier.slow;
  }

  Map<String, Object?> toMap() => {'samples': List<int>.of(samples)};

  void restore(Map<String, Object?> map) {
    samples
      ..clear()
      ..addAll(
        ((map['samples'] as List<Object?>?) ?? const []).map(
          (e) => (e as num).toInt(),
        ),
      );
  }
}
