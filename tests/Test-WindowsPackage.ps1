[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RunDirectory,
    [Parameter(Mandatory)][string]$BuildDirectory,
    [Parameter(Mandatory)][string]$BepInExZip
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$installation = Find-DDInstallation
$artifacts = Get-Content -LiteralPath (Join-Path $BuildDirectory 'build.json') -Raw | ConvertFrom-Json
$steam = Join-Path $RunDirectory 'steam-package-fixture'
$steamApps = Join-Path $steam 'steamapps'
$root = Join-Path $steamApps 'common/DDOptimizer Test Fixture'
$managed = Join-Path $root $script:DDManaged
[IO.Directory]::CreateDirectory($managed) | Out-Null
$manifest = @'
"AppState"
{
    "appid"      "1694430"
    "installdir" "DDOptimizer Test Fixture"
    "buildid"    "26266074"
}
'@
[IO.File]::WriteAllText((Join-Path $steamApps 'appmanifest_1694430.acf'), $manifest)
[IO.File]::WriteAllText((Join-Path $root "$script:DDEditor.exe"), 'Synthetic placeholder. Never launched.')
$assembly = Join-Path $managed 'Assembly-CSharp.dll'
[IO.File]::Copy($installation.Assembly, $assembly, $false)
$loaderArea = Join-Path $RunDirectory 'package-loader'
[IO.Directory]::CreateDirectory($loaderArea) | Out-Null
$loader = Expand-DDLoader $loaderArea $BepInExZip
$plugin = Get-DDSafePath $root $script:DDPlugin

foreach ($state in @('Absent', 'Pinned')) {
    if ($state -eq 'Pinned') {
        foreach ($entry in Get-DDLoaderEntries) {
            $destination = Get-DDSafePath $root $entry.Relative
            [IO.Directory]::CreateDirectory((Split-Path -Parent $destination)) | Out-Null
            [IO.File]::Copy((Join-Path $loader $entry.Relative), $destination, $false)
        }
    }
    & (Join-Path $PSScriptRoot '../scripts/Install.ps1') -GameRoot $root -BuildDirectory $BuildDirectory -BepInExZip $BepInExZip
    if ((Get-DDHash $plugin) -ne $artifacts.PluginSHA256 -or (Get-DDLoaderState $root) -ne 'Pinned') {
        throw 'Package installation produced inconsistent files.'
    }
    & (Join-Path $PSScriptRoot '../scripts/Uninstall.ps1') -GameRoot $root
    if ((Test-Path -LiteralPath $plugin) -or (Get-DDLoaderState $root) -ne $state -or
        (Get-DDHash $assembly) -ne $installation.GameHash -or (Get-DDHash $installation.Assembly) -ne $installation.GameHash) {
        throw 'Package removal or source preservation failed.'
    }
}
