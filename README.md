# texocr-ort

Trimmed, LTO + ICF optimized ONNX Runtime (`v1.22.0`, `ORT_API_VERSION=22`) shared library builds for **TeXOCR**.

## Structure

- `config/ort-version.env` — pinned ORT version, commit SHA, and source archive SHA-256.
- `config/required_operators.config` — operator allowlist extracted from both raw and `ORT_ENABLE_ALL`-optimized encoder/decoder ONNX graphs.
- `patches/` — minimal build compatibility patches (`eigen` archive SHA-1 update, GCC `<cstdint>` include).
- `scripts/` — cross-platform build scripts (`build-linux.sh`, `build-macos.sh`, `build-windows.ps1`) and C API smoke test (`smoke_test.c`).
- `.github/workflows/release.yml` — builds Linux `x86_64`, Windows `x86_64`, macOS `arm64` & `x86_64`, verifies `OrtGetApiBase()->GetApi(22)`, and publishes Release artifacts with `SHA256SUMS.txt`.

## GitHub Actions Setup

By default, CI fetches the pinned `v1.22.0` commit (`f217402897f40ebba457e2421bc0a4702771968e`) directly from `https://github.com/intel/onnxruntime.git` with zero extra secrets.

Optionally, you can set **`ORT_SOURCE_URL`** (Repository Secret or Variable) to the HTTPS download URL of `onnxruntime-v1.22.0-f2174028.tar.gz` (SHA-256: `9596d3f3adc935de0e3c1489c7c54b960232617db6e41ef919faec734393a89d`) as an archive fallback, then either:

1. Run **Actions -> Build & Release texocr-ort -> Run workflow** to build and verify workflow artifacts without publishing a Release.
2. Push a tag such as `v1.22.0-texocr.1` to publish a GitHub Release with all 4 platform archives and `SHA256SUMS.txt`.

## Local Usage

```bash
export ORT_RCLONE_REMOTE=r2:dolphins/texsnap   # or export ORT_SOURCE_URL=https://...
./scripts/prepare-source.sh
./scripts/build-linux.sh
```

## Cross-Platform Operator Check Note

`config/required_operators.config` was extracted on Linux `x86_64` from both raw models and `ORT_ENABLE_ALL`-optimized graphs.

- **Windows `x64` / macOS `x86_64`**: Same `x86_64` CPU EP graph fusions; no separate extraction normally needed.
- **macOS `arm64` (Apple Silicon) or new model versions**: Run the snippet below with official `onnxruntime==1.22.0` to verify no extra `(domain, op_type)` is emitted by `ORT_ENABLE_ALL`. If any new op appears, merge the union into `config/required_operators.config` (one shared config for all platforms).

```python
import onnx, onnxruntime as ort

for name in ["encoder", "decoder"]:
    so = ort.SessionOptions()
    so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    so.optimized_model_filepath = f"{name}.opt.onnx"
    ort.InferenceSession(f"models/{name}.onnx", sess_options=so, providers=["CPUExecutionProvider"])
    m = onnx.load(f"{name}.opt.onnx", load_external_data=False)
    print(name, sorted({(n.domain or "ai.onnx", n.op_type) for n in m.graph.node}))
```
