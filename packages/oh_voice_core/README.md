# oh_voice_core

Shared, strictly offline Speech-to-Text (STT) and Text-to-Speech (TTS) core for the OpenHearth household app fleet (Peckish, Lullaby, Tally, Furrow, Trellis, and Glean).

## Ghost-Tier Zero-Network Contract

- Zero `android.permission.INTERNET` requirement.
- Zero HTTP clients, sockets, or cloud voice APIs.
- Local ONNX weights only, checked by on-disk existence and file size/hash before loading.

## Verified Default Offline Stack

| Role | Engine | Disk Footprint | Peak RAM | CPU Speed / Latency | Accuracy | `dq_gate.py` |
|---|---|---:|---:|---|---|---|
| **Offline TTS** | `Piper` VITS (`en_US-lessac-medium.onnx`) + sentence streaming + `-18 LUFS` DSP | `60.28 MB` | `273.3 MB` | `0.0380` RTF (`26.3x` RT), `94.6 ms` mean / `164.5 ms` max first-audio | `4.11%` roundtrip WER (`4/5` phrases `0.00%` WER) | **PASS (16/16, 0 DQs)** |
| **Offline STT** | `Moonshine-v2 Streaming Small` INT8 ONNX + Silero VAD | `161.66 MB` | `432.3 MB` | `0.0365` RTF (`27.4x` RT), `68.7 ms` first-token | `2.52%` cold zero-glossary WER | **PASS (0 DQs)** |
| **Low-RAM STT Fallback** | `faster-whisper-tiny` INT8 | `72.04 MB` | `345.6 MB` | `0.0428` RTF (`23.4x` RT), `282.0 ms` P95 | `6.82%` clean WER | **PASS (11/11, 0 DQs)** |

## Contents

- `lib/src/voice_models.dart`: Immutable model artifacts, STT/TTS configs, audio quality metrics, and typed exceptions.
- `lib/src/voice_text_normalizer.dart`: Deterministic household text normalizer (`Dr.`, `7:30 a.m.`, `$42.65`, small integers) and natural sentence-boundary stream splitter.
- `lib/src/voice_dsp.dart`: Pure-Dart PCM Float32/Int16 silence trimmer, `-18 LUFS` RMS/K-weighted loudness normalizer, `-1.0 dBFS` soft limiter, and acoustic quality analyzer.
- `lib/src/voice_engine_contracts.dart`: Dart/FFI engine interfaces (`OfflineSttEngine`, `OfflineTtsEngine`) and local ONNX file-backed adapters.
- `tools/oh_voice_pipeline.py`: Verified offline Python ONNX Runtime reference pipeline for Piper VITS TTS and Moonshine-v2 STT.
- `SPEC.md`: Full architecture, FFI bridge contract, and hardware budget specification.

## Verification

```bash
cd packages/oh_voice_core
dart test
```
