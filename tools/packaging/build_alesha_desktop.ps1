<#
Build the independent Strata Alesha Windows NSIS installer on a Windows build runner.
Node 24.12, Rust/MSVC, Python and 7-Zip must already be available. EngineDir is the
verified output of build_alesha_engine.ps1; this step does not compile or run a model.
The pinned official installer supplies only the unchanged, verified Harness dependency.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$EngineDir,
    [string]$OutDir = 'out-alesha-desktop',
    [string]$Python = 'python',
    [string]$SevenZip = '7z'
)

$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
Set-Location -LiteralPath $Repo

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program failed with exit code $LASTEXITCODE" }
}

function Workspace-Path {
    param([string]$Path)
    $absolute = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $Repo $Path }))
    $prefix = $Repo.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if (-not $absolute.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Build path must stay inside this checkout: $absolute"
    }
    # Refuse a junction/symlink that could send staging or extraction into another installation.
    $ancestor = $absolute
    while ($ancestor -and $ancestor.Length -ge $Repo.Length) {
        if (Test-Path -LiteralPath $ancestor) {
            if ((Get-Item -LiteralPath $ancestor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Build path may not pass through a junction or symlink: $ancestor"
            }
        }
        $ancestor = [IO.Path]::GetDirectoryName($ancestor)
    }
    return $absolute
}

function Empty-Stage {
    param([string]$Path, [switch]$AllowIgnore)
    $absolute = Workspace-Path $Path
    if (Test-Path -LiteralPath $absolute) {
        $existing = @(Get-ChildItem -LiteralPath $absolute -Force | Where-Object { -not ($AllowIgnore -and $_.Name -eq '.gitignore') })
        if ($existing.Count) { throw "Staging must be empty; inspect it before retrying: $absolute" }
    }
    New-Item -ItemType Directory -Path $absolute -Force | Out-Null
    return $absolute
}

$engine = Workspace-Path $EngineDir
if (-not (Test-Path -LiteralPath (Join-Path $engine 'engine-component.json'))) { throw 'EngineDir must directly contain engine-component.json' }
$out = Empty-Stage $OutDir
$work = Empty-Stage '.alesha-desktop-build'
$resources = Workspace-Path 'app/desktop/src-tauri/resources'
$controlStage = Empty-Stage (Join-Path $resources 'control') -AllowIgnore
$nodeStage = Empty-Stage (Join-Path $resources 'node') -AllowIgnore
$harnessStage = Empty-Stage (Join-Path $resources 'harness') -AllowIgnore
$engineStage = Empty-Stage (Join-Path $resources 'engine-bundle') -AllowIgnore

if (-not (Get-Command $SevenZip -ErrorAction SilentlyContinue)) {
    $candidate = Join-Path $env:ProgramFiles '7-Zip/7z.exe'
    if (-not (Test-Path -LiteralPath $candidate)) { throw '7-Zip is required to inspect the pinned dependency and the produced installer' }
    $SevenZip = $candidate
}
Invoke-Checked $Python @('--version')
Invoke-Checked 'node' @('--version')
Invoke-Checked 'cargo' @('--version')
Invoke-Checked $Python @('tools/packaging/test_alesha_installer.py')
Invoke-Checked $Python @('tools/packaging/package_engine.py', '--verify', $engine)
$engineManifest = Get-Content -LiteralPath (Join-Path $engine 'engine-component.json') -Raw | ConvertFrom-Json
if ($engineManifest.id -ne 'strata-q4-lite' -or $engineManifest.shape -ne 'q4_lite' -or
    $engineManifest.platform -ne 'windows-x86_64' -or $engineManifest.backend -ne 'cuda' -or
    $engineManifest.local -ne $true -or $null -ne $engineManifest.signature) { throw 'Engine artifact is not the expected local Windows CUDA q4_lite component' }

# Fetch exactly the already released dependency, then authenticate the complete archive before extracting any bytes.
$dependencyUrl = 'https://github.com/Niko1221/Strata/releases/download/v0.2.29/Strata-0.2.29-windows-x64-setup.exe'
$dependencySha = 'ee51b93df5ef0d445b1226ab2429ac0eabbe085385381bc356b684cd36c72d29'
$dependencyBytes = 104398241
$dependency = Join-Path $work 'Strata-0.2.29-windows-x64-setup.exe'
Invoke-WebRequest -Uri $dependencyUrl -OutFile $dependency
if ((Get-Item -LiteralPath $dependency).Length -ne $dependencyBytes -or
    (Get-FileHash -LiteralPath $dependency -Algorithm SHA256).Hash.ToLowerInvariant() -ne $dependencySha) {
    throw 'Pinned Harness dependency archive size/SHA256 mismatch'
}
Invoke-Checked $Python @('tools/packaging/check_harness_bundle.py', '--platform', 'win32', $dependency)
$dependencyExtract = Empty-Stage (Join-Path $work 'dependency-extract')
Invoke-Checked $SevenZip @('x', '-y', $dependency, "-o$dependencyExtract", 'harness/*', '-r')
$extractedHarness = Join-Path $dependencyExtract 'harness'
if (-not (Test-Path -LiteralPath (Join-Path $extractedHarness 'BUNDLE.json'))) { throw 'The verified installer did not expose its Harness dependency' }
Invoke-Checked $Python @('tools/packaging/check_harness_bundle.py', '--platform', 'win32', $extractedHarness)
Get-ChildItem -LiteralPath $extractedHarness -Force | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $harnessStage -Recurse -Force }

# Every other executable/script comes from this fork or the hash-locked runtime recipe.
Invoke-Checked 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'app/desktop/scripts/fetch-node.ps1', '-Dest', $nodeStage)
Invoke-Checked $Python @('app/desktop/scripts/stage-control.py', '--out', $controlStage)
Invoke-Checked $Python @('app/desktop/scripts/stage-control.py', '--out', $controlStage, '--check')
$controlPython = Join-Path $controlStage 'python/python.exe'
Invoke-Checked $controlPython @('terminal/tools/test_qwen4_gsq_catalog.py')
Invoke-Checked $controlPython @('terminal/tools/test_setup_qwen4.py', 'GgufBuild')
Invoke-Checked $controlPython @('-m', 'unittest', 'discover', '-s', 'terminal/tests/terminal', '-p', 'test_alesha_shape_engine.py', '-v')
$bundledEngine = Empty-Stage (Join-Path $engineStage 'alesha-q4-sm86-cuda129')
Get-ChildItem -LiteralPath $engine -Force | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $bundledEngine -Recurse -Force }
Invoke-Checked $Python @('tools/packaging/package_engine.py', '--verify', $bundledEngine)
Invoke-Checked 'npm.cmd' @('--prefix', 'app/host', 'ci')
Invoke-Checked 'npm.cmd' @('--prefix', 'app/host', 'run', 'typecheck')
$hostTests = @(
    'app/host/tests/bundled-engine.test.mjs',
    'app/host/tests/platform-paths.test.mjs',
    'app/host/tests/alesha-model-reuse.test.mjs',
    'app/host/tests/alesha-gsq-catalog.test.mjs',
    'app/host/tests/alesha-preferred-model.test.mjs',
    'app/host/tests/qwen4-family.test.mjs',
    'app/host/tests/qwen4-ram-reserve.test.mjs'
)
Invoke-Checked 'node' (@('--test') + $hostTests)
Invoke-Checked 'npm.cmd' @('--prefix', 'app/host', 'run', 'build')
Invoke-Checked 'npm.cmd' @('--prefix', 'app/desktop', 'ci')

Push-Location -LiteralPath (Join-Path $Repo 'app/desktop')
try {
    # The tracked NSIS template uses the independent product, identifier and executable names from tauri.conf/Cargo.toml.
    Invoke-Checked 'cargo' @('test', '--manifest-path', 'src-tauri/Cargo.toml', 'alesha_profile')
    Invoke-Checked 'npx.cmd' @('--no-install', 'tauri', 'build', '--bundles', 'nsis')
} finally { Pop-Location }

$installerFolder = Join-Path $Repo 'app/desktop/src-tauri/target/release/bundle/nsis'
$installers = @(Get-ChildItem -LiteralPath $installerFolder -File -Filter '*-setup.exe')
if ($installers.Count -ne 1) { throw "Expected exactly one installer in $installerFolder" }
$desktopPackage = Get-Content -LiteralPath 'app/desktop/package.json' -Raw | ConvertFrom-Json
$installer = Join-Path $out ("Strata-Alesha-{0}-windows-x64-setup.exe" -f $desktopPackage.version)
Copy-Item -LiteralPath $installers[0].FullName -Destination $installer
Invoke-Checked $Python @('tools/packaging/check_harness_bundle.py', '--platform', 'win32', $installer)

# Exercise the actual NSIS payload without installing registry entries or starting an inference engine.
$smoke = Empty-Stage (Join-Path $work 'installer-smoke')
Invoke-Checked $SevenZip @('x', '-y', $installer, "-o$smoke")
$desktopExe = Join-Path $smoke 'strata-alesha-desktop.exe'
if (-not (Test-Path -LiteralPath $desktopExe)) { throw 'The installer has no independent desktop executable' }
$smokeReport = Join-Path $out 'desktop-self-test.json'
$oldEnvironment = @{}
foreach ($key in @('STRATA_ALESHA_HOME', 'STRATA_ALESHA_SHARED_ROOT', 'STRATA_NO_REPAIR_ACCESS')) { $oldEnvironment[$key] = [Environment]::GetEnvironmentVariable($key, 'Process') }
try {
    $env:STRATA_ALESHA_HOME = Workspace-Path (Join-Path $work 'smoke-state')
    $env:STRATA_ALESHA_SHARED_ROOT = Workspace-Path (Join-Path $work 'no-shared-models')
    $env:STRATA_NO_REPAIR_ACCESS = '1'
    $process = Start-Process -FilePath $desktopExe -ArgumentList ('--self-test="{0}"' -f $smokeReport) -WindowStyle Hidden -PassThru
    if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'Packaged desktop self-test exceeded two minutes' }
    if ($process.ExitCode -ne 0) { throw "Packaged desktop self-test failed: $($process.ExitCode)" }
    if (-not (Test-Path -LiteralPath $smokeReport)) { throw 'Packaged desktop did not write its self-test report' }
    $selfTest = Get-Content -LiteralPath $smokeReport -Raw | ConvertFrom-Json
    if ($selfTest.ok -ne $true) { throw 'Packaged desktop self-test reported a failed check' }
} finally {
    foreach ($key in $oldEnvironment.Keys) { [Environment]::SetEnvironmentVariable($key, $oldEnvironment[$key], 'Process') }
}

$commit = (& git rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Cannot record the source commit' }
$harnessRecord = Get-Content -LiteralPath (Join-Path $harnessStage 'BUNDLE.json') -Raw | ConvertFrom-Json
$installerHash = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
$provenance = [ordered]@{
    schema = 1; product = 'Strata Alesha'; app_version = $desktopPackage.version; source_commit = $commit
    built_at_utc = [DateTime]::UtcNow.ToString('o'); github_run_id = $env:GITHUB_RUN_ID
    source_repository = 'https://github.com/Linbenni/Strata-Alesha-Windows'
    engine = [ordered]@{ id = $engineManifest.id; shape = $engineManifest.shape; version = $engineManifest.version; build_id = $engineManifest.build_id; archs = $engineManifest.archs; local = $true; files = $engineManifest.files.Count; min_driver = $engineManifest.min_driver }
    harness_dependency = [ordered]@{ archive_url = $dependencyUrl; archive_bytes = $dependencyBytes; archive_sha256 = $dependencySha; commit = $harnessRecord.commit; patches = $harnessRecord.patches }
    installer = [ordered]@{ name = [IO.Path]::GetFileName($installer); bytes = (Get-Item -LiteralPath $installer).Length; sha256 = $installerHash; windows_code_signed = $false }
    checks = [ordered]@{ engine_manifest_and_imports = 'passed'; harness_pin_and_patch_bytes = 'passed'; host_typecheck = 'passed'; focused_host_tests = 'passed'; desktop_profile_tests = 'passed'; packaged_desktop_self_test = 'passed'; real_gpu_inference = 'not_run_on_hosted_runner' }
}
$provenance | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $out 'build-provenance.json') -Encoding utf8
@'
Strata Alesha Windows 安装包

运行 Strata-Alesha-*-windows-x64-setup.exe 安装。程序名称、运行配置和组件目录与官方 Strata 分开，可并存。
这个安装包包含从 Alesha 分支编译的 CUDA 12.9.1 / sm_86 引擎及 CPU 图片读取程序，不包含模型权重。
已有 D:\Strata AI 内的兼容 GSQ 模型可以复用；通过检查后，在软件自己的模型列表中选择、加载。
官方程序、原始模型和已有聊天不会被这个安装包覆盖。

如果 D:\Strata AI 已存在，此版本的数据目录默认是 D:\Strata AI\alesha-pro\app-data；
否则默认使用 %LOCALAPPDATA%\StrataAlesha。加载模型需要时间，切换模型使用软件内置列表。

SHA256SUMS.txt 用于核对文件，build-provenance.json 记录源码提交、引擎和依赖来源。
desktop-self-test.json 是安装包实际解包后的检查结果。云端没有 GPU，未测推理速度；速度需在实际显卡上验证。
安装包未做 Windows 代码签名。
'@ | Set-Content -LiteralPath (Join-Path $out 'README.txt') -Encoding utf8
$sums = foreach ($file in Get-ChildItem -LiteralPath $out -File | Sort-Object Name) {
    "{0}  {1}" -f (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant(), $file.Name
}
$sums | Set-Content -LiteralPath (Join-Path $out 'SHA256SUMS.txt') -Encoding ascii
Write-Host "Desktop installer and verification records: $out"
