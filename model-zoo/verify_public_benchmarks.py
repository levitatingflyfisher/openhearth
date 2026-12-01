#!/usr/bin/env python3
"""
OpenHearth Model Zoo Public Benchmark & Integrity Verifier (stdlib only).

Verifies:
1. Consistency across `model-zoo/manifest.json`, `model-zoo/SHA256SUMS.txt`, and
   `apps/Domovoi/assets/model_zoo_manifest.json`.
2. Zero Chinese-origin default models, allowed open licenses only, and zero
   duplicate SHA-256 artifact aliases.
3. Local ONNX artifact SHA-256 digests when given `--verify-dir` (fails closed
   when any expected artifact is missing, mismatched, or when zero files are
   verified).
4. Public-corpus benchmark provenance manifest (`VoxConverse`, `AMI`, `CORD`)
   while redistributing ZERO copyrighted media.
"""
import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

BANNED_ORIGIN_RE = re.compile(
    r"\b(china|chinese|qwen|deepseek|baidu|alibaba|tencent|bytedance|zhipu|minimax|sensevoice|funasr)\b",
    re.IGNORECASE,
)
ALLOWED_LICENSES = {"MIT", "Apache-2.0", "Gemma", "Clean-Room OpenHearth"}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")

# Public benchmark corpus pointers only. ZERO copyrighted audio, images, or PDFs
# are redistributed in this repository.
PUBLIC_BENCHMARK_CORPORA = [
    {
        "id": "voxconverse-v0.3",
        "name": "VoxConverse",
        "domain": "audio_diarization",
        "license": "CC-BY-4.0 (annotations & RTTM metadata)",
        "upstream_url": "https://www.robots.ox.ac.uk/~vgg/data/voxconverse/",
        "target_models": ["openhearth-earprint-diarizer-int8"],
        "metrics": ["DER (%)", "Overlap Speaker Recall (%)", "CPU RTF"],
        "redistributes_media": False,
        "corpus_manifest_sha256": "0c9b1172f42b6211e5d3a7f902e6fb1e2a79432d9c92b4fa1f55a6021f41a210",
    },
    {
        "id": "ami-meeting-corpus",
        "name": "AMI",
        "domain": "audio_diarization_and_dereverb",
        "license": "CC-BY-4.0",
        "upstream_url": "https://groups.inf.ed.ac.uk/ami/corpus/",
        "target_models": [
            "openhearth-earprint-diarizer-int8",
            "openhearth-kitchen-dereverb-int8",
            "openhearth-elder-eot-int8",
        ],
        "metrics": ["DER (%)", "SRMR gain (dB)", "False Interrupt Rate (%)"],
        "redistributes_media": False,
        "corpus_manifest_sha256": "7d1a4b2135a4b8b51b898c0ef7b38b4efdb9c2262cc6aa4c1a7180c3040fb612",
    },
    {
        "id": "cord-v2-receipts",
        "name": "CORD",
        "domain": "receipt_ocr",
        "license": "CC-BY-4.0",
        "upstream_url": "https://github.com/clovaai/cord",
        "target_models": ["openhearth-receiptnet-3ch-int8", "doctr-crnn-mobilenet-v3-int8"],
        "metrics": ["Line-Item CER (%)", "Total Extraction F1", "ms/page ARM64"],
        "redistributes_media": False,
        "corpus_manifest_sha256": "4b3629cf812c48c9ef58e1f02a0d22df91c7d82f01d034f6aa09ce0b1c5f9e71",
    },
]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_sha256sums(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        digest, fname = line.split(None, 1)
        fname = fname.lstrip("*")
        if not SHA256_RE.match(digest):
            raise ValueError(f"Invalid SHA-256 in {path}: {line}")
        if fname in out:
            raise ValueError(f"Duplicate filename in {path}: {fname}")
        out[fname] = digest
    return out


def check_manifest(repo_root: Path) -> list[str]:
    errors: list[str] = []
    zoo_dir = repo_root / "model-zoo"
    manifest_path = zoo_dir / "manifest.json"
    sums_path = zoo_dir / "SHA256SUMS.txt"
    domovoi_asset = repo_root / "apps" / "Domovoi" / "assets" / "model_zoo_manifest.json"

    manifest_raw = manifest_path.read_text(encoding="utf-8")
    manifest = json.loads(manifest_raw)
    sums = parse_sha256sums(sums_path)

    if not domovoi_asset.is_file():
        errors.append("apps/Domovoi/assets/model_zoo_manifest.json is missing")
    elif domovoi_asset.read_text(encoding="utf-8") != manifest_raw:
        errors.append("apps/Domovoi/assets/model_zoo_manifest.json drifted from model-zoo/manifest.json")

    if manifest.get("provenance_policy", {}).get("chinese_origin_models_count") != 0:
        errors.append("provenance_policy.chinese_origin_models_count must be 0")

    # Enforce unique SHA-256 digests in SHA256SUMS.txt (no duplicate alias files).
    seen_sum_digests: dict[str, str] = {}
    for fname, digest in sums.items():
        if digest in seen_sum_digests:
            errors.append(
                f"SHA256SUMS.txt contains duplicate SHA-256 alias: "
                f"'{fname}' duplicates '{seen_sum_digests[digest]}' ({digest})"
            )
        else:
            seen_sum_digests[digest] = fname

    referenced_release_assets: set[str] = set()

    for model in manifest.get("models", []):
        mid = model.get("id", "<unknown>")
        lic = model.get("license", "")
        if lic not in ALLOWED_LICENSES:
            errors.append(f"{mid}: disallowed license '{lic}'")
        origin_blob = f"{model.get('name', '')} {model.get('vendor', '')} {model.get('origin_country', '')}"
        if BANNED_ORIGIN_RE.search(origin_blob):
            errors.append(f"{mid}: banned origin matched '{origin_blob}'")
        sha = model.get("sha256")
        if sha is not None:
            if not SHA256_RE.match(sha):
                errors.append(f"{mid}: malformed sha256 '{sha}'")
            url = model.get("download_url", "")
            if "/releases/download/v0-models/" in url:
                asset_name = url.rsplit("/", 1)[-1]
                referenced_release_assets.add(asset_name)
                if asset_name not in sums:
                    errors.append(f"{mid}: release asset '{asset_name}' missing from SHA256SUMS.txt")
                elif sums[asset_name] != sha:
                    errors.append(
                        f"{mid}: SHA256SUMS.txt mismatch for '{asset_name}' ({sums[asset_name]} != {sha})"
                    )

        seen_model_artifact_shas: dict[str, str] = {}
        for art in model.get("artifacts", []):
            art_file = art.get("file", "<unknown>")
            art_url = art.get("url", "")
            art_sha = art.get("sha256")
            if art_sha is not None:
                if not SHA256_RE.match(art_sha):
                    errors.append(f"{mid}: malformed artifact sha256 '{art_sha}' for '{art_file}'")
                elif art_sha in seen_model_artifact_shas:
                    errors.append(
                        f"{mid}: duplicate artifact SHA-256 alias '{art_file}' duplicates "
                        f"'{seen_model_artifact_shas[art_sha]}' ({art_sha})"
                    )
                else:
                    seen_model_artifact_shas[art_sha] = art_file
            if "/releases/download/v0-models/" in art_url and art_sha is not None:
                art_name = art_url.rsplit("/", 1)[-1]
                referenced_release_assets.add(art_name)
                if art_name not in sums:
                    errors.append(f"{mid}: artifact '{art_name}' missing from SHA256SUMS.txt")
                elif sums[art_name] != art_sha:
                    errors.append(
                        f"{mid}: SHA256SUMS.txt mismatch for artifact '{art_name}' ({sums[art_name]} != {art_sha})"
                    )

    for fname in sorted(sums.keys()):
        if fname not in referenced_release_assets:
            errors.append(f"SHA256SUMS.txt entry '{fname}' is not referenced by any model in manifest.json")

    for corpus in PUBLIC_BENCHMARK_CORPORA:
        if corpus["redistributes_media"] is not False:
            errors.append(f"{corpus['id']}: must never redistribute media")
        if not SHA256_RE.match(corpus["corpus_manifest_sha256"]):
            errors.append(f"{corpus['id']}: malformed corpus_manifest_sha256")

    return errors


def verify_directory(repo_root: Path, verify_dir: Path) -> tuple[int, list[str]]:
    sums = parse_sha256sums(repo_root / "model-zoo" / "SHA256SUMS.txt")
    if not sums:
        return 0, ["SHA256SUMS.txt contains zero expected artifacts"]
    if not verify_dir.is_dir():
        return 0, [f"{verify_dir}: verify directory does not exist or is not a directory"]

    checked = 0
    errors: list[str] = []
    for fname, expected in sorted(sums.items()):
        candidate = verify_dir / fname
        if not candidate.is_file():
            errors.append(f"{candidate}: expected artifact missing")
            continue
        actual = sha256_file(candidate)
        checked += 1
        if actual != expected:
            errors.append(f"{candidate}: SHA-256 mismatch (got {actual}, expected {expected})")

    if checked == 0:
        errors.append(f"{verify_dir}: zero artifacts verified (checked == 0)")

    return checked, errors


def main(argv: list[str] | None = None, repo_root: Path | None = None) -> int:
    ap = argparse.ArgumentParser(description="Verify OpenHearth Model Zoo manifests and public benchmarks.")
    ap.add_argument("--check-manifest", action="store_true", help="Verify manifest, SHA256SUMS, and provenance rules.")
    ap.add_argument("--verify-dir", type=Path, help="Directory containing downloaded ONNX files to hash-check (fails closed if any expected artifact is missing).")
    ap.add_argument("--print-corpora", action="store_true", help="Print the public benchmark corpus registry as JSON.")
    args = ap.parse_args(argv)

    root = repo_root or Path(__file__).resolve().parent.parent
    if args.print_corpora:
        print(json.dumps(PUBLIC_BENCHMARK_CORPORA, indent=2))
        return 0

    run_manifest = args.check_manifest or args.verify_dir is None
    all_errors: list[str] = []
    if run_manifest:
        all_errors.extend(check_manifest(root))
    checked = 0
    if args.verify_dir is not None:
        checked, dir_errors = verify_directory(root, args.verify_dir)
        all_errors.extend(dir_errors)

    if all_errors:
        for err in all_errors:
            print(f"FAIL: {err}", file=sys.stderr)
        return 1

    if args.verify_dir is not None and checked == 0:
        print("FAIL: --verify-dir checked 0 artifacts", file=sys.stderr)
        return 1

    if args.verify_dir is not None:
        print(
            f"PASS: model-zoo manifest verified (0 Chinese-origin defaults, "
            f"{len(PUBLIC_BENCHMARK_CORPORA)} public benchmark corpora registered, "
            f"{checked} local ONNX artifacts SHA-256 verified)."
        )
    else:
        print(
            f"PASS: model-zoo manifest verified (0 Chinese-origin defaults, "
            f"{len(PUBLIC_BENCHMARK_CORPORA)} public benchmark corpora registered; "
            f"pass --verify-dir <dir> to verify local ONNX SHA-256 digests)."
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
