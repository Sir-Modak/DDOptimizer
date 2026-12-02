function Read-DDMarkers([string]$Path) {
    $pattern = '(?:^|\]\s+)DDOPT02 (start|sample) (\S+) (\d{1,10}) (0\.2\.0) ([A-F0-9]{64}) ([A-F0-9]{64}) (active|disabled|unsupported|rejected|fallback) (\d{1,3}) (-?\d{1,10}) (\d{1,19}) (\d{1,19}) (\d{1,19})$'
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
                VSync = [int]$g[8].Value; TargetFPS = [long]$g[9].Value; Committed = [long]$g[10].Value
                SourceBytes = [long]$g[11].Value; PreviewBytes = [long]$g[12].Value
            }
        }
    } finally { $reader.Dispose() }
}

function Confirm-DDMarkers($Markers, [int]$EditorPid, [datetime]$ProcessStart, [datetime]$Begin, [datetime]$End,
    [string]$GameHash, [string]$PluginHash) {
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
        if ($marker.Patch -ne 'active' -or $marker.VSync -ne $before.VSync -or $marker.TargetFPS -ne $before.TargetFPS) {
            throw 'The preview patch or frame settings changed during measurement.'
        }
        if ($previous -and (($marker.Utc - $previous.Utc).TotalSeconds -gt 12 -or
            $marker.Committed -lt $previous.Committed -or $marker.SourceBytes -lt $previous.SourceBytes -or
            $marker.PreviewBytes -lt $previous.PreviewBytes)) { throw 'Plugin markers are discontinuous.' }
        $previous = $marker
    }
    if ($before.Committed -lt 1 -or $before.PreviewBytes -ge $before.SourceBytes) {
        throw 'The workload did not generate a reduced preview before sampling.'
    }
    # Keep the startup record in exported evidence even when sampling starts much later.
    if ($before.Kind -ne 'start') { $start[0] }
    $window
}
