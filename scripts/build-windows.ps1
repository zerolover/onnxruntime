$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$EnvFile = Join-Path $RootDir "config\ort-version.env"

$Cfg = @{}
Get-Content $EnvFile | ForEach-Object {
    if ($_ -match '^([^#=]+)=(.*)$') {
        $Cfg[$matches[1].Trim()] = $matches[2].Trim()
    }
}

$OrtVersion = $Cfg["ORT_VERSION"]
$OrtGitUrl = $Cfg["ORT_GIT_URL"]
$OrtCommit = $Cfg["ORT_COMMIT"]
$ArchiveName = $Cfg["ORT_ARCHIVE_NAME"]
$ExpectedSha = $Cfg["ORT_ARCHIVE_SHA256"].ToLowerInvariant()

$SrcParent = Join-Path $RootDir "src"
$SrcDir = Join-Path $SrcParent "onnxruntime-$OrtVersion"
$ArchivePath = Join-Path $RootDir $ArchiveName
$BuildDir = Join-Path $RootDir "build\windows"
$DistDir = Join-Path $RootDir "dist"
$OpsConfig = Join-Path $RootDir "config\required_operators.config"
$PatchesDir = Join-Path $RootDir "patches"

New-Item -ItemType Directory -Force -Path $SrcParent | Out-Null

if (-not (Test-Path (Join-Path $SrcDir "VERSION_NUMBER"))) {
    $FetchedFromGit = $false
    try {
        Write-Host "==> Fetching ORT commit $OrtCommit from $OrtGitUrl..."
        if (Test-Path $SrcDir) { Remove-Item -Recurse -Force $SrcDir }
        New-Item -ItemType Directory -Force -Path $SrcDir | Out-Null
        git -C $SrcDir init -q
        if ($LASTEXITCODE -ne 0) { throw "git init failed" }
        git -C $SrcDir remote add origin $OrtGitUrl
        if ($LASTEXITCODE -ne 0) { throw "git remote add failed" }
        git -C $SrcDir fetch --depth 1 origin $OrtCommit
        if ($LASTEXITCODE -ne 0) { throw "git fetch failed" }
        git -C $SrcDir -c advice.detachedHead=false checkout --detach FETCH_HEAD
        if ($LASTEXITCODE -ne 0) { throw "git checkout failed" }
        $ActualCommit = (git -C $SrcDir rev-parse HEAD).Trim()
        if ($ActualCommit -ne $OrtCommit) { throw "Commit mismatch: $ActualCommit != $OrtCommit" }
        $FetchedFromGit = $true
    } catch {
        Write-Warning "Git fetch from $OrtGitUrl failed ($_); trying archive fallback..."
        if (Test-Path $SrcDir) { Remove-Item -Recurse -Force $SrcDir }
    }

    if (-not $FetchedFromGit) {
        if (-not (Test-Path $ArchivePath)) {
            if (-not $env:ORT_SOURCE_URL) {
                throw "Failed to fetch from $OrtGitUrl, and neither $ArchivePath nor ORT_SOURCE_URL is available."
            }
            Write-Host "==> Downloading $ArchiveName..."
            curl.exe -fL --retry 3 --retry-delay 3 -o $ArchivePath $env:ORT_SOURCE_URL
            if ($LASTEXITCODE -ne 0) { throw "curl download failed" }
        }

        $ActualSha = (Get-FileHash -Algorithm SHA256 $ArchivePath).Hash.ToLowerInvariant()
        if ($ActualSha -ne $ExpectedSha) {
            throw "SHA-256 mismatch! expected=$ExpectedSha actual=$ActualSha"
        }

        Write-Host "==> Extracting $ArchiveName..."
        if (Test-Path $SrcDir) { Remove-Item -Recurse -Force $SrcDir }
        New-Item -ItemType Directory -Force -Path $SrcDir | Out-Null
        tar -xzf $ArchivePath -C $SrcDir --strip-components=1
        if ($LASTEXITCODE -ne 0) { throw "tar extraction failed" }

        # Isolate extracted tree from parent repo so `git apply` cannot escape upward.
        git -C $SrcDir init -q
        if ($LASTEXITCODE -ne 0) { throw "git init after tar failed" }
    }

    if (Test-Path $PatchesDir) {
        Get-ChildItem (Join-Path $PatchesDir "*.patch") | Sort-Object Name | ForEach-Object {
            Write-Host "    applying $($_.Name)"
            git -C $SrcDir apply $_.FullName
            if ($LASTEXITCODE -ne 0) { throw "patch failed: $($_.Name)" }
        }
    }
}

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

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
$OutDll = Join-Path $DistDir "texocr_ort.dll"
$BuiltDll = Join-Path $BuildDir "Release\onnxruntime.dll"
if (-not (Test-Path $BuiltDll)) {
    $BuiltDll = Join-Path $BuildDir "Release\Release\onnxruntime.dll"
}
Copy-Item $BuiltDll $OutDll -Force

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
