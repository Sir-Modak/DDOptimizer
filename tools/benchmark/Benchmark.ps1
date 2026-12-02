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
    if ($Phase -eq 'B' -and -not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'Enable plugin diagnostics and restart before benchmarking.' }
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
    $deadline = $fullBegin.AddMinutes(25)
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
            $confirmed = $utc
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
                $epoch = @(Read-DDMarkers $log | Where-Object { $_.EditorPid -eq $editorPid -and $_.Utc -ge $processStart -and
                    $_.PluginSHA256 -ceq $pluginHash -and $_.GameSHA256 -ceq $installation.GameHash })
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
    $end = $fullBegin.AddSeconds($previous)
    $samples = @($stable.ToArray())
    if (-not $begin) { $begin = $end }
    $markers = @()
    if ($Phase -eq 'B' -and $stability -eq 'stable') {
        for ($i = 0; $i -lt 7; $i++) {
            $records = @(Read-DDMarkers $log)
            if (@($records | Where-Object { $_.EditorPid -eq $editorPid -and $_.Utc -ge $end }).Count) { break }
            Start-Sleep -Seconds 1
        }
        $markers = @(Confirm-DDMarkers $records $editorPid $processStart $begin $end $installation.GameHash $pluginHash $Profile)
        if ($markers[-1].VSync -ne $VSync -or $markers[-1].TargetFPS -ne $TargetFPS) { throw 'Confirmed plugin settings differ from requested baseline settings.' }
        if ($markers[0].Features -and $markers[-1].Features.Lazy -eq 'active') {
            $during = @($markers | Where-Object { $_.Utc -ge $begin -and $_.Utc -le $end })
            $firstState = $during[0].Features
            if ($during.Count -lt 3 -or @($during | Where-Object { $_.Features.Pending -ne 0 -or
                $_.Features.Lazy -ne 'active' -or $_.Features.Started -ne $firstState.Started -or
                $_.Features.Completed -ne $firstState.Completed -or $_.Features.Deferred -ne $firstState.Deferred -or
                $_.Features.Cancelled -ne $firstState.Cancelled -or $_.Features.Failed -ne $firstState.Failed }).Count) {
                $stability = 'transient'
            }
        }
    }
    $p.Refresh()
    if ($p.HasExited -or $p.StartTime.ToUniversalTime() -ne $processStart -or
        (Get-DDHash $installation.Assembly) -ne $installation.GameHash -or (Get-DDLoaderState $root) -ne $loader -or
        (Test-DDOtherExtensions $root)) { throw 'Editor, installation or loader changed during sampling.' }
    if (($Phase -eq 'B' -and (Get-DDHash $plugin) -ne $pluginHash) -or
        ($Phase -ne 'B' -and (Test-Path -LiteralPath $plugin))) { throw 'Plugin state changed during sampling.' }
    $report = [ordered]@{
        Schema = 3; Phase = $Phase; Run = $Run; Scenario = $Scenario; Profile = $Profile; ImportComplete = $null -ne $confirmed
        SteamBuildId = $installation.BuildId; GameSHA256 = $installation.GameHash; Loader = $loader; PluginSHA256 = $pluginHash
        EditorPid = $editorPid; ProcessStartUtc = $processStart.ToString('O'); BeginUtc = $begin.ToString('O'); EndUtc = $end.ToString('O')
        LogicalProcessors = [Environment]::ProcessorCount; VSync = $VSync; TargetFPS = $TargetFPS
        SettingsEvidence = if ($Phase -eq 'B') { 'plugin' } else { 'operator' }
        Stability = $stability
        ImportEvidence = if ($Phase -eq 'B' -and $markers.Count -and $markers[-1].Features.Lazy -eq 'active') { 'operator-and-plugin' }
            elseif ($confirmed) { 'operator-and-process' } else { 'unavailable' }
        OperatorConfirmedUtc = if ($confirmed) { $confirmed.ToString('O') } else { 'unavailable' }
        FullBeginUtc = $fullBegin.ToString('O'); FullSamples = $full.ToArray(); Samples = $samples; Markers = $markers
        Workload = [ordered]@{
            Images = if ($PSBoundParameters.ContainsKey('ImageCount')) { $ImageCount } else { 'unavailable' }
            Videos = if ($PSBoundParameters.ContainsKey('VideoCount')) { $VideoCount } else { 'unavailable' }
            AssetMiB = if ($AssetMiB) { $AssetMiB } else { 'unavailable' }
            Width = if ($Width) { $Width } else { 'unavailable' }
            Height = if ($Height) { $Height } else { 'unavailable' }
            Displays = if ($DisplayCount) { $DisplayCount } else { 'unavailable' }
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
    if ($stability -ne 'stable') { throw 'No stable interval. Use the retained report to inspect transient work or timeout.' }
} finally { $p.Dispose() }
