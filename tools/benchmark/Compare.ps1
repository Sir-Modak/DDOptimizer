[CmdletBinding()]
param([Parameter(Mandatory)][string[]]$Report, [Parameter(Mandatory)][string]$Output)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Protocol.ps1')

function Get-Median($Values) {
    $sorted = @($Values | Sort-Object)
    $middle = [int][math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2 -eq 1) { return $sorted[$middle] }
    ($sorted[$middle - 1] + $sorted[$middle]) / 2
}

function Convert-DDUtc($Value) {
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    [datetime]::Parse($Value, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
}

$reports = @(foreach ($path in $Report) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json })
$groups = @($reports | Group-Object -Property Run)
if ($groups.Count -lt 3) { throw 'At least three independent A1/B/A2 triplets are required.' }
$first = $reports[0]
$observed = @()
$intervals = @()
$baselineLoader = $null
$modHash = $null
$settingsByArm = @{}
$metrics = @('CPUPercent', 'RAMPrivateMiB', 'WorkingSetMiB', 'GPUDedicatedMiB', 'GPUSharedMiB')
$runs = @(foreach ($group in $groups) {
    $a1 = @($group.Group | Where-Object Phase -eq 'A1')
    $b = @($group.Group | Where-Object Phase -eq 'B')
    $a2 = @($group.Group | Where-Object Phase -eq 'A2')
    if ($a1.Count -ne 1 -or $b.Count -ne 1 -or $a2.Count -ne 1 -or $group.Count -ne 3) { throw 'Expected one report per phase per run.' }
    $run = @($a1[0], $b[0], $a2[0])
    $previousEnd = $null
    foreach ($r in $run) {
        $start = Convert-DDUtc $r.ProcessStartUtc
        $begin = Convert-DDUtc $r.BeginUtc
        $end = Convert-DDUtc $r.EndUtc
        $session = "$($r.EditorPid)/$($start.Ticks)"
        if ($r.Schema -ne 3 -or $r.Profile -notin @('Thumbnail', 'FPS', 'Combined') -or $r.Profile -ne $first.Profile -or $r.ImportComplete -ne $true -or $end -lt $begin.AddSeconds(60) -or
            $start -gt $begin -or ($previousEnd -and $start -le $previousEnd) -or $session -in $observed -or
            @($intervals | Where-Object { $start -le $_.End -and $end -ge $_.Start }).Count -or
            $r.Samples.Count -ne 12 -or $r.Samples[-1].Seconds -lt 60 -or
            @($r.Samples | Where-Object { $_.IntervalSeconds -lt 3 -or $_.IntervalSeconds -gt 8 }).Count -or
            $r.Scenario -ne $first.Scenario -or $r.GameSHA256 -ne $first.GameSHA256 -or $r.SteamBuildId -ne $first.SteamBuildId -or
            $r.LogicalProcessors -ne $first.LogicalProcessors) {
            throw 'Reports are not independent, complete, and comparable.'
        }
        foreach ($field in @('Images', 'Videos', 'AssetMiB', 'Width', 'Height', 'Displays')) {
            if ($r.Workload.$field -ne $first.Workload.$field) { throw 'Workload properties differed between reports.' }
        }
        $arm = if ($r.Phase -eq 'B' -and $r.Profile -ne 'Thumbnail') { 'optimizer' } else { 'control' }
        $settings = "$($r.VSync)/$($r.TargetFPS)"
        if ($settingsByArm.ContainsKey($arm) -and $settingsByArm[$arm] -ne $settings) {
            throw 'Frame settings varied between reports in the same arm.'
        }
        $settingsByArm[$arm] = $settings
        $observed += $session
        $intervals += @{ Start = $start; End = $end }
        $previousEnd = $end
        if ($r.Phase -eq 'B') {
            if ($r.Loader -ne 'Pinned' -or $r.SettingsEvidence -ne 'plugin' -or $r.PluginSHA256 -cnotmatch '^[A-F0-9]{64}$' -or
                ($modHash -and $r.PluginSHA256 -ne $modHash)) { throw 'Inconsistent plugin build or evidence.' }
            $modHash = $r.PluginSHA256
            foreach ($marker in $r.Markers) { $marker.Utc = Convert-DDUtc $marker.Utc }
            $confirmed = @(Confirm-DDMarkers $r.Markers $r.EditorPid $start $begin $end $r.GameSHA256 $modHash $r.Profile)
            if ($confirmed[-1].VSync -ne $r.VSync -or $confirmed[-1].TargetFPS -ne $r.TargetFPS) {
                throw 'Frame settings do not match the confirmed measurement.'
            }
        } else {
            if ($r.Loader -notin @('Pinned', 'Absent') -or $r.SettingsEvidence -ne 'operator' -or
                $r.PluginSHA256 -ne 'unavailable' -or ($baselineLoader -and $r.Loader -ne $baselineLoader)) {
                throw 'Inconsistent baseline loader or baseline contains the plugin.'
            }
            $baselineLoader = $r.Loader
        }
    }
    $byMetric = [ordered]@{}
    foreach ($metric in $metrics) {
        $phases = [ordered]@{}
        foreach ($r in $run) {
            $values = @($r.Samples | ForEach-Object { $_.$metric })
            $available = @($values | Where-Object { $_ -is [ValueType] -and $_ -ge 0 })
            $phases[$r.Phase] = if ($available.Count -eq 12) {
                @{ Median = (Get-Median $available); Min = ($available | Measure-Object -Minimum).Minimum
                    Max = ($available | Measure-Object -Maximum).Maximum }
            } else { 'unavailable' }
        }
        $delta = if ('unavailable' -in @($phases.Values)) { 'unavailable' }
            else { [math]::Round($phases.B.Median - (($phases.A1.Median + $phases.A2.Median) / 2), 3) }
        $byMetric[$metric] = @{ Phases = $phases; BMinusMeanOfBaselineMedians = $delta }
    }
    @{ Run = $a1[0].Run; Metrics = $byMetric; Workload = $first.Workload; Phases = @($run | ForEach-Object {
        @{ Phase = $_.Phase; ImportSeconds = $_.Workload.ImportSeconds; ObservedFPS = $_.ObservedFPS }
    }) }
})
$summary = [ordered]@{}
foreach ($metric in $metrics) {
    $values = @($runs | ForEach-Object { $_.Metrics[$metric].BMinusMeanOfBaselineMedians } | Where-Object { $_ -ne 'unavailable' })
    $summary[$metric] = if ($values.Count -ge 3) {
        @{ Runs = $values.Count; Median = (Get-Median $values); Min = ($values | Measure-Object -Minimum).Minimum
            Max = ($values | Measure-Object -Maximum).Maximum }
    } else { 'unavailable' }
}
[ordered]@{
    Schema = 3; Scenario = $first.Scenario; Profile = $first.Profile; GameSHA256 = $first.GameSHA256; PluginSHA256 = $modHash
    BaselineLoader = $baselineLoader; ModifiedLoader = 'Pinned'; SettingsByArm = $settingsByArm
    Runs = $runs; Summary = $summary
} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Output -Encoding UTF8
