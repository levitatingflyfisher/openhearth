import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:oh_voice_core/oh_voice_core.dart';
import 'package:test/test.dart';

Float32List _sineWave(int sampleRate, double seconds, double amplitude) {
  final n = (sampleRate * seconds).round();
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = (amplitude * math.sin(2.0 * math.pi * 220.0 * i / sampleRate))
        .toDouble();
  }
  return out;
}

void main() {
  group('VoiceTextNormalizer', () {
    test('expands abbreviations, clock times with trailing dot, and integers', () {
      final normed = VoiceTextNormalizer.normalize(
        'Dr. Miller checked the garden at 7:30 a.m. Expect 14 degrees Celsius.',
      );
      expect(
        normed,
        'Doctor Miller checked the garden at seven thirty A M. Expect fourteen degrees Celsius.',
      );
    });

    test('expands dollar amounts cleanly into spoken words', () {
      final normed = VoiceTextNormalizer.normalize(
        'Logged \$42.65 for groceries in 3 minutes.',
      );
      expect(
        normed,
        'Logged forty two dollars and sixty five cents for groceries in three minutes.',
      );
    });

    test('splits streaming sentences cleanly at natural punctuation', () {
      final sentences = VoiceTextNormalizer.splitSentenceStreams(
        'Timer done. Take the sourdough out of the oven! Let it rest?',
      );
      expect(sentences, [
        'Timer done.',
        'Take the sourdough out of the oven!',
        'Let it rest?',
      ]);
    });
  });

  group('VoiceDsp', () {
    test('trims heavy leading/trailing silence and caps internal dead air', () {
      const sr = 22050;
      final leadSilence = Float32List(sr); // 1.0s silence
      final speechA = _sineWave(sr, 0.5, 0.15);
      final longGap = Float32List((sr * 0.8).round()); // 0.8s internal gap
      final speechB = _sineWave(sr, 0.5, 0.15);
      final tailSilence = Float32List(sr); // 1.0s silence

      final raw = Float32List(
        leadSilence.length +
            speechA.length +
            longGap.length +
            speechB.length +
            tailSilence.length,
      );
      var pos = 0;
      for (final part in [leadSilence, speechA, longGap, speechB, tailSilence]) {
        raw.setRange(pos, pos + part.length, part);
        pos += part.length;
      }

      final before = VoiceDsp.measureQuality(raw, sr);
      expect(before.silenceRatio, greaterThan(0.65));

      final processed = VoiceDsp.processSpeechChunk(raw, sr);
      expect(processed.metrics.silenceRatio, lessThanOrEqualTo(0.35));
      expect(processed.metrics.clippingRatio, equals(0.0));
      expect(processed.metrics.estimatedLufs, greaterThanOrEqualTo(-24.0));
      expect(processed.metrics.estimatedLufs, lessThanOrEqualTo(-12.0));
      expect(processed.metrics.passesHouseholdGates, isTrue);
    });

    test('soft-limits hot peaks to zero clipping while holding -18 LUFS', () {
      const sr = 24000;
      final hot = _sineWave(sr, 1.0, 1.8); // Deliberately clipped input
      final normed = VoiceDsp.normalizeLufsAndLimit(hot, sr, targetLufs: -18.0);
      final metrics = VoiceDsp.measureQuality(normed, sr);
      expect(metrics.clippingRatio, equals(0.0));
      expect(metrics.estimatedLufs, greaterThanOrEqualTo(-20.0));
      expect(metrics.estimatedLufs, lessThanOrEqualTo(-16.0));
    });
  });

  group('Offline ONNX adapters (Ghost-tier zero network)', () {
    test('OnnxPiperTtsAdapter verifies local model files and streams normalized PCM16', () async {
      final tmp = await Directory.systemTemp.createTemp('oh_voice_piper_');
      addTearDown(() => tmp.delete(recursive: true));
      final model = File('${tmp.path}/en_US-lessac-medium.onnx')
        ..writeAsBytesSync(Uint8List(1024));
      final cfg = File('${tmp.path}/en_US-lessac-medium.onnx.json')
        ..writeAsStringSync('{"audio":{"sample_rate":22050}}');

      final unlinked = OnnxPiperTtsAdapter(
        modelPath: model.path,
        configPath: cfg.path,
      );
      expect(unlinked.hasNativeRuntime, isFalse);
      expect(unlinked.isModelReady, isFalse);
      await expectLater(
        () => unlinked.synthesizeStream('Hello.').toList(),
        throwsA(isA<VoiceEngineUnavailableException>()),
      );

      final adapter = OnnxPiperTtsAdapter(
        modelPath: model.path,
        configPath: cfg.path,
        nativeSynthesizer: (sentence, config) => _sineWave(22050, 0.5, 0.05),
      );
      expect(adapter.hasNativeRuntime, isTrue);
      expect(adapter.isModelReady, isTrue);

      final chunks = await adapter
          .synthesizeStream('Timer done. Check the sourdough.')
          .toList();
      expect(chunks.length, 2);
      expect(chunks[0].clauseText, 'Timer done.');
      expect(chunks[1].clauseText, 'Check the sourdough.');
      expect(chunks[0].quality.passesHouseholdGates, isTrue);
      expect(chunks[1].quality.passesHouseholdGates, isTrue);
    });

    test('OnnxMoonshineSttAdapter rejects missing local ONNX weights cleanly', () async {
      final adapter = OnnxMoonshineSttAdapter(
        encoderPath: '/tmp/missing_enc.onnx',
        decoderPath: '/tmp/missing_dec.onnx',
        tokenizerPath: '/tmp/missing_tok.json',
      );
      expect(adapter.isModelReady, isFalse);
      await expectLater(
        () => adapter.transcribePcm16(Int16List(1600)),
        throwsA(isA<VoiceEngineUnavailableException>()),
      );
    });

    test('OnnxMoonshineSttAdapter transcribes PCM16 and computes RTF when ready', () async {
      final tmp = await Directory.systemTemp.createTemp('oh_voice_ms_');
      addTearDown(() => tmp.delete(recursive: true));
      final enc = File('${tmp.path}/enc.onnx')..writeAsBytesSync(Uint8List(512));
      final dec = File('${tmp.path}/dec.onnx')..writeAsBytesSync(Uint8List(512));
      final tok = File('${tmp.path}/tok.json')..writeAsStringSync('{}');

      final unlinked = OnnxMoonshineSttAdapter(
        encoderPath: enc.path,
        decoderPath: dec.path,
        tokenizerPath: tok.path,
      );
      expect(unlinked.hasNativeRuntime, isFalse);
      expect(unlinked.isModelReady, isFalse);

      final adapter = OnnxMoonshineSttAdapter(
        encoderPath: enc.path,
        decoderPath: dec.path,
        tokenizerPath: tok.path,
        nativeTranscriber: (pcm, sr, cfg) => 'Timer done.',
      );
      expect(adapter.hasNativeRuntime, isTrue);
      expect(adapter.isModelReady, isTrue);
      final res = await adapter.transcribePcm16(Int16List(16000));
      expect(res.text, 'Timer done.');
      expect(res.audioDuration, const Duration(seconds: 1));
      expect(res.rtf, lessThan(0.35));
    });
  });
}
