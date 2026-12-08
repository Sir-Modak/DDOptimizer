[CmdletBinding()]
param(
    [string]$GameRoot,
    [string]$BepInExZip,
    [string]$SdkZip,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../artifacts/build'),
    [switch]$VerifyReproducible,
    [string]$ExtractSdkTo,
    [string]$ScenarioOutput,
    [switch]$ScenarioOnly,
    [switch]$C3Candidate,
    [switch]$C6Scenario
)
$ErrorActionPreference = 'Stop'
if($C6Scenario -and (-not $ScenarioOnly -or $C3Candidate)){throw 'c6-scenario-only'}
if ($ScenarioOnly -and (-not $ScenarioOutput -or $VerifyReproducible)) { throw 'scenario-only-output-required' }
. (Join-Path $PSScriptRoot 'Common.ps1')
$installation = Find-DDInstallation $GameRoot
$work = New-DDWorkDirectory
$originalCliHome = $env:DOTNET_CLI_HOME
$originalTelemetry = $env:DOTNET_CLI_TELEMETRY_OPTOUT
try {
    $env:DOTNET_CLI_HOME = $work
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    if ($ScenarioOnly -and $C6Scenario) {
        . (Join-Path $PSScriptRoot 'Deployment.ps1')
        if ((Get-DDLoaderState $installation.Root) -cne 'Pinned') { throw 'c6-pinned-loader-required' }
        # The C6-F adapter compiles against the already installed, hash-pinned loader.
        # Do not download a second BepInEx archive for every cold arm.
        $loader = $installation.Root
    } else {
        $loader = Expand-DDLoader $work $BepInExZip
    }
    $sdkArchive = Join-Path $work 'sdk.zip'
    if ($ScenarioOnly -and $C6Scenario -and -not $SdkZip) {
        $local = [Environment]::GetFolderPath('LocalApplicationData')
        if (-not [IO.Path]::IsPathRooted($local)) { throw 'c6-dependency-cache-root' }
        $cache = Join-Path $local 'DDOptimizer/Dependencies'
        Assert-DDDirectoryTree $cache
        [void][IO.Directory]::CreateDirectory($cache)
        $sdkArchive = Join-Path $cache ('dotnet-sdk-' + $script:DDDependencies.SdkVersion + '-win-x64.zip')
        try {
            # Existing cache is always re-hashed; network is attempted only when absent.
            Get-DDArchive $sdkArchive $script:DDDependencies.SdkUrl $script:DDDependencies.SdkHash SHA512 45
        } catch [System.Net.WebException] {
            throw [InvalidOperationException]::new('c6-dependency-network-sdk', $_.Exception)
        }
    } else {
        if ($SdkZip) { Copy-Item -LiteralPath $SdkZip -Destination $sdkArchive }
        Get-DDArchive $sdkArchive $script:DDDependencies.SdkUrl $script:DDDependencies.SdkHash SHA512
    }
    $sdk = if ($ExtractSdkTo) {
        $destination = [IO.Path]::GetFullPath($ExtractSdkTo)
        if (Test-Path -LiteralPath $destination) { throw 'SDK extraction destination already exists.' }
        Assert-DDDirectoryTree (Split-Path -Parent $destination)
        $destination
    } else { Join-Path $work 'sdk' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($sdkArchive, $sdk)
    $dotnet = Join-Path $sdk 'dotnet.exe'
    $compiler = Join-Path $sdk ("sdk/{0}/Roslyn/bincore/csc.dll" -f $script:DDDependencies.SdkVersion)
    $sources = @('DDOptimizer.cs', 'ThumbnailPatch.cs', 'CatalogTexturePatch.cs', 'CatalogLayoutPatch.cs', 'SessionMonitor.cs') | ForEach-Object { Join-Path $PSScriptRoot "../src/$_" }
    $c3=$null
    if(-not $ScenarioOnly){
        if(-not $C3Candidate){throw 'c3-explicit-build-required'}
        . (Join-Path $PSScriptRoot 'C3-Bindings.ps1')
        $pinSource=Join-Path $work 'AvProLatencyPins.cs'
        $c3=New-DDC3Pins $installation $loader $pinSource
        $sources+=@((Join-Path $PSScriptRoot '../src/AvProStandardLatency.cs'),$pinSource)
    }
    $refs = @('mscorlib.dll', 'System.dll', 'System.Core.dll', 'netstandard.dll', 'UnityEngine.dll',
        'UnityEngine.CoreModule.dll', 'UnityEngine.VideoModule.dll', 'UnityEngine.UI.dll', 'UnityEngine.UIModule.dll') | ForEach-Object { Join-Path $installation.Root "$script:DDManaged/$_" }
    $refs += @('BepInEx.dll', '0Harmony.dll') | ForEach-Object { Join-Path $loader "BepInEx/core/$_" }
    $referenceHashes = [ordered]@{}
    foreach ($ref in $refs) { $referenceHashes[[IO.Path]::GetFileName($ref)] = Get-DDHash $ref }
    $sourceHashes = [ordered]@{}
    foreach ($source in $sources) { $sourceHashes[[IO.Path]::GetFileName($source)] = Get-DDHash $source }
    $options = @('/nologo', '/noconfig', '/nostdlib+', '/target:library', '/platform:anycpu', '/langversion:7.3',
        '/optimize+', '/deterministic+', '/debug-', '/warnaserror+')
    $options += $refs | ForEach-Object { '/reference:' + $_ }
    $numberOfBuilds = if ($ScenarioOnly) { 0 } elseif ($VerifyReproducible) { 2 } else { 1 }
    $buildHashes = @()
    $output = $null
    for ($i = 0; $i -lt $numberOfBuilds; $i++) {
        $directory = Join-Path $work "compile-$i"
        [IO.Directory]::CreateDirectory($directory) | Out-Null
        $output = Join-Path $directory 'DDOptimizer.dll'
        # Native diagnostics may include personal paths. Keep them out of runner logs.
        $diagnostics = @(& $dotnet $compiler @options "/out:$output" @sources 2>&1)
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $output -PathType Leaf)) {
            $codes = @([regex]::Matches(($diagnostics -join "`n"), '\bCS\d{4}\b') | ForEach-Object Value | Select-Object -Unique)
            throw ('Compilation failed. Compiler diagnostics: ' + ($codes -join ', '))
        }
        $buildHashes += Get-DDHash $output
    }
    if ($ScenarioOutput) {
        $scenario = @('EditorScenario.cs','ReferenceStory.cs','ExternalImport.cs','Residual.cs') | ForEach-Object { Join-Path $PSScriptRoot ('../tools/benchmark/' + $_) }
        $scenarioOptions=@($options)
        if($C6Scenario){
            . (Join-Path $PSScriptRoot 'C3-Bindings.ps1')
            $pinSource=Join-Path $work 'AvProLatencyPins.cs'
            $c6Pins=New-DDC3Pins $installation $loader $pinSource
            $scenario+=@((Join-Path $PSScriptRoot '../tools/benchmark/C6VideoFactors.cs'),$pinSource)
            $scenarioOptions+='/define:DD_C6_QA'
        }
        $scenarioHashes = @($scenario | ForEach-Object { Get-DDHash $_ })
        $diagnostics = @(& $dotnet $compiler @scenarioOptions "/reference:$($installation.Assembly)" "/out:$ScenarioOutput" @scenario 2>&1)
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $ScenarioOutput -PathType Leaf)) {
            $codes = @([regex]::Matches(($diagnostics -join "`n"), '\bCS\d{4}\b') | ForEach-Object Value | Select-Object -Unique)
            throw ('Compilation failed. Compiler diagnostics: ' + ($codes -join ', '))
        }
    }
    if ($ScenarioOnly) {
        for ($i=0; $i -lt $scenario.Count; $i++) { if ((Get-DDHash $scenario[$i]) -cne $scenarioHashes[$i]) { throw 'scenario-input-changed' } }
        foreach ($ref in $refs) { if ((Get-DDHash $ref) -cne $referenceHashes[[IO.Path]::GetFileName($ref)]) { throw 'scenario-reference-changed' } }
        if ((Get-DDHash $installation.Assembly) -cne $installation.GameHash) { throw 'scenario-game-changed' }
        if($C6Scenario -and ((Get-DDHash $c6Pins.NativeFile) -cne $c6Pins.Pins.NativeSHA256 -or (Get-DDHash $c6Pins.AVProFile) -cne $c6Pins.Pins.AVProSHA256)){throw 'c6-native-input-changed'}
        return
    }
    if ($buildHashes[0] -ne $buildHashes[-1]) { throw 'Deterministic rebuild produced different bytes.' }
    foreach ($ref in $refs) {
        if ((Get-DDHash $ref) -ne $referenceHashes[[IO.Path]::GetFileName($ref)]) { throw 'A compile input changed.' }
    }
    foreach ($source in $sources) {
        if ((Get-DDHash $source) -ne $sourceHashes[[IO.Path]::GetFileName($source)]) { throw 'A compile source changed.' }
    }
    if ((Get-DDHash $installation.Assembly) -ne $installation.GameHash) { throw 'Game assembly changed during build.' }
    [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)) | Out-Null
    Copy-Item -LiteralPath $output -Destination (Join-Path $OutputDirectory 'DDOptimizer.dll') -Force
    if($c3 -and ((Get-DDHash $c3.NativeFile) -cne $c3.Pins.NativeSHA256 -or (Get-DDHash $c3.AVProFile) -cne $c3.Pins.AVProSHA256)){throw 'c3-native-input-changed'}
    if($c3){[IO.File]::Copy($pinSource,(Join-Path $OutputDirectory 'AvProLatencyPins.cs'),$false)}
    [ordered]@{
        Version = '0.2.0'; Candidate = '0.3.0-C3'; AVProStandardLatency = $c3.Pins; SteamBuildId = $installation.BuildId; GameSHA256 = $installation.GameHash
        BepInExSHA256 = $script:DDDependencies.BepInExHash; SdkVersion = $script:DDDependencies.SdkVersion
        SdkSHA512 = $script:DDDependencies.SdkHash; References = $referenceHashes; Sources = $sourceHashes
        PluginSHA256 = $buildHashes[0]; MatchingBuilds = $numberOfBuilds
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'build.json') -Encoding UTF8
} finally {
    $env:DOTNET_CLI_HOME = $originalCliHome
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $originalTelemetry
    Remove-Item -LiteralPath $work -Recurse -Force
}
