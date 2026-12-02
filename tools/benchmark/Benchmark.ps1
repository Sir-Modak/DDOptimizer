[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('A1', 'B', 'A2')][string]$Phase,
    [Parameter(Mandatory)][ValidateRange(1, 1000)][int]$Run,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]{1,48}$')][string]$Scenario,
    [Parameter(Mandatory)][ValidateRange(0, 4)][int]$VSync,
    [Parameter(Mandatory)][ValidateRange(-1, 1000)][int]$TargetFPS,
    [Parameter(Mandatory)][switch]$ImportComplete,
    [ValidateRange(0, 100000)][int]$ImageCount,
    [ValidateRange(0, 100000)][int]$VideoCount,
    [ValidateRange(0, 1000000)][double]$AssetMiB,
    [ValidateRange(0, 16384)][int]$Width,
    [ValidateRange(0, 16384)][int]$Height,
    [ValidateRange(0, 16)][int]$DisplayCount,
    [ValidateRange(0, 86400)][double]$ImportSeconds,
    [ValidateSet('Thumbnail', 'FPS', 'Combined')][string]$Profile = 'Thumbnail',
    [string]$GameRoot,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../../artifacts/benchmark')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot 'Protocol.ps1')
if (-not $ImportComplete) { throw 'Complete the import and stabilize the editor before sampling.' }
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
    Write-Host 'Keep the workload, focus and window state fixed for 60 seconds.'
    $gpuStatus = 'unavailable'
    $p.Refresh()
    $lastCpu = $p.TotalProcessorTime.TotalSeconds
    $begin = [DateTime]::UtcNow
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $previous = 0.0
    $samples = @(for ($i = 1; $i -le 12; $i++) {
        $delay = [math]::Ceiling(1000 * (5 * $i - $watch.Elapsed.TotalSeconds))
        if ($delay -gt 0) { Start-Sleep -Milliseconds ([int]$delay) }
        $p.Refresh()
        if ($p.HasExited -or $p.StartTime.ToUniversalTime() -ne $processStart) { throw 'Measured process exited or changed.' }
        $cpu = $p.TotalProcessorTime.TotalSeconds
        $now = $watch.Elapsed.TotalSeconds
        $interval = $now - $previous
        if ($interval -lt 3 -or $interval -gt 8 -or $cpu -lt $lastCpu) { throw 'Sampling interval or CPU counter was invalid.' }
        $dedicated = $shared = 'unavailable'
        if ($gpuStatus -ne 'counter-unavailable') {
            try {
                $gpu = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -OperationTimeoutSec 2 -ErrorAction Stop |
                    Where-Object { $_.Name -match ('^pid_' + $editorPid + '_') })
                if ($gpu.Count -and @($gpu | Where-Object { $null -eq $_.DedicatedUsage -or $null -eq $_.SharedUsage }).Count -eq 0) {
                    $dedicated = [math]::Round((($gpu | Measure-Object DedicatedUsage -Sum).Sum / 1MB), 2)
                    $shared = [math]::Round((($gpu | Measure-Object SharedUsage -Sum).Sum / 1MB), 2)
                    $gpuStatus = 'available'
                }
            } catch { $gpuStatus = 'counter-unavailable' }
        }
        [pscustomobject]@{
            Seconds = [math]::Round($now, 3); IntervalSeconds = [math]::Round($interval, 3)
            CPUPercent = [math]::Round(100 * ($cpu - $lastCpu) / $interval / [Environment]::ProcessorCount, 3)
            RAMPrivateMiB = if ($p.PrivateMemorySize64 -gt 0) { [math]::Round($p.PrivateMemorySize64 / 1MB, 2) } else { 'unavailable' }
            WorkingSetMiB = if ($p.WorkingSet64 -gt 0) { [math]::Round($p.WorkingSet64 / 1MB, 2) } else { 'unavailable' }
            GPUDedicatedMiB = $dedicated; GPUSharedMiB = $shared
        }
        $lastCpu = $cpu
        $previous = $now
    })
    $end = $begin.AddSeconds($previous)
    $markers = @()
    if ($Phase -eq 'B') {
        for ($i = 0; $i -lt 7; $i++) {
            $records = @(Read-DDMarkers $log)
            if (@($records | Where-Object { $_.EditorPid -eq $editorPid -and $_.Utc -ge $end }).Count) { break }
            Start-Sleep -Seconds 1
        }
        $markers = @(Confirm-DDMarkers $records $editorPid $processStart $begin $end $installation.GameHash $pluginHash $Profile)
        if ($markers[-1].VSync -ne $VSync -or $markers[-1].TargetFPS -ne $TargetFPS) { throw 'Confirmed plugin settings differ from requested baseline settings.' }
    }
    $p.Refresh()
    if ($p.HasExited -or $p.StartTime.ToUniversalTime() -ne $processStart -or
        (Get-DDHash $installation.Assembly) -ne $installation.GameHash -or (Get-DDLoaderState $root) -ne $loader -or
        (Test-DDOtherExtensions $root)) { throw 'Editor, installation or loader changed during sampling.' }
    if (($Phase -eq 'B' -and (Get-DDHash $plugin) -ne $pluginHash) -or
        ($Phase -ne 'B' -and (Test-Path -LiteralPath $plugin))) { throw 'Plugin state changed during sampling.' }
    $report = [ordered]@{
        Schema = 3; Phase = $Phase; Run = $Run; Scenario = $Scenario; Profile = $Profile; ImportComplete = $true
        SteamBuildId = $installation.BuildId; GameSHA256 = $installation.GameHash; Loader = $loader; PluginSHA256 = $pluginHash
        EditorPid = $editorPid; ProcessStartUtc = $processStart.ToString('O'); BeginUtc = $begin.ToString('O'); EndUtc = $end.ToString('O')
        LogicalProcessors = [Environment]::ProcessorCount; VSync = $VSync; TargetFPS = $TargetFPS
        SettingsEvidence = if ($Phase -eq 'B') { 'plugin' } else { 'operator' }
        GPUStatus = $gpuStatus; Samples = $samples; Markers = $markers
        Workload = [ordered]@{
            Images = if ($PSBoundParameters.ContainsKey('ImageCount')) { $ImageCount } else { 'unavailable' }
            Videos = if ($PSBoundParameters.ContainsKey('VideoCount')) { $VideoCount } else { 'unavailable' }
            AssetMiB = if ($AssetMiB) { $AssetMiB } else { 'unavailable' }
            Width = if ($Width) { $Width } else { 'unavailable' }
            Height = if ($Height) { $Height } else { 'unavailable' }
            Displays = if ($DisplayCount) { $DisplayCount } else { 'unavailable' }
            ImportSeconds = if ($ImportSeconds) { $ImportSeconds } else { 'unavailable' }
        }
        ObservedFPS = if ($Phase -eq 'B') { @($markers | Where-Object { $_.Utc -gt $begin -and $_.Utc -le $end } | ForEach-Object MeasuredFPS) } else { 'unavailable' }
    }
    [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)) | Out-Null
    $filename = Join-Path $OutputDirectory ("$Scenario-$Profile-$Run-$Phase.json")
    $data = [Text.Encoding]::UTF8.GetBytes(($report | ConvertTo-Json -Depth 6))
    $output = [IO.File]::Open($filename, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $output.Write($data, 0, $data.Length) } finally { $output.Dispose() }
    Write-Host ('Saved ' + [IO.Path]::GetFileName($filename))
} finally { $p.Dispose() }
