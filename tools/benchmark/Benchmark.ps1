[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('A1', 'B', 'A2')][string]$Phase,
    [Parameter(Mandatory)][ValidateRange(1, 1000)][int]$Run,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]{1,48}$')][string]$Scenario,
    [Parameter(Mandatory)][ValidateRange(0, 4)][int]$VSync,
    [Parameter(Mandatory)][ValidateRange(-1, 1000)][int]$TargetFPS,
    [switch]$ImportComplete,
    [ValidateRange(0, 100000)][int]$ImageCount,
    [ValidateRange(0, 100000)][int]$VideoCount,
    [ValidateRange(0, 1000000)][double]$AssetMiB,
    [ValidateRange(0, 16384)][int]$Width,
    [ValidateRange(0, 16384)][int]$Height,
    [ValidateRange(0, 16)][int]$DisplayCount,
    [ValidateRange(0, 86400)][double]$ImportSeconds,
    [ValidateSet('Thumbnail', 'FPS', 'Combined')][string]$Profile = 'Thumbnail',
    [string]$GameRoot,
    [string]$ConfirmationFile,
    [switch]$SameWorkloadConfirmed,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../../artifacts/benchmark')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot 'Protocol.ps1')
. (Join-Path $PSScriptRoot 'GPU.ps1')
if (-not $ImportComplete -and -not $ConfirmationFile) { throw 'Confirm completed import or supply the trial confirmation file.' }
$installation = Find-DDInstallation $GameRoot
$root = $installation.Root
if (Test-DDOtherExtensions $root) { throw 'Use an installation without other plugins or patchers.' }
$loader = Get-DDLoaderState $root
if ($loader -eq 'Conflict') { throw 'Unrecognized loader state.' }
$plugin = Get-DDSafePath $root $script:DDPlugin
$pluginHash = if (Test-Path -LiteralPath $plugin -PathType Leaf) { Get-DDHash $plugin } else { 'unavailable' }
if (($Phase -eq 'B') -ne ($pluginHash -ne 'unavailable') -or ($Phase -eq 'B' -and $loader -ne 'Pinned')) {
    throw 'Expected no DDOptimizer plugin for A1/A2, and the pinned loader plus 0.2.0 for B.'
}
$processes = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
if ($processes.Count -ne 1 -or $processes[0].Path -ne $installation.Exe) {
    foreach ($process in $processes) { $process.Dispose() }
    throw 'Start exactly one editor from the selected Steam installation.'
}
$p = $processes[0]
try {
    $editorPid = $p.Id
    $processStart = $p.StartTime.ToUniversalTime()
    $log = Get-DDSafePath $root 'BepInEx/LogOutput.log'
    $p.Refresh()
    $lastCpu = $p.TotalProcessorTime.TotalSeconds
    $fullBegin = [DateTime]::UtcNow
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if ($ConfirmationFile) { [IO.File]::WriteAllText(($ConfirmationFile + ".ready"), "") }
    $previous = 0.0
    $full = New-Object 'System.Collections.Generic.List[object]'
    $stable = New-Object 'System.Collections.Generic.List[object]'
    $begin = $null
    $confirmed = if (-not $ConfirmationFile) { $fullBegin } else { $null }
    $stability = 'timeout'
    $issues = [Collections.Generic.List[string]]::new()
    $readMarkers = {
        if (Test-Path -LiteralPath $log -PathType Leaf) {
            Read-DDMarkers $log | Where-Object { $_.EditorPid -eq $editorPid -and $_.Utc -ge $processStart -and
                $_.PluginSHA256 -ceq $pluginHash -and $_.GameSHA256 -ceq $installation.GameHash }
        }
    }
    $deadline = $fullBegin.AddMinutes(25)
    try {
        for ($i = 1; $i -le 300; $i++) {
            $delay = [math]::Ceiling(1000 * (5 * $i - $watch.Elapsed.TotalSeconds))
            if ($delay -gt 0) { Start-Sleep -Milliseconds ([int]$delay) }
            $p.Refresh()
            if ($p.HasExited -or $p.StartTime.ToUniversalTime() -ne $processStart) { throw 'Measured process exited or changed.' }
            $cpu = $p.TotalProcessorTime.TotalSeconds
            $now = $watch.Elapsed.TotalSeconds
            $utc = $fullBegin.AddSeconds($now)
            $interval = $now - $previous
            if ($interval -lt 3 -or $interval -gt 8 -or $cpu -lt $lastCpu) { throw 'Sampling interval or CPU counter was invalid.' }
            $gpu = Get-DDGpuSample $editorPid
            $sample = [pscustomobject]@{
                Utc = $utc.ToString('O'); Seconds = [math]::Round($now, 3); IntervalSeconds = [math]::Round($interval, 3)
                CPUPercent = [math]::Round(100 * ($cpu - $lastCpu) / $interval / [Environment]::ProcessorCount, 3)
                RAMPrivateMiB = if ($p.PrivateMemorySize64 -gt 0) { [math]::Round($p.PrivateMemorySize64 / 1MB, 2) } else { 'unavailable' }
                WorkingSetMiB = if ($p.WorkingSet64 -gt 0) { [math]::Round($p.WorkingSet64 / 1MB, 2) } else { 'unavailable' }
                GPUDedicatedMiB = $gpu.Dedicated; GPUSharedMiB = $gpu.Shared
                GPUSource = $gpu.Source; GPUValid = $gpu.Valid; GPUReason = $gpu.Reason; GPUInstances = $gpu.Instances
            }
            $full.Add($sample)
            $lastCpu = $cpu
            $previous = $now
            if (-not $confirmed -and (Test-Path -LiteralPath $ConfirmationFile -PathType Leaf)) {
                $confirmed = (Get-Item -LiteralPath $ConfirmationFile).LastWriteTimeUtc
                $deadline = $confirmed.AddMinutes(5)
            }

            if ($begin) {
                $copy = $sample | Select-Object *
                $copy.Seconds = [math]::Round(($utc - $begin).TotalSeconds, 3)
                $stable.Add($copy)
                if ($stable.Count -eq 12) { $stability = 'stable'; break }
            } elseif ($confirmed -and ($utc - $confirmed).TotalSeconds -ge 12) {
                $ready = $false
                if ($Phase -eq 'B') {
                    try { $epoch = @(& $readMarkers) } catch { $epoch = @() }
                    if ($epoch.Count -and $epoch[-1].Features -and $epoch[-1].Features.Lazy -eq 'active') {
                        $ready = Test-DDSettled $epoch $confirmed $utc
                    } else {
                        $ready = ($utc - $confirmed).TotalSeconds -ge 15
                    }
                } elseif ($full.Count -ge 3) {
                    $tail = @($full | Select-Object -Last 3)
                    $ram = $tail | Measure-Object RAMPrivateMiB -Minimum -Maximum
                    $load = $tail | Measure-Object CPUPercent -Minimum -Maximum
                    $ready = $ram.Minimum -gt 0 -and ($ram.Maximum - $ram.Minimum) -le [math]::Max(64, 0.05 * $ram.Maximum) -and
                        ($load.Maximum - $load.Minimum) -le [math]::Max(3, 0.5 * $load.Maximum)
                }
                if ($ready) {
                    $begin = $utc
                }
            }
            if ($utc -ge $deadline) { break }
        }
    } catch {
        $stability = 'interrupted'
        $issues.Add('sampling-interrupted')
    }
    $end = $fullBegin.AddSeconds($previous)
    $samples = @($stable.ToArray())
    if (-not $begin) { $begin = $end }
    $markers = @()
    $featureValidation = $null
    if ($Phase -eq 'B') {
        try {
            for ($i = 0; $i -lt 7; $i++) {
                $markers = @(& $readMarkers)
                if ($stability -ne 'stable' -or @($markers | Where-Object Utc -ge $end).Count) { break }
                Start-Sleep -Seconds 1
            }
        } catch { $issues.Add('marker-read-failed') }
        if ($stability -eq 'stable') {
            try {
                $validated = @(Confirm-DDMarkers $markers $editorPid $processStart $begin $end $installation.GameHash $pluginHash $Profile)
                if ($validated[-1].VSync -ne $VSync -or $validated[-1].TargetFPS -ne $TargetFPS) {
                    $issues.Add('frame-settings-mismatch')
                }
            } catch { $issues.Add($_.Exception.Message) }
            if ($markers.Count -and $markers[-1].Features.Lazy -eq 'active') {
                $during = @($markers | Where-Object { $_.Utc -ge $begin -and $_.Utc -le $end })
                $firstState = $during[0].Features
                if ($during.Count -lt 3 -or @($during | Where-Object {
                    $_.Features.Pending -ne 0 -or $_.Features.Imports.Pending -gt 0 -or
                    $_.Features.Lazy -ne 'active' -or $_.Features.Started -ne $firstState.Started -or
                    $_.Features.Completed -ne $firstState.Completed -or $_.Features.Deferred -ne $firstState.Deferred -or
                    $_.Features.Cancelled -ne $firstState.Cancelled -or $_.Features.Failed -ne $firstState.Failed -or
                    $_.Features.Evicted -ne $firstState.Evicted -or
                    $_.Features.Imports.Started -ne $firstState.Imports.Started -or
                    $_.Features.Imports.Completed -ne $firstState.Imports.Completed -or
                    $_.Features.Imports.Failed -ne $firstState.Imports.Failed }).Count) {
                    $stability = 'transient'
                }
            }
        }
        if ($ConfirmationFile) {
            $featureValidation = Get-DDTrialFeatures $markers $fullBegin
            foreach ($name in $featureValidation.Keys) {
                if (-not $featureValidation[$name].Valid) { $issues.Add($name + ':' + $featureValidation[$name].Reason) }
            }
        }
    }
    try {
        $p.Refresh()
        if ($p.HasExited -or $p.StartTime.ToUniversalTime() -ne $processStart -or
            (Get-DDHash $installation.Assembly) -ne $installation.GameHash -or (Get-DDLoaderState $root) -ne $loader -or
            (Test-DDOtherExtensions $root)) { $issues.Add('editor-installation-or-loader-changed') }
        if (($Phase -eq 'B' -and (Get-DDHash $plugin) -ne $pluginHash) -or
            ($Phase -ne 'B' -and (Test-Path -LiteralPath $plugin))) { $issues.Add('plugin-state-changed') }
    } catch { $issues.Add('installation-recheck-failed') }
    if ($stability -ne 'stable') { $issues.Add('measurement-' + $stability) }
    if ($ConfirmationFile -and -not $SameWorkloadConfirmed) { $issues.Add('workload-not-confirmed') }
    $status = if ($issues.Count -eq 0) { 'valid' }
        elseif ($stability -eq 'stable' -and $featureValidation -and @($featureValidation.Values | Where-Object Valid).Count) { 'partial' }
        else { 'invalid' }
    $report = [ordered]@{
        Schema = 3; Phase = $Phase; Run = $Run; Scenario = $Scenario; Profile = $Profile; ImportComplete = $null -ne $confirmed
        SteamBuildId = $installation.BuildId; GameSHA256 = $installation.GameHash; Loader = $loader; PluginSHA256 = $pluginHash
        EditorPid = $editorPid; ProcessStartUtc = $processStart.ToString('O'); BeginUtc = $begin.ToString('O'); EndUtc = $end.ToString('O')
        LogicalProcessors = [Environment]::ProcessorCount; VSync = $VSync; TargetFPS = $TargetFPS
        SettingsEvidence = if ($Phase -eq 'B') { 'plugin' } else { 'operator' }
        Stability = $stability; ValidationStatus = $status; ValidationIssues = $issues.ToArray(); FeatureValidation = $featureValidation
        ImportEvidence = if ($Phase -eq 'B' -and $featureValidation -and $featureValidation.Lazy.Valid) { 'operator-and-plugin' }
            elseif ($confirmed) { 'operator-and-process' } else { 'unavailable' }
        OperatorConfirmedUtc = if ($confirmed) { $confirmed.ToString('O') } else { 'unavailable' }
        FullBeginUtc = $fullBegin.ToString('O'); FullSamples = $full.ToArray(); Samples = $samples; Markers = $markers
        ImportSamples = @($full | Where-Object { $confirmed -and [datetime]$_.Utc -le $confirmed })
        Workload = [ordered]@{
            SameInBothArms = if ($SameWorkloadConfirmed) { 'operator-confirmed' } else { 'unknown' }
            Images = if ($PSBoundParameters.ContainsKey('ImageCount')) { $ImageCount } else { 'unknown' }
            Videos = if ($PSBoundParameters.ContainsKey('VideoCount')) { $VideoCount } else { 'unknown' }
            AssetMiB = if ($AssetMiB) { $AssetMiB } else { 'unknown' }
            Width = if ($Width) { $Width } else { 'unknown' }
            Height = if ($Height) { $Height } else { 'unknown' }
            Displays = if ($DisplayCount) { $DisplayCount } else { 'unknown' }
            ImportSeconds = if ($ImportSeconds) { $ImportSeconds } elseif ($confirmed -and $ConfirmationFile) {
                [math]::Round(($confirmed - $fullBegin).TotalSeconds, 1)
            } else { 'unavailable' }
        }
        ObservedFPS = if ($Phase -eq 'B') { @($markers | Where-Object { $_.Utc -gt $begin -and $_.Utc -le $end } | ForEach-Object MeasuredFPS) } else { 'unavailable' }
    }
    [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)) | Out-Null
    $filename = Join-Path $OutputDirectory ("$Scenario-$Profile-$Run-$Phase.json")
    $data = [Text.Encoding]::UTF8.GetBytes(($report | ConvertTo-Json -Depth 6))
    $output = [IO.File]::Open($filename, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $output.Write($data, 0, $data.Length) } finally { $output.Dispose() }
    Write-Host ('Saved ' + [IO.Path]::GetFileName($filename))
    if ($status -ne 'valid') {
        Write-Warning ('Measurement ' + $status + '. See ValidationIssues in the saved report.')
        if (-not $ConfirmationFile) { throw 'Benchmark validation failed. See the saved report.' }
    }
} finally { $p.Dispose() }
