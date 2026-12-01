import 'dart:typed_data';

/// Immutable descriptor for a local ONNX model file stored on device.
class VoiceModelArtifact {
  const VoiceModelArtifact({
    required this.id,
    required this.filePath,
    required this.maxSizeBytes,
    this.expectedSha256,
  });

  final String id;
  final String filePath;
  final int maxSizeBytes;
  final String? expectedSha256;
}

/// Configuration for local offline Speech-to-Text execution.
class SttConfig {
  const SttConfig({
    this.language = 'en',
    this.cpuThreads = 6,
    this.enableVad = true,
    this.maxTokensPerSecond = 6.5,
  });

  final String language;
  final int cpuThreads;
  final bool enableVad;
  final double maxTokensPerSecond;
}

/// Configuration for local offline Text-to-Speech synthesis and DSP.
class TtsConfig {
  const TtsConfig({
    this.voiceId = 'en_US-lessac-medium',
    this.lengthScale = 1.0,
    this.noiseScale = 0.667,
    this.noiseWScale = 0.8,
    this.targetLufs = -18.0,
    this.limiterCeiling = 0.891,
    this.trimPadMs = 30.0,
    this.maxInternalSilenceMs = 120.0,
    this.sentenceGapMs = 85.0,
    this.cpuThreads = 6,
  });

  final String voiceId;
  final double lengthScale;
  final double noiseScale;
  final double noiseWScale;
  final double targetLufs;
  final double limiterCeiling;
  final double trimPadMs;
  final double maxInternalSilenceMs;
  final double sentenceGapMs;
  final int cpuThreads;
}

/// Result returned by an offline STT engine.
class TranscriptResult {
  const TranscriptResult({
    required this.text,
    required this.engineName,
    required this.audioDuration,
    required this.processingTime,
    this.firstTokenLatency = Duration.zero,
    this.confidence = 1.0,
  });

  final String text;
  final String engineName;
  final Duration audioDuration;
  final Duration processingTime;
  final Duration firstTokenLatency;
  final double confidence;

  /// Real-Time Factor (processing time divided by audio duration).
  double get rtf {
    final audioUs = audioDuration.inMicroseconds;
    if (audioUs <= 0) return 0.0;
    return processingTime.inMicroseconds / audioUs;
  }
}

/// One streamed audio sentence chunk produced by an offline TTS engine.
class SynthesizedChunk {
  const SynthesizedChunk({
    required this.chunkIndex,
    required this.clauseText,
    required this.pcm16,
    required this.sampleRateHz,
    required this.synthesisLatency,
    required this.quality,
  });

  final int chunkIndex;
  final String clauseText;
  final Int16List pcm16;
  final int sampleRateHz;
  final Duration synthesisLatency;
  final AudioQualityMetrics quality;

  double get durationSeconds =>
      sampleRateHz > 0 ? pcm16.length / sampleRateHz : 0.0;
}

/// Objective acoustic metrics measured on synthesized PCM buffers.
class AudioQualityMetrics {
  const AudioQualityMetrics({
    required this.peakDbfs,
    required this.clippingRatio,
    required this.silenceRatio,
    required this.estimatedLufs,
  });

  final double peakDbfs;
  final double clippingRatio;
  final double silenceRatio;
  final double estimatedLufs;

  bool get passesHouseholdGates =>
      clippingRatio <= 0.01 &&
      silenceRatio <= 0.35 &&
      silenceRatio < 0.95 &&
      estimatedLufs >= -24.0 &&
      estimatedLufs <= -12.0;
}

/// Thrown when local ONNX voice weights are missing, oversized, or unlinked.
class VoiceEngineUnavailableException implements Exception {
  const VoiceEngineUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'VoiceEngineUnavailableException: $message';
}
