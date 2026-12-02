[CmdletBinding()]
param([string]$GameRoot, [ValidateRange(0, 4)][int]$VSync = 1, [ValidateRange(-1, 1000)][int]$TargetFPS = -1)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$installation = Find-DDInstallation $GameRoot
$root = $installation.Root
Assert-DDEditorClosed $root
if ((Test-Path -LiteralPath (Get-DDSafePath $root $script:DDJournal)) -or
    (Test-Path -LiteralPath (Get-DDSafePath $root $script:DDPlugin))) { throw 'Remove DDOptimizer before measuring a clean baseline.' }
$measure = Join-Path $PSScriptRoot '../tools/benchmark/Benchmark.ps1'
$output = Join-Path $PSScriptRoot ('../results-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$params = @{ GameRoot = $root; Run = 1; Scenario = 'trial'; Profile = 'Thumbnail'; VSync = $VSync
    TargetFPS = $TargetFPS; OutputDirectory = $output; ImportComplete = $true }
$answer = Read-Host 'Use a disposable test scene and the same workload in both runs. Press Enter to open the baseline, or enter Q to cancel'
if ($answer -eq 'Q') { return }
Start-Process 'steam://run/1694430'
[void](Read-Host 'Open the test scene, finish importing, then press Enter for the 60-second baseline')
& $measure @params -Phase A1
[void](Read-Host 'Close the editor normally, then press Enter to install the test package')
Assert-DDEditorClosed $root
$installed = $false
try {
    & (Join-Path $PSScriptRoot 'Setup.ps1') -GameRoot $root
    $installed = $true
    Start-Process 'steam://run/1694430//-ddoptimizer-trial/'
    [void](Read-Host 'Open the same test scene, finish importing the same videos, then press Enter for 60 seconds')
    & $measure @params -Phase B
    $report = Get-Content -LiteralPath (Join-Path $output 'trial-Thumbnail-1-B.json') -Raw | ConvertFrom-Json
    if ($report.Markers[-1].DecodersReleased -lt 1) { throw 'No completed decoder release was recorded. Retain the reports for diagnosis.' }
    Write-Host ('Result files: ' + [IO.Path]::GetFileName($output))
} finally {
    if ($installed) {
        [void](Read-Host 'Close the editor normally, then press Enter to remove the test package')
        & (Join-Path $PSScriptRoot 'Uninstall.ps1') -GameRoot $root
    }
}
