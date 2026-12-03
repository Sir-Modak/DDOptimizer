[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunDirectory, [Parameter(Mandatory)][string]$PackageDirectory)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-DDWindows
if (Test-Path -LiteralPath $RunDirectory) { throw 'qa-run-directory-exists' }
$run = [IO.Directory]::CreateDirectory($RunDirectory).FullName
$sdkZip = Join-Path $run 'sdk.zip'
$beZip = Join-Path $run $script:DDDependencies.BepInExName
$sdk = Join-Path $run 'sdk'
$build = Join-Path $run 'build'
$previousHome = $env:DOTNET_CLI_HOME
$previousTelemetry = $env:DOTNET_CLI_TELEMETRY_OPTOUT
try {
    $env:DOTNET_CLI_HOME = $run
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $stage = 'dependencies'
    Get-DDArchive $sdkZip $script:DDDependencies.SdkUrl $script:DDDependencies.SdkHash SHA512
    Get-DDArchive $beZip $script:DDDependencies.BepInExUrl $script:DDDependencies.BepInExHash SHA256

    $stage = 'real-build'
    & (Join-Path $PSScriptRoot 'Build.ps1') -SdkZip $sdkZip -BepInExZip $beZip -OutputDirectory $build -ExtractSdkTo $sdk
    $proof = Get-Content -LiteralPath (Join-Path $build 'build.json') -Raw | ConvertFrom-Json
    if ($proof.PluginSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $proof.GameSHA256 -ne $script:DDDependencies.GameHash -or
        $proof.MatchingBuilds -ne 1) { throw 'Build evidence invalid.' }
    $message = 'QA Windows real SDK/Unity build: ' + $proof.PluginSHA256
    Write-Output $message
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message -Encoding UTF8 }

    $dotnet = Join-Path $sdk 'dotnet.exe'
    $stage = 'real-binding'
    . (Join-Path $PSScriptRoot '../tools/source-collector/research/Compile.ps1')
    $installation = Find-DDInstallation
    $loaderDirectory = Join-Path $run 'probe-dependencies'
    [IO.Directory]::CreateDirectory($loaderDirectory) | Out-Null
    $loader = Expand-DDLoader $loaderDirectory $beZip
    $harness = Build-DDResearchAnalyzer $dotnet $loader (Join-Path $run 'probe') @(Join-Path $PSScriptRoot '../tests/RealBinding.cs') 'RealBinding'
    $unity = Get-DDSafePath $installation.Root "$script:DDManaged/UnityEngine.CoreModule.dll"
    & $dotnet $harness $installation.Assembly $unity (Join-Path $build 'DDOptimizer.dll') *> $null
    if ($LASTEXITCODE -ne 0) { throw 'Real metadata binding probe failed.' }
    $stage = 'lifecycle-fixture'
    & (Join-Path $PSScriptRoot '../tests/Test-Compile.ps1') -Dotnet $dotnet -BepInExZip $beZip -LifecycleOnly
    $stage = 'diagnostics'
    & (Join-Path $PSScriptRoot '../tests/Test.ps1') -BenchmarkOnly
    $stage = 'package-round-trip'
    & (Join-Path $PSScriptRoot '../tests/Test-WindowsPackage.ps1') -RunDirectory $run -BuildDirectory $build -BepInExZip $beZip *> $null
    $stage = 'package'
    if (Test-Path -LiteralPath $PackageDirectory) { throw 'Package directory already exists.' }
    $repo = Split-Path -Parent $PSScriptRoot
    $packageFiles = @(
        'Install-DDOptimizer.cmd', 'Uninstall-DDOptimizer.cmd', 'Measure-DDOptimizer.cmd',
        'scripts/Setup.ps1', 'scripts/Install.ps1', 'scripts/Uninstall.ps1', 'scripts/Measure.ps1',
        'scripts/Common.ps1', 'scripts/Deployment.ps1', 'scripts/Dependencies.psd1', 'scripts/LoaderFiles.json',
        'tools/benchmark/Benchmark.ps1', 'tools/benchmark/Protocol.ps1', 'tools/benchmark/Compare.ps1', 'tools/benchmark/GPU.ps1'
    )
    foreach ($relative in $packageFiles) {
        $destination = Join-Path $PackageDirectory $relative
        [IO.Directory]::CreateDirectory((Split-Path -Parent $destination)) | Out-Null
        [IO.File]::Copy((Join-Path $repo $relative), $destination, $false)
    }
    $packageBuild = Join-Path $PackageDirectory 'build'
    [IO.Directory]::CreateDirectory($packageBuild) | Out-Null
    foreach ($name in @('DDOptimizer.dll', 'build.json')) {
        [IO.File]::Copy((Join-Path $build $name), (Join-Path $packageBuild $name), $false)
    }
    if ((Get-DDHash (Join-Path $packageBuild 'DDOptimizer.dll')) -cne $proof.PluginSHA256) {
        throw 'Package plugin hash mismatch.'
    }
    $message = 'QA Windows passed: original hook boundaries, synthetic lifecycle, diagnostics, compiled package install/remove, and verified package files.'
    Write-Output $message
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message -Encoding UTF8 }
} catch {
    $codeSuffix = ''
    if ($_.Exception.Message -cmatch '^Compilation failed\. Compiler diagnostics: (CS\d{4}(?:, CS\d{4})*)$') { $codeSuffix = ' ' + $Matches[1] }
    Write-Output ('QA Windows exception type: ' + $_.Exception.GetType().Name)
    throw ('qa-' + $stage + $codeSuffix)
} finally {
    $env:DOTNET_CLI_HOME = $previousHome
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $previousTelemetry
}
