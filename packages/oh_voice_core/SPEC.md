# oh_voice_core Architecture Specification (v1.0)

## 1. Purpose

Unify offline household voice recognition (STT) and speech synthesis (TTS) across OpenHearth apps so each app shares one audited local ONNX model cache, one deterministic text normalizer, and one PCM DSP post-processing stage instead of duplicating voice stacks.

## 2. Hard Offline Budgets (`voice-stt-tts` Preset)

### Offline TTS (`offline_tts_household`)
- Disk footprint: `<= 120.0 MB` (Winning default: `60.28 MB`, Piper `en_US-lessac-medium.onnx` + `.json`)
- Peak process RAM: `<= 350.0 MB` (Measured: `273.3 MB` in isolated CPU process)
- CPU Real-Time Factor: `<= 0.35` (Measured: `0.0380`, `26.3x` faster than real-time on CPU)
- Time to first audio: `<= 250.0 ms` (Measured: `94.6 ms` mean, `164.5 ms` max via sentence streaming)
- P95 synthesis chunk latency: `<= 500.0 ms` (Measured: `158.3 ms` chunk / `200.4 ms` full phrase)
- Integrated loudness: `[-24.0, -12.0] LUFS` (Measured: `-17.6 LUFS`, target `-18.0 LUFS`)
- Clipping ratio (`|x| >= 0.999`): `<= 0.01` (Measured: `0.0000` with `-1.0 dBFS` `tanh` limiter)
- Silence ratio (20 ms frame RMS `< -40 dBFS`): `<= 0.35` (Measured: `0.0948`)
- Roundtrip WER (Moonshine-v2 offline verifier): `<= 8.0%` (Measured: `4.11%`, `4/5` phrases `0.00%` WER)

### Offline STT (`offline_stt_household`)
- Default engine: `Moonshine-v2 Streaming Small` INT8 ONNX + Silero VAD (`161.66 MB` disk, `432.3 MB` peak RAM, `0.0365` RTF, `68.7 ms` first-token, `2.52%` cold zero-glossary WER, `100%` cold proper-noun recall).
- Entry-device fallback: `faster-whisper-tiny` INT8 (`72.04 MB` disk, `345.6 MB` RAM, `0.0428` RTF, `6.82%` clean WER).

## 3. Dart / Flutter FFI Bridge Contract

Native runtimes (ONNX Runtime C API on Android ARM64/iOS/Linux/macOS) bind behind two abstract interfaces in `lib/src/voice_engine_contracts.dart`:

1. `OfflineTtsEngine`:
   - `bool get isModelReady` (checks local ONNX model + config file presence on device storage)
   - `Stream<SynthesizedChunk> synthesizeStream(String text, {TtsConfig config})`
     - Runs `VoiceTextNormalizer.normalize(text)` -> `VoiceTextNormalizer.splitSentenceStreams(...)`
     - Synthesizes each sentence independently through the ONNX session
     - Passes each PCM buffer through `VoiceDsp.processSpeechChunk(...)` (silence trim + `-18 LUFS` normalization + `-1 dBFS` soft limiter) before yielding PCM16 bytes to the audio sink.
2. `OfflineSttEngine`:
   - `bool get isModelReady`
   - `Future<TranscriptResult> transcribePcm16(Int16List pcm16, {int sampleRateHz = 16000, SttConfig config})`
     - Runs local Silero VAD framing followed by Moonshine-v2 INT8 encoder/decoder ONNX sessions strictly on CPU/NPU with zero network sockets.

## 4. Target OpenHearth Fleet Integrations

- **Peckish**: hands-free kitchen timer alerts and step-by-step recipe readback.
- **Lullaby**: low-light bedtime voice logging and spoken shift handoffs at controlled `-18 LUFS` loudness.
- **Tally & Glean**: spoken expense capture parsed directly into exact integer cents.
- **Furrow & Trellis**: offline garden notes, weather alerts, and spaced-repetition card narration.
