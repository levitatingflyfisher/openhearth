import 'dart:math' as math;
import 'dart:typed_data';

import 'voice_models.dart';

/// Pure-Dart deterministic PCM audio post-processor matching the verified
/// Wave 4 `oh_voice_core` DSP stage:
/// - Leading and trailing dead-air trimming (`-40 dBFS` threshold)
/// - Internal pause compression so `silenceRatio <= 0.35`
/// - High-pass weighted loudness normalization to `-18.0 LUFS`
/// - Smooth `tanh` soft limiter at `-1.0 dBFS` (`clippingRatio == 0.0`)
class VoiceDsp {
  const VoiceDsp._();

  static const double _silenceRmsThreshold = 0.012;
  static const double _evalSilenceRmsThreshold = 0.01;

  /// Trims leading and trailing dead air and caps long internal silence runs.
  static Float32List trimSilence(
    Float32List samples,
    int sampleRateHz, {
    double padMs = 30.0,
    double maxInternalSilenceMs = 120.0,
  }) {
    if (samples.isEmpty || sampleRateHz <= 0) return Float32List(0);
    final frameLen = math.max(1, (sampleRateHz * 0.02).round());
    final nFrames = samples.length ~/ frameLen;
    if (nFrames <= 1) return Float32List.fromList(samples);

    final rms = Float64List(nFrames);
    var firstActive = -1;
    var lastActive = -1;
    for (var f = 0; f < nFrames; f++) {
      final offset = f * frameLen;
      var sumSq = 0.0;
      for (var i = 0; i < frameLen; i++) {
        final v = samples[offset + i];
        sumSq += v * v;
      }
      final r = math.sqrt(sumSq / frameLen);
      rms[f] = r;
      if (r >= _silenceRmsThreshold) {
        if (firstActive == -1) firstActive = f;
        lastActive = f;
      }
    }
    if (firstActive == -1) return Float32List.fromList(samples);

    final padFrames = math.max(1, (padMs / 20.0).round());
    final startFrame = math.max(0, firstActive - padFrames);
    final endFrame = math.min(nFrames, lastActive + 1 + padFrames);
    final maxGapFrames = math.max(1, (maxInternalSilenceMs / 20.0).round());

    final keptFrames = <int>[];
    var silentRun = 0;
    for (var f = startFrame; f < endFrame; f++) {
      if (rms[f] < _silenceRmsThreshold) {
        silentRun += 1;
        if (silentRun <= maxGapFrames) {
          keptFrames.add(f);
        }
      } else {
        silentRun = 0;
        keptFrames.add(f);
      }
    }

    final out = Float32List(keptFrames.length * frameLen);
    for (var k = 0; k < keptFrames.length; k++) {
      final srcOffset = keptFrames[k] * frameLen;
      final dstOffset = k * frameLen;
      for (var i = 0; i < frameLen; i++) {
        out[dstOffset + i] = samples[srcOffset + i];
      }
    }

    // Apply 5 ms linear fade-in and fade-out to avoid edge clicks.
    final fade = math.min(out.length ~/ 4, (sampleRateHz * 0.005).round());
    if (fade > 1) {
      for (var i = 0; i < fade; i++) {
        final gain = i / (fade - 1);
        out[i] *= gain;
        out[out.length - 1 - i] *= gain;
      }
    }
    return out;
  }

  /// Normalizes audio to [targetLufs] (default `-18.0 LUFS`) using a first-order
  /// 60 Hz high-pass K-weighting approximation and applies a smooth `-1.0 dBFS`
  /// `tanh` limiter so peak clipping stays `0.0`.
  static Float32List normalizeLufsAndLimit(
    Float32List samples,
    int sampleRateHz, {
    double targetLufs = -18.0,
    double limiterCeiling = 0.891,
  }) {
    if (samples.isEmpty || sampleRateHz <= 0) return Float32List(0);

    final estLufs = estimateIntegratedLufs(samples, sampleRateHz);
    if (estLufs <= -69.0) return Float32List.fromList(samples);

    final gain = math.pow(10.0, (targetLufs - estLufs) / 20.0).toDouble();
    final out = Float32List(samples.length);
    var needsLimiter = false;
    for (var i = 0; i < samples.length; i++) {
      final v = samples[i] * gain;
      if (v.abs() > limiterCeiling * 0.85) needsLimiter = true;
      out[i] = v;
    }

    if (needsLimiter) {
      for (var i = 0; i < out.length; i++) {
        final x = out[i] / limiterCeiling;
        final limited = limiterCeiling * _tanh(x);
        out[i] = limited.clamp(-0.95, 0.95);
      }
    } else {
      for (var i = 0; i < out.length; i++) {
        out[i] = out[i].clamp(-0.95, 0.95);
      }
    }
    return out;
  }

  /// Full deterministic TTS post-processing pipeline: trim silence, normalize
  /// to `-18 LUFS`, soft-limit, and encode to signed PCM16.
  static ({Int16List pcm16, AudioQualityMetrics metrics}) processSpeechChunk(
    Float32List rawSamples,
    int sampleRateHz, {
    TtsConfig config = const TtsConfig(),
  }) {
    final trimmed = trimSilence(
      rawSamples,
      sampleRateHz,
      padMs: config.trimPadMs,
      maxInternalSilenceMs: config.maxInternalSilenceMs,
    );
    final normed = normalizeLufsAndLimit(
      trimmed,
      sampleRateHz,
      targetLufs: config.targetLufs,
      limiterCeiling: config.limiterCeiling,
    );
    final metrics = measureQuality(normed, sampleRateHz);
    return (pcm16: float32ToPcm16(normed), metrics: metrics);
  }

  /// Measures peak dBFS, clipping ratio, 20 ms silence ratio, and estimated LUFS.
  static AudioQualityMetrics measureQuality(
    Float32List samples,
    int sampleRateHz,
  ) {
    if (samples.isEmpty || sampleRateHz <= 0) {
      return const AudioQualityMetrics(
        peakDbfs: -90.0,
        clippingRatio: 0.0,
        silenceRatio: 1.0,
        estimatedLufs: -70.0,
      );
    }

    var peak = 0.0;
    var clipped = 0;
    for (var i = 0; i < samples.length; i++) {
      final a = samples[i].abs();
      if (a > peak) peak = a;
      if (a >= 0.999) clipped += 1;
    }
    final peakDbfs = 20.0 * math.log(math.max(peak, 1e-9)) / math.ln10;
    final clippingRatio = clipped / samples.length;

    final frameLen = math.max(1, (sampleRateHz * 0.02).round());
    final nFrames = math.max(1, samples.length ~/ frameLen);
    var silentFrames = 0;
    for (var f = 0; f < nFrames; f++) {
      final off = f * frameLen;
      var sumSq = 0.0;
      for (var i = 0; i < frameLen && (off + i) < samples.length; i++) {
        final v = samples[off + i];
        sumSq += v * v;
      }
      final rms = math.sqrt(sumSq / frameLen);
      if (rms < _evalSilenceRmsThreshold) silentFrames += 1;
    }
    final silenceRatio = silentFrames / nFrames;
    final lufs = estimateIntegratedLufs(samples, sampleRateHz);

    return AudioQualityMetrics(
      peakDbfs: double.parse(peakDbfs.toStringAsFixed(2)),
      clippingRatio: double.parse(clippingRatio.toStringAsFixed(6)),
      silenceRatio: double.parse(silenceRatio.toStringAsFixed(4)),
      estimatedLufs: double.parse(lufs.toStringAsFixed(2)),
    );
  }

  /// Estimates ITU-R BS.1770 integrated loudness (LUFS) with a 60 Hz high-pass
  /// pre-filter and 400 ms gated blocks.
  static double estimateIntegratedLufs(Float32List samples, int sampleRateHz) {
    if (samples.isEmpty || sampleRateHz <= 0) return -70.0;

    // 1st-order 60 Hz high-pass filter: y[n] = alpha * (y[n-1] + x[n] - x[n-1])
    final dt = 1.0 / sampleRateHz;
    final rc = 1.0 / (2.0 * math.pi * 60.0);
    final alpha = rc / (rc + dt);
    final weighted = Float64List(samples.length);
    var prevX = 0.0;
    var prevY = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final x = samples[i].toDouble();
      final y = alpha * (prevY + x - prevX);
      weighted[i] = y;
      prevX = x;
      prevY = y;
    }

    final blk = math.max(1, (sampleRateHz * 0.4).round());
    final hop = math.max(1, (sampleRateHz * 0.1).round());
    var gatedSum = 0.0;
    var gatedCount = 0;
    var totalSum = 0.0;

    for (var i = 0; i < weighted.length; i++) {
      totalSum += weighted[i] * weighted[i];
    }

    final maxStart = math.max(0, weighted.length - blk);
    for (var start = 0; start <= maxStart; start += hop) {
      final end = math.min(weighted.length, start + blk);
      var sq = 0.0;
      for (var i = start; i < end; i++) {
        sq += weighted[i] * weighted[i];
      }
      final meanP = sq / (end - start);
      if (meanP > 1e-7) {
        gatedSum += meanP;
        gatedCount += 1;
      }
    }

    final meanPower =
        gatedCount > 0 ? (gatedSum / gatedCount) : (totalSum / weighted.length);
    if (meanPower <= 1e-10) return -70.0;
    return -0.691 + 10.0 * (math.log(meanPower) / math.ln10);
  }

  /// Converts normalized float32 samples (`[-1.0, 1.0]`) to signed PCM16.
  static Int16List float32ToPcm16(Float32List samples) {
    final out = Int16List(samples.length);
    for (var i = 0; i < samples.length; i++) {
      final clamped = samples[i].clamp(-1.0, 1.0);
      out[i] = (clamped * 32767.0).round().clamp(-32768, 32767);
    }
    return out;
  }

  /// Converts signed PCM16 samples back to float32 (`[-1.0, 1.0]`).
  static Float32List pcm16ToFloat32(Int16List pcm16) {
    final out = Float32List(pcm16.length);
    for (var i = 0; i < pcm16.length; i++) {
      out[i] = pcm16[i] / 32768.0;
    }
    return out;
  }

  static double _tanh(double x) {
    if (x > 12.0) return 1.0;
    if (x < -12.0) return -1.0;
    final e2x = math.exp(2.0 * x);
    return (e2x - 1.0) / (e2x + 1.0);
  }
}
