# GUI installer preset: stable 0.2.0, monitoring disabled.
$script:DDPresetPlugin='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'
$script:DDPresetRelative='BepInEx/config/org.ddoptimizer.core.cfg'
$script:DDPresetJournal='DDOptimizer-0.2-gui-preset'
$script:DDPresetMonitor=$false
$script:DDPresetPreviousPlugin=$null
function Get-DDPresetValues([bool]$Diagnostic) {
    $values=[ordered]@{
        General=[ordered]@{Enabled='true'}
        Thumbnails=[ordered]@{ExperimentalReleaseCpuCopy='true';ExperimentalReleasePooledDecoder='true';ExperimentalDirectAllocation='true';MinimumEdgeToReleaseCpuCopy='512'}
        Catalog=[ordered]@{ExperimentalDeferredLayout='true';ExperimentalLazyVideoThumbnails='true'}
        Performance=[ordered]@{MaxFPS='0';OverrideVSync='false'}
        Diagnostics=[ordered]@{Enabled=if($Diagnostic){'true'}else{'false'}}
        SessionMonitor=[ordered]@{Enabled='false'}
    }
    $values
}
function Get-DDPresetHash([byte[]]$Bytes) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-','') } finally { $sha.Dispose() }
}
function Read-DDPresetBytes([string]$Path) {
    $item=$null
    try { $item=Get-Item -LiteralPath $Path -Force -ErrorAction Stop } catch [System.Management.Automation.ItemNotFoundException] { }
    if (-not $item) { return [pscustomobject]@{Exists=$false;Hash='absent';Bytes=[byte[]]@()} }
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -gt 1048576) { throw 'preset-config-unsupported' }
    $bytes=[IO.File]::ReadAllBytes($Path)
    [pscustomobject]@{Exists=$true;Hash=Get-DDPresetHash $bytes;Bytes=$bytes}
}
function Convert-DDPresetBytes([byte[]]$Bytes,[bool]$Diagnostic) {
    $bom=$Bytes.Length -ge 3 -and $Bytes[0] -eq 239 -and $Bytes[1] -eq 187 -and $Bytes[2] -eq 191
    $utf=[Text.UTF8Encoding]::new($false,$true)
    $start=if($bom){3}else{0}
    $source=$utf.GetString($Bytes,$start,$Bytes.Length-$start)
    if ($source.Contains([char]0) -or $source -match '\r(?!\n)') { throw 'preset-config-encoding' }
    $crlf=[string][char]13+[char]10
    $newline=if($source.Contains($crlf)){$crlf}elseif($source.Contains([char]10)){[string][char]10}else{$crlf}
    $values=Get-DDPresetValues $Diagnostic
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $keys=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $out=[Text.StringBuilder]::new()
    $section=''
    function Add-Missing([string]$Name) {
        if (-not $values.Contains($Name)) { return }
        foreach($key in $values[$Name].Keys) {
            if ($keys.Contains($Name+'/'+$key)) { continue }
            if ($out.Length -and $out[$out.Length-1] -ne [char]10) { [void]$out.Append($newline) }
            [void]$out.Append($key+' = '+$values[$Name][$key]+$newline)
        }
    }
    foreach($match in [regex]::Matches($source,'[^\r\n]*(?:\r\n|\n|$)')) {
        if ($match.Length -eq 0) { continue }
        $line=$match.Value.TrimEnd([char[]]@(13,10))
        $ending=$match.Value.Substring($line.Length)
        if ($line -match '^\s*\[([^\]]+)\]\s*$') {
            Add-Missing $section
            $section=$Matches[1]
            if ($values.Contains($section)) {
                if ($section -cnotin @($values.Keys) -or -not $seen.Add($section)) { throw 'preset-duplicate-or-case-section' }
            }
        } elseif ($values.Contains($section) -and $line -match '^(\s*([^#;=]+?)\s*=\s*)(.*)$') {
            $prefix=$Matches[1];$key=$Matches[2].Trim()
            if ($values[$section].Contains($key)) {
                if ($key -cnotin @($values[$section].Keys) -or -not $keys.Add($section+'/'+$key)) { throw 'preset-duplicate-or-case-key' }
                $line=$prefix+$values[$section][$key]
            }
        }
        [void]$out.Append($line+$ending)
    }
    Add-Missing $section
    foreach($name in $values.Keys) {
        if ($seen.Contains($name)) { continue }
        if ($out.Length -and $out[$out.Length-1] -ne [char]10) { [void]$out.Append($newline) }
        if ($out.Length) { [void]$out.Append($newline) }
        [void]$out.Append('['+$name+']'+$newline)
        Add-Missing $name
    }
    $body=$utf.GetBytes($out.ToString())
    if($bom){ return ,([byte[]](@(239,187,191)+$body)) }
    return ,$body
}
function Write-DDPresetNew([string]$Path,[byte[]]$Bytes) {
    $file=[IO.File]::Open($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $file.Write($Bytes,0,$Bytes.Length);$file.Flush($true) } finally { $file.Dispose() }
}
# Real pinned BepInEx parser. Only a private scratch file is serialized.
function Get-DDPresetNativeBytes([byte[]]$Bytes,[string]$Core,[string]$Managed,[bool]$Diagnostic) {
    $work=New-DDWorkDirectory
    try {
        $inputPath=Join-Path $work 'input.cfg'
        $output=Join-Path $work 'native.cfg'
        Write-DDPresetNew $inputPath $Bytes
        $result=@(& "$PSHOME/powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-PresetParser.ps1') -InputFile $inputPath -OutputFile $output -Core $Core -Managed $Managed -Mode $(if($Diagnostic){'Diagnostic'}else{'User'}) 2>&1)
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $output -PathType Leaf)) {
            $code=@($result|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -cmatch '^preset-native-[a-zA-Z0-9_.-]{2,240}$'}|Select-Object -Last 1)
            throw ('preset-native-parser-failed'+$(if($code.Count){'-'+$code[0]}else{''}))
        }
        return ,([IO.File]::ReadAllBytes($output))
    } finally { Remove-Item -LiteralPath $work -Recurse -Force }
}
function Get-DDPresetRecord([string]$Root) {
    $dir=Get-DDSafePath $Root $script:DDPresetJournal
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw 'preset-journal-invalid' }
    $recordPath=Get-DDSafePath $Root ($script:DDPresetJournal+'/transaction.json')
    $record=Get-Content -LiteralPath $recordPath -Raw -Encoding UTF8|ConvertFrom-Json
    if ($record.Schema -ne 1 -or ($record.PluginSHA256 -cne $script:DDPresetPlugin -and (-not $script:DDPresetPreviousPlugin -or $record.PluginSHA256 -cne $script:DDPresetPreviousPlugin)) -or $record.Diagnostic -isnot [bool] -or
        $record.BeforeExists -isnot [bool] -or $record.BeforeHash -cnotmatch '^(absent|[A-F0-9]{64})$' -or
        $record.AfterHash -cnotmatch '^[A-F0-9]{64}$' -or $record.NativeHash -cnotmatch '^[A-F0-9]{64}$') { throw 'preset-journal-invalid' }
    $allowed=@('transaction.json','before.cfg','after.cfg','native.cfg','pending.cfg','displaced.cfg')
    $items=@(Get-ChildItem -LiteralPath $dir -Force)
    if (@($items|Where-Object {$_.Name -cnotin $allowed -or $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}).Count) { throw 'preset-journal-conflict' }
    $before=Read-DDPresetBytes (Join-Path $dir 'before.cfg')
    $after=Read-DDPresetBytes (Join-Path $dir 'after.cfg')
    $native=Read-DDPresetBytes (Join-Path $dir 'native.cfg')
    if ($before.Exists -ne $record.BeforeExists -or $before.Hash -cne $record.BeforeHash -or $after.Hash -cne $record.AfterHash -or $native.Hash -cne $record.NativeHash) { throw 'preset-journal-hash' }
    if ((Get-DDPresetHash (Convert-DDPresetBytes $before.Bytes $record.Diagnostic)) -cne $record.AfterHash) { throw 'preset-journal-not-derived-from-original' }
    $pending=Read-DDPresetBytes (Join-Path $dir 'pending.cfg')
    $displaced=Read-DDPresetBytes (Join-Path $dir 'displaced.cfg')
    if ($pending.Exists -or $displaced.Exists) {
        $current=Read-DDPresetBytes (Get-DDSafePath $Root $script:DDPresetRelative)
        $known=@($record.BeforeHash,$record.AfterHash,$record.NativeHash)
        if ($current.Hash -notin $known -or ($pending.Exists -and $pending.Hash -notin $known) -or ($displaced.Exists -and $displaced.Hash -notin $known)) { throw 'preset-interrupted-conflict-backup-preserved' }
        if ($pending.Exists) { [IO.File]::Delete((Join-Path $dir 'pending.cfg')) }
        if ($displaced.Exists) { [IO.File]::Delete((Join-Path $dir 'displaced.cfg')) }
    }
    [pscustomobject]@{Dir=$dir;Record=$record;Before=$before;After=$after;Native=$native}
}
function Assert-DDPresetClosed([string]$Root) {
    Assert-DDEditorClosed $Root
    $running=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    if (-not $running.Count) { return }
    $qaRoot=$env:DDOPTIMIZER_E2E_ROOT
    if ($qaRoot) {
        try {
            $actual=[IO.Path]::GetFullPath($Root).TrimEnd([char]92)
            $expected=[IO.Path]::GetFullPath($qaRoot).TrimEnd([char]92)
            $pattern='^C:\\DDO-E2E-[a-f0-9]{8}\\steamapps\\common\\Dynamic Dungeons Editor$'
            if ($actual -ceq $expected -and $actual -cmatch $pattern) { return }
        } catch { }
    }
    throw 'preset-editor-active'
}
function Set-DDPresetExact([string]$Root,$Txn,[string]$Expected,[byte[]]$Bytes,[bool]$Delete) {
    $path=Get-DDSafePath $Root $script:DDPresetRelative
    Assert-DDPresetClosed $Root
    if ((Read-DDPresetBytes $path).Hash -cne $Expected) { throw 'preset-config-concurrent-change' }
    if ($Delete) {
        if ($Expected -eq 'absent') { return }
        $removed=Join-Path $Txn.Dir 'displaced.cfg'
        [IO.File]::Move($path,$removed)
        if ((Get-DDHash $removed) -cne $Expected) { throw 'preset-config-displaced-conflict' }
        [IO.File]::Delete($removed)
        return
    }
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    $temp=Join-Path $Txn.Dir 'pending.cfg'
    $displaced=Join-Path $Txn.Dir 'displaced.cfg'
    Write-DDPresetNew $temp $Bytes
    Assert-DDPresetClosed $Root
    if ((Read-DDPresetBytes $path).Hash -cne $Expected) { throw 'preset-config-concurrent-change' }
    if ($Expected -eq 'absent') { [IO.File]::Move($temp,$path) }
    else {
        try { [IO.File]::Replace($temp,$path,$displaced,$false) }
        catch [IO.IOException] { throw 'preset-config-replace-io' }
        if ((Get-DDHash $displaced) -cne $Expected) { throw 'preset-config-displaced-conflict' }
        [IO.File]::Delete($displaced)
    }
    if ((Read-DDPresetBytes $path).Hash -cne (Get-DDPresetHash $Bytes)) { throw 'preset-config-write-unverified' }
}
function Invoke-DDPresetApply([string]$Root,[string]$Core,[string]$Managed,[bool]$Diagnostic) {
    Assert-DDPresetClosed $Root
    $path=Get-DDSafePath $Root $script:DDPresetRelative
    $txn=Get-DDPresetRecord $Root
    $before=Read-DDPresetBytes $path
    if ($txn) {
        if ($txn.Record.Diagnostic -ne $Diagnostic) { throw 'preset-existing-transaction-mode' }
        if ($before.Hash -in @($txn.Record.AfterHash,$txn.Record.NativeHash)) { return $txn }
        if ($before.Hash -cne $txn.Record.BeforeHash) { throw 'preset-existing-config-changed' }
    } else {
        $after=Convert-DDPresetBytes $before.Bytes $Diagnostic
        $native=Get-DDPresetNativeBytes $after $Core $Managed $Diagnostic
        $record=[ordered]@{Schema=1;PluginSHA256=$script:DDPresetPlugin;Diagnostic=$Diagnostic;BeforeExists=$before.Exists;BeforeHash=$before.Hash;AfterHash=Get-DDPresetHash $after;NativeHash=Get-DDPresetHash $native}
        $pending=Get-DDSafePath $Root ('DDOptimizer-0.2-preset-prepare-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($pending)
        if($before.Exists){Write-DDPresetNew (Join-Path $pending 'before.cfg') $before.Bytes}
        Write-DDPresetNew (Join-Path $pending 'after.cfg') $after
        Write-DDPresetNew (Join-Path $pending 'native.cfg') $native
        Write-DDPresetNew (Join-Path $pending 'transaction.json') ([Text.Encoding]::UTF8.GetBytes(($record|ConvertTo-Json -Compress)))
        [IO.Directory]::Move($pending,(Get-DDSafePath $Root $script:DDPresetJournal))
        $txn=Get-DDPresetRecord $Root
    }
    Set-DDPresetExact $Root $txn $txn.Record.BeforeHash $txn.After.Bytes $false
    Get-DDPresetRecord $Root
}
function Restore-DDPreset([string]$Root) {
    Assert-DDPresetClosed $Root
    $txn=Get-DDPresetRecord $Root
    if (-not $txn) { return $false }
    $path=Get-DDSafePath $Root $script:DDPresetRelative
    $current=Read-DDPresetBytes $path
    if ($current.Hash -cne $txn.Record.BeforeHash) {
        if ($current.Hash -notin @($txn.Record.AfterHash,$txn.Record.NativeHash)) { throw 'preset-restore-conflict-backup-preserved' }
        Set-DDPresetExact $Root $txn $current.Hash $txn.Before.Bytes (-not $txn.Record.BeforeExists)
    }
    if ((Read-DDPresetBytes $path).Hash -cne $txn.Record.BeforeHash) { throw 'preset-restore-unverified' }
    $done=Get-DDSafePath $Root ('DDOptimizer-0.2-preset-restored-'+[guid]::NewGuid().ToString('N'))
    [IO.Directory]::Move($txn.Dir,$done)
    $true
}
) { return }
        } catch { }
    }
    throw 'preset-editor-active'
}
function Set-DDPresetExact([string]$Root,$Txn,[string]$Expected,[byte[]]$Bytes,[bool]$Delete) {
    $path=Get-DDSafePath $Root $script:DDPresetRelative
    Assert-DDPresetClosed $Root
    if ((Read-DDPresetBytes $path).Hash -cne $Expected) { throw 'preset-config-concurrent-change' }
    if ($Delete) {
        if ($Expected -eq 'absent') { return }
        $removed=Join-Path $Txn.Dir 'displaced.cfg'
        [IO.File]::Move($path,$removed)
        if ((Get-DDHash $removed) -cne $Expected) { throw 'preset-config-displaced-conflict' }
        [IO.File]::Delete($removed)
        return
    }
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    $temp=Join-Path $Txn.Dir 'pending.cfg'
    $displaced=Join-Path $Txn.Dir 'displaced.cfg'
    Write-DDPresetNew $temp $Bytes
    Assert-DDPresetClosed $Root
    if ((Read-DDPresetBytes $path).Hash -cne $Expected) { throw 'preset-config-concurrent-change' }
    if ($Expected -eq 'absent') { [IO.File]::Move($temp,$path) }
    else {
        try { [IO.File]::Replace($temp,$path,$displaced,$false) }
        catch [IO.IOException] { throw 'preset-config-replace-io' }
        if ((Get-DDHash $displaced) -cne $Expected) { throw 'preset-config-displaced-conflict' }
        [IO.File]::Delete($displaced)
    }
    if ((Read-DDPresetBytes $path).Hash -cne (Get-DDPresetHash $Bytes)) { throw 'preset-config-write-unverified' }
}
function Invoke-DDPresetApply([string]$Root,[string]$Core,[string]$Managed,[bool]$Diagnostic) {
    Assert-DDPresetClosed $Root
    $path=Get-DDSafePath $Root $script:DDPresetRelative
    $txn=Get-DDPresetRecord $Root
    $before=Read-DDPresetBytes $path
    if ($txn) {
        if ($txn.Record.Diagnostic -ne $Diagnostic) { throw 'preset-existing-transaction-mode' }
        if ($before.Hash -in @($txn.Record.AfterHash,$txn.Record.NativeHash)) { return $txn }
        if ($before.Hash -cne $txn.Record.BeforeHash) { throw 'preset-existing-config-changed' }
    } else {
        $after=Convert-DDPresetBytes $before.Bytes $Diagnostic
        $native=Get-DDPresetNativeBytes $after $Core $Managed $Diagnostic
        $record=[ordered]@{Schema=1;PluginSHA256=$script:DDPresetPlugin;Diagnostic=$Diagnostic;BeforeExists=$before.Exists;BeforeHash=$before.Hash;AfterHash=Get-DDPresetHash $after;NativeHash=Get-DDPresetHash $native}
        $pending=Get-DDSafePath $Root ('DDOptimizer-0.2-preset-prepare-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($pending)
        if($before.Exists){Write-DDPresetNew (Join-Path $pending 'before.cfg') $before.Bytes}
        Write-DDPresetNew (Join-Path $pending 'after.cfg') $after
        Write-DDPresetNew (Join-Path $pending 'native.cfg') $native
        Write-DDPresetNew (Join-Path $pending 'transaction.json') ([Text.Encoding]::UTF8.GetBytes(($record|ConvertTo-Json -Compress)))
        [IO.Directory]::Move($pending,(Get-DDSafePath $Root $script:DDPresetJournal))
        $txn=Get-DDPresetRecord $Root
    }
    Set-DDPresetExact $Root $txn $txn.Record.BeforeHash $txn.After.Bytes $false
    Get-DDPresetRecord $Root
}
function Restore-DDPreset([string]$Root) {
    Assert-DDPresetClosed $Root
    $txn=Get-DDPresetRecord $Root
    if (-not $txn) { return $false }
    $path=Get-DDSafePath $Root $script:DDPresetRelative
    $current=Read-DDPresetBytes $path
    if ($current.Hash -cne $txn.Record.BeforeHash) {
        if ($current.Hash -notin @($txn.Record.AfterHash,$txn.Record.NativeHash)) { throw 'preset-restore-conflict-backup-preserved' }
        Set-DDPresetExact $Root $txn $current.Hash $txn.Before.Bytes (-not $txn.Record.BeforeExists)
    }
    if ((Read-DDPresetBytes $path).Hash -cne $txn.Record.BeforeHash) { throw 'preset-restore-unverified' }
    $done=Get-DDSafePath $Root ('DDOptimizer-0.2-preset-restored-'+[guid]::NewGuid().ToString('N'))
    [IO.Directory]::Move($txn.Dir,$done)
    $true
}
