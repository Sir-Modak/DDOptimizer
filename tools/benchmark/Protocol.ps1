function Read-DDMarkers([string]$Path) {
    $pattern = '(?:^|\]\s+)DDOPT03 (start|sample) (\S+) (\d{1,10}) (0\.2\.0) ([A-F0-9]{64}) ([A-F0-9]{64}) (active|disabled|unsupported|rejected|fallback) (\d{1,3}) (-?\d{1,10}) (\d{1,18}) ([01]) (-?\d{1,7})(?: (\d{1,18}))?$'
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
            [pscustomobject]@{
                Kind = $g[1].Value; Utc = $utc; EditorPid = [long]$g[3].Value; Version = $g[4].Value
                GameSHA256 = $g[5].Value; PluginSHA256 = $g[6].Value; Patch = $g[7].Value
                VSync = [int]$g[8].Value; TargetFPS = [long]$g[9].Value; Released = [long]$g[10].Value
                CapApplied = $g[11].Value -eq '1'
                DecodersReleased = if ($g[13].Success) { [long]$g[13].Value } else { 0 }
                MeasuredFPS = if ([int]$g[12].Value -ge 0) { [int]$g[12].Value / 1000.0 } else { 'unavailable' }
            }
        }
    } finally { $reader.Dispose() }
}

function Confirm-DDMarkers($Markers, [int]$EditorPid, [datetime]$ProcessStart, [datetime]$Begin, [datetime]$End,
    [string]$GameHash, [string]$PluginHash, [string]$Profile = 'Thumbnail') {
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
        if ($marker.Patch -ne $wantPatch -or $marker.CapApplied -ne $wantCap -or $marker.VSync -ne $before.VSync -or $marker.TargetFPS -ne $before.TargetFPS) {
            throw 'The preview patch or frame settings changed during measurement.'
        }
        if ($previous -and (($marker.Utc - $previous.Utc).TotalSeconds -gt 12 -or
            $marker.Released -lt $previous.Released -or $marker.DecodersReleased -lt $previous.DecodersReleased)) { throw 'Plugin markers are discontinuous.' }
        $previous = $marker
    }
    if ($wantCap -and ($before.VSync -ne 0 -or $before.TargetFPS -le 0)) {
        throw 'Reported cap is inconsistent with VSync or target FPS.'
    }
    if ($wantPreviews -and $before.Released -lt 1) {
        throw 'The workload did not release a preview CPU copy before sampling.'
    }
    # Keep the startup record in exported evidence even when sampling starts much later.
    if ($before.Kind -ne 'start') { $start[0] }
    $window
}
