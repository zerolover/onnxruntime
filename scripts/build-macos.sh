#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ARCH="${1:-$(uname -m)}"
case "$ARCH" in
  arm64|aarch64) OSX_ARCH="arm64" ;;
  x86_64|amd64) OSX_ARCH="x86_64" ;;
  *)
    echo "Unsupported macOS arch: $ARCH (expected arm64 or x86_64)" >&2
    exit 1
    ;;
esac

DEPLOY_TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}"
SRC_DIR="$ROOT_DIR/src/onnxruntime"
ORT_VERSION="$(<"$SRC_DIR/VERSION_NUMBER")"
BUILD_DIR="$ROOT_DIR/build/onnxruntime-macos-${OSX_ARCH}"
DIST_DIR="$ROOT_DIR/dist"
LIB_DIR="$DIST_DIR/libs"
OPS_CONFIG="$ROOT_DIR/config/required_operators.config"
NPROC="$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"

if ! python3 -c "import flatbuffers" >/dev/null 2>&1; then
  if command -v uv >/dev/null 2>&1; then
    VENV_DIR="$ROOT_DIR/.venv"
    if [[ ! -x "$VENV_DIR/bin/python3" ]]; then
      echo "==> Bootstrapping Python 3.12 venv with flatbuffers..."
      uv venv --python 3.12 "$VENV_DIR"
    fi
    uv pip install --python "$VENV_DIR/bin/python" flatbuffers
    export PATH="$VENV_DIR/bin:$PATH"
  else
    echo "ERROR: Python module 'flatbuffers' is required (pip install flatbuffers or install uv)." >&2
    exit 1
  fi
fi

PYTHON_BIN="$(command -v python3)"

EXTRA_DEFINES=(
  "onnxruntime_BUILD_UNIT_TESTS=OFF"
  "CMAKE_POLICY_VERSION_MINIMUM=3.5"
  "FETCHCONTENT_TRY_FIND_PACKAGE_MODE=NEVER"
  "Python_EXECUTABLE=${PYTHON_BIN}"
  "Python3_EXECUTABLE=${PYTHON_BIN}"
)

EXTRA_BUILD_FLAGS=()
if [[ "$OSX_ARCH" == "x86_64" ]]; then
  # Avoid ARM64 KleidiAI compiler-flag probe when cross-compiling x86_64 on Apple Silicon.
  EXTRA_BUILD_FLAGS+=("--no_kleidiai")
fi

cd "$SRC_DIR"
./build.sh \
  --build_dir "$BUILD_DIR" \
  --config Release \
  --build_shared_lib \
  --cmake_generator Ninja \
  --parallel "$NPROC" \
  --skip_submodule_sync \
  --skip_tests \
  --compile_no_warning_as_error \
  --enable_lto \
  --osx_arch "$OSX_ARCH" \
  --apple_deploy_target "$DEPLOY_TARGET" \
  --include_ops_by_config "$OPS_CONFIG" \
  ${EXTRA_BUILD_FLAGS[@]+"${EXTRA_BUILD_FLAGS[@]}"} \
  --cmake_extra_defines "${EXTRA_DEFINES[@]}"

mkdir -p "$LIB_DIR"
OUT_DYLIB="$LIB_DIR/libonnxruntime.dylib"
cp "$BUILD_DIR/Release/libonnxruntime.${ORT_VERSION}.dylib" "$OUT_DYLIB"
strip -x "$OUT_DYLIB"
install_name_tool -id "@rpath/libonnxruntime.dylib" "$OUT_DYLIB"
codesign --force -s - "$OUT_DYLIB"

echo "==> Built: $OUT_DYLIB ($(stat -f '%z' "$OUT_DYLIB") bytes)"
echo "==> Arch check:"
lipo -info "$OUT_DYLIB"
lipo -info "$OUT_DYLIB" | grep -q "$OSX_ARCH"

echo "==> Install name check:"
otool -D "$OUT_DYLIB"
otool -D "$OUT_DYLIB" | grep -Fxq '@rpath/libonnxruntime.dylib'

echo "==> Deployment target check (expected minos ${DEPLOY_TARGET}):"
MINOS_VAL="$(otool -l "$OUT_DYLIB" | awk '/minos/ {print $2; exit}')"
echo "    detected minos=${MINOS_VAL:-unknown}"
if [[ -z "$MINOS_VAL" || "$(printf '%s\n%s\n' "$DEPLOY_TARGET" "$MINOS_VAL" | sort -V | tail -n 1)" != "$DEPLOY_TARGET" ]]; then
  echo "ERROR: Deployment target minos ($MINOS_VAL) exceeds $DEPLOY_TARGET" >&2
  exit 1
fi

echo "==> Linked libraries check:"
OTOOL_OUT="$(otool -L "$OUT_DYLIB")"
echo "$OTOOL_OUT"
if echo "$OTOOL_OUT" | grep -qE '/opt/homebrew|/usr/local'; then
  echo "ERROR: Unexpected Homebrew/local library dependency in $OUT_DYLIB!" >&2
  exit 1
fi

echo "==> Compiling C API smoke test..."
SMOKE_BIN="$BUILD_DIR/smoke_test"
cc -arch "$OSX_ARCH" -O2 "$ROOT_DIR/scripts/smoke_test.c" -o "$SMOKE_BIN"

HOST_ARCH="$(uname -m)"
if [[ "$OSX_ARCH" == "$HOST_ARCH" ]] || arch -"$OSX_ARCH" /usr/bin/true >/dev/null 2>&1; then
  echo "==> Running C API smoke test ($OSX_ARCH)..."
  "$SMOKE_BIN" "$OUT_DYLIB"
else
  echo "WARN: Host ($HOST_ARCH) cannot execute $OSX_ARCH binary (Rosetta unavailable); skipping execution."
fi
rm -f "$SMOKE_BIN"

mkdir -p "$DIST_DIR/include"
cp "$SRC_DIR/include/onnxruntime/core/session/"onnxruntime_*.h \
  "$SRC_DIR/include/onnxruntime/core/providers/cpu/cpu_provider_factory.h" \
  "$DIST_DIR/include/"
