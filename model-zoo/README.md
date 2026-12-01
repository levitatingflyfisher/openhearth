# OpenHearth Model Zoo (`v0-models`)

Signed-checksum catalog of on-device local models shared across the OpenHearth fleet through `Domovoi`.

## Provenance Rules

- **Zero Chinese-origin default models:** Every entry carries explicit origin provenance (`USA`, `USA / UK`, `USA / EU`, `EU / France`, or `Clean-Room OpenHearth`) and license (`MIT`, `Apache-2.0`, `Gemma`).
- **On-Device Only by default:** Models run locally inside `Domovoi`'s `:inference` process and unload after 60 seconds of idle time (`0 MB` idle).
- **Verifiable checksums:** Every OpenHearth-forged ONNX artifact in GitHub Release `v0-models` ships with an exact SHA-256 hash in [SHA256SUMS.txt](SHA256SUMS.txt) and [manifest.json](manifest.json).

## Forged Clean-Room OpenHearth ONNX Models (`v0-models`)

| Model | Artifact | Size | License | CPU Benchmark | SHA-256 (12-char prefix) |
|---|---|---|---|---|---|
| Earprint Hybrid Diarizer | `earprint_diarizer_int8.onnx` | 1.25 MB | MIT | 99.8x realtime, 9.1/10 blind winner, 79.2% overlap recall | `e5d40e6f282f` |
| KitchenGTCRN-Lite Dereverb | `dereverb_int8.onnx` | 441 KB (0.431 MiB) | MIT | 28.7x realtime, 32 ms causal, +3.27 dB SRMR | `9901fed4074d` |
| Elder Prosodic End-of-Turn | `elder_eot_int8.onnx` | 61.3 KB | MIT | 8,137x realtime, 25 ms causal, 8.3% vs 90% VAD FI | `5584a39051ff` |
| ReceiptNet-3Ch v2 Real + Z3 Solver | `receiptnet_3ch_v2_real_int8.onnx` (alias `receiptnet_3ch_int8.onnx`) | 3.18 MB | MIT | 94.67% real CORD-v2 exact price, 6.55% raw CER, 1.11% Western CER, 97.06% bank chain, 100.0% receipt total & recipe fractions | `a3f046d293f2` |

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
