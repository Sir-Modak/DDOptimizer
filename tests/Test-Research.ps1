[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dotnet,
    [Parameter(Mandatory)][string]$BepInExZip
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../tools/source-collector/research/Compile.ps1')
$dotnet = (Get-Item -LiteralPath $Dotnet).FullName
$work = New-DDWorkDirectory
$originalCliHome = $env:DOTNET_CLI_HOME
$originalTelemetry = $env:DOTNET_CLI_TELEMETRY_OPTOUT
try {
    $env:DOTNET_CLI_HOME = $work
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $loader = Expand-DDLoader $work $BepInExZip
    $fixture = Join-Path $PSScriptRoot 'ResearchFixture.cs'
    $harness = Build-DDResearchAnalyzer $dotnet $loader (Join-Path $work 'build') @($fixture) 'ResearchFixture'
    & $dotnet $harness $work
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic research tests failed.' }
    $analyzer = Build-DDResearchAnalyzer $dotnet $loader (Join-Path $work 'prod')
    # The production verifier must refuse synthetic evidence even when its schema is valid.
    $previousErrorPreference = $ErrorActionPreference
    try {
        # The negative case deliberately writes to stderr. Windows PowerShell 5.1 otherwise
        # terminates on that native error before the asserted exit code can be checked.
        $ErrorActionPreference = 'Continue'
        & $dotnet $analyzer verify $work *> $null
        $result = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previousErrorPreference }
    if ($result -ne 1) { throw 'Production verifier did not reject synthetic evidence.' }
    Write-Host 'PASS production entry point refuses fixture provenance.'
} finally {
    $env:DOTNET_CLI_HOME = $originalCliHome
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $originalTelemetry
    Remove-Item -LiteralPath $work -Recurse -Force
}
