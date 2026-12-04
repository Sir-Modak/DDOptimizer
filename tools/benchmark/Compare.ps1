[CmdletBinding()]
param([Parameter(Mandatory)][string[]]$Report, [Parameter(Mandatory)][string]$Output, [switch]$Pair,[switch]$P4,[switch]$VerifiedRollbackAndSource)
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

function Get-DDMetric($Runs, [string]$Metric, [string]$Collection, [bool]$Trial) {
    $source = $null
    if ($Metric -like 'GPU*' -and @($Runs | Where-Object {
        @($_.$Collection | Where-Object { $_ -and $_.PSObject.Properties['GPUSource'] }).Count -gt 0
    }).Count) {
        foreach ($candidate in @('CIM', 'PDH')) {
            if (@($Runs | Where-Object { @($_.$Collection | Where-Object {
                    $_.GPUSource -eq $candidate -and $_.GPUValid -eq $true -and $_.$Metric -is [ValueType]
                }).Count -lt $(if ($Trial) { 3 } else { 12 }) }).Count -eq 0) {
                $source = $candidate
                break
            }
        }
        if (-not $source) { $source = 'unavailable' }
    }
    $phases = [ordered]@{}
    foreach ($item in $Runs) {
        $values = @($item.$Collection | Where-Object { -not $source -or ($_.GPUValid -and $_.GPUSource -eq $source) } |
            ForEach-Object { $_.$Metric } | Where-Object { $_ -is [ValueType] -and $_ -ge 0 })
        $minimum = if ($Trial) { 3 } else { 12 }
        if ($values.Count -lt $minimum) { $phases[$item.Phase] = 'unavailable'; continue }
        $limits = $values | Measure-Object -Minimum -Maximum
        $sortedValues = @($values | Sort-Object)
        $p95 = $sortedValues[[int][math]::Ceiling(0.95 * $sortedValues.Count) - 1]
        $phases[$item.Phase] = @{ Median = (Get-Median $values); P95 = $p95; Min = $limits.Minimum; Max = $limits.Maximum; Samples = $values.Count }
    }
    $delta = $percent = 'unavailable'
    if ('unavailable' -notin @($phases.Values)) {
        $baseline = if ($Trial) { $phases.A1.Median } else { ($phases.A1.Median + $phases.A2.Median) / 2 }
        $delta = [math]::Round($phases.B.Median - $baseline, 3)
        if ($baseline -gt 0) { $percent = [math]::Round(100 * $delta / $baseline, 2) }
    }
    @{ Phases = $phases; BMinusMeanOfBaselineMedians = $delta; RelativePercent = $percent; GPUSource = $source }
}

function Get-DDPairDelta($Baseline, $Optimized) {
    if ($Baseline -isnot [ValueType] -or $Optimized -isnot [ValueType] -or $Baseline -lt 0 -or $Optimized -lt 0) { return 'unavailable' }
    @{ A1 = $Baseline; B = $Optimized; Delta = [math]::Round($Optimized - $Baseline, 3)
        RelativePercent = if ($Baseline -gt 0) { [math]::Round(100 * ($Optimized - $Baseline) / $Baseline, 2) } else { 'unavailable' } }
}

# Preserve per-arm observations on invalid comparisons without presenting a delta.
function Get-DDObservedMetric($Samples,[string]$Metric) {
    $source = $null
    if ($Metric -like 'GPU*') {
        $best = 0
        foreach ($candidate in @('CIM','PDH')) {
            $count = @($Samples | Where-Object {
                $_.GPUValid -eq $true -and $_.GPUSource -eq $candidate -and $_.$Metric -is [ValueType] -and $_.$Metric -ge 0
            }).Count
            if ($count -gt $best) { $best = $count; $source = $candidate }
        }
        if (-not $source) { return 'unavailable' }
    }
    $values = @($Samples | Where-Object { -not $source -or ($_.GPUValid -eq $true -and $_.GPUSource -eq $source) } |
        ForEach-Object { $_.$Metric } | Where-Object { $_ -is [ValueType] -and $_ -isnot [bool] -and $_ -ge 0 })
    if ($values.Count -eq 0) { return 'unavailable' }
    $sorted = @($values | Sort-Object)
    [ordered]@{ Samples = $values.Count; Median = (Get-Median $values)
        P95 = $sorted[[int][math]::Ceiling(.95 * $sorted.Count) - 1]; Min = $sorted[0]; Max = $sorted[-1]; GPUSource = $source }
}

function Get-DDReferenceFocus($Report,[string]$Window) {
    if (-not $Report) { return $null }
    $work = $Report.Workload
    switch ($Window) {
        'static' { if ($work.SceneFocus -cmatch '^([01]) ([01])$') { return ($Matches[1] -eq '1') } }
        'animated' { if ($work.SceneFocus -cmatch '^([01]) ([01])$') { return ($Matches[2] -eq '1') } }
        'recovery' { if ($work.SteadyFocused -is [bool]) { return $work.SteadyFocused } }
        'catalog' { if ($work.CatalogFocusStable -eq $true -and $work.CatalogFocused -is [bool]) { return $work.CatalogFocused } }
        'startup' { if ($work.StartupFocusStable -eq $true -and $work.Focused -is [bool]) { return $work.Focused } }
    }
    $null
}

function Get-DDReferenceFocusEvidence($Reports) {
    $a = @($Reports | Where-Object Phase -eq 'A1')
    $b = @($Reports | Where-Object Phase -eq 'B')
    $result = [ordered]@{}
    foreach ($window in @('startup','catalog','static','animated','recovery')) {
        $left = if ($a.Count -eq 1) { Get-DDReferenceFocus $a[0] $window } else { $null }
        $right = if ($b.Count -eq 1) { Get-DDReferenceFocus $b[0] $window } else { $null }
        $state = if ($left -isnot [bool] -or $right -isnot [bool]) { 'unknown' }
            elseif ($left -ne $right) { 'mismatch' } else { 'matched' }
        $result[$window] = [ordered]@{ A1 = $left; B = $right; State = $state }
    }
    $result
}

function Get-DDReferenceObservations($Reports) {
    $collections = [ordered]@{ startup = 'StartupSamples'; catalog = 'CatalogSamples'; offscreen = 'OffscreenSamples'
        returned = 'ReturnedSamples'; static = 'StaticSamples'; animated = 'AnimatedSamples'; recovery = 'Samples'; full = 'FullSamples' }
    foreach ($report in $Reports) {
        $windows = [ordered]@{}
        foreach ($name in $collections.Keys) {
            $collection = $collections[$name]
            $samples = @($report.$collection | Where-Object { $null -ne $_ })
            $metrics = [ordered]@{}
            foreach ($metric in @('CPUPercent','RAMPrivateMiB','WorkingSetMiB','GPUDedicatedMiB','GPUSharedMiB')) {
                $metrics[$metric] = Get-DDObservedMetric $samples $metric
            }
            $windows[$name] = [ordered]@{ SampleCount = $samples.Count; Metrics = $metrics }
        }
        [ordered]@{ Phase = $report.Phase; Stability = $report.Stability
            StartupFocusSnapshot = $report.Workload.Focused; Windows = $windows
            ObservedFPS = $report.ObservedFPS; CatalogCycles = $report.CatalogCycles }
    }
}

function Save-DDInvalidPair($Reports, [string]$Reason, [string]$FailureKind = 'validation-rejection') {
    $reference = @($Reports | Where-Object Scenario -eq 'reference-ab').Count -gt 0
    $partial = @($Reports | Where-Object ValidationStatus -eq 'partial').Count -gt 0
    $record = [ordered]@{
        Status = if ($partial -and -not $reference) { 'partial' } else { 'invalid' }
        WorkloadMode = if ($reference) { 'fixed-reference' } elseif (@($Reports | Where-Object Scenario -eq 'catalog').Count) { 'startup/catalog-only' } else { 'standard' }
        Schema = 3; Reason = $Reason; FailureKind = $FailureKind; Phases = @($Reports | ForEach-Object {
            @{ Phase = $_.Phase; ValidationStatus = $_.ValidationStatus; ValidationIssues = $_.ValidationIssues
                Workload = $_.Workload; FeatureValidation = $_.FeatureValidation }
        })
    }
    if ($reference) {
        $complete = @($Reports).Count -eq 2 -and @($Reports | Where-Object Phase -eq 'A1').Count -eq 1 -and
            @($Reports | Where-Object Phase -eq 'B').Count -eq 1 -and @($Reports | Where-Object {
                $_.Stability -ne 'stable' -or $_.StaticSamples.Count -ne 12 -or $_.AnimatedSamples.Count -ne 12 -or
                $_.Samples.Count -ne 12 -or $_.CatalogCycles.Count -ne 2
            }).Count -eq 0
        $record.ExecutionStatus = if ($complete) { 'complete' } else { 'incomplete' }
        $record.FunctionalStatus = if (@($Reports | Where-Object {
            $_.ValidationIssues -contains 'reference-feature-not-verified' -or $_.ValidationIssues -contains 'reference-eviction-not-confirmed'
        }).Count) { 'invalid' } elseif ($complete -and @($Reports | Where-Object ValidationStatus -ne 'valid').Count -eq 0) { 'valid' }
            else { 'unverified' }
        $record.ComparabilityStatus = 'not-accepted'
        $record.FocusWindows = Get-DDReferenceFocusEvidence $Reports
        $record.Observations = @(Get-DDReferenceObservations $Reports)
    }
    $record | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath $Output -Encoding UTF8
}
if ($P4) {
    $r4 = @(foreach ($path in $Report) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json })
    $e4 = @{}
    foreach ($arm in $r4) {
        $path = Join-Path (Split-Path -Parent $Output) ('functional-' + $arm.Phase + '.json')
        if (Test-Path -LiteralPath $path -PathType Leaf) { $e4[$arm.Phase] = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json }
    }
    Compare-DDP4 $r4 $e4 ([bool]$VerifiedRollbackAndSource) | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $Output -Encoding UTF8
    return
}
$reports = @()
try {
    $reports = @(foreach ($path in $Report) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json })
    $groups = @($reports | Group-Object -Property Run)
    if (-not $Pair -and $groups.Count -lt 3) { throw 'At least three independent A1/B/A2 triplets are required.' }
    if ($Pair -and ($groups.Count -ne 1 -or $reports.Count -ne 2)) { throw 'Pair mode requires one A1 and one B report.' }
    $first = $reports[0]
    $automated = $first.Control -eq 'same-loader-and-harness'
    $referenceRun = $automated -and $first.Scenario -eq 'reference-ab'
    $rejected = @($reports | Where-Object { $_.ValidationStatus -and $_.ValidationStatus -ne 'valid' })
    $featureRejected = $referenceRun -and $rejected.Count -eq 1 -and $rejected[0].Phase -eq 'B' -and
        @($rejected[0].ValidationIssues).Count -eq 1 -and $rejected[0].ValidationIssues[0] -eq 'reference-feature-not-verified'
    if ($Pair -and $rejected.Count -and -not $featureRejected) {
        Save-DDInvalidPair $reports 'phase-validation-failed'
        return
    }
    $catalogRun = $automated -and $first.Scenario -in @('catalog','reference-ab')
    if ($catalogRun -and $first.Workload.Scope -ne 'catalog-scroll') { throw 'Incomplete catalog workload.' }
    if ($automated -and (-not $Pair -or $first.ScenarioSHA256 -cnotmatch '^[A-F0-9]{64}$' -or
        $first.Workload.MediaSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $first.Workload.SameInBothArms -ne 'manifest-verified')) {
        throw 'Missing verified common harness or workload.'
    }
    $matchedNativeFailures = $false
    $referenceFocus = $null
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
        $expected = if ($Pair) { 0 } else { 1 }
        if ($a1.Count -ne 1 -or $b.Count -ne 1 -or $a2.Count -ne $expected -or $group.Count -ne (2 + $expected)) { throw 'Expected one report per phase per run.' }
        $run = @($a1[0], $b[0]) + @($a2)
        $previousEnd = $null
        foreach ($r in $run) {
            $start = Convert-DDUtc $r.ProcessStartUtc
            $begin = Convert-DDUtc $r.BeginUtc
            $end = Convert-DDUtc $r.EndUtc
            $session = "$($r.EditorPid)/$($start.Ticks)"
            if ($r.Schema -ne 3 -or $r.Profile -notin @('Thumbnail', 'FPS', 'Combined') -or $r.Profile -ne $first.Profile -or (-not $catalogRun -and $r.ImportComplete -ne $true) -or $end -lt $begin.AddSeconds(59) -or
                $start -gt $begin -or ($previousEnd -and $start -le $previousEnd) -or $session -in $observed -or
                @($intervals | Where-Object { $start -le $_.End -and $end -ge $_.Start }).Count -or
                $r.Samples.Count -ne 12 -or $r.Samples[-1].Seconds -lt 59 -or
                @($r.Samples | Where-Object { $_.IntervalSeconds -lt 3 -or $_.IntervalSeconds -gt 8 }).Count -or
                ($r.Stability -and $r.Stability -ne 'stable') -or
                ($Pair -and ($r.EditorPid -le 0 -or $r.GameSHA256 -cnotmatch '^[A-F0-9]{64}$' -or
                    $r.FullSamples.Count -lt $r.Samples.Count -or $r.Stability -ne 'stable')) -or
                $r.Scenario -ne $first.Scenario -or $r.GameSHA256 -ne $first.GameSHA256 -or $r.SteamBuildId -ne $first.SteamBuildId -or
                $r.LogicalProcessors -ne $first.LogicalProcessors) {
                throw 'Reports are not independent, complete, and comparable.'
            }
            foreach ($field in @('Images', 'Videos', 'AssetMiB', 'Width', 'Height', 'Displays', 'SameInBothArms', 'MediaSHA256', 'DisplayGeometry', 'Items', 'Scope', 'Focused', 'SteadyFocused', 'SceneFocus', 'Viewport')) {
                if ($referenceRun -and $field -in @('Focused','SteadyFocused','SceneFocus')) { continue }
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
            if ($referenceRun -and ($r.ReferenceSHA256 -cnotmatch '^[A-F0-9]{64}$' -or
                $r.ReferenceWorkloadSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $r.ReferenceSHA256 -cne $first.ReferenceSHA256 -or
                $r.ReferenceWorkloadSHA256 -cne $first.ReferenceWorkloadSHA256 -or
                $r.StaticSamples.Count -ne 12 -or $r.AnimatedSamples.Count -ne 12 -or $r.CatalogCycles.Count -ne 2)) {
                throw 'Fixed reference windows or identity differed.'
            }
            if ($referenceRun) {
                foreach ($window in @('StaticSamples','AnimatedSamples')) {
                    $windowSamples = @($r.$window)
                    $elapsed = ((Convert-DDUtc $windowSamples[-1].Utc) - (Convert-DDUtc $windowSamples[0].Utc)).TotalSeconds +
                        $windowSamples[0].IntervalSeconds
                    if ($elapsed -lt 59 -or @($windowSamples | Where-Object {
                        $_.IntervalSeconds -lt 3 -or $_.IntervalSeconds -gt 8
                    }).Count) { throw 'Reference window duration was incomplete.' }
                }
            }
            if ($automated -and ($r.Control -ne $first.Control -or $r.ScenarioSHA256 -cne $first.ScenarioSHA256 -or
                $r.PluginSHA256 -cne $first.PluginSHA256 -or $r.SettingsEvidence -ne 'harness' -or $r.Loader -ne 'Pinned')) {
                throw 'Harness or plugin identity changed between arms.'
            }
            if ($r.Phase -eq 'B' -or $automated) {
                if ($r.Loader -ne 'Pinned' -or ($r.SettingsEvidence -ne 'plugin' -and -not $automated) -or $r.PluginSHA256 -cnotmatch '^[A-F0-9]{64}$' -or
                    ($modHash -and $r.PluginSHA256 -ne $modHash)) { throw 'Inconsistent plugin build or evidence.' }
                $modHash = $r.PluginSHA256
                if ($automated -and $r.Phase -eq 'A1') { $baselineLoader = $r.Loader }
                foreach ($marker in $r.Markers) { $marker.Utc = Convert-DDUtc $marker.Utc }
                $checkProfile = if ($automated -and $r.Phase -eq 'A1') { 'control' } else { $r.Profile }
                $confirmed = @(Confirm-DDMarkers $r.Markers $r.EditorPid $start $begin $end $r.GameSHA256 $modHash $checkProfile -ObserveActivation:($catalogRun -and $r.Phase -eq 'B'))
                if ($Pair -and $r.ValidationStatus -and $r.Phase -eq 'B' -and -not $catalogRun) {
                    $featureStart = if ($automated) { $r.StepEvidence.'import-start' } else { $r.FullBeginUtc }
                    $trialFeatures = Get-DDTrialFeatures $r.Markers (Convert-DDUtc $featureStart)
                    if (@($trialFeatures.Values | Where-Object { -not $_.Valid }).Count) {
                        throw 'Trial feature evidence was incomplete.'
                    }
                }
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
        if ($referenceRun) {
            $referenceFocus = Get-DDReferenceFocusEvidence $run
            $requiredFocus = @('catalog','static','animated','recovery')
            if (@($requiredFocus | Where-Object { $referenceFocus[$_].State -eq 'mismatch' }).Count) {
                throw 'Reference window focus differed.'
            }
            if (@($requiredFocus | Where-Object { $referenceFocus[$_].State -ne 'matched' }).Count) {
                throw 'Reference window focus was not established.'
            }
            $aImports = $a1[0].Markers[-1].Features.Imports
            $bImports = $b[0].Markers[-1].Features.Imports
            $bFeatures = $b[0].Markers[-1].Features
            $sameLoadOutcomes = $aImports.Started -gt 0 -and $bImports.Started -gt 0 -and
                $aImports.Pending -eq 0 -and $bImports.Pending -eq 0 -and
                $aImports.NonMedia -is [ValueType] -and $bImports.NonMedia -is [ValueType] -and $aImports.NonMedia -eq $bImports.NonMedia -and
                $aImports.Started -eq ($aImports.Completed + $aImports.Failed) -and
                $bImports.Started -eq ($bImports.Completed + $bImports.Failed) -and
                $aImports.Failed -eq $bImports.Failed -and ($aImports.Failed -eq 0 -or
                    ($aImports.FailureFingerprint -cmatch '^[A-F0-9]{64}$' -and
                        $aImports.FailureFingerprint -ceq $bImports.FailureFingerprint))
            if (-not $featureRejected -and -not $sameLoadOutcomes) { throw 'Reference load outcomes differed.' }
            if ($featureRejected -and $sameLoadOutcomes -and $bImports.Failed -gt 0 -and
                $aImports.Started -eq $bImports.Started -and $aImports.Completed -eq $bImports.Completed -and
                $bFeatures.Failed -eq 0 -and $bFeatures.RefreshCallbackFailures -eq 0 -and
                $bFeatures.Pending -eq 0 -and $bFeatures.Waiting -eq 0 -and
                $bFeatures.Started -eq ($bFeatures.Completed + $bFeatures.Cancelled) -and
                $b[0].FeatureValidation.Lazy.Reason -eq 'import-or-decoder-failed' -and
                @($b[0].FeatureValidation.PSObject.Properties | Where-Object { $_.Name -ne 'Lazy' -and -not $_.Value.Valid }).Count -eq 0) {
                $matchedNativeFailures = $true
            }
        }
        if ($referenceRun -and $featureRejected -and -not $matchedNativeFailures) {
            throw 'Reference features were not verified.'
        }
        $startupComparable = -not $referenceRun -or $referenceFocus.startup.State -eq 'matched'
        $catalogComparable = -not $referenceRun -or $referenceFocus.catalog.State -eq 'matched'
        $byMetric = [ordered]@{}
        $fullMetric = [ordered]@{}
        $importMetric = [ordered]@{}
        $startupMetric = [ordered]@{}
        $timings = [ordered]@{}
        $catalogMetric = [ordered]@{}
        $offscreenMetric = [ordered]@{}
        $returnedMetric = [ordered]@{}
        $staticMetric = [ordered]@{}
        $animatedMetric = [ordered]@{}
        foreach ($metric in $metrics) {
            $byMetric[$metric] = Get-DDMetric $run $metric 'Samples' $Pair
            if ($referenceRun) {
                $staticMetric[$metric] = Get-DDMetric $run $metric 'StaticSamples' $true
                $animatedMetric[$metric] = Get-DDMetric $run $metric 'AnimatedSamples' $true
            }
            if ($catalogRun -and $first.Workload.Scope -eq 'catalog-scroll') {
                foreach ($window in @('CatalogSamples','OffscreenSamples','ReturnedSamples')) {
                    $result = if ($catalogComparable -and $a1[0].$window.Count -and $b[0].$window.Count) {
                        Get-DDMetric $run $metric $window $true
                    } else { 'unavailable' }
                    switch ($window) {
                        'CatalogSamples' { $catalogMetric[$metric] = $result }
                        'OffscreenSamples' { $offscreenMetric[$metric] = $result }
                        'ReturnedSamples' { $returnedMetric[$metric] = $result }
                    }
                }
            }
            if ($Pair) {
                $fullMetric[$metric] = if ($startupComparable -and $catalogComparable) { Get-DDMetric $run $metric 'FullSamples' $true } else { 'unavailable' }
                if ($a1[0].ImportSamples.Count -and $b[0].ImportSamples.Count) {
                    $importMetric[$metric] = Get-DDMetric $run $metric 'ImportSamples' $true
                } elseif ($automated) { $importMetric[$metric] = 'unavailable' }
                if ($automated) {
                    $startupMetric[$metric] = if ($startupComparable -and $a1[0].StartupSamples.Count -and $b[0].StartupSamples.Count) {
                        Get-DDMetric $run $metric 'StartupSamples' $true
                    } else { 'unavailable' }
                }
            }
        }
        if ($catalogRun) {
            $timings['StartupSeconds'] = if ($startupComparable) { Get-DDPairDelta $a1[0].StartupSeconds $b[0].StartupSeconds } else { 'focus-mismatch' }
            if ($first.Workload.Scope -eq 'catalog-scroll') {
                $timeA = ((Convert-DDUtc $a1[0].StepEvidence.'catalog-ready') - (Convert-DDUtc $a1[0].StepEvidence.'catalog-start')).TotalSeconds
                $timeB = ((Convert-DDUtc $b[0].StepEvidence.'catalog-ready') - (Convert-DDUtc $b[0].StepEvidence.'catalog-start')).TotalSeconds
                $timings['CatalogSeconds'] = if ($catalogComparable) { Get-DDPairDelta $timeA $timeB } else { 'focus-interrupted' }
            }
        } elseif ($automated) {
            $cpuA = $a1[0].BoundaryCounters.'import-end'.CPUSeconds - $a1[0].BoundaryCounters.'import-start'.CPUSeconds
            $cpuB = $b[0].BoundaryCounters.'import-end'.CPUSeconds - $b[0].BoundaryCounters.'import-start'.CPUSeconds
            $timings = [ordered]@{
                StartupSeconds = (Get-DDPairDelta $a1[0].StartupSeconds $b[0].StartupSeconds)
                ImportSeconds = (Get-DDPairDelta $a1[0].Workload.ImportSeconds $b[0].Workload.ImportSeconds)
                ImportCPUSeconds = (Get-DDPairDelta $cpuA $cpuB)
            }
        }
        @{ Run = $a1[0].Run; Metrics = $byMetric; FullMetrics = $fullMetric; ImportMetrics = $importMetric
            StartupMetrics = $startupMetric; CatalogMetrics = $catalogMetric; OffscreenMetrics = $offscreenMetric
            ReturnedMetrics = $returnedMetric; StaticMetrics = $staticMetric; AnimatedMetrics = $animatedMetric; Timings = $timings; Workload = $first.Workload; Phases = @($run | ForEach-Object {
            @{ Phase = $_.Phase; ImportSeconds = $_.Workload.ImportSeconds; ObservedFPS = $_.ObservedFPS
                ImportEvidence = $_.ImportEvidence; NotTested = $_.NotTested; CatalogCycles = $_.CatalogCycles
                FeatureValidation = $_.FeatureValidation; Features = if ($_.Markers.Count) { $_.Markers[-1].Features } else { $null } }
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
        Status = if ($featureRejected -and -not $matchedNativeFailures) { 'invalid' } elseif ($referenceRun) { 'provisional' } elseif ($catalogRun) { 'partial' } elseif ($Pair) { 'provisional' } else { 'release-matrix' }
        WorkloadMode = if ($referenceRun) { 'fixed-reference' } elseif ($catalogRun) { 'startup/catalog-only' } else { 'standard' }
        Reason = if ($matchedNativeFailures) { 'matched-native-load-failures' } elseif ($featureRejected) { 'reference-feature-not-verified' } else { $null }
        ExecutionStatus = if ($referenceRun) { 'complete' } else { $null }
        FunctionalStatus = if ($matchedNativeFailures) { 'matched-native-load-failures' } elseif ($referenceRun) { 'valid' } else { $null }
        ComparabilityStatus = if ($referenceRun) { 'matched-required-windows' } else { $null }
        FocusWindows = $referenceFocus
        Control = $first.Control; ReferenceSHA256 = $first.ReferenceSHA256
        ReferenceWorkloadSHA256 = $first.ReferenceWorkloadSHA256
        Schema = 3; Scenario = $first.Scenario; Profile = $first.Profile; GameSHA256 = $first.GameSHA256; PluginSHA256 = $modHash
        BaselineLoader = $baselineLoader; ModifiedLoader = 'Pinned'; SettingsByArm = $settingsByArm
        Runs = $runs; Summary = if ($Pair) { $runs[0].Metrics } else { $summary }
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Output -Encoding UTF8
} catch {
    if ($Pair) {
        if (@($reports | Where-Object Scenario -eq 'reference-ab').Count) {
            # Whitelist intentional validation errors, never export private exception text.
            $known = @{
                'Pair mode requires one A1 and one B report.' = 'pair-incomplete'
                'Expected one report per phase per run.' = 'pair-phases-invalid'
                'Reports are not independent, complete, and comparable.' = 'reports-incomplete-or-not-comparable'
                'Incomplete catalog workload.' = 'catalog-incomplete'
                'Missing verified common harness or workload.' = 'identity-unverified'
                'Workload properties differed between reports.' = 'workload-mismatch'
                'Frame settings varied between reports in the same arm.' = 'settings-mismatch'
                'Fixed reference windows or identity differed.' = 'reference-windows-or-identity-mismatch'
                'Reference window duration was incomplete.' = 'reference-window-incomplete'
                'Harness or plugin identity changed between arms.' = 'harness-mismatch'
                'Inconsistent plugin build or evidence.' = 'plugin-evidence-invalid'
                'Missing unique plugin startup marker for the measured process.' = 'startup-marker-missing'
                'Plugin markers do not bracket the measurement interval.' = 'marker-bracket-missing'
                'The preview patch or frame settings changed during measurement.' = 'marker-settings-mismatch'
                'Plugin markers are discontinuous.' = 'marker-discontinuity'
                'Reported cap is inconsistent with VSync or target FPS.' = 'cap-settings-mismatch'
                'The workload did not release a preview CPU copy before sampling.' = 'preview-not-exercised'
                'Frame settings do not match the confirmed measurement.' = 'marker-frame-settings-mismatch'
                'Reference window focus differed.' = 'reference-window-focus-mismatch'
                'Reference window focus was not established.' = 'reference-window-focus-unknown'
                'Reference load outcomes differed.' = 'reference-load-outcomes-mismatch'
                'Reference features were not verified.' = 'reference-feature-not-verified'
            }
            $message = $_.Exception.Message
            if ($known.ContainsKey($message)) {
                Save-DDInvalidPair $reports $known[$message]
                return
            }
            Save-DDInvalidPair $reports 'comparison-runtime-error' 'unexpected-error'
        } else { Save-DDInvalidPair $reports 'reports-incomplete-or-not-comparable' }
    }
    throw
}
