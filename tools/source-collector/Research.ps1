[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$BepInExZip,
    [string]$SdkZip
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Common.ps1')
. (Join-Path $PSScriptRoot 'research/Compile.ps1')
$work = $null
$originalCliHome = $env:DOTNET_CLI_HOME
$originalTelemetry = $env:DOTNET_CLI_TELEMETRY_OPTOUT
function Test-DDResearchUnityVersion([string]$Path) {
    $version = (Get-Item -LiteralPath $Path).VersionInfo
    $identity = '^6000\.3\.6f1(?: \([0-9a-f]{7,40}\))?$'
    $version.FileVersion -match $identity -or $version.ProductVersion -match $identity
}

try {
    $installation = Find-DDInstallation
    $player = Get-DDSafePath $installation.Root 'UnityPlayer.dll'
    $mono = Get-DDSafePath $installation.Root 'MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll'
    foreach ($path in @($player, $mono)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'research-player-layout' }
    }
    if (-not (Test-DDResearchUnityVersion $player)) { throw 'research-unity-version' }

    $output = [IO.Path]::GetFullPath($OutputDirectory)
    $rootPrefix = $installation.Root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($output -eq $installation.Root -or $output.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase) -or
        (Test-Path -LiteralPath $output)) { throw 'research-output-not-isolated' }
    Assert-DDDirectoryTree (Split-Path -Parent $output)
    $work = New-DDWorkDirectory
    $env:DOTNET_CLI_HOME = $work
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $loader = Expand-DDLoader $work $BepInExZip
    $archive = Join-Path $work 'sdk.zip'
    if ($SdkZip) { Copy-Item -LiteralPath $SdkZip -Destination $archive }
    Get-DDArchive $archive $script:DDDependencies.SdkUrl $script:DDDependencies.SdkHash SHA512
    $sdk = Join-Path $work 'sdk'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $sdk)
    $dotnet = Join-Path $sdk 'dotnet.exe'
    $analyzer = Build-DDResearchAnalyzer $dotnet $loader (Join-Path $work 'analyzer')
    $report = Join-Path $work 'report'
    [IO.Directory]::CreateDirectory($report) | Out-Null
    # Native output is suppressed. It cannot reach the workflow log.
    & $dotnet $analyzer analyze $installation.Assembly $installation.Exe $player $mono $report *> $null
    if ($LASTEXITCODE -ne 0) { throw 'research-analysis' }
    & $dotnet $analyzer verify $report *> $null
    if ($LASTEXITCODE -ne 0) { throw 'research-schema-validation' }
    $after = Find-DDInstallation $installation.Root
    if ($after.GameHash -cne $installation.GameHash -or $after.BuildId -ne $installation.BuildId -or
        -not (Test-DDResearchUnityVersion $player)) {
        throw 'research-installation-changed'
    }
    [IO.Directory]::CreateDirectory($output) | Out-Null
    foreach ($name in @('research.json', 'research.md')) {
        [IO.File]::Copy((Join-Path $report $name), (Join-Path $output $name), $false)
    }
} catch {
    $message = $_.Exception.Message
    if ($message -cmatch '^research-[a-z-]+(?: CS\d{4}(?:,CS\d{4})*)?$') { throw $message }
    if ($message -eq 'Unsupported Steam build or Assembly-CSharp hash.') { throw 'research-unsupported-steam-build-or-hash' }
    throw ('research-failed-' + $_.Exception.GetType().Name)
} finally {
    $env:DOTNET_CLI_HOME = $originalCliHome
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $originalTelemetry
    if ($work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
