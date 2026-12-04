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
    $p4 = $env:DD_QA_P4 -eq 'true'
    $importPackage = $env:DD_QA_EXTERNAL_IMPORT_PACKAGE -eq 'true'
    if ($p4) {
        $stage = 'p4-protocol'
        & (Join-Path $PSScriptRoot '../tests/Test-P4.ps1')
    }
    if ($importPackage) {
        $stage = 'external-import-protocol'
        & (Join-Path $PSScriptRoot '../tests/Test-ExternalImport.ps1')
    }
    $stage = 'dependencies'
    Get-DDArchive $sdkZip $script:DDDependencies.SdkUrl $script:DDDependencies.SdkHash SHA512
    Get-DDArchive $beZip $script:DDDependencies.BepInExUrl $script:DDDependencies.BepInExHash SHA256

    $stage = 'real-build'
    $scenario = Join-Path $run 'DDScenario.dll'
    & (Join-Path $PSScriptRoot 'Build.ps1') -SdkZip $sdkZip -BepInExZip $beZip -OutputDirectory $build -ExtractSdkTo $sdk -ScenarioOutput $scenario
    $proof = Get-Content -LiteralPath (Join-Path $build 'build.json') -Raw | ConvertFrom-Json
    if ($proof.PluginSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $proof.GameSHA256 -ne $script:DDDependencies.GameHash -or
        $proof.MatchingBuilds -ne 1) { throw 'Build evidence invalid.' }
    $message = 'QA Windows real SDK/Unity build: ' + $proof.PluginSHA256
    Write-Output $message
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message -Encoding UTF8 }

    if (-not $importPackage -and -not $p4) {
    $dotnet = Join-Path $sdk 'dotnet.exe'
    $stage = 'real-binding'
    . (Join-Path $PSScriptRoot '../tools/source-collector/research/Compile.ps1')
    $installation = Find-DDInstallation
    $loaderDirectory = Join-Path $run 'probe-dependencies'
    [IO.Directory]::CreateDirectory($loaderDirectory) | Out-Null
    $loader = Expand-DDLoader $loaderDirectory $beZip
    $harness = Build-DDResearchAnalyzer $dotnet $loader (Join-Path $run 'probe') @(Join-Path $PSScriptRoot '../tests/RealBinding.cs') 'RealBinding'
    $unity = Get-DDSafePath $installation.Root "$script:DDManaged/UnityEngine.CoreModule.dll"
    & $dotnet $harness $installation.Assembly $unity (Join-Path $build 'DDOptimizer.dll') (Join-Path $loader 'BepInEx/core')
    if ($LASTEXITCODE -ne 0) { throw 'Original binding and transpiler probe failed.' }
    $stage = 'lifecycle-fixture'
    & (Join-Path $PSScriptRoot '../tests/Test-Compile.ps1') -Dotnet $dotnet -BepInExZip $beZip -LifecycleOnly
    $stage = 'diagnostics'
    & (Join-Path $PSScriptRoot '../tests/Test.ps1') -BenchmarkOnly
    if ($env:DD_QA_RUNTIME_CHECK_ONLY -eq 'true') {
        [void][IO.Directory]::CreateDirectory($PackageDirectory)
        [IO.File]::Copy((Join-Path $build 'DDOptimizer.dll'), (Join-Path $PackageDirectory 'DDOptimizer.dll'), $false)
        [IO.File]::Copy((Join-Path $build 'build.json'), (Join-Path $PackageDirectory 'build.json'), $false)
        [ordered]@{ Status = 'runtime-check-passed'; PluginSHA256 = $proof.PluginSHA256; GameSHA256 = $proof.GameSHA256
            Build = 'passed'; OriginalBindings = 'passed'; Lifecycle = 'passed'; Protocol = 'passed'; EditorLaunched = $false } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $PackageDirectory 'runtime-check.json') -Encoding UTF8
        Write-Output 'PASS P2 runtime-only build and regression checks (no editor launch).'
        return
    }
    $stage = 'package-round-trip'
    & (Join-Path $PSScriptRoot '../tests/Test-WindowsPackage.ps1') -RunDirectory $run -BuildDirectory $build -BepInExZip $beZip *> $null
    }
    $stage = 'package'
    if (Test-Path -LiteralPath $PackageDirectory) { throw 'Package directory already exists.' }
    $repo = Split-Path -Parent $PSScriptRoot
    $packageFiles = @(
        'Install-DDOptimizer.cmd', 'Uninstall-DDOptimizer.cmd', 'Measure-DDOptimizer.cmd', 'Smoke-DDOptimizer.cmd', 'Import-DDOptimizer.cmd',
        'scripts/Setup.ps1', 'scripts/Install.ps1', 'scripts/Uninstall.ps1', 'scripts/Measure.ps1',
        'scripts/Common.ps1', 'scripts/Deployment.ps1', 'scripts/Dependencies.psd1', 'scripts/LoaderFiles.json',
        'tools/benchmark/Benchmark.ps1', 'tools/benchmark/Protocol.ps1', 'tools/benchmark/Compare.ps1', 'tools/benchmark/GPU.ps1',
        'tools/benchmark/fixtures/alpha.png', 'tools/benchmark/fixtures/alpha.webm', 'tools/benchmark/fixtures/video.mp4',
        'tools/benchmark/ReferencePlan.ps1', 'tools/benchmark/fixed-workload.json', 'tools/benchmark/LaunchEvidence.ps1', 'tools/benchmark/ImportProtocol.ps1'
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
    $bench = Join-Path $PackageDirectory 'tools/benchmark'
    [IO.File]::Copy($scenario, (Join-Path $bench 'DDScenario.dll'))
    $media = [ordered]@{}
    foreach ($name in @('alpha.png','alpha.webm','video.mp4')) {
        $media[$name] = Get-DDHash (Join-Path $bench ('fixtures/' + $name))
    }
    [ordered]@{ ScenarioSHA256 = Get-DDHash $scenario; Media = $media } |
        ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $bench 'scenario.json') -Encoding UTF8

    if ($importPackage) {
        [ordered]@{ Status = 'external-import-package-compiled'; PluginSHA256 = $proof.PluginSHA256; GameSHA256 = $proof.GameSHA256
            ScenarioSHA256 = Get-DDHash $scenario; Media = $media; Protocol = 'passed'; EditorLaunched = $false
            PracticalImport = 'not-tested'; FunctionalAcceptance = $false } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $PackageDirectory 'external-import-package.json') -Encoding UTF8
        Write-Output 'PASS external import package build and targeted offline protocol (no editor launch).'
        return
    }
    $stage = 'automated-trial'
    $resultDir = Join-Path $run 'trial'
    try {
        $optimizedOnly = $env:DD_QA_OPTIMIZED_DIAGNOSTIC -eq 'true'
        $probe = $env:DD_QA_IMPORT_PROBE -eq 'true'
        $smoke = $env:DD_QA_REFERENCE_SMOKE -eq 'true' -or $probe
        & (Join-Path $PackageDirectory 'scripts/Measure.ps1') -ResultsDirectory $resultDir -BepInExZip $beZip -RecoverPreviousTrial:(-not $p4) -OptimizedDiagnostic:$optimizedOnly -ReferenceSmoke:$smoke -ImportProbe:$probe *> $null
    } catch {
        if (-not @(Get-ChildItem -LiteralPath $resultDir -Filter 'results-*.zip' -ErrorAction SilentlyContinue).Count) { throw }
    }
    $result = @(Get-ChildItem -LiteralPath $resultDir -Filter 'results-*.zip')
    if ($result.Count -ne 1) { throw 'Expected one automatic trial result archive.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($result[0].FullName)
    try {
        $reader = [IO.StreamReader]::new($archive.GetEntry('execution.json').Open())
        try { $execution = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        $reader = [IO.StreamReader]::new($archive.GetEntry('comparison.json').Open())
        try { $comparison = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    } finally { $archive.Dispose() }
    if ($execution.Status -notin @('blocked','invalid','partial','provisional','reference-prepared','reference-verified','smoke-passed','import-probe-complete')) { throw 'Unknown trial result.' }
    $measurement = 'no-comparable-metrics'
    if ($comparison.Runs.Count -eq 1 -and $comparison.Runs[0].Workload.Scope -in @('startup-only', 'catalog-scroll')) {
        $measurement = $comparison.Runs[0].Workload.Scope
    }
    $trialMessage = 'QA automatic trial: ' + $execution.Status + ' ' + $measurement + ' ' + $execution.FailureStage
    foreach ($step in @($execution.Steps)) {
        if ($step.Step -cmatch '^[a-zA-Z0-9-]+$' -and ($step.Result -cmatch '^[a-zA-Z0-9-]+$' -or ($step.Step -eq 'reference-stack' -and $step.Result -cmatch '^[a-zA-Z0-9_.|+<>]{1,1000}$'))) {
            Write-Output ('Trial ' + $step.Step + ' ' + $step.Result)
        }
    }
    Write-Output $trialMessage
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $trialMessage -Encoding UTF8 }
    [IO.File]::Copy($result[0].FullName, (Join-Path $PackageDirectory 'windows-trial-results.zip'))
    if ($execution.FailureStage -in @('rollback','previous-rollback')) { throw 'Automatic trial rollback failed.' }
    if ($probe -and $execution.Status -ne 'import-probe-complete') { throw 'Import probe did not complete.' }
    if ($smoke -and -not $probe -and ($execution.Status -ne 'smoke-passed' -or
        $comparison.ShortConditionsStatus -ne 'matched' -or $comparison.FunctionalSmokeStatus -ne 'passed')) {
        throw 'Functional smoke or non-focus short conditions did not pass.'
    }

    if ($p4) {
        Write-Output ('P4 result: ' + $comparison.ComparabilityStatus + '; valid windows=' + $comparison.ValidWindows + '; rollback/source=' + $comparison.RollbackAndSourceVerified)
        if ($execution.Status -eq 'blocked' -or -not $comparison.RollbackAndSourceVerified -or $comparison.ValidWindows -lt 1) { throw 'P4 no comparable window or safety gate failed.' }
        return
    }
    $message = if ($probe) { 'QA Windows: startup probe completed; diagnostic data only, no functional or performance acceptance.' }
        elseif ($smoke) { 'QA Windows: short functional reference smoke and non-focus conditions passed; focus is diagnostic; new import and performance not accepted.' }
        else { 'QA Windows passed: original hook boundaries, synthetic lifecycle, diagnostics, compiled package install/remove, and verified package files.' }
    Write-Output $message
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message -Encoding UTF8 }
} catch {
    $codeSuffix = ''
    if ($_.Exception.Message -cmatch '^Compilation failed\. Compiler diagnostics: (CS\d{4}(?:, CS\d{4})*)$') { $codeSuffix = ' ' + $Matches[1] }
    Write-Output ('QA Windows exception type: ' + $_.Exception.GetType().Name)
    $where = $_.InvocationInfo
    if ($where.ScriptName) {
        Write-Output ('QA Windows failure location: ' + [IO.Path]::GetFileName($where.ScriptName) + ':' + $where.ScriptLineNumber)
    }
    $reason = $_.Exception.Message
    if ($stage -in @('diagnostics','external-import-protocol','p4-protocol') -and $reason -cmatch '^(?:PowerShell parse failure in [A-Za-z0-9.-]+|[A-Za-z][A-Za-z0-9 /()-]{1,120}[.])$') {
        Write-Output ('QA diagnostics: ' + $reason)
    }
    throw ('qa-' + $stage + $codeSuffix)
} finally {
    $env:DOTNET_CLI_HOME = $previousHome
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $previousTelemetry
}
