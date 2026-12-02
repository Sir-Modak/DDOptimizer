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
    TargetFPS = $TargetFPS; OutputDirectory = $output }
$answer = Read-Host 'Use a disposable scene and enough disposable video copies to fill more than one catalog screen (at least 512 pixels on one side). Enter the file count, leave blank if unknown, or enter Q to cancel'
if ($answer -eq 'Q') { return }
if ($answer -match '^[1-9][0-9]{0,4}$') { $params.VideoCount = [int]$answer }
$agreement = Read-Host 'Press Enter to confirm the same files and steps in both runs, or enter Q to cancel'
if ($agreement -eq 'Q') { return }
$params.SameWorkloadConfirmed = $true
function Invoke-DDTrial([string]$Phase) {
    [void](Read-Host 'Keep the same scene, display and focus conditions. Press Enter BEFORE starting the import')
    [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($output)) | Out-Null
    $signal = Join-Path $output ("confirmed-$Phase")
    $job = Start-Job -ArgumentList $measure, $params, $Phase, $signal -ScriptBlock {
        param($scriptPath, $options, $phaseName, $confirmation)
        & $scriptPath @options -Phase $phaseName -ConfirmationFile $confirmation
    }
    try {
        $ready = $signal + '.ready'
        $checkUntil = [DateTime]::UtcNow.AddSeconds(30)
        while (-not (Test-Path -LiteralPath $ready) -and $job.State -in @('Running', 'NotStarted') -and
            [DateTime]::UtcNow -lt $checkUntil) { Start-Sleep -Milliseconds 250 }
        if (-not (Test-Path -LiteralPath $ready)) {
            Receive-Job $job
            throw 'Sampler did not start.'
        }
        [void](Read-Host 'Import the files. Immediately drag a new video and check its first frame and playback. Scroll off the first screen for at least 10 seconds, return and check the previews. Remove and reimport one disposable video. Press Enter when done, then focus the editor and wait')
        [IO.File]::WriteAllText($signal, '')
        Receive-Job $job -Wait
        if ($job.State -ne 'Completed') { throw 'Trial measurement failed.' }
    } finally {
        if ($job.State -in @('Running', 'NotStarted')) { Stop-Job $job }
        Remove-Job $job -Force
        foreach ($path in @($signal, ($signal + '.ready'))) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        }
    }
}
Start-Process 'steam://run/1694430'
Invoke-DDTrial A1
[void](Read-Host 'Clear only the temporary scene and test catalog entries so the same files can be freshly imported. Close the editor, then press Enter to install the test package')
Assert-DDEditorClosed $root
$installed = $false
try {
    & (Join-Path $PSScriptRoot 'Setup.ps1') -GameRoot $root
    $installed = $true
    Start-Process 'steam://run/1694430//-ddoptimizer-trial/'
    Invoke-DDTrial B
    $reports = @(Join-Path $output 'trial-Thumbnail-1-A1.json'; Join-Path $output 'trial-Thumbnail-1-B.json')
    try { & (Join-Path $PSScriptRoot '../tools/benchmark/Compare.ps1') -Pair -Report $reports -Output (Join-Path $output 'comparison.json') }
    catch { Write-Warning 'Comparison is invalid. The phase reports and any comparison report were retained.' }
    Write-Host ('Result files: ' + [IO.Path]::GetFileName($output))
} finally {
    if ($installed) {
        [void](Read-Host 'Clear only the temporary scene and test catalog entries. Close the editor, then press Enter to remove the test package')
        & (Join-Path $PSScriptRoot 'Uninstall.ps1') -GameRoot $root
    }
}
