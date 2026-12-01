# AGENTS.md - oh_voice_core

Rules for working inside `packages/oh_voice_core/`.

1. **Zero network access**: Never add `package:http`, `package:dio`, `dart:io` `HttpClient`, or `android.permission.INTERNET`. Every engine operates on local ONNX weights verified on disk.
2. **Deterministic DSP**: Keep `VoiceDsp` pure Dart with zero native dependencies so unit tests and Flutter apps share identical loudness (`-18.0 LUFS`), soft limiting (`<= -1.0 dBFS`, `0.0` clipping), and silence trimming (`<= 0.35` silence ratio).
3. **Hard hardware budgets**: Default mobile TTS weights must stay `<= 120 MB` on disk and `<= 350 MB` peak RAM with `<= 250 ms` time-to-first-audio.
4. **Tests**: Run `dart test` in `packages/oh_voice_core` after every edit.
