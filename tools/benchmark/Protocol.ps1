function Read-DDMarkers([string]$Path) {
    $pattern = '(?:^|\]\s+)DDOPT03 (start|sample) (\S+) (\d{1,10}) (0\.2\.0) ([A-F0-9]{64}) ([A-F0-9]{64}) (active|disabled|unsupported|rejected|fallback) (\d{1,3}) (-?\d{1,10}) (\d{1,18}) ([01]) (-?\d{1,7})(?: (\d{1,18}))?(?: ((?:(?:active|disabled|unsupported|rejected|fallback) ){5}(?:\d{1,18} ){7}\d{1,9}))?(?: ((?:\d{1,18} ){7}[a-z0-9-]{1,32}))?(?: ((?:\d{1,18} ){2}[a-z0-9-]{1,32} [A-Za-z0-9-]{1,32}))?(?: (\d{1,18}) ([A-Za-z0-9_.-]{1,120})(?: (\d{1,18})(?: ([A-F0-9]{64}|unavailable)(?: (none|[a-z-]+:\d{1,18}(?:,[a-z-]+:\d{1,18}){0,15}))?)?)?)?$'
    $file = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $reader = [IO.StreamReader]::new($file)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            $m = [regex]::Match($line, $pattern)
            if (-not $m.Success) { continue }
            $g = $m.Groups
            $utc = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($g[2].Value, 'O', [cultureinfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind, [ref]$utc) -or $utc.Kind -ne 'Utc') { continue }
            $extra = if ($g[14].Success) { $g[14].Value.Split(' ') }
            $split = if ($g[15].Success) { $g[15].Value.Split(' ') }
            $layout = if ($g[16].Success) { $g[16].Value.Split(' ') }
            [pscustomobject]@{
                Kind = $g[1].Value; Utc = $utc; EditorPid = [long]$g[3].Value; Version = $g[4].Value
                GameSHA256 = $g[5].Value; PluginSHA256 = $g[6].Value; Patch = $g[7].Value
                VSync = [int]$g[8].Value; TargetFPS = [long]$g[9].Value; Released = [long]$g[10].Value
                CapApplied = $g[11].Value -eq '1'
                DecodersReleased = if ($g[13].Success) { [long]$g[13].Value } else { 'unavailable' }
                Features = if ($extra) {
                    [pscustomobject]@{ CPUCopy = $extra[0]; Decoder = $extra[1]; Allocation = $extra[2]
                        Lazy = $extra[3]; Layout = $extra[4]; DirectAllocations = [long]$extra[5]
                        Deferred = [long]$extra[6]; LayoutQueued = [long]$extra[7]; Started = [long]$extra[8]
                        Completed = [long]$extra[9]; Cancelled = [long]$extra[10]; Failed = [long]$extra[11]; Pending = [int]$extra[12]
                        Imports = if ($split) {
                            [pscustomobject]@{ Started = [long]$split[0]; Completed = [long]$split[1]
                                Failed = [long]$split[2]; Pending = [long]$split[3]
                                NonMedia = if ($g[19].Success) { [long]$g[19].Value } else { 0 }
                                FailureFingerprint = if ($g[20].Success) { $g[20].Value } else { 'unavailable' }
                                FailureKinds = if ($g[21].Success) { $g[21].Value } else { 'unavailable' } }
                        } else { $null }
                        Evicted = if ($split) { [long]$split[4] } else { 'unknown' }
                        Waiting = if ($split) { [long]$split[5] } else { 'unknown' }
                        QueuedCancelled = if ($split) { [long]$split[6] } else { 'unknown' }
                        LazyError = if ($split) { $split[7] } else { 'unknown' }
                        LayoutCalls = if ($layout) { [long]$layout[0] } else { 'unknown' }
                        LayoutForced = if ($layout) { [long]$layout[1] } else { 'unknown' }
                        LayoutLastForce = if ($layout) { $layout[2] } else { 'unknown' }
                        LazyInstallStage = if ($layout) { $layout[3] } else { 'unknown' }
                        RefreshCallbackFailures = if ($g[17].Success) { [long]$g[17].Value } else { 'unknown' }
                        LastRefreshCallback = if ($g[18].Success) { $g[18].Value } else { 'unknown' } }
                } else { $null }
                MeasuredFPS = if ([int]$g[12].Value -ge 0) { [int]$g[12].Value / 1000.0 } else { 'unavailable' }
            }
        }
    } finally { $reader.Dispose() }
}

function Confirm-DDMarkers($Markers, [int]$EditorPid, [datetime]$ProcessStart, [datetime]$Begin, [datetime]$End,
    [string]$GameHash, [string]$PluginHash, [string]$Profile = 'Thumbnail', [switch]$ObserveActivation) {
    $wantPreviews = $Profile -in @('Thumbnail', 'Combined')
    $wantCap = $Profile -in @('FPS', 'Combined')
    $wantPatch = if ($wantPreviews) { 'active' } else { 'disabled' }
    $epoch = @($Markers | Where-Object {
        $_.EditorPid -eq $EditorPid -and $_.Utc -ge $ProcessStart -and $_.GameSHA256 -ceq $GameHash -and
        $_.PluginSHA256 -ceq $PluginHash
    } | Sort-Object -Property Utc)
    $start = @($epoch | Where-Object Kind -eq 'start')
    if ($start.Count -ne 1 -or $start[0].Utc -gt $Begin -or $epoch[0].Kind -ne 'start') {
        throw 'Missing unique plugin startup marker for the measured process.'
    }
    $before = @($epoch | Where-Object Utc -le $Begin)[-1]
    $after = @($epoch | Where-Object Utc -ge $End | Select-Object -First 1)
    if (-not $before -or $after.Count -ne 1 -or ($Begin - $before.Utc).TotalSeconds -gt 12 -or
        ($after[0].Utc - $End).TotalSeconds -gt 12) { throw 'Plugin markers do not bracket the measurement interval.' }
    $window = @($epoch | Where-Object { $_.Utc -ge $before.Utc -and $_.Utc -le $after[0].Utc })
    $previous = $null
    foreach ($marker in $window) {
        if ((-not $ObserveActivation -and $marker.Patch -ne $wantPatch) -or $marker.CapApplied -ne $wantCap -or $marker.VSync -ne $before.VSync -or $marker.TargetFPS -ne $before.TargetFPS) {
            throw 'The preview patch or frame settings changed during measurement.'
        }
        if ($previous -and (($marker.Utc - $previous.Utc).TotalSeconds -gt 12 -or
            $marker.Released -lt $previous.Released -or (($marker.DecodersReleased -is [ValueType]) -and $marker.DecodersReleased -lt $previous.DecodersReleased))) { throw 'Plugin markers are discontinuous.' }
        $previous = $marker
    }
    if ($wantCap -and ($before.VSync -ne 0 -or $before.TargetFPS -le 0)) {
        throw 'Reported cap is inconsistent with VSync or target FPS.'
    }
    if ($wantPreviews -and -not $ObserveActivation -and $before.Released -lt 1) {
        throw 'The workload did not release a preview CPU copy before sampling.'
    }
    # Keep the startup record in exported evidence even when sampling starts much later.
    if ($before.Kind -ne 'start') { $start[0] }
    $window
}

function Test-DDSettled($Records, [datetime]$Confirmed, [datetime]$Now) {
    $recent = @($Records | Where-Object { $_.Utc -ge $Confirmed -and $_.Utc -le $Now } | Select-Object -Last 4)
    if ($recent.Count -lt 3 -or ($Now - $recent[-1].Utc).TotalSeconds -gt 8) { return $false }
    $latest = $recent[-1].Features
    if (-not $latest -or $latest.Lazy -ne 'active' -or ($recent[-1].Utc - $recent[0].Utc).TotalSeconds -lt 10) { return $false }
    foreach ($record in $recent) {
        $state = $record.Features
        if (-not $state -or $state.Lazy -ne 'active' -or $state.Pending -ne 0 -or $state.Started -ne $latest.Started -or
            $state.Deferred -ne $latest.Deferred -or $state.Completed -ne $latest.Completed -or
            $state.Cancelled -ne $latest.Cancelled -or $state.Failed -ne $latest.Failed -or $state.Evicted -ne $latest.Evicted -or
            ($latest.Imports -and (-not $state.Imports -or $state.Imports.Pending -ne 0 -or
                $state.Imports.Started -ne $latest.Imports.Started -or $state.Imports.Completed -ne $latest.Imports.Completed -or
                $state.Imports.Failed -ne $latest.Imports.Failed))) { return $false }
    }
    $true
}

function Get-DDTrialFeatures($Records, [datetime]$WorkloadBegin, [switch]$Catalog) {
    $observed = @($Records)
    $latest = if ($observed.Count) { $observed[-1] }
    $first = @($observed | Where-Object Utc -le $WorkloadBegin | Select-Object -Last 1)
    if ($Catalog -and -not $first.Count) { $first = @($observed | Where-Object Kind -eq 'start' | Select-Object -First 1) }
    $baseline = if ($first.Count) { $first[0] }
    $state = [ordered]@{}
    $activity = @{
        CPUCopy = 'Released'; Decoder = 'DecodersReleased'; Allocation = 'DirectAllocations'
        Lazy = 'Deferred'; Layout = 'LayoutQueued'
    }
    foreach ($name in @('CPUCopy', 'Decoder', 'Allocation', 'Lazy', 'Layout')) {
        $counter = $activity[$name]
        $lastCount = if ($name -in @('CPUCopy', 'Decoder')) { $latest.$counter } else { $latest.Features.$counter }
        $firstCount = if ($name -in @('CPUCopy', 'Decoder')) { $baseline.$counter } else { $baseline.Features.$counter }
        $reason = 'none'
        $bad = @($observed | Where-Object { $_.Features.$name -ne 'active' } | Select-Object -Last 1)
        if (-not $latest.Features) { $reason = 'missing-feature-markers' }
        elseif ($bad.Count) {
            $reason = if ($name -eq 'Lazy' -and $bad[0].Features.LazyError -eq 'install-rejected') {
                'install-rejected-' + $bad[0].Features.LazyInstallStage
            } elseif ($name -eq 'Lazy' -and $bad[0].Features.LazyError -notin @('none', 'unknown', $null)) {
                $bad[0].Features.LazyError
            } elseif ($bad[0].Features.$name) { 'patch-' + $bad[0].Features.$name } else { 'missing-feature-state' }
        } elseif ($firstCount -isnot [ValueType] -or $lastCount -isnot [ValueType]) { $reason = 'activity-unknown' }
        elseif ($lastCount -le $firstCount) {
            $reason = if ($name -eq 'Layout' -and $latest.Features.LayoutForced -is [ValueType] -and
                $latest.Features.LayoutForced -gt $baseline.Features.LayoutForced) {
                'forced-layout-' + $latest.Features.LayoutLastForce
            } else { 'workload-did-not-exercise-feature' }
        }
        if ($name -eq 'Lazy' -and $reason -eq 'none') {
            $imports = $latest.Features.Imports
            $initial = $baseline.Features.Imports
            $decoders = $latest.Features
            if (-not $imports -or -not $initial) { $reason = 'missing-import-counters' }
            elseif ($decoders.RefreshCallbackFailures -is [ValueType] -and
                $decoders.RefreshCallbackFailures -gt $baseline.Features.RefreshCallbackFailures) { $reason = 'native-refresh-callback-failed' }
            elseif (($imports.Failed - $(if ($Catalog) { $imports.NonMedia } else { 0 })) -gt
                ($initial.Failed - $(if ($Catalog) { $initial.NonMedia } else { 0 })) -or
                $decoders.Failed -gt $baseline.Features.Failed) { $reason = 'import-or-decoder-failed' }
            elseif ($imports.Pending -ne 0 -or $decoders.Pending -ne 0 -or
                $imports.Started -ne ($imports.Completed + $imports.Failed) -or
                $decoders.Started -ne ($decoders.Completed + $decoders.Failed + $decoders.Cancelled)) {
                $reason = 'unfinished-import-or-decoder'
            } elseif ((-not $Catalog -and $imports.Completed -le $initial.Completed) -or $decoders.Completed -le $baseline.Features.Completed) {
                $reason = 'no-completed-import-or-decoder'
            } elseif ($decoders.Evicted -le $baseline.Features.Evicted) {
                $reason = 'workload-did-not-exercise-eviction'
            }
        }
        $state[$name] = [ordered]@{
            Expected = 'active'; State = if ($latest.Features.$name) { $latest.Features.$name } else { 'unknown' }
            Valid = $reason -eq 'none'; Reason = $reason
            Count = if ($lastCount -is [ValueType]) { $lastCount } else { 'unknown' }
        }
    }
    $state
}

function Get-DDActivityDelta($Records, $From, $To) {
    if (-not $From -or -not $To) { return 'unknown' }
    $start = @($Records | Where-Object Utc -le $From | Select-Object -Last 1)
    if (-not $start.Count) { $start = @($Records | Where-Object Kind -eq 'start' | Select-Object -First 1) }
    $end = @($Records | Where-Object Utc -le $To | Select-Object -Last 1)
    if (-not $start.Count -or -not $end.Count -or -not $start[0].Features -or -not $end[0].Features -or
        $start[0].Utc -gt $end[0].Utc) { return 'unknown' }
    $first = $start[0]
    $last = $end[0]
    $delta = [ordered]@{ BeginMarkerUtc = $first.Utc.ToString('O'); EndMarkerUtc = $last.Utc.ToString('O') }
    foreach ($name in @('Released', 'DecodersReleased')) {
        $delta[$name] = if ($first.$name -is [ValueType] -and $last.$name -is [ValueType]) { $last.$name - $first.$name } else { 'unknown' }
    }
    foreach ($name in @('DirectAllocations', 'Deferred', 'Evicted', 'Started', 'Completed', 'Cancelled', 'Failed', 'LayoutCalls', 'LayoutQueued', 'LayoutForced')) {
        $delta[$name] = if ($first.Features.$name -is [ValueType] -and $last.Features.$name -is [ValueType]) {
            $last.Features.$name - $first.Features.$name
        } else { 'unknown' }
    }
    $delta['Imports'] = if ($first.Features.Imports -and $last.Features.Imports) {
        @{ Started = $last.Features.Imports.Started - $first.Features.Imports.Started
            Completed = $last.Features.Imports.Completed - $first.Features.Imports.Completed
            Failed = $last.Features.Imports.Failed - $first.Features.Imports.Failed }
    } else { 'unknown' }
    $delta
}


# Compare actual cache and bounded native outcome ledger. Request counts are
# diagnostic, not a substitute for resource identity or real failures.
function Compare-DDReferenceSmoke($A, $B) {
    $issues = [Collections.Generic.List[string]]::new()
    $conditions = [Collections.Generic.List[string]]::new()
    if ($A.Status -cne 'valid' -or $B.Status -cne 'valid') { $issues.Add('arm-invalid') }
    foreach ($name in @('catalog-manifest','catalog-viewport','smoke-manifest')) {
        $pattern = if ($name -eq 'catalog-viewport') { '^[A-F0-9]{64} 3$' } else { '^[A-F0-9]{64} \d+ \d+ \d+$' }
        if ($A.Signals[$name] -cnotmatch $pattern -or $B.Signals[$name] -cnotmatch $pattern -or
            $A.Signals[$name] -cne $B.Signals[$name]) { $issues.Add($name + '-mismatch') }
    }
    $successA = @($A.ImportOutcomes | Where-Object Outcome -eq 'completed' | ForEach-Object Identity | Sort-Object -Unique)
    $successB = @($B.ImportOutcomes | Where-Object Outcome -eq 'completed' | ForEach-Object Identity | Sort-Object -Unique)
    $failA = @($A.ImportOutcomes | Where-Object Outcome -notin @('completed','sprite-duplicate-current') |
        ForEach-Object { $_.Identity + ' ' + $_.Outcome } | Sort-Object)
    $failB = @($B.ImportOutcomes | Where-Object Outcome -notin @('completed','sprite-duplicate-current') |
        ForEach-Object { $_.Identity + ' ' + $_.Outcome } | Sort-Object)
    $duplicateA = @($A.ImportOutcomes | Where-Object Outcome -eq 'sprite-duplicate-current')
    $duplicateB = @($B.ImportOutcomes | Where-Object Outcome -eq 'sprite-duplicate-current')
    if (-not $successA.Count -or -not $successB.Count -or ($successA -join "\n") -cne ($successB -join "\n")) { $issues.Add('native-success-identity-mismatch') }
    if (($failA -join "\n") -cne ($failB -join "\n")) { $issues.Add('native-genuine-failure-mismatch') }
    if (@($duplicateA | Where-Object { $_.Identity -notin $successA }).Count -or
        @($duplicateB | Where-Object { $_.Identity -notin $successB }).Count) { $issues.Add('native-unverified-duplicate') }
    if ($null -eq $A.Features.Imports.NonMedia -or $null -eq $B.Features.Imports.NonMedia -or
        $A.Features.Imports.NonMedia -ne $B.Features.Imports.NonMedia) { $issues.Add('native-nonmedia-mismatch') }

    # Focus is observational for smoke; only actual workload/view conditions gate it.
    $focusIssues = [Collections.Generic.List[string]]::new()
    $focus = [ordered]@{}
    $gate = $A.Signals['focus-gate']
    foreach ($name in @('focus-gate','catalog-focus','smoke-render-catalog','smoke-render-static','smoke-render-animated','smoke-render-recovery')) {
        $left = $A.Signals[$name]; $right = $B.Signals[$name]
        $state = if ($left -cnotmatch '^1 [01]$' -or $right -cnotmatch '^1 [01]$') { 'unstable-or-unknown' }
            elseif ($left -cne $right) { 'mismatch' }
            elseif ($left -cne $gate) { 'mode-changed' } else { 'matched' }
        $focus[$name] = [ordered]@{ A1 = $left; B = $right; State = $state }
        if ($state -ne 'matched') { $focusIssues.Add($name + '-' + $state) }
    }
    $display = $A.Signals['display']
    if ($display -cnotmatch '^[1-9]\d* [1-9]\d* [1-9]\d*$' -or $display -cne $B.Signals['display']) { $conditions.Add('display-mismatch') }
    $settings = @()
    foreach ($arm in @($A,$B)) {
        if ($arm.Signals['settings'] -cmatch '^(\d+) (-?\d+) [01]$') { $settings += ($Matches[1] + ' ' + $Matches[2]) }
    }
    if ($settings.Count -ne 2 -or $settings[0] -cne $settings[1] -or $settings[0] -cne '1 -1') { $conditions.Add('frame-settings-mismatch') }
    foreach ($name in @('catalog','static','animated','recovery')) {
        $key = 'smoke-view-' + $name
        $counts = if ($name -eq 'animated') { '11 8' } else { '3 0' }
        $expectedTail = ' ' + $counts + ' ' + $display + ' 1 -1'
        $left = $A.Signals[$key]; $right = $B.Signals[$key]
        if ($left -cnotmatch ('^1 [A-F0-9]{64}' + [regex]::Escape($expectedTail) + '$') -or
            $right -cnotmatch ('^1 [A-F0-9]{64}' + [regex]::Escape($expectedTail) + '$') -or
            $left -cne $right) { $conditions.Add($key + '-unverified-or-mismatch') }
    }
    [pscustomobject]@{ Issues = $issues.ToArray(); ConditionIssues = $conditions.ToArray(); FocusIssues = $focusIssues.ToArray(); FocusWindows = $focus
        SmokePassed = ($issues.Count -eq 0 -and $conditions.Count -eq 0)
        ImportComparison = [ordered]@{ UniqueSuccessA1 = $successA.Count; UniqueSuccessB = $successB.Count
            GenuineFailuresA1 = $failA; GenuineFailuresB = $failB; VerifiedDuplicateCandidatesA1 = $duplicateA
            VerifiedDuplicateCandidatesB = $duplicateB; RequestsA1 = @($A.ImportOutcomes).Count; RequestsB = @($B.ImportOutcomes).Count } }
}


function Convert-DDP4Utc($Value) {
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    [datetime]::Parse($Value,[cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
}
function Get-DDP4Window($Arm,$Evidence,[string]$Name) {
    $reasons = [Collections.Generic.List[string]]::new()
    $collection = @{catalog='CatalogSamples';static='StaticSamples';animated='AnimatedSamples';recovery='RecoverySamples'}[$Name]
    $samples = @($Arm.$collection | Where-Object { $_ })
    $signal = $Evidence.Signals.('p4-window-' + $Name)
    $fpsText = $Evidence.Signals.('p4-fps-' + $Name)
    $view = $Evidence.Signals.('smoke-view-' + $Name)
    if ($Evidence.Signals -is [System.Collections.IDictionary]) { $signal=$Evidence.Signals['p4-window-'+$Name]; $fpsText=$Evidence.Signals['p4-fps-'+$Name]; $view=$Evidence.Signals['smoke-view-'+$Name] }
    $mode = $null; $seconds=0.0; $frames=0; $fps=@(); $frameGap=$null
    if ($signal -cmatch '^([01]) ([01]) ([01]) ([01]) ([01]) ([01]) (\d+\.\d+) (\d+) (\d+\.\d+) (\d+) (\d+) (\d+)$') {
        $bits = $signal.Split(' ')
        $mode = $bits[1]
        $seconds = [double]::Parse($bits[6],[cultureinfo]::InvariantCulture)
        $frames = [int]$bits[7]
        $frameGap = [double]::Parse($bits[8],[cultureinfo]::InvariantCulture)
        $checks = [int]$bits[9]
        if ($bits[0] -ne '1' -or $bits[10] -ne $bits[11]) { $reasons.Add('focus-unstable-or-native-unknown') }
        if ($bits[2] -ne '1') { $reasons.Add('window-hidden-or-minimized-unverified') }
        if ($bits[3] -ne '1' -or $frames -lt 3 -or $frameGap -gt 3) { $reasons.Add('render-unverified') }
        if ($bits[4] -ne '1') { $reasons.Add('playback-unverified') }
        $counts = if ($Name -eq 'animated') {'11 8'} else {'3 0'}
        $tail = ' ' + $counts + ' ' + $Arm.Workload.DisplayGeometry + ' ' + $Arm.VSync + ' ' + $Arm.TargetFPS
        if ($bits[5] -ne '1' -or $view -cnotmatch ('^1 [A-F0-9]{64}'+[regex]::Escape($tail)+'$') -or $Arm.TargetFPS -ne -1) { $reasons.Add('view-unverified') }
        if ($fpsText -cmatch '^\d+\.\d+(?: \d+\.\d+)*$') { $fps = @($fpsText.Split(' ') | ForEach-Object { [double]::Parse($_,[cultureinfo]::InvariantCulture) }) }
        if ($fps.Count -ne $checks -or $checks -lt 3 -or $checks -lt ($seconds-3)/2) { $reasons.Add('fps-window-incomplete') }
    } else { $reasons.Add('window-evidence-missing') }
    $duration = 0.0; $prev = $null
    $begin = $null; $end = $null
    try {
        $startName = if ($Name -eq 'catalog') {'catalog-start'} else {$Name+'-ready'}
        $begin = Convert-DDP4Utc $Arm.StepEvidence.$startName
        $end = Convert-DDP4Utc $Arm.StepEvidence.($Name+'-end')
        if ($end -le $begin -or [math]::Abs(($end-$begin).TotalSeconds-$seconds) -gt 3) { $reasons.Add('window-boundaries-mismatch') }
        foreach ($sample in $samples) {
            $at = Convert-DDP4Utc $sample.Utc
            $interval = [double]$sample.IntervalSeconds
            $from = $at.AddSeconds(-$interval)
            if ($interval -lt 3 -or $interval -gt 8 -or $from -lt $begin.AddMilliseconds(-10) -or $at -gt $end.AddMilliseconds(10) -or
                ($prev -and [math]::Abs(($from-$prev).TotalSeconds) -gt .05)) { $reasons.Add('noncontiguous-samples'); break }
            $duration += $interval; $prev = $at
        }
        if ($Name -ne 'catalog' -and ($samples.Count -ne 12 -or $duration -lt 59 -or $seconds -lt 59 -or $seconds -gt 80)) { $reasons.Add('60s-window-incomplete') }
        if ($Name -eq 'catalog' -and ($samples.Count -lt 3 -or $duration -lt 15)) { $reasons.Add('catalog-window-incomplete') }
        if ($samples.Count -gt 0) {
            $first = (Convert-DDP4Utc $samples[0].Utc).AddSeconds(-[double]$samples[0].IntervalSeconds)
            if (($first-$begin).TotalSeconds -gt 8 -or ($end-$prev).TotalSeconds -gt 8) { $reasons.Add('window-coverage-incomplete') }
        }
        $markers = @($Arm.Markers | ForEach-Object { $_.Utc = Convert-DDP4Utc $_.Utc; $_ })
        $profile = if ($Arm.Phase -eq 'A1') {'control'} else {'Thumbnail'}
        $checked = @(Confirm-DDMarkers $markers $Arm.EditorPid (Convert-DDP4Utc $Arm.ProcessStartUtc) $begin $end $Arm.GameSHA256 $Arm.PluginSHA256 $profile -ObserveActivation:($Arm.Phase -eq 'B'))
        $expected = if ($Arm.Phase -eq 'B') {'active'} else {'disabled'}
        $during = @($checked | Where-Object { $_.Utc -ge $begin -and $_.Utc -le $end })
        if ($Name -ne 'catalog') {
            if ($during.Count -lt 3) { $reasons.Add('settling-markers-missing') }
            else {
                $first=$during[0].Features
                if (@($during | Where-Object { $_.Features.Pending -ne 0 -or $_.Features.Waiting -ne 0 -or $_.Features.Imports.Pending -ne 0 -or
                    $_.Features.Started -ne $first.Started -or $_.Features.Completed -ne $first.Completed -or $_.Features.Evicted -ne $first.Evicted -or
                    $_.Features.Imports.Started -ne $first.Imports.Started }).Count) { $reasons.Add('window-not-settled') }
            }
        }
        foreach ($record in $checked) {
            if ($record.VSync -ne $Arm.VSync -or $record.TargetFPS -ne $Arm.TargetFPS -or @('CPUCopy','Decoder','Allocation','Lazy','Layout' | Where-Object { $record.Features.$_ -ne $expected }).Count) { $reasons.Add('marker-window-invalid'); break }
        }
    } catch { $reasons.Add('window-boundary-or-marker-unverified') }
    [pscustomobject]@{ Valid = $reasons.Count -eq 0; Issues = @($reasons | Select-Object -Unique); Focus = $mode; View = $view
        DurationSeconds = [math]::Round($duration,3); ObserverSeconds = $seconds; Frames = $frames; MaxRenderGap = $frameGap
        Samples = $samples; FPS = $fps }
}

function Get-DDP4Stats($Values) {
    $v = @($Values | Where-Object { $_ -is [ValueType] -and $_ -isnot [bool] -and $_ -ge 0 -and -not [double]::IsNaN([double]$_) -and -not [double]::IsInfinity([double]$_) } | Sort-Object)
    if (-not $v.Count) { return 'unavailable' }
    $mid = [int][math]::Floor($v.Count/2)
    $median = if ($v.Count%2) {$v[$mid]} else {($v[$mid-1]+$v[$mid])/2}
    [ordered]@{ Samples=$v.Count; Median=[math]::Round($median,3); P95=$v[[int][math]::Ceiling(.95*$v.Count)-1]; Max=$v[-1] }
}
function Get-DDP4Metric($Left,$Right,[string]$Metric,[bool]$Comparable) {
    $source = $null
    if ($Metric -like 'GPU*') {
        foreach ($candidate in @('CIM','PDH')) {
            if ($Left.Samples.Count -gt 0 -and $Right.Samples.Count -gt 0 -and
                @($Left.Samples | Where-Object { $_.GPUValid -ne $true -or $_.GPUSource -cne $candidate -or $_.$Metric -isnot [ValueType] }).Count -eq 0 -and
                @($Right.Samples | Where-Object { $_.GPUValid -ne $true -or $_.GPUSource -cne $candidate -or $_.$Metric -isnot [ValueType] }).Count -eq 0) { $source=$candidate; break }
        }
    }
    $stats = [ordered]@{}; $sources=[ordered]@{}
    foreach ($side in @('A1','B')) {
        $window = if ($side -eq 'A1') {$Left} else {$Right}
        if ($Metric -eq 'FPS') { $values = @($window.FPS) }
        elseif ($Metric -like 'GPU*') {
            $sideSource=$source
            if (-not $sideSource) {
                $sideSource = @($window.Samples | Where-Object GPUValid -eq $true | Group-Object GPUSource | Sort-Object Count -Descending | Select-Object -First 1 -ExpandProperty Name)[0]
            }
            $sources[$side]=$sideSource
            $values=@($window.Samples | Where-Object {$_.GPUValid -eq $true -and $_.GPUSource -ceq $sideSource} | ForEach-Object {$_.$Metric})
        } else { $values=@($window.Samples | ForEach-Object {$_.$Metric}) }
        $stats[$side]=Get-DDP4Stats $values
    }
    $delta=[ordered]@{}
    foreach ($stat in @('Median','P95','Max')) {
        $delta[$stat]='unavailable'
        if ($Comparable -and ($Metric -notlike 'GPU*' -or $source) -and $stats.A1 -ne 'unavailable' -and $stats.B -ne 'unavailable' -and
            ($Metric -eq 'FPS' -or ($stats.A1.Samples -eq $Left.Samples.Count -and $stats.B.Samples -eq $Right.Samples.Count))) {
            $d=[math]::Round($stats.B[$stat]-$stats.A1[$stat],3)
            $delta[$stat]=[ordered]@{BMinusA1=$d; Percent=if ($stats.A1[$stat] -gt 0) {[math]::Round(100*$d/$stats.A1[$stat],2)} else {'unavailable'}}
        }
    }
    [ordered]@{Phases=$stats; Delta=$delta; CommonGPUSource=$source; ObservedGPUSources=$sources}
}
function Compare-DDP4($Reports,$Evidence,[bool]$Verified) {
    $left = @($Reports | Where-Object Phase -eq 'A1')
    $right = @($Reports | Where-Object Phase -eq 'B')
    $global = [Collections.Generic.List[string]]::new()
    $pair = $null
    if (-not $Verified) { $global.Add('rollback-or-source-not-verified') }
    if ($left.Count -ne 1 -or $right.Count -ne 1 -or $Reports.Count -ne 2) { $global.Add('pair-incomplete') }
    $a1 = $left | Select-Object -First 1
    $b = $right | Select-Object -First 1
    $ea = $Evidence.A1; $eb = $Evidence.B
    if ($a1 -and $b -and $ea -and $eb) {
        foreach ($field in @('GameSHA256','PluginSHA256','ScenarioSHA256','ReferenceSHA256','ReferenceWorkloadSHA256','Control','LogicalProcessors','Profile','SteamBuildId','Loader')) {
            if ($null -eq $a1.$field -or $a1.$field -cne $b.$field) { $global.Add('identity-' + $field) }
        }
        if ($a1.PerformanceVersion -ne 1 -or $b.PerformanceVersion -ne 1 -or $a1.ValidationStatus -ne 'valid' -or $b.ValidationStatus -ne 'valid' -or
            (Convert-DDP4Utc $a1.EndUtc) -ge (Convert-DDP4Utc $b.ProcessStartUtc)) { $global.Add('execution-incomplete-or-not-independent') }
        if ($a1.PluginSHA256 -cne 'C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206' -or
            $a1.ReferenceSHA256 -cne '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702' -or
            $a1.ReferenceWorkloadSHA256 -cne 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63' -or
            $a1.GameSHA256 -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or
            $a1.ScenarioSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $a1.Control -cne 'same-loader-and-harness' -or $a1.Loader -cne 'Pinned') { $global.Add('pinned-identity-unverified') }
        # Convert JSON property bags back to dictionary for the existing ledger comparator.
        foreach ($e in @($ea,$eb)) {
            if ($e.Signals -isnot [System.Collections.IDictionary]) {
                $map = [ordered]@{}; foreach ($prop in $e.Signals.PSObject.Properties) {$map[$prop.Name]=$prop.Value}; $e.Signals=$map
            }
        }
        $pair = Compare-DDReferenceSmoke $ea $eb
        foreach ($issue in $pair.Issues) {$global.Add($issue)}
        # Native content identity is global; render interruptions disqualify individual windows.
    } else { $global.Add('functional-evidence-incomplete') }
    $windows=[ordered]@{}; $valid=0; $renderIssue=$false
    foreach ($name in @('catalog','static','animated','recovery')) {
        $la=Get-DDP4Window $a1 $ea $name; $rb=Get-DDP4Window $b $eb $name
        $issues=@($la.Issues)+@($rb.Issues)
        if (@($issues | Where-Object { $_ -in @('render-unverified','playback-unverified','window-evidence-missing') }).Count) { $renderIssue=$true }
        if ($la.Focus -cne $rb.Focus) {$issues+='focus-mismatch'}
        if ($la.View -cne $rb.View) {$issues+='view-mismatch'}
        if ($global.Count) {$issues+='global-functional-or-rollback-unverified'}
        $ok=$issues.Count -eq 0
        if ($ok) {$valid++}
        $metrics=[ordered]@{}
        foreach ($metric in @('RAMPrivateMiB','WorkingSetMiB','GPUDedicatedMiB','GPUSharedMiB','CPUPercent','FPS','SystemCPUPercent','SystemAvailableMiB')) { $metrics[$metric]=Get-DDP4Metric $la $rb $metric $ok }
        $windows[$name]=[ordered]@{Status=if ($ok){'matched'}else{'not-comparable'}; Issues=@($issues|Select-Object -Unique)
            A1=[ordered]@{Focus=$la.Focus;View=$la.View;Duration=$la.DurationSeconds;ObserverDuration=$la.ObserverSeconds;Samples=$la.Samples.Count;Frames=$la.Frames;MaxRenderGap=$la.MaxRenderGap;Issues=$la.Issues}
            B=[ordered]@{Focus=$rb.Focus;View=$rb.View;Duration=$rb.DurationSeconds;ObserverDuration=$rb.ObserverSeconds;Samples=$rb.Samples.Count;Frames=$rb.Frames;MaxRenderGap=$rb.MaxRenderGap;Issues=$rb.Issues}
            Metrics=$metrics}
    }
    $timings=[ordered]@{}
    foreach ($arm in $Reports) {
        $t=[ordered]@{StartupSeconds=$arm.StartupSeconds;StartupComparability='not-certified-from-process-start'}
        foreach ($name in @('catalog','animated-1','static-1','animated-2','static-2')) {
            if ($name -eq 'catalog') {$from='catalog-start';$to='catalog-ready'} else {$parts=$name.Split('-');$from=$parts[0]+'-transition-'+$parts[1];$to=$parts[0]+'-verified-'+$parts[1]}
            if ($arm.StepEvidence.$from -and $arm.StepEvidence.$to) {$t[$name]=((Convert-DDP4Utc $arm.StepEvidence.$to)-(Convert-DDP4Utc $arm.StepEvidence.$from)).TotalSeconds}
        }
        $t.LoadingPeak=[ordered]@{}
        foreach ($metric in @('RAMPrivateMiB','WorkingSetMiB','GPUDedicatedMiB','GPUSharedMiB','CPUPercent')) {
            $subset=@($arm.StartupSamples)
            if ($metric -like 'GPU*') { $subset=@($subset|Where-Object {$_.GPUValid -eq $true -and $_.GPUSource -eq 'CIM'}); if (-not $subset.Count) {$subset=@($arm.StartupSamples|Where-Object {$_.GPUValid -eq $true -and $_.GPUSource -eq 'PDH'})} }
            $t.LoadingPeak[$metric]=Get-DDP4Stats @($subset | ForEach-Object {$_.$metric})
        }
        $timings[$arm.Phase]=$t
    }
    [ordered]@{Status=if($valid -eq 4){'provisional'}else{'invalid'};ExecutionStatus=if($left.Count -eq 1 -and $right.Count -eq 1 -and $a1.ValidationStatus -eq 'valid' -and $b.ValidationStatus -eq 'valid'){'complete'}else{'incomplete'}
        FunctionalStatus=if($pair -and -not $pair.Issues.Count -and -not $renderIssue){'observed-valid'}elseif($pair -and -not $pair.Issues.Count){'partial-render-evidence'}else{'unverified'}
        ComparabilityStatus=if($valid -eq 4){'matched-required-windows'}elseif($valid){'partially-matched'}else{'none'}
        ValidWindows=$valid;GlobalIssues=$global.ToArray();Windows=$windows;Timings=$timings;TimingDelta='unavailable-without-transition-focus-proof'
        RollbackAndSourceVerified=$Verified;ProfileRollback='not-verified';WorkloadMode='fixed-reference';ImportComparison=$pair.ImportComparison
        CPUUnit='percent-of-all-logical-processors';FPSUnit='unique-main-camera-frames-per-second';SequentialPair=$true
        PerformanceMeasured=(@($Reports | Where-Object {$_.FullSamples.Count -gt 0}).Count -gt 0);ExternalImport='not-tested';FunctionalAcceptance=$false}
}
