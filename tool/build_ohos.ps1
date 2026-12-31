# Builds the HarmonyOS core (`libconcord.so`) on Windows with the OpenHarmony native SDK.
#
#   pwsh -File tool/build_ohos.ps1            # arm64 -> target/dist-ohos/libconcord.so + dist.json
#   pwsh -File tool/build_ohos.ps1 -Target x86_64-unknown-linux-ohos -OutDir D:\out
#
# The native SDK is located through OHOS_SDK_NATIVE (the `native` directory itself), else
# OHOS_NDK_HOME (the OpenHarmony SDK directory that holds `native`), else DEVECO_SDK_HOME
# (the HarmonyOS SDK root), else the default DevEco Studio installation.
param(
    [string]$OutDir,
    [string]$Target = 'aarch64-unknown-linux-ohos'
)

$ErrorActionPreference = 'Stop'

$targets = @{
    'aarch64-unknown-linux-ohos' = @{ ClangTarget = 'aarch64-linux-ohos'; Dir = 'dist-ohos' }
    'x86_64-unknown-linux-ohos'  = @{ ClangTarget = 'x86_64-linux-ohos';  Dir = 'dist-ohos-x64' }
}
if (-not $targets.ContainsKey($Target)) {
    throw "Unsupported target: $Target. Supported: $($targets.Keys -join ', ')."
}
$spec = $targets[$Target]
if (-not $OutDir) {
    $OutDir = Join-Path $PSScriptRoot "..\target\$($spec.Dir)"
}

function Find-NativeSdk {
    $candidates = @()
    if ($env:OHOS_SDK_NATIVE) { $candidates += $env:OHOS_SDK_NATIVE }
    if ($env:OHOS_NDK_HOME) { $candidates += (Join-Path $env:OHOS_NDK_HOME 'native') }
    if ($env:DEVECO_SDK_HOME) { $candidates += (Join-Path $env:DEVECO_SDK_HOME 'default\openharmony\native') }
    $candidates += 'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native'
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'llvm\bin\clang.exe')) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    throw 'OpenHarmony native SDK not found. Set OHOS_SDK_NATIVE to <sdk>/native.'
}

$ndk = Find-NativeSdk
$sdk = Split-Path -Parent $ndk
$workspace = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$toolchainDir = Join-Path $workspace "target\ohos-toolchain-$($spec.ClangTarget)"
New-Item -ItemType Directory -Force -Path $toolchainDir | Out-Null

# The NDK ships `<triple>-clang` as a /bin/sh script, which Windows cannot run.
# Wrap clang.exe with the flags that script passes, so `cc` and rustc can call it as a compiler
# and as the linker.
$clangFlags = "--target=$($spec.ClangTarget) --sysroot=`"$ndk\sysroot`" -D__MUSL__"
$wrappers = @{
    'clang.cmd'   = "@echo off`r`n`"$ndk\llvm\bin\clang.exe`" $clangFlags %*`r`n"
    'clangxx.cmd' = "@echo off`r`n`"$ndk\llvm\bin\clang++.exe`" $clangFlags %*`r`n"
}
foreach ($name in $wrappers.Keys) {
    Set-Content -LiteralPath (Join-Path $toolchainDir $name) -Value $wrappers[$name] -Encoding ascii -NoNewline
}

$env:OHOS_SDK_NATIVE = $ndk
$env:OHOS_NDK_HOME = $sdk
$env:CMAKE_TOOLCHAIN_FILE = Join-Path $ndk 'build\cmake\ohos.toolchain.cmake'
$env:CMAKE_GENERATOR = 'Ninja'
$env:LIBCLANG_PATH = Join-Path $ndk 'llvm\bin'
# bindgen splits this with shell quoting rules: backslashes would be eaten as escapes.
$env:BINDGEN_EXTRA_CLANG_ARGS = "--target=$($spec.ClangTarget) --sysroot=$($ndk.Replace('\', '/'))/sysroot -D__MUSL__"

$envSuffix = $Target.Replace('-', '_')
$clang = Join-Path $toolchainDir 'clang.cmd'
$clangxx = Join-Path $toolchainDir 'clangxx.cmd'
[Environment]::SetEnvironmentVariable("CC_$envSuffix", $clang)
[Environment]::SetEnvironmentVariable("CXX_$envSuffix", $clangxx)
[Environment]::SetEnvironmentVariable("AR_$envSuffix", (Join-Path $ndk 'llvm\bin\llvm-ar.exe'))
[Environment]::SetEnvironmentVariable("CARGO_TARGET_$($envSuffix.ToUpperInvariant())_LINKER", $clang)
# BoringSSL is C++ and OHOS links libc++_shared, not GNU libstdc++ (boring-sys assumes the latter).
$env:BORING_BSSL_RUST_CPPLIB = 'c++_shared'

$cmakeBin = Join-Path $ndk 'build-tools\cmake\bin'
if (Test-Path -LiteralPath (Join-Path $cmakeBin 'ninja.exe')) {
    $env:PATH = "$cmakeBin;$env:PATH"
}

Push-Location $workspace
try {
    & cargo run --locked -p xtask -- dist --target $Target --out $OutDir
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Pop-Location
}