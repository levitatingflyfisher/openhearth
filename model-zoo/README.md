# OpenHearth Model Zoo (`v0-models`)

Signed-checksum catalog of on-device local models shared across the OpenHearth fleet through `Domovoi`.

## Provenance Rules

- **Zero Chinese-origin default models:** Every entry carries explicit origin provenance (`USA`, `USA / UK`, `USA / EU`, `EU / France`, or `Clean-Room OpenHearth`) and license (`MIT`, `Apache-2.0`, `Gemma`).
- **On-Device Only by default:** Models run locally inside `Domovoi`'s `:inference` process and unload after 60 seconds of idle time (`0 MB` idle).
- **Verifiable checksums:** Every OpenHearth-forged ONNX artifact in GitHub Release `v0-models` ships with an exact SHA-256 hash in [SHA256SUMS.txt](SHA256SUMS.txt) and [manifest.json](manifest.json).

## Forged Clean-Room OpenHearth ONNX Models (`v0-models`)

| Model | Artifact | Size | License | CPU Benchmark | SHA-256 (12-char prefix) |
|---|---|---|---|---|---|
| AudioIO Causal Spotter (4-model INT8 ensemble) | `audioio-causal-spotter-int8-v0.tar.gz` | 2.01 MB raw (1.68 MB tar.gz) | MIT | 169.6x realtime, 124.7 ms median, 0.767 F1 | `0155e9d3b440` |
| CleanVideo CleanNet-Nano | `cleannet_nano_r2_int8.onnx` | 52.5 KB | MIT | 4,335 FPS CPU, 0.991 F1, 0 flicker | `3ffee66d76c2` |
| Earprint Hybrid Diarizer | `earprint_diarizer_r2_int8.onnx` | 861 KB | MIT | 88.9x realtime, 35.6% DER, 79.8% overlap recall | `ccb5c323eaf6` |
| KitchenGTCRN-Lite Dereverb | `kitchen_dereverb_int8.onnx` | 942 KB | MIT | 28.3x realtime, 32 ms causal, +3.30 dB SRMR | `652fd6c12ef3` |
| Elder Prosodic End-of-Turn | `elder_eot_int8.onnx` | 232 KB | MIT | 3,430x realtime, 25 ms causal | `4c6db2121335` |

## Core Western `Domovoi` Local Models

| Model | Vendor & Origin | Size | RAM Active | License | Shared By |
|---|---|---|---|---|---|
| Gemma 4 E2B | Google DeepMind (USA / UK) | 1.5 GB INT4 | 2.1 GB | Gemma | Peckish, Trellis, Tally |
| Gemma 4 E4B | Google DeepMind (USA / UK) | 2.7 GB INT4 | 3.8 GB | Gemma | Trellis, Folio, Peckish |
| Moonshine-v2 Small | Useful Sensors (USA) | 158.1 MB INT8 | 190 MB | MIT | Peckish, Lullaby, Trellis |
| Piper VITS Lessac | Open Home Foundation / Rhasspy (USA / EU) | 60.3 MB ONNX | 110 MB | MIT | Trellis, Lullaby |
| DocTR MobileNetV3 | Mindee (France / EU) | 45 MB INT8 | 140 MB | Apache-2.0 | Tally, Folio, Lucida |

## Verifying Downloads

```bash
sha256sum -c SHA256SUMS.txt
```
