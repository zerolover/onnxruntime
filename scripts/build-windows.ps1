$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$SrcDir = Join-Path $RootDir "src\onnxruntime"
$BuildDir = Join-Path $RootDir "build\onnxruntime-windows"
$DistDir = Join-Path $RootDir "dist"
$LibDir = Join-Path $DistDir "libs"
$OpsConfig = Join-Path $RootDir "config\required_operators.config"

$env:CC = "cl.exe"
$env:CXX = "cl.exe"

Push-Location $SrcDir
try {
    & python tools\ci_build\build.py `
        --build_dir $BuildDir `
        --config Release `
        --build_shared_lib `
        --cmake_generator Ninja `
        --parallel 0 `
        --skip_submodule_sync `
        --skip_tests `
        --compile_no_warning_as_error `
        --enable_lto `
        --include_ops_by_config $OpsConfig `
        --cmake_extra_defines onnxruntime_BUILD_UNIT_TESTS=OFF CMAKE_POLICY_VERSION_MINIMUM=3.5 FETCHCONTENT_TRY_FIND_PACKAGE_MODE=NEVER CMAKE_C_COMPILER=cl.exe CMAKE_CXX_COMPILER=cl.exe CMAKE_C_FLAGS=/FS CMAKE_CXX_FLAGS=/FS
    if ($LASTEXITCODE -ne 0) { throw "ORT Windows build failed" }
} finally {
    Pop-Location
}

New-Item -ItemType Directory -Force -Path $LibDir | Out-Null
$OutDll = Join-Path $LibDir "onnxruntime.dll"
$BuiltDll = Join-Path $BuildDir "Release\onnxruntime.dll"
if (-not (Test-Path $BuiltDll)) {
    $BuiltDll = Join-Path $BuildDir "Release\Release\onnxruntime.dll"
}
Copy-Item $BuiltDll $OutDll -Force
Copy-Item ([System.IO.Path]::ChangeExtension($BuiltDll, ".lib")) (Join-Path $LibDir "onnxruntime.lib") -Force

$IncludeDir = Join-Path $DistDir "include"
New-Item -ItemType Directory -Force -Path $IncludeDir | Out-Null
Copy-Item (Join-Path $SrcDir "include\onnxruntime\core\session\onnxruntime_*.h") $IncludeDir -Force
Copy-Item (Join-Path $SrcDir "include\onnxruntime\core\providers\cpu\cpu_provider_factory.h") $IncludeDir -Force

$Size = (Get-Item $OutDll).Length
Write-Host "==> Built: $OutDll ($Size bytes)"

if (Get-Command dumpbin.exe -ErrorAction SilentlyContinue) {
    Write-Host "==> DLL dependents:"
    & dumpbin.exe /dependents $OutDll
}

Write-Host "==> Running C API smoke test..."
$SmokeExe = Join-Path $BuildDir "smoke_test.exe"
$SmokeObj = Join-Path $BuildDir "smoke_test.obj"
cl.exe /nologo /O2 "/Fo:$SmokeObj" (Join-Path $RootDir "scripts\smoke_test.c") "/Fe:$SmokeExe"
if ($LASTEXITCODE -ne 0) { throw "smoke_test.c compile failed" }
& $SmokeExe $OutDll
if ($LASTEXITCODE -ne 0) { throw "smoke_test.exe failed" }
Remove-Item $SmokeExe, $SmokeObj -Force -ErrorAction SilentlyContinue
