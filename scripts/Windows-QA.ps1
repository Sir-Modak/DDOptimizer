[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunDirectory)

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
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($sdkZip, $sdk)

    $stage = 'real-build'
    & (Join-Path $PSScriptRoot 'Build.ps1') -SdkZip $sdkZip -BepInExZip $beZip -OutputDirectory $build -VerifyReproducible
    $proof = Get-Content -LiteralPath (Join-Path $build 'build.json') -Raw | ConvertFrom-Json
    if ($proof.PluginSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $proof.GameSHA256 -ne $script:DDDependencies.GameHash -or
        $proof.MatchingBuilds -ne 2) { throw 'Build evidence invalid.' }
    $message = 'QA Windows real SDK/Unity build twice: ' + $proof.PluginSHA256
    Write-Output $message
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message -Encoding UTF8 }

    $stage = 'fixtures'
    & (Join-Path $PSScriptRoot '../tests/Test.ps1') -BepInExZip $beZip *> $null
    $dotnet = Join-Path $sdk 'dotnet.exe'
    $stage = 'csharp-fixtures'
    & (Join-Path $PSScriptRoot '../tests/Test-Compile.ps1') -Dotnet $dotnet -BepInExZip $beZip *> $null
    $stage = 'research-fixtures'
    & (Join-Path $PSScriptRoot '../tests/Test-Research.ps1') -Dotnet $dotnet -BepInExZip $beZip *> $null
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
    $stage = 'package-round-trip'
    & (Join-Path $PSScriptRoot '../tests/Test-WindowsPackage.ps1') -RunDirectory $run -BuildDirectory $build -BepInExZip $beZip *> $null
    $message = 'QA Windows passed: real ProcessFrame CFG and Unity binding, compiled package install/remove in a Steam fixture, deployment and benchmark fixtures.'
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
