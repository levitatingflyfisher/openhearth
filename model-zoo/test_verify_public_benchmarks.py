#!/usr/bin/env python3
"""Unit tests for model-zoo/verify_public_benchmarks.py (stdlib only)."""
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

MODEL_ZOO_DIR = Path(__file__).resolve().parent
REPO_ROOT = MODEL_ZOO_DIR.parent
sys.path.insert(0, str(MODEL_ZOO_DIR))

import verify_public_benchmarks as vpb  # noqa: E402


class VerifyPublicBenchmarksTest(unittest.TestCase):
    def test_repo_manifest_passes(self) -> None:
        errors = vpb.check_manifest(REPO_ROOT)
        self.assertEqual(errors, [])

    def test_verify_dir_missing_directory_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            missing = Path(tmp) / "does-not-exist"
            checked, errors = vpb.verify_directory(REPO_ROOT, missing)
            self.assertEqual(checked, 0)
            self.assertTrue(errors)
            rc = vpb.main(["--verify-dir", str(missing)], repo_root=REPO_ROOT)
            self.assertNotEqual(rc, 0)

    def test_verify_dir_empty_directory_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            empty_dir = Path(tmp)
            proc = subprocess.run(
                [sys.executable, str(MODEL_ZOO_DIR / "verify_public_benchmarks.py"), "--verify-dir", str(empty_dir)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertNotIn("PASS:", proc.stdout)
            self.assertIn("expected artifact missing", proc.stderr)

    def test_verify_dir_partial_artifacts_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_root = Path(tmp) / "repo"
            zoo = fake_root / "model-zoo"
            assets = fake_root / "apps" / "Domovoi" / "assets"
            zoo.mkdir(parents=True)
            assets.mkdir(parents=True)

            b1 = b"artifact-one-bytes"
            b2 = b"artifact-two-bytes"
            h1 = hashlib.sha256(b1).hexdigest()
            h2 = hashlib.sha256(b2).hexdigest()
            (zoo / "SHA256SUMS.txt").write_text(
                f"{h1} *one.onnx\n{h2} *two.onnx\n",
                encoding="utf-8",
            )

            artifact_dir = Path(tmp) / "artifacts"
            artifact_dir.mkdir()
            (artifact_dir / "one.onnx").write_bytes(b1)

            checked, errors = vpb.verify_directory(fake_root, artifact_dir)
            self.assertEqual(checked, 1)
            self.assertEqual(len(errors), 1)
            self.assertIn("two.onnx", errors[0])

    def test_verify_dir_corrupted_artifact_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_root = Path(tmp) / "repo"
            zoo = fake_root / "model-zoo"
            zoo.mkdir(parents=True)

            b1 = b"expected-weights"
            h1 = hashlib.sha256(b1).hexdigest()
            (zoo / "SHA256SUMS.txt").write_text(f"{h1} *one.onnx\n", encoding="utf-8")

            artifact_dir = Path(tmp) / "artifacts"
            artifact_dir.mkdir()
            (artifact_dir / "one.onnx").write_bytes(b"corrupted-weights")

            checked, errors = vpb.verify_directory(fake_root, artifact_dir)
            self.assertEqual(checked, 1)
            self.assertTrue(any("SHA-256 mismatch" in e for e in errors))

    def test_verify_dir_all_valid_artifacts_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_root = Path(tmp) / "repo"
            zoo = fake_root / "model-zoo"
            assets = fake_root / "apps" / "Domovoi" / "assets"
            zoo.mkdir(parents=True)
            assets.mkdir(parents=True)

            b1 = b"valid-model-a"
            b2 = b"valid-model-b"
            h1 = hashlib.sha256(b1).hexdigest()
            h2 = hashlib.sha256(b2).hexdigest()

            manifest = {
                "schema_version": 1,
                "provenance_policy": {"chinese_origin_models_count": 0},
                "models": [
                    {
                        "id": "m-a",
                        "name": "Model A",
                        "vendor": "Clean-Room OpenHearth",
                        "origin_country": "USA",
                        "license": "MIT",
                        "download_url": "https://example.org/releases/download/v0-models/a.onnx",
                        "sha256": h1,
                    },
                    {
                        "id": "m-b",
                        "name": "Model B",
                        "vendor": "Clean-Room OpenHearth",
                        "origin_country": "USA",
                        "license": "MIT",
                        "download_url": "https://example.org/releases/download/v0-models/b.onnx",
                        "sha256": h2,
                    },
                ],
            }
            manifest_raw = json.dumps(manifest, indent=2) + "\n"
            (zoo / "manifest.json").write_text(manifest_raw, encoding="utf-8")
            (assets / "model_zoo_manifest.json").write_text(manifest_raw, encoding="utf-8")
            (zoo / "SHA256SUMS.txt").write_text(
                f"{h1} *a.onnx\n{h2} *b.onnx\n",
                encoding="utf-8",
            )

            artifact_dir = Path(tmp) / "artifacts"
            artifact_dir.mkdir()
            (artifact_dir / "a.onnx").write_bytes(b1)
            (artifact_dir / "b.onnx").write_bytes(b2)

            rc = vpb.main(["--check-manifest", "--verify-dir", str(artifact_dir)], repo_root=fake_root)
            self.assertEqual(rc, 0)

    def test_duplicate_sha256_alias_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_root = Path(tmp) / "repo"
            zoo = fake_root / "model-zoo"
            assets = fake_root / "apps" / "Domovoi" / "assets"
            zoo.mkdir(parents=True)
            assets.mkdir(parents=True)

            h = hashlib.sha256(b"same-bytes").hexdigest()
            manifest = {
                "schema_version": 1,
                "provenance_policy": {"chinese_origin_models_count": 0},
                "models": [
                    {
                        "id": "m-dup",
                        "name": "Model Dup",
                        "vendor": "Clean-Room OpenHearth",
                        "origin_country": "USA",
                        "license": "MIT",
                        "download_url": "https://example.org/releases/download/v0-models/a.onnx",
                        "sha256": h,
                        "artifacts": [
                            {
                                "file": "a.onnx",
                                "sha256": h,
                                "url": "https://example.org/releases/download/v0-models/a.onnx",
                            },
                            {
                                "file": "alias.onnx",
                                "sha256": h,
                                "url": "https://example.org/releases/download/v0-models/alias.onnx",
                            },
                        ],
                    }
                ],
            }
            manifest_raw = json.dumps(manifest, indent=2) + "\n"
            (zoo / "manifest.json").write_text(manifest_raw, encoding="utf-8")
            (assets / "model_zoo_manifest.json").write_text(manifest_raw, encoding="utf-8")
            (zoo / "SHA256SUMS.txt").write_text(
                f"{h} *a.onnx\n{h} *alias.onnx\n",
                encoding="utf-8",
            )

            errors = vpb.check_manifest(fake_root)
            self.assertTrue(any("duplicate SHA-256 alias" in e for e in errors))
            self.assertTrue(any("duplicate artifact SHA-256 alias" in e for e in errors))


if __name__ == "__main__":
    unittest.main()
