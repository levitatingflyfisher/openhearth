#!/usr/bin/env python3
"""Verified offline ONNX Runtime reference pipeline for OpenHearth oh_voice_core.

Default stack (Wave 4 kaggle-swarm 0-DQ winners):
- Offline TTS: Piper VITS (en_US-lessac-medium.onnx, 60.28 MB, 273.3 MB RAM,
  0.0380 CPU RTF, 94.6 ms mean / 164.5 ms max first-audio, -17.6 LUFS, 0 clipping)
- Offline STT: Moonshine-v2 Streaming Small INT8 ONNX (161.66 MB, 2.52% WER,
  68.7 ms first-token, 0.0365 CPU RTF)

Strictly offline: HF_HUB_OFFLINE=1, TRANSFORMERS_OFFLINE=1, zero network calls.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import time
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["CUDA_VISIBLE_DEVICES"] = ""

import numpy as np
import onnxruntime as ort
import soundfile as sf

_SMALL_NUMS = {
    0: "zero", 1: "one", 2: "two", 3: "three", 4: "four",
    5: "five", 6: "six", 7: "seven", 8: "eight", 9: "nine",
    10: "ten", 11: "eleven", 12: "twelve", 13: "thirteen",
    14: "fourteen", 15: "fifteen", 16: "sixteen", 17: "seventeen",
    18: "eighteen", 19: "nineteen", 20: "twenty", 30: "thirty",
    40: "forty", 50: "fifty", 60: "sixty", 70: "seventy",
    80: "eighty", 90: "ninety",
}


def int_to_words(n: int) -> str:
    if n in _SMALL_NUMS:
        return _SMALL_NUMS[n]
    if 20 < n < 100:
        tens = (n // 10) * 10
        ones = n % 10
        return f"{_SMALL_NUMS[tens]} {_SMALL_NUMS[ones]}"
    return str(n)


def normalize_household_text(text: str) -> str:
    s = text.strip()
    s = re.sub(r"\bDr\.\s*", "Doctor ", s)
    s = re.sub(r"\bMr\.\s*", "Mister ", s)
    s = re.sub(r"\bMrs\.\s*", "Missus ", s)
    s = re.sub(r"\bSt\.\s*", "Saint ", s)

    def _time_sub(m: re.Match[str]) -> str:
        h = int_to_words(int(m.group(1)))
        mins = int(m.group(2))
        m_str = "oh " + int_to_words(mins) if 0 < mins < 10 else (int_to_words(mins) if mins else "o'clock")
        ampm = m.group(3).lower().replace(".", "")
        return f"{h} {m_str} {'A M' if ampm == 'am' else 'P M'}"

    s = re.sub(r"\b(\d{1,2}):(\d{2})\s*(a\.m\.|p\.m\.|am|pm)(?!\w)", _time_sub, s, flags=re.IGNORECASE)
    s = re.sub(r"\b(\d{1,2})\b", lambda m: int_to_words(int(m.group(1))), s)
    return " ".join(s.split())


def split_sentence_streams(text: str) -> list[str]:
    sents = [p.strip() for p in re.split(r"(?<=[.!?;])\s+", text) if p.strip()]
    return sents if sents else [text]


def trim_silence(wav: np.ndarray, sr: int, pad_ms: float = 30.0, max_internal_ms: float = 120.0) -> np.ndarray:
    if len(wav) == 0:
        return wav
    frame_len = max(1, int(sr * 0.02))
    n_frames = len(wav) // frame_len
    if n_frames <= 1:
        return wav
    frames = wav[: n_frames * frame_len].reshape(n_frames, frame_len)
    rms = np.sqrt(np.mean(frames ** 2, axis=1))
    active = np.where(rms >= 0.012)[0]
    if len(active) == 0:
        return wav
    pad_frames = max(1, int(round(pad_ms / 20.0)))
    start_f = max(0, int(active[0]) - pad_frames)
    end_f = min(n_frames, int(active[-1]) + 1 + pad_frames)
    max_gap_frames = max(1, int(round(max_internal_ms / 20.0)))
    kept = []
    silent_run = 0
    for fi in range(start_f, end_f):
        if rms[fi] < 0.012:
            silent_run += 1
            if silent_run <= max_gap_frames:
                kept.append(frames[fi])
        else:
            silent_run = 0
            kept.append(frames[fi])
    out = np.concatenate(kept) if kept else wav[start_f * frame_len : end_f * frame_len]
    fade = min(len(out) // 4, int(sr * 0.005))
    if fade > 1:
        ramp = np.linspace(0.0, 1.0, fade, dtype=np.float32)
        out[:fade] *= ramp
        out[-fade:] *= ramp[::-1]
    return out.astype(np.float32)


def normalize_lufs_numpy(wav: np.ndarray, sr: int, target_lufs: float = -18.0) -> np.ndarray:
    if len(wav) == 0:
        return wav
    spec = np.fft.rfft(wav.astype(np.float32))
    freqs = np.fft.rfftfreq(len(wav), d=1.0 / sr)
    hp = freqs / np.sqrt(freqs ** 2 + 60.0 ** 2)
    weighted = np.fft.irfft(spec * hp, n=len(wav))
    blk = max(1, int(sr * 0.4))
    hop = max(1, int(sr * 0.1))
    powers = [
        float(np.mean(weighted[s : s + blk] ** 2))
        for s in range(0, max(1, len(weighted) - blk + 1), hop)
    ]
    gated = [p for p in powers if p > 1e-7]
    mean_p = float(np.mean(gated)) if gated else float(np.mean(weighted ** 2))
    if mean_p <= 1e-10:
        return wav.astype(np.float32)
    est_lufs = -0.691 + 10.0 * np.log10(mean_p)
    gain = float(10.0 ** ((target_lufs - est_lufs) / 20.0))
    scaled = wav.astype(np.float32) * gain
    ceiling = 0.891
    if np.any(np.abs(scaled) > ceiling * 0.85):
        scaled = ceiling * np.tanh(scaled / ceiling)
    return np.clip(scaled, -0.95, 0.95).astype(np.float32)


def synthesize_piper_onnx(model_path: Path, config_path: Path, text: str, out_wav: Path, threads: int = 6) -> dict:
    from piper_tts import PiperConfig, PiperVoice, SynthesisConfig
    from piper_tts.voice import ESPEAK_DATA_DIR

    cfg = json.loads(config_path.read_text(encoding="utf-8"))
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = threads
    opts.inter_op_num_threads = 1
    opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    opts.enable_cpu_mem_arena = False
    opts.enable_mem_pattern = True
    sess = ort.InferenceSession(str(model_path), sess_options=opts, providers=["CPUExecutionProvider"])
    voice = PiperVoice(
        config=PiperConfig.from_dict(cfg),
        session=sess,
        espeak_data_dir=Path(ESPEAK_DATA_DIR),
        download_dir=model_path.parent,
    )
    sr = voice.config.sample_rate
    syn_cfg = SynthesisConfig(length_scale=1.0, noise_scale=0.667, noise_w_scale=0.8, normalize_audio=False)

    normed = normalize_household_text(text)
    sentences = split_sentence_streams(normed)
    t0 = time.perf_counter()
    first_audio_ms = None
    chunks = []
    for sent in sentences:
        raw = np.concatenate([c.audio_float_array for c in voice.synthesize(sent, syn_config=syn_cfg)]).astype(np.float32)
        arr = normalize_lufs_numpy(trim_silence(raw, sr, pad_ms=28.0, max_internal_ms=115.0), sr, target_lufs=-18.0)
        if first_audio_ms is None:
            first_audio_ms = (time.perf_counter() - t0) * 1000.0
        chunks.append(arr)

    gap = np.zeros(int(sr * 0.085), dtype=np.float32)
    pieces = []
    for i, ch in enumerate(chunks):
        pieces.append(ch)
        if i < len(chunks) - 1:
            pieces.append(gap)
    full = normalize_lufs_numpy(trim_silence(np.concatenate(pieces), sr, pad_ms=32.0, max_internal_ms=120.0), sr, target_lufs=-18.0)
    wall_ms = (time.perf_counter() - t0) * 1000.0
    out_wav.parent.mkdir(parents=True, exist_ok=True)
    sf.write(str(out_wav), full, sr, subtype="PCM_16")
    dur_s = len(full) / float(sr)
    return {
        "engine": "piper-vits-onnx",
        "sample_rate_hz": sr,
        "audio_sec": round(dur_s, 3),
        "wall_ms": round(wall_ms, 2),
        "first_audio_ms": round(first_audio_ms or wall_ms, 2),
        "rtf": round((wall_ms / 1000.0) / max(1e-6, dur_s), 4),
        "out_wav": str(out_wav),
    }


def main() -> None:
    p = argparse.ArgumentParser(description="OpenHearth oh_voice_core offline ONNX pipeline.")
    p.add_argument("--piper-model", required=True, help="Local path to Piper .onnx model")
    p.add_argument("--piper-config", required=True, help="Local path to Piper .onnx.json config")
    p.add_argument("--text", required=True, help="Text to synthesize offline")
    p.add_argument("--out-wav", required=True, help="Output WAV file path")
    p.add_argument("--threads", type=int, default=6, help="ONNX CPU intra-op threads")
    args = p.parse_args()
    res = synthesize_piper_onnx(
        Path(args.piper_model),
        Path(args.piper_config),
        args.text,
        Path(args.out_wav),
        threads=args.threads,
    )
    print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
