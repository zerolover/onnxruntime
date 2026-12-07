#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/config/ort-version.env"

SRC_PARENT="$ROOT_DIR/src"
SRC_DIR="$SRC_PARENT/onnxruntime-${ORT_VERSION}"
ARCHIVE_PATH="$ROOT_DIR/${ORT_ARCHIVE_NAME}"

mkdir -p "$SRC_PARENT"

if [[ -f "$SRC_DIR/VERSION_NUMBER" ]]; then
  echo "==> Source already prepared at $SRC_DIR"
  exit 0
fi

fetch_from_intel_git() {
  echo "==> Fetching ORT commit ${ORT_COMMIT} from ${ORT_GIT_URL}..."
  rm -rf "$SRC_DIR"
  mkdir -p "$SRC_DIR"
  git -C "$SRC_DIR" init -q
  git -C "$SRC_DIR" remote add origin "$ORT_GIT_URL"
  git -C "$SRC_DIR" fetch --depth 1 origin "$ORT_COMMIT"
  git -C "$SRC_DIR" -c advice.detachedHead=false checkout --detach FETCH_HEAD
  local actual_commit
  actual_commit="$(git -C "$SRC_DIR" rev-parse HEAD)"
  if [[ "$actual_commit" != "$ORT_COMMIT" ]]; then
    echo "ERROR: Commit mismatch! expected=$ORT_COMMIT actual=$actual_commit" >&2
    return 1
  fi
}

fetch_from_archive() {
  if [[ ! -f "$ARCHIVE_PATH" ]]; then
    if [[ -n "${ORT_SOURCE_URL:-}" ]]; then
      echo "==> Downloading ${ORT_ARCHIVE_NAME} from ORT_SOURCE_URL..."
      curl -fL --retry 3 --retry-delay 3 -o "$ARCHIVE_PATH" "$ORT_SOURCE_URL"
    elif command -v rclone >/dev/null 2>&1 && [[ -n "${ORT_RCLONE_REMOTE:-}" ]]; then
      echo "==> Fetching ${ORT_ARCHIVE_NAME} via rclone from ${ORT_RCLONE_REMOTE}..."
      rclone copyto --progress "${ORT_RCLONE_REMOTE}/${ORT_ARCHIVE_NAME}" "$ARCHIVE_PATH"
    else
      return 1
    fi
  fi

  echo "==> Verifying SHA-256..."
  local actual_sha256
  actual_sha256="$(sha256sum "$ARCHIVE_PATH" | awk '{print $1}')"
  if [[ "$actual_sha256" != "$ORT_ARCHIVE_SHA256" ]]; then
    echo "ERROR: SHA-256 mismatch! expected=$ORT_ARCHIVE_SHA256 actual=$actual_sha256" >&2
    return 1
  fi

  echo "==> Extracting ${ORT_ARCHIVE_NAME}..."
  rm -rf "$SRC_DIR"
  mkdir -p "$SRC_DIR"
  tar -xzf "$ARCHIVE_PATH" -C "$SRC_DIR" --strip-components=1
}

if ! fetch_from_intel_git; then
  echo "WARN: Git fetch from ${ORT_GIT_URL} failed; trying archive fallback..." >&2
  rm -rf "$SRC_DIR"
  if ! fetch_from_archive; then
    echo "ERROR: Failed to obtain ORT source from both ${ORT_GIT_URL} and archive fallback." >&2
    exit 1
  fi
fi

echo "==> Applying patches..."
for p in "$ROOT_DIR"/patches/*.patch; do
  [[ -e "$p" ]] || continue
  echo "    applying $(basename "$p")"
  patch -d "$SRC_DIR" -p1 < "$p"
done

echo "==> Source ready at $SRC_DIR (version $(cat "$SRC_DIR/VERSION_NUMBER"))"
