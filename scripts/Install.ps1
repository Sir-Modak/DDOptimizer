[CmdletBinding()]
param([string]$GameRoot, [string]$BepInExZip, [string]$BuildDirectory = (Join-Path $PSScriptRoot '../artifacts/build'))
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$installation = Find-DDInstallation $GameRoot
Assert-DDEditorClosed $installation.Root
$build = Get-Content -LiteralPath (Join-Path $BuildDirectory 'build.json') -Raw | ConvertFrom-Json
if ($build.Version -ne '0.2.0' -or $build.GameSHA256 -ne $installation.GameHash -or $build.SteamBuildId -ne $installation.BuildId -or
    $build.BepInExSHA256 -ne $script:DDDependencies.BepInExHash -or $build.PluginSHA256 -cnotmatch '^[A-F0-9]{64}$') {
    throw 'Build report is incompatible with this installation.'
}
$work = New-DDWorkDirectory
try {
    $loader = Expand-DDLoader $work $BepInExZip
    $lock = Enter-DDDeploymentLock $installation.Root
    try {
        if ((Get-DDHash $installation.Assembly) -ne $installation.GameHash) { throw 'Game changed after discovery.' }
        Invoke-DDInstall $installation.Root (Join-Path $BuildDirectory 'DDOptimizer.dll') $loader $build.PluginSHA256
    } finally { $lock.Dispose() }
    Write-Host 'DDOptimizer 0.2.0 installed.'
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
