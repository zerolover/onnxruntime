#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/config/ort-version.env"

SRC_DIR="$ROOT_DIR/src/onnxruntime-${ORT_VERSION}"
BUILD_DIR="$ROOT_DIR/build/linux"
DIST_DIR="$ROOT_DIR/dist"
OPS_CONFIG="$ROOT_DIR/config/required_operators.config"
NPROC="$(nproc 2>/dev/null || echo 8)"

if [[ ! -d "$SRC_DIR" ]]; then
  "$ROOT_DIR/scripts/prepare-source.sh"
fi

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

# Pair compiler and linker explicitly: never mix GCC LTO with ld.lld.
# Also require Clang >= 16 when pairing Clang + lld because ORT's CMake enables
# AVX-NE-CONVERT (cvtfp16Avx.S) whenever CXX_COMPILER_VERSION >= 13.1.
SECTION_FLAGS="-ffunction-sections -fdata-sections"
CLANG_MAJOR=""
if command -v clang++ >/dev/null 2>&1; then
  CLANG_MAJOR="$(clang++ -dumpversion 2>/dev/null | cut -d. -f1 || true)"
fi
if [[ -n "$CLANG_MAJOR" && "$CLANG_MAJOR" -ge 16 ]] && command -v clang >/dev/null 2>&1 && command -v ld.lld >/dev/null 2>&1; then
  export CC="${CC:-clang}"
  export CXX="${CXX:-clang++}"
  LINKER_FLAGS="-fuse-ld=lld -Wl,--icf=safe -Wl,--threads=2 -Wl,--gc-sections -Wl,-z,noexecstack"
elif command -v ld.gold >/dev/null 2>&1; then
  export CC="${CC:-gcc}"
  export CXX="${CXX:-g++}"
  LINKER_FLAGS="-fuse-ld=gold -Wl,--icf=safe -flto=2 -Wl,--gc-sections -Wl,-z,noexecstack"
else
  export CC="${CC:-gcc}"
  export CXX="${CXX:-g++}"
  LINKER_FLAGS="-flto=2 -Wl,--gc-sections -Wl,-z,noexecstack"
fi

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

if command -v ccache >/dev/null 2>&1; then
  EXTRA_DEFINES+=("CMAKE_CXX_COMPILER_LAUNCHER=ccache" "CMAKE_C_COMPILER_LAUNCHER=ccache")
fi

if [[ -f "$BUILD_DIR/Release/build.ninja" ]]; then
  EXTRA_DEFINES+=("FETCHCONTENT_FULLY_DISCONNECTED=ON")
fi

EXTRA_BUILD_FLAGS=()
if [[ "$(id -u)" -eq 0 ]]; then
  EXTRA_BUILD_FLAGS+=("--allow_running_as_root")
fi

CMAKE_VER="$(cmake --version | awk 'NR==1 {print $3}')"
if [[ -n "$CMAKE_VER" && "$(printf '3.24.0\n%s\n' "$CMAKE_VER" | sort -V | head -n 1)" == "3.24.0" ]]; then
  EXTRA_BUILD_FLAGS+=("--compile_no_warning_as_error")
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
  --enable_lto \
  --include_ops_by_config "$OPS_CONFIG" \
  ${EXTRA_BUILD_FLAGS[@]+"${EXTRA_BUILD_FLAGS[@]}"} \
  --cmake_extra_defines "${EXTRA_DEFINES[@]}"

mkdir -p "$DIST_DIR"
OUT_SO="$DIST_DIR/libtexocr_ort.so"
cp "$BUILD_DIR/Release/libonnxruntime.so.${ORT_VERSION}" "$OUT_SO"
strip --strip-unneeded "$OUT_SO"

echo "==> Built: $OUT_SO ($(stat -c '%s' "$OUT_SO") bytes)"
echo "==> ldd:"
ldd "$OUT_SO"

if command -v readelf >/dev/null 2>&1; then
  echo "==> GNU_STACK check:"
  GNU_STACK_LINE="$(readelf -lW "$OUT_SO" | grep -E 'GNU_STACK' || true)"
  echo "$GNU_STACK_LINE"
  if echo "$GNU_STACK_LINE" | grep -q 'RWE'; then
    echo "ERROR: Executable stack (RWE) detected in $OUT_SO!" >&2
    exit 1
  fi
fi

if command -v objdump >/dev/null 2>&1; then
  MAX_FOUND_GLIBC="$(objdump -T "$OUT_SO" | grep -oE 'GLIBC_[0-9]+\.[0-9]+' | sed 's/GLIBC_//' | sort -V | tail -n 1 || true)"
  echo "==> Max GLIBC symbol version: ${MAX_FOUND_GLIBC:-none}"
  if [[ -n "${MAX_GLIBC_VERSION:-}" && -n "$MAX_FOUND_GLIBC" ]]; then
    if [[ "$(printf '%s\n%s\n' "$MAX_GLIBC_VERSION" "$MAX_FOUND_GLIBC" | sort -V | tail -n 1)" != "$MAX_GLIBC_VERSION" ]]; then
      echo "ERROR: GLIBC symbol $MAX_FOUND_GLIBC exceeds MAX_GLIBC_VERSION=$MAX_GLIBC_VERSION" >&2
      exit 1
    fi
  fi

  MAX_FOUND_GLIBCXX="$(objdump -T "$OUT_SO" | grep -oE 'GLIBCXX_[0-9]+\.[0-9]+(\.[0-9]+)?' | sed 's/GLIBCXX_//' | sort -V | tail -n 1 || true)"
  echo "==> Max GLIBCXX symbol version: ${MAX_FOUND_GLIBCXX:-none}"
  if [[ -n "${MAX_GLIBCXX_VERSION:-}" && -n "$MAX_FOUND_GLIBCXX" ]]; then
    if [[ "$(printf '%s\n%s\n' "$MAX_GLIBCXX_VERSION" "$MAX_FOUND_GLIBCXX" | sort -V | tail -n 1)" != "$MAX_GLIBCXX_VERSION" ]]; then
      echo "ERROR: GLIBCXX symbol $MAX_FOUND_GLIBCXX exceeds MAX_GLIBCXX_VERSION=$MAX_GLIBCXX_VERSION" >&2
      exit 1
    fi
  fi
fi

echo "==> Running C API smoke test..."
SMOKE_BIN="$BUILD_DIR/smoke_test"
"${CC}" -O2 "$ROOT_DIR/scripts/smoke_test.c" -ldl -o "$SMOKE_BIN"
"$SMOKE_BIN" "$OUT_SO"
rm -f "$SMOKE_BIN"
