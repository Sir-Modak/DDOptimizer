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
