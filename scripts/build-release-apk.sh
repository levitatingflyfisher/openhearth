#!/usr/bin/env bash
set -euo pipefail

# Build (and optionally upload) a version-bumped arm64 release APK for an OpenHearth Flutter app.
# Usage:
#   ./scripts/build-release-apk.sh <AppName> [--bump-patch] [--no-bump] [--upload] [--allow-same-version]
# Example:
#   ./scripts/build-release-apk.sh Trellis --bump-patch --upload

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <AppName> [--bump-patch] [--no-bump] [--upload] [--allow-same-version]" >&2
  exit 2
fi

APP="$1"
shift

BUMP_BUILD=1
BUMP_PATCH=0
UPLOAD=0
ALLOW_SAME=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bump-patch) BUMP_PATCH=1 ;;
    --no-bump) BUMP_BUILD=0 ;;
    --upload) UPLOAD=1 ;;
    --allow-same-version) ALLOW_SAME=1 ;;
    -h|--help)
      echo "Usage: $0 <AppName> [--bump-patch] [--no-bump] [--upload] [--allow-same-version]"
      exit 0
      ;;
    *)
      echo "Unknown flag: $1" >&2
      exit 2
      ;;
  esac
  shift
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "$ROOT/apps/$APP/app/pubspec.yaml" ]]; then
  APP_DIR="$ROOT/apps/$APP/app"
elif [[ -f "$ROOT/apps/$APP/pubspec.yaml" ]]; then
  APP_DIR="$ROOT/apps/$APP"
else
  echo "ERROR: Could not find pubspec.yaml under apps/$APP or apps/$APP/app" >&2
  exit 1
fi

PUBSPEC="$APP_DIR/pubspec.yaml"
REL_PUBSPEC="${PUBSPEC#$ROOT/}"

FLUTTER_BIN="${FLUTTER_BIN:-$(command -v flutter || true)}"
if [[ -z "$FLUTTER_BIN" ]]; then
  for cand in "$HOME/androidDevTools/flutter/bin/flutter" "$HOME/flutter/bin/flutter" "/opt/flutter/bin/flutter"; do
    if [[ -x "$cand" ]]; then
      FLUTTER_BIN="$cand"
      break
    fi
  done
fi
if [[ -z "$FLUTTER_BIN" ]]; then
  echo "ERROR: flutter binary not found on PATH (set FLUTTER_BIN if installed elsewhere)" >&2
  exit 1
fi

if [[ -z "${ANDROID_HOME:-}" ]]; then
  for cand in "$HOME/Android/Sdk" "$HOME/androidDevTools" "/opt/android-sdk"; do
    if [[ -d "$cand/platforms" ]]; then
      export ANDROID_HOME="$cand"
      export ANDROID_SDK_ROOT="$cand"
      break
    fi
  done
fi

if [[ -z "${JAVA_HOME:-}" ]]; then
  for cand in "$HOME"/androidDevTools/jdk-* /usr/lib/jvm/java-21-* /usr/lib/jvm/default; do
    if [[ -x "$cand/bin/java" ]]; then
      export JAVA_HOME="$cand"
      export PATH="$JAVA_HOME/bin:$PATH"
      break
    fi
  done
fi

HEAD_VERSION="$(git -C "$ROOT" show "HEAD:$REL_PUBSPEC" 2>/dev/null | sed -nE 's/^version:[[:space:]]*([^[:space:]]+).*/\1/p' | head -n 1 || true)"

NEW_VERSION="$(python3 - "$PUBSPEC" "$BUMP_BUILD" "$BUMP_PATCH" <<'PY'
import re, sys
from pathlib import Path

p = Path(sys.argv[1])
bump_build = sys.argv[2] == "1"
bump_patch = sys.argv[3] == "1"

text = p.read_text(encoding="utf-8")
m = re.search(r"^(version:\s*)(\d+)\.(\d+)\.(\d+)\+(\d+)(\s*)$", text, re.MULTILINE)
if not m:
    raise SystemExit(f"ERROR: Could not parse X.Y.Z+N version line in {p}")

prefix, maj, min_, pat, bld, suffix = m.group(1), int(m.group(2)), int(m.group(3)), int(m.group(4)), int(m.group(5)), m.group(6)
if bump_patch:
    pat += 1
if bump_build:
    bld += 1
new_ver = f"{maj}.{min_}.{pat}+{bld}"
if bump_build or bump_patch:
    updated = text[:m.start()] + f"{prefix}{new_ver}{suffix}" + text[m.end():]
    p.write_text(updated, encoding="utf-8")
print(new_ver)
PY
)"

HEAD_BUILD="${HEAD_VERSION##*+}"
NEW_BUILD="${NEW_VERSION##*+}"

echo "App:          $APP ($REL_PUBSPEC)"
echo "Git HEAD ver: ${HEAD_VERSION:-<none>}"
echo "Build ver:    $NEW_VERSION"

if [[ "$UPLOAD" -eq 1 && "$ALLOW_SAME" -eq 0 && -n "$HEAD_BUILD" && "$HEAD_BUILD" =~ ^[0-9]+$ ]]; then
  if (( NEW_BUILD <= HEAD_BUILD )); then
    echo "ERROR: Refusing to upload APK without strictly increasing pubspec build number ($NEW_BUILD <= $HEAD_BUILD). Omit --no-bump or pass --allow-same-version." >&2
    exit 1
  fi
fi

echo "Building arm64-v8a release APK..."
(
  cd "$APP_DIR"
  "$FLUTTER_BIN" build apk --release --split-per-abi
)

APK_PATH="$APP_DIR/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk"
if [[ ! -f "$APK_PATH" ]]; then
  echo "ERROR: Expected arm64 APK not found at $APK_PATH" >&2
  exit 1
fi

APK_BYTES="$(stat -c '%s' "$APK_PATH" 2>/dev/null || stat -f '%z' "$APK_PATH")"
echo "Built APK:    $APK_PATH ($APK_BYTES bytes)"

AAPT2_BIN="$(command -v aapt2 || true)"
if [[ -z "$AAPT2_BIN" ]]; then
  AAPT2_BIN="$(find "${ANDROID_HOME:-$HOME/androidDevTools}" -maxdepth 4 -name aapt2 2>/dev/null | sort -V | tail -n 1 || true)"
fi
if [[ -n "$AAPT2_BIN" && -x "$AAPT2_BIN" ]]; then
  BADGING="$("$AAPT2_BIN" dump badging "$APK_PATH" | awk 'NR==1{print}')"
  echo "Badging:      $BADGING"
fi

if [[ "$UPLOAD" -eq 1 ]]; then
  STAGE_DIR="$(mktemp -d)"
  trap 'rm -rf "$STAGE_DIR"' EXIT
  cp "$APK_PATH" "$STAGE_DIR/${APP}.apk"
  echo "Uploading ${APP}.apk to GitHub release v0-apks..."
  (cd "$ROOT" && gh release upload v0-apks "$STAGE_DIR/${APP}.apk" --clobber)
  echo "Uploaded ${APP}.apk ($NEW_VERSION, $APK_BYTES bytes) to v0-apks."
fi
