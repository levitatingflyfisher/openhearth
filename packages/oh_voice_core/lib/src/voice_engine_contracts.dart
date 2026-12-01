import 'dart:io';
import 'dart:typed_data';

import 'voice_dsp.dart';
import 'voice_models.dart';
import 'voice_text_normalizer.dart';

/// Ghost-tier offline Speech-to-Text interface for OpenHearth apps.
///
/// Every implementation runs locally on device with zero network permissions.
abstract interface class OfflineSttEngine {
  String get engineName;
  bool get isModelReady;
  Future<TranscriptResult> transcribePcm16(
    Int16List pcm16, {
    int sampleRateHz = 16000,
    SttConfig config = const SttConfig(),
  });
}

/// Ghost-tier offline Text-to-Speech interface for OpenHearth apps.
///
/// Streams sentence-level PCM16 chunks normalized to `-18 LUFS` with zero
/// clipping and bounded silence ratio.
abstract interface class OfflineTtsEngine {
  String get engineName;
  int get sampleRateHz;
  bool get isModelReady;
  Stream<SynthesizedChunk> synthesizeStream(
    String text, {
    TtsConfig config = const TtsConfig(),
  });
}

/// Verifies local ONNX model artifacts on disk against size budgets without
/// ever touching the network.
class LocalOnnxVoiceManifest {
  const LocalOnnxVoiceManifest({
    required this.artifacts,
  });

  final List<VoiceModelArtifact> artifacts;

  /// Returns true when every declared artifact exists on disk and stays within
  /// its byte budget.
  bool verifyAllOnDisk() {
    for (final a in artifacts) {
      final f = File(a.filePath);
      if (!f.existsSync()) return false;
      final size = f.lengthSync();
      if (size <= 0 || size > a.maxSizeBytes) return false;
    }
    return artifacts.isNotEmpty;
  }

  /// Total on-disk footprint in megabytes across all existing artifacts.
  double totalMegabytesOnDisk() {
    var totalBytes = 0;
    for (final a in artifacts) {
      final f = File(a.filePath);
      if (f.existsSync()) {
        totalBytes += f.lengthSync();
      }
    }
    return totalBytes / (1024.0 * 1024.0);
  }
}

/// Callback signature for a native FFI Piper VITS ONNX sentence synthesizer.
typedef NativeSentenceSynthFn = Float32List Function(
  String normalizedSentence,
  TtsConfig config,
);

/// Callback signature for a native FFI Moonshine-v2 ONNX PCM16 transcriber.
typedef NativeSttTranscribeFn = String Function(
  Int16List pcm16,
  int sampleRateHz,
  SttConfig config,
);

/// Local ONNX Piper VITS adapter wrapping a native FFI synthesis function with
/// OpenHearth's verified Wave 4 text normalizer, sentence streamer, and DSP.
class OnnxPiperTtsAdapter implements OfflineTtsEngine {
  OnnxPiperTtsAdapter({
    required this.modelPath,
    required this.configPath,
    this.sampleRateHz = 22050,
    NativeSentenceSynthFn? nativeSynthesizer,
  }) : _nativeSynthesizer = nativeSynthesizer;

  static const int maxModelBudgetBytes = 120 * 1024 * 1024;

  final String modelPath;
  final String configPath;
  @override
  final int sampleRateHz;
  final NativeSentenceSynthFn? _nativeSynthesizer;

  @override
  String get engineName => 'Piper VITS ONNX (local)';

  LocalOnnxVoiceManifest get manifest => LocalOnnxVoiceManifest(
        artifacts: [
          VoiceModelArtifact(
            id: 'piper_vits_onnx',
            filePath: modelPath,
            maxSizeBytes: maxModelBudgetBytes,
          ),
          VoiceModelArtifact(
            id: 'piper_vits_config',
            filePath: configPath,
            maxSizeBytes: 2 * 1024 * 1024,
          ),
        ],
      );

  /// True only when a native ONNX Runtime FFI synthesis callback is linked.
  bool get hasNativeRuntime => _nativeSynthesizer != null;

  @override
  bool get isModelReady => hasNativeRuntime && manifest.verifyAllOnDisk();

  @override
  Stream<SynthesizedChunk> synthesizeStream(
    String text, {
    TtsConfig config = const TtsConfig(),
  }) async* {
    if (!manifest.verifyAllOnDisk()) {
      throw VoiceEngineUnavailableException(
        'Local Piper ONNX weights missing or over budget at $modelPath.',
      );
    }
    final synth = _nativeSynthesizer;
    if (synth == null) {
      throw const VoiceEngineUnavailableException(
        'Native ONNX Runtime FFI bridge is not linked in this Dart isolate.',
      );
    }

    final normalized = VoiceTextNormalizer.normalize(text);
    final sentences = VoiceTextNormalizer.splitSentenceStreams(normalized);
    for (var i = 0; i < sentences.length; i++) {
      final sentence = sentences[i];
      final sw = Stopwatch()..start();
      final raw = synth(sentence, config);
      final processed = VoiceDsp.processSpeechChunk(
        raw,
        sampleRateHz,
        config: config,
      );
      sw.stop();
      yield SynthesizedChunk(
        chunkIndex: i,
        clauseText: sentence,
        pcm16: processed.pcm16,
        sampleRateHz: sampleRateHz,
        synthesisLatency: sw.elapsed,
        quality: processed.metrics,
      );
    }
  }
}

/// Local ONNX Moonshine-v2 Streaming Small adapter (161.66 MB disk, 2.52% WER).
class OnnxMoonshineSttAdapter implements OfflineSttEngine {
  OnnxMoonshineSttAdapter({
    required this.encoderPath,
    required this.decoderPath,
    required this.tokenizerPath,
    NativeSttTranscribeFn? nativeTranscriber,
  }) : _nativeTranscriber = nativeTranscriber;

  static const int maxEncoderBudgetBytes = 100 * 1024 * 1024;
  static const int maxDecoderBudgetBytes = 120 * 1024 * 1024;

  final String encoderPath;
  final String decoderPath;
  final String tokenizerPath;
  final NativeSttTranscribeFn? _nativeTranscriber;

  @override
  String get engineName => 'Moonshine-v2 Streaming Small INT8 ONNX (local)';

  LocalOnnxVoiceManifest get manifest => LocalOnnxVoiceManifest(
        artifacts: [
          VoiceModelArtifact(
            id: 'moonshine_v2_encoder',
            filePath: encoderPath,
            maxSizeBytes: maxEncoderBudgetBytes,
          ),
          VoiceModelArtifact(
            id: 'moonshine_v2_decoder',
            filePath: decoderPath,
            maxSizeBytes: maxDecoderBudgetBytes,
          ),
          VoiceModelArtifact(
            id: 'moonshine_v2_tokenizer',
            filePath: tokenizerPath,
            maxSizeBytes: 8 * 1024 * 1024,
          ),
        ],
      );

  /// True only when a native ONNX Runtime FFI transcription callback is linked.
  bool get hasNativeRuntime => _nativeTranscriber != null;

  @override
  bool get isModelReady => hasNativeRuntime && manifest.verifyAllOnDisk();

  @override
  Future<TranscriptResult> transcribePcm16(
    Int16List pcm16, {
    int sampleRateHz = 16000,
    SttConfig config = const SttConfig(),
  }) async {
    if (!manifest.verifyAllOnDisk()) {
      throw VoiceEngineUnavailableException(
        'Local Moonshine-v2 ONNX weights missing at $encoderPath.',
      );
    }
    final runner = _nativeTranscriber;
    if (runner == null) {
      throw const VoiceEngineUnavailableException(
        'Native Moonshine-v2 ONNX Runtime FFI bridge is not linked.',
      );
    }
    final sw = Stopwatch()..start();
    final transcript = runner(pcm16, sampleRateHz, config).trim();
    sw.stop();
    final audioUs = sampleRateHz > 0
        ? (pcm16.length * 1000000) ~/ sampleRateHz
        : 0;
    return TranscriptResult(
      text: transcript,
      engineName: engineName,
      audioDuration: Duration(microseconds: audioUs),
      processingTime: sw.elapsed,
    );
  }
}
