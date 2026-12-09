#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SRC_DIR="$ROOT_DIR/src/onnxruntime"
ORT_VERSION="$(<"$SRC_DIR/VERSION_NUMBER")"
BUILD_DIR="$ROOT_DIR/build/onnxruntime-linux"
DIST_DIR="$ROOT_DIR/dist"
LIB_DIR="$DIST_DIR/libs"
OPS_CONFIG="$ROOT_DIR/config/required_operators.config"

PYTHON_BIN=python3
if grep -Eq '^ID="?almalinux"?$' /etc/os-release; then
  if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
    dnf install -y python3.11 python3.11-pip
    PYTHON_BIN=python3.11
  fi

  # The AlmaLinux images ship a CMake built without HTTPS support.
  "$PYTHON_BIN" -m pip install 'cmake==3.31.10' flatbuffers
elif ! "$PYTHON_BIN" -c 'import flatbuffers' >/dev/null 2>&1; then
  "$PYTHON_BIN" -m pip install --no-cache-dir flatbuffers
fi
PYTHON_BIN="$(command -v "$PYTHON_BIN")"

export CC=gcc CXX=g++
SECTION_FLAGS="-ffunction-sections -fdata-sections"
LINKER_FLAGS="-fuse-ld=gold -Wl,--icf=safe -flto=2 -Wl,--gc-sections -Wl,-z,noexecstack"

EXTRA_DEFINES=(
  "onnxruntime_BUILD_UNIT_TESTS=OFF"
  "CMAKE_POLICY_VERSION_MINIMUM=3.5"
  "FETCHCONTENT_TRY_FIND_PACKAGE_MODE=NEVER"
  "Python_EXECUTABLE=${PYTHON_BIN}"
  "Python3_EXECUTABLE=${PYTHON_BIN}"
  "CMAKE_C_FLAGS=${SECTION_FLAGS}"
  "CMAKE_CXX_FLAGS=${SECTION_FLAGS}"
  "CMAKE_SHARED_LINKER_FLAGS=${LINKER_FLAGS}"
)

if [[ -f "$BUILD_DIR/Release/build.ninja" ]]; then
  EXTRA_DEFINES+=("FETCHCONTENT_FULLY_DISCONNECTED=ON")
fi

cd "$SRC_DIR"
"$PYTHON_BIN" tools/ci_build/build.py \
  --build_dir "$BUILD_DIR" \
  --config Release \
  --build_shared_lib \
  --cmake_generator Ninja \
  --parallel "$(nproc)" \
  --skip_submodule_sync \
  --skip_tests \
  --enable_lto \
  --allow_running_as_root \
  --compile_no_warning_as_error \
  --include_ops_by_config "$OPS_CONFIG" \
  --cmake_extra_defines "${EXTRA_DEFINES[@]}"

mkdir -p "$LIB_DIR"
OUT_SO="$LIB_DIR/libonnxruntime.so.${ORT_VERSION}"
cp -P "$BUILD_DIR/Release/libonnxruntime.so.${ORT_VERSION}" \
  "$BUILD_DIR/Release/libonnxruntime.so.1" \
  "$BUILD_DIR/Release/libonnxruntime.so" \
  "$LIB_DIR/"
strip --strip-unneeded "$OUT_SO"

echo "==> Built: $OUT_SO ($(stat -c '%s' "$OUT_SO") bytes)"
echo "==> ldd:"
ldd "$OUT_SO"

echo "==> GNU_STACK check:"
GNU_STACK_LINE="$(readelf -lW "$OUT_SO" | awk '/GNU_STACK/')"
echo "$GNU_STACK_LINE"
if [[ "$GNU_STACK_LINE" == *RWE* ]]; then
  echo "ERROR: Executable stack (RWE) detected in $OUT_SO!" >&2
  exit 1
fi

check_symbol_version() {
  local family="$1" limit="$2" found
  found="$(sed -nE "s/.*\b${family}_([0-9]+\.[0-9]+(\.[0-9]+)?).*/\1/p" | sort -V | tail -n 1)"
  echo "==> Max $family symbol version: ${found:-none}"
  if [[ -n "$limit" && -n "$found" &&
        "$(printf '%s\n%s\n' "$limit" "$found" | sort -V | tail -n 1)" != "$limit" ]]; then
    echo "ERROR: $family symbol $found exceeds MAX_${family}_VERSION=$limit" >&2
    exit 1
  fi
}

DYNAMIC_SYMBOLS="$(objdump -T "$OUT_SO")"
check_symbol_version GLIBC "${MAX_GLIBC_VERSION:-}" <<< "$DYNAMIC_SYMBOLS"
check_symbol_version GLIBCXX "${MAX_GLIBCXX_VERSION:-}" <<< "$DYNAMIC_SYMBOLS"

echo "==> Running C API smoke test..."
SMOKE_BIN="$BUILD_DIR/smoke_test"
"${CC}" -O2 "$ROOT_DIR/scripts/smoke_test.c" -ldl -o "$SMOKE_BIN"
"$SMOKE_BIN" "$LIB_DIR/libonnxruntime.so"
rm -f "$SMOKE_BIN"

mkdir -p "$DIST_DIR/include"
cp "$SRC_DIR/include/onnxruntime/core/session/"onnxruntime_*.h \
  "$SRC_DIR/include/onnxruntime/core/providers/cpu/cpu_provider_factory.h" \
  "$DIST_DIR/include/"
