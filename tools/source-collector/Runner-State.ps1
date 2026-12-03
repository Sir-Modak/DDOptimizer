[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../benchmark/ReferencePlan.ps1')

# Read-only safety gate. No editor launch, install, repair, deletion or downloads.
$report = [ordered]@{ Schema = 1; Status = 'blocked'; Stage = 'installation'; Reason = $null }
function Read-P0File([string]$Root,[string]$Relative) {
    $path = Get-DDSafePath $Root $Relative
    if (-not (Test-Path -LiteralPath $path)) { return [ordered]@{ Present = $false; SHA256 = $null } }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'p0-not-plain-file' }
    [ordered]@{ Present = $true; SHA256 = Get-DDHash $path }
}
try {
    $installation = Find-DDInstallation
    $report.GameSHA256 = $installation.GameHash
    $report.SteamBuildId = $installation.BuildId
    $report.Stage = 'processes'
    $processes = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    try { $report.EditorProcessCount = $processes.Count }
    finally { foreach ($process in $processes) { $process.Dispose() } }
    $report.Stage = 'installation-state'
    $report.Loader = Get-DDLoaderState $installation.Root
    $report.Plugin = Read-P0File $installation.Root $script:DDPlugin
    $report.Adapter = Read-P0File $installation.Root 'BepInEx/plugins/DDScenario.dll'
    $report.Journal = Read-P0File $installation.Root $script:DDJournal
    $report.AlphaJournal = Read-P0File $installation.Root 'DDOptimizer-install.json'
    $report.LockPresent = Test-Path -LiteralPath (Get-DDSafePath $installation.Root 'DDOptimizer-0.2.lock')
    $report.StageEntries = @(Get-ChildItem -LiteralPath $installation.Root -Filter '.ddoptimizer-stage-*' -Force).Count
    $report.OtherExtensions = Test-DDOtherExtensions $installation.Root $report.Adapter.SHA256
    if ($report.Journal.Present) {
        try {
            $journal = Read-DDJournal $installation.Root
            $report.JournalRecord = [ordered]@{ Valid = $true; OwnsLoader = $journal.OwnsLoader; PluginSHA256 = $journal.PluginSHA256 }
        } catch { $report.JournalRecord = [ordered]@{ Valid = $false } }
    }
    $report.Stage = 'reference'
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $reference = Read-DDReferencePlan $repo $installation
    $referenceRoot = Join-Path $reference.Root 'reference-story'
    $story = Get-DDReferenceFile $referenceRoot 'reference.ddstory'
    $proof = Get-DDReferenceFile $referenceRoot 'reference.json'
    $record = Get-Content -LiteralPath $proof -Raw -Encoding UTF8 | ConvertFrom-Json
    $report.ReferenceSHA256 = Get-DDHash $story
    $report.WorkloadSHA256 = $reference.ManifestSHA256
    $report.ReferenceBytes = (Get-Item -LiteralPath $story).Length
    $report.VerifiedAssets = @($reference.Lines).Count
    $report.ReferenceValid = (
        $report.ReferenceSHA256 -ceq '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702' -and
        $report.ReferenceSHA256 -ceq $record.StorySHA256 -and
        $report.WorkloadSHA256 -ceq 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63' -and
        $report.WorkloadSHA256 -ceq $record.WorkloadSHA256 -and
        $record.GameSHA256 -ceq $installation.GameHash -and
        $record.Evidence -ceq 'native-saved-reopened;animated-videos=8;animated-props=10;static-props=2' -and
        $report.ReferenceBytes -eq $record.StoryBytes -and $report.VerifiedAssets -eq 13)
    if (-not $report.ReferenceValid) { throw 'p0-reference-mismatch' }
    $report.Stage = 'safety-gate'
    $blockers = @(
        if ($report.EditorProcessCount -ne 0) { 'editor-active' }
        if ($report.Loader -notin @('Absent','Pinned')) { 'loader-conflict' }
        if ($report.Plugin.Present) { 'plugin-present' }
        if ($report.Adapter.Present) { 'adapter-present' }
        if ($report.Journal.Present) { 'journal-present' }
        if ($report.AlphaJournal.Present) { 'alpha-journal-present' }
        if ($report.LockPresent) { 'deployment-lock-present' }
        if ($report.StageEntries -ne 0) { 'stage-remnants-present' }
        if ($report.OtherExtensions) { 'other-extensions' }
    )
    $report.Blockers = $blockers
    if ($blockers.Count -eq 0) { $report.Status = 'clean'; $report.Stage = 'complete' }
    else { $report.Reason = 'installation-not-clean' }
} catch {
    $reason = $_.Exception.Message
    $report.Reason = if ($reason -cmatch '^p0-[a-z-]+$') { $reason } else { $_.Exception.GetType().Name }
}
if (Test-Path -LiteralPath $OutputDirectory) { throw 'p0-output-exists' }
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$json = ConvertTo-Json -InputObject $report -Depth 6
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'scene-preflight.json'), $json, [Text.UTF8Encoding]::new($false))
Write-Output ('P0 state: ' + $report.Status + '; stage: ' + $report.Stage + '; reason: ' + $report.Reason)
Write-Output ('P0 evidence: ' + (ConvertTo-Json -InputObject $report -Depth 6 -Compress))
