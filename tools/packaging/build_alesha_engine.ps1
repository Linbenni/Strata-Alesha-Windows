<##
Build an unsigned local q4_lite component for the Alesha desktop bundle.
Requires Windows x64, Visual Studio 2022 v143, CUDA 12.9.1, CMake, Ninja and Python.
No GPU, model weights, network API, installation or publishing is used here.
The workflow installs the compiler dependencies before calling this helper.
##>
[CmdletBinding()]
param(
    [string]$BuildRoot = 'build-alesha-windows',
    [string]$StageDir = 'out-alesha-engine',
    [ValidateRange(1, 16)][int]$Jobs = 2
)

$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
Set-Location -LiteralPath $Repo

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program failed with exit code $LASTEXITCODE"
    }
}

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere)) { throw 'Visual Studio Installer/vswhere is missing' }
$vs = & $vswhere -latest -products '*' -version '[17.0,18.0)' `
    -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Visual Studio 2022 v143 C++ tools are missing' }
$vcvars = Join-Path $vs 'VC/Auxiliary/Build/vcvars64.bat'
# cmd's nested command quotes must reach CreateProcess unchanged. PowerShell 7
# native argument escaping otherwise turns the first path into '""C:\Program'.
$startInfo = [Diagnostics.ProcessStartInfo]::new()
$startInfo.FileName = $env:ComSpec
$startInfo.Arguments = '/d /s /c ""{0}" >nul && set"' -f $vcvars
$startInfo.UseShellExecute = $false
$startInfo.CreateNoWindow = $true
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$vcProcess = [Diagnostics.Process]::new()
$vcProcess.StartInfo = $startInfo
$null = $vcProcess.Start()
$nativeEnvironment = $vcProcess.StandardOutput.ReadToEnd() -split '\r?\n'
$vcError = $vcProcess.StandardError.ReadToEnd()
$vcProcess.WaitForExit()
if ($vcProcess.ExitCode -ne 0) { throw 'vcvars64 failed before importing the compiler environment' }
$vcProcess.Dispose()
foreach ($line in $nativeEnvironment) {
    $pair = $line -split '=', 2
    if ($pair.Length -eq 2 -and $pair[0] -match '^[A-Za-z_][A-Za-z0-9_()]*$') {
        [Environment]::SetEnvironmentVariable($pair[0], $pair[1], 'Process')
    }
}
$cuda = $env:CUDA_PATH
if (-not (Test-Path -LiteralPath "$cuda/bin/nvcc.exe")) { throw 'CUDA_PATH does not contain nvcc' }
$env:PATH = "$cuda/bin;$cuda/bin/x64;$env:PATH"
Invoke-Checked "$cuda/bin/nvcc.exe" @('--version')
$engineBuild = Join-Path $BuildRoot 'gguf'
$nativeBuild = Join-Path $BuildRoot 'native'
$visionBuild = Join-Path $BuildRoot 'vision-cpu'

# The GSQ GGUF engine is the main target compiled at the q4_lite geometry.
Invoke-Checked 'cmake' @(
    '-S', 'engine', '-B', $engineBuild, '-G', 'Ninja',
    '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_CXX_COMPILER=cl',
    "-DCMAKE_CUDA_COMPILER=$cuda/bin/nvcc.exe", "-DCUDAToolkit_ROOT=$cuda",
    '-DCMAKE_CUDA_ARCHITECTURES=86-real;86-virtual',
    '-DSTRATA_ENABLE_CUDA=ON', '-DSTRATA_GEOMETRY=q4_lite', '-DSTRATA_WINDOW_MAX_T=64',
    '-DSTRATA_BUILD_TESTS=OFF', '-DSTRATA_NATIVE_EXPERTS=ON', '-DSTRATA_PORTABLE=ON',
    '-DSTRATA_BUILD_INKLING=OFF', '-DSTRATA_BUILD_INKLING2=OFF',
    '-DSTRATA_BUILD_SPLIT=OFF', '-DSTRATA_BUILD_HY4=OFF', '-DSTRATA_BUILD_HY4_FLASH=OFF'
)
Invoke-Checked 'cmake' @('--build', $engineBuild, '--target', 'strata', '--parallel', "$Jobs")

# Keep the Compact/Balanced/Ultra .strata catalog usable in the same app.
Invoke-Checked 'cmake' @(
    '-S', 'engine/src/q4lite', '-B', $nativeBuild, '-G', 'Ninja',
    '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_C_COMPILER=cl', '-DCMAKE_CXX_COMPILER=cl',
    '-DCMAKE_CXX_FLAGS=/utf-8', '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
    '-DCMAKE_CUDA_RUNTIME_LIBRARY=Shared', '-DQ4LITE_CUDA_ARCH=86',
    '-DQ4LITE_VENDORED_ZSTD=ON', '-DQ4LITE_HIP=OFF',
    "-DCMAKE_CUDA_COMPILER=$cuda/bin/nvcc.exe", "-DCUDAToolkit_ROOT=$cuda"
)
Invoke-Checked 'cmake' @('--build', $nativeBuild, '--target', 'strata-q4-lite', '--parallel', "$Jobs")

# The author's CPU reader consumes no graphics memory. It has no CUDA arch list.
Invoke-Checked 'cmake' @(
    '-S', 'terminal/tools/vision', '-B', $visionBuild, '-G', 'Ninja',
    '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_C_COMPILER=cl', '-DCMAKE_CXX_COMPILER=cl',
    '-DSTRATA_VISION_CUDA=OFF', '-DSTRATA_VISION_HIP=OFF', '-DSTRATA_VISION_SYCL=OFF',
    '-DSTRATA_PORTABLE=ON'
)
Invoke-Checked 'cmake' @('--build', $visionBuild, '--target', 'strata-vision', '--parallel', "$Jobs")
if ((Test-Path -LiteralPath $StageDir) -and (Get-ChildItem -LiteralPath $StageDir -Force | Select-Object -First 1)) {
    throw 'StageDir must be empty so stale files cannot enter the component'
}
New-Item -ItemType Directory -Path $StageDir -Force | Out-Null
Copy-Item -LiteralPath "$engineBuild/strata.exe" -Destination "$StageDir/strata.exe"
Copy-Item -LiteralPath "$nativeBuild/strata-q4-lite.exe" -Destination "$StageDir/strata-q4-lite.exe"
Copy-Item -LiteralPath "$visionBuild/bin/strata-vision.exe" -Destination "$StageDir/strata-vision.exe"
$env:ALESHAPRO_ENGINE_STAGE = (Resolve-Path -LiteralPath $StageDir).Path

@'
import hashlib, json, os, re, subprocess, sys
from pathlib import Path
sys.path.insert(0, str(Path('tools/packaging').resolve()))
import package_engine
stage = Path(os.environ['ALESHAPRO_ENGINE_STAGE'])
# Reuse the existing PE import collector, including transitive CUDA/VC DLLs.
# Full package_engine CLI expects CUDA vision_archs for every CUDA package;
# this reader is deliberately CPU-only, so retain truthful metadata here.
package_engine._bundle_missing_libraries(stage, 'windows-x86_64', [], [], [])
held = []
for p in sorted(stage.rglob('*')):
    if p.is_file():
        with p.open('rb') as f:
            digest = hashlib.file_digest(f, 'sha256').hexdigest()
        held.append({'path': p.relative_to(stage).as_posix(), 'bytes': p.stat().st_size, 'sha256': digest})
package_engine.lib_notices.ensure(stage, held, entrypoint='strata.exe', backend='cuda')
version = re.search(r'project\([^)]*VERSION\s+([0-9.]+)', Path('engine/CMakeLists.txt').read_text()).group(1)
commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
build = {'version': version, 'source': 'alesha-pro/Strata', 'commit': commit,
         'geometry': 'q4_lite', 'archs': [86], 'ptx': True, 'cuda': '12.9.1',
         'vision': 'cpu', 'portable': True, 'window_max_t': 64,
         'github_run_id': os.environ.get('GITHUB_RUN_ID')}
(stage / 'BUILD.json').write_text(json.dumps(build, indent=2) + '\n', encoding='utf-8')
'@ | python -
if ($LASTEXITCODE -ne 0) { throw 'Dependency collection or BUILD.json generation failed' }
Invoke-Checked 'python' @('tools/packaging/add_notices.py', $StageDir)
Invoke-Checked 'python' @('tools/packaging/binary_deps.py', $StageDir)

# All these flags return before GPU initialization. There is no model/inference
# test in hosted CI; that validation happens on the user's actual GPU afterward.
Invoke-Checked "$StageDir/strata.exe" @('--version')
$geometry = @(& "$StageDir/strata.exe" --geometry)
if ($LASTEXITCODE -ne 0 -or $geometry[0] -ne 'q4_lite') { throw 'Wrong main engine geometry' }
& "$StageDir/strata.exe" --help | Out-File "$StageDir/engine-help.txt" -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw 'Engine help smoke test failed' }
Invoke-Checked "$StageDir/strata-q4-lite.exe" @('--version')
Invoke-Checked "$StageDir/strata-vision.exe" @('--version')

@'
import hashlib, json, os
from pathlib import Path
stage = Path(os.environ['ALESHAPRO_ENGINE_STAGE'])
build = json.loads((stage / 'BUILD.json').read_text(encoding='utf-8'))
files = []
for p in sorted(stage.rglob('*')):
    if p.is_file() and p.name != 'engine-component.json':
        with p.open('rb') as f:
            digest = hashlib.file_digest(f, 'sha256').hexdigest()
        files.append({'path': p.relative_to(stage).as_posix(), 'bytes': p.stat().st_size, 'sha256': digest})
manifest = {'schema_version': 2, 'id': 'strata-q4-lite', 'name': 'strata-q4-lite',
            'shape': 'q4_lite', 'version': build['version'], 'platform': 'windows-x86_64',
            'backend': 'cuda', 'variant': 'cuda12', 'entrypoint': 'strata.exe',
            'build_id': build['commit'] + '-alesha-cuda12.9.1-sm86', 'archs': ['sm_86'],
            'min_driver': {'nvidia': '576.02'}, 'files': files, 'local': True, 'signature': None}
(stage / 'engine-component.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
print('Staged local q4_lite component:', len(files), 'verified files')
'@ | python -
if ($LASTEXITCODE -ne 0) { throw 'Component manifest generation failed' }
Invoke-Checked 'python' @('tools/packaging/package_engine.py', '--verify', $StageDir)
Write-Host "Built engine component: $StageDir"
