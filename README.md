# ONNX Runtime SDK

Reduced-operator ONNX Runtime shared libraries for Linux, macOS, and Windows. The default build uses ONNX Runtime `1.22.2` with C API `22`.

## Structure

- `config/required_operators.config` — operator allowlist for reduced builds.
- `scripts/` — cross-platform build scripts (`build-linux.sh`, `build-macos.sh`, `build-windows.ps1`) and C API smoke test (`smoke_test.c`).
- `.github/workflows/release.yml` — builds Linux `x86_64`, Windows `x86_64`, macOS `arm64` & `x86_64`, verifies `OrtGetApiBase()->GetApi(22)`, and uploads each platform SDK separately.

## GitHub Actions Setup

CI shallow-clones `https://github.com/microsoft/onnxruntime.git` into `src/onnxruntime`. The archive version comes from the checkout's `VERSION_NUMBER` file.

Run **Actions → Build ONNX Runtime → Run workflow** and enter the ONNX Runtime branch. The default is `rel-1.22.2`, which builds `1.22.2`. Download the archive for your platform from the workflow run's **Artifacts** section.

## C and C++ development files

Each platform SDK is uploaded as `onnxruntime-<platform>-<arch>-<version>.tar.xz`. Extract it to get the C and C++ headers in `include/` and the platform libraries in `libs/`.

- **Linux** ships `libonnxruntime.so.<version>` and its two symlinks, `libonnxruntime.so.1` and `libonnxruntime.so`.
- **macOS** ships `libonnxruntime.dylib` in each architecture archive.
- **Windows** ships `onnxruntime.dll` and the `onnxruntime.lib` import library.

## Local Usage

```bash
git clone --depth=1 --branch rel-1.22.2 https://github.com/microsoft/onnxruntime.git src/onnxruntime
./scripts/build-linux.sh
```

## Operator allowlist

The build scripts pass `config/required_operators.config` to ONNX Runtime with `--include_ops_by_config`. The list covers operators from the original ONNX graphs and the graphs produced with `ORT_ENABLE_ALL`, so the library can load and optimize the models at session creation.

### Cross-platform operator check

The allowlist was checked on Linux `x86_64` with the CPU execution provider. Recheck on the target architecture, especially macOS `arm64`, or when changing models or runtime versions. Add any missing operators to `config/required_operators.config` under their domain and opset.

Run this from the project root with one or more ONNX model paths. Keep any external data files next to their model. The example uses the full ONNX Runtime 1.22.1 Python package, which is available on PyPI.

```bash
uv run --no-project --with onnx --with 'onnxruntime==1.22.1' python - path/to/model.onnx <<'PY'
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

import onnx
import onnxruntime as ort

required = set()
with TemporaryDirectory() as tmp:
    optimized = Path(tmp) / "optimized.onnx"
    for model in sys.argv[1:]:
        options = ort.SessionOptions()
        options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
        options.optimized_model_filepath = str(optimized)
        ort.InferenceSession(model, sess_options=options, providers=["CPUExecutionProvider"])
        for path in (model, optimized):
            graph = onnx.load(path, load_external_data=False).graph
            required.update((node.domain or "ai.onnx", node.op_type) for node in graph.node)
print(sorted(required))
PY
```
