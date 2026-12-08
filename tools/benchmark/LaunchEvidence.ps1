# Bounded launch observation. Only fixed diagnostic codes, timestamps, counters
# and owned process exit codes leave the runner. Never export raw logs, paths,
# command lines, registry user IDs or arbitrary exception messages.
function Get-DDSteamRunning {
    $value = Get-ItemProperty -LiteralPath 'HKCU:/Software/Valve/Steam/Apps/1694430' -Name Running -ErrorAction SilentlyContinue
    if ($null -eq $value -or $null -eq $value.Running) { return 'unknown' }
    if ($value.Running -eq 1) { return 'running' }
    if ($value.Running -eq 0) { return 'idle' }
    'unknown'
}

function Wait-DDSteamIdle([string]$GameRoot) {
    $deadline = [DateTime]::UtcNow.AddSeconds(35)
    $state = Get-DDSteamRunning
    $initial = $state
    $idleSince = $null
    do {
        Assert-DDEditorClosed $GameRoot
        $state = Get-DDSteamRunning
        if ($state -ne 'running') {
            if ($null -eq $idleSince) { $idleSince = [DateTime]::UtcNow }
            # Require two seconds of a consistently closed editor and no
            # positive Steam Running signal. Unknown is explicitly recorded.
            if (([DateTime]::UtcNow - $idleSince).TotalSeconds -ge 2) {
                return [ordered]@{ Initial = $initial; Final = $state; Status = 'ready' }
            }
        } else { $idleSince = $null }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $deadline)
    [ordered]@{ Initial = $initial; Final = $state; Status = 'steam-still-running' }
}

function Get-DDLaunchLogStamp([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return [ordered]@{ Exists = $false; Bytes = 0; WriteTicks = 0 } }
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'launch-log-not-plain-file'
    }
    # A private hash of the previous tail detects appends without re-attributing
    # startup messages from A1 to B. The hash is never included in the report.
    $tail = $null
    if ($item.Length -gt 0) {
        try {
            $file = [IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $tail = Get-DDLaunchTailHash $file $item.Length
            } finally { $file.Dispose() }
        } catch { $tail = $null }
    }
    [ordered]@{ Exists = $true; Bytes = $item.Length; WriteTicks = $item.LastWriteTimeUtc.Ticks; Tail = $tail }
}

function Get-DDLaunchTailHash($Stream,[long]$Length) {
    if ($Length -le 0 -or $Stream.Length -lt $Length) { return $null }
    $size = [int][math]::Min(256,$Length)
    $bytes = New-Object byte[] $size
    [void]$Stream.Seek($Length - $size,[IO.SeekOrigin]::Begin)
    $total = 0
    while ($total -lt $size) {
        $count = $Stream.Read($bytes,$total,$size - $total)
        if ($count -le 0) { return $null }
        $total += $count
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [Convert]::ToBase64String($sha.ComputeHash($bytes)) } finally { $sha.Dispose() }
}

function Get-DDLaunchLineCodes([string]$Line, [string]$Source) {
    if ($Source -eq 'steam') {
        # Only the exact app; never emit the line itself.
        if ($Line -notmatch '(?i)\bAppID[\s:=]+1694430\b') { return }
        if ($Line -match '(?i)state changed') {
            if ($Line -match '(?i)\bRunning\b') { 'steam-app-running' }
            elseif ($Line -match '(?i)\b(?:Fully Installed|None|Stopped)\b') { 'steam-app-idle' }
            else { 'steam-app-state-change' }
        }
        if ($Line -match '(?i)game process added|adding process') { 'steam-process-added' }
        if ($Line -match '(?i)game process removed|removing process') { 'steam-process-removed' }
        if ($Line -match '(?i)already running') { 'steam-already-running' }
        if ($Line -match '(?i)failed|error|denied') { 'steam-app-error' }
        return
    }
    if ($Line -match 'Initialize engine version|Unity Player') { 'unity-engine' }
    if ($Line -match 'GfxDevice|Direct3D|Vulkan') { 'graphics-init' }
    if ($Line -match 'Mono path|Mono config') { 'mono-init' }
    if ($Line -match 'BepInEx [0-9]|Chainloader ready|Chainloader started') { 'loader-start' }
    if ($Line -match 'Chainloader startup complete') { 'loader-ready' }
    if ($Line -match 'Loading \[DD Optimizer') { 'optimizer-loading' }
    if ($Line -match 'Loading \[DDOptimizer A/B scenario') { 'adapter-loading' }
    if ($Line -match 'DDOPT03 start ') { 'optimizer-start-marker' }
    if ($Line -match 'DDOptimizer initialization failed') { 'optimizer-init-rejected' }
    if ($Line -match 'Native import observation rejected') { 'observer-rejected' }
    if ($Line -match 'Video preview patch rejected') { 'preview-patch-rejected' }
    if ($Line -match 'Catalog lazy installation failed') { 'lazy-install-rejected' }
    if ($Line -match 'Catalog layout installation failed') { 'layout-install-rejected' }
    if ($Line -match 'Crash!!!|Fatal error|EXCEPTION_ACCESS_VIOLATION') { 'native-crash' }
    if ($Line -match 'SteamAPI_Init.*(?:fail|error)|Steam must be running|SteamAPI.*not initialized') { 'steam-api-failed' }
    if ($Line -match '(?:Exception|Error)\s*:') {
        # Finite whitelist, no exception messages or arbitrary type names.
        foreach ($type in @('NullReferenceException','ArgumentNullException','ArgumentException','InvalidOperationException',
            'TypeLoadException','MissingMethodException','FileNotFoundException','DllNotFoundException',
            'BadImageFormatException','OutOfMemoryException','HarmonyException','TargetInvocationException',
            'AccessViolationException','TimeoutException','IOException')) {
            if ($Line -match ('\b' + $type + '\b')) { 'exception-' + $type }
        }
    }
}

function Read-DDLaunchLog([string]$Path, [string]$Source, $Before, [datetime]$After) {
    $stamp = Get-DDLaunchLogStamp $Path
    $result = [ordered]@{ State = 'absent'; Bytes = $stamp.Bytes; Codes = @(); Truncated = $false }
    if (-not $stamp.Exists) { return $result }
    if ($stamp.WriteTicks -eq $Before.WriteTicks -and $stamp.Bytes -eq $Before.Bytes -and $Before.Exists) {
        $result.State = 'unchanged'; return $result
    }
    if ($stamp.WriteTicks -lt $After.Ticks) { $result.State = 'old'; return $result }
    $result.State = 'changed'
    $stream = $null
    $reader = $null
    try {
        $stream = [IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        # Read only appended bytes when the previous tail is demonstrably intact.
        # A replaced/truncated log starts a new epoch. If that distinction is
        # unavailable for Steam, do not claim new app events from its old log.
        $offset = 0L
        if ($Before.Exists -and $Before.Bytes -gt 0 -and $stream.Length -ge $Before.Bytes -and $Before.Tail) {
            if ((Get-DDLaunchTailHash $stream $Before.Bytes) -ceq $Before.Tail) { $offset = [long]$Before.Bytes }
        } elseif ($Source -eq 'steam' -and $Before.Exists -and $Before.Bytes -gt 0 -and $stream.Length -ge $Before.Bytes) {
            $result.State = 'epoch-unverified'; return $result
        }
        if ($stream.Length - $offset -gt 262144) { $offset = $stream.Length - 262144; $result.Truncated = $true }
        [void]$stream.Seek($offset,[IO.SeekOrigin]::Begin)
        $reader = [IO.StreamReader]::new($stream)
        if ($offset -gt 0 -and $result.Truncated) { [void]$reader.ReadLine() }
        $codes = [Collections.Generic.List[string]]::new()
        $read = 0
        while ($read -lt 262144 -and $null -ne ($line = $reader.ReadLine())) {
            $read += $line.Length + 1
            foreach ($code in @(Get-DDLaunchLineCodes $line $Source)) {
                if (-not $codes.Contains($code)) { $codes.Add($code) }
            }
        }
        $result.Codes = $codes.ToArray()
    } catch { $result.State = 'read-unavailable' }
    finally {
        if ($reader) { $reader.Dispose() } elseif ($stream) { $stream.Dispose() }
    }
    $result
}

function New-DDLaunchObservation([string]$Directory, [string]$GameRoot, [string]$SteamExe) {
    $paths = [ordered]@{
        unity = (Get-DDSafePath $Directory 'unity.log')
        loader = (Get-DDSafePath $GameRoot 'BepInEx/LogOutput.log')
        steam = (Get-DDSafePath (Split-Path -Parent $SteamExe) 'logs/gameprocess_log.txt')
    }
    $before = [ordered]@{}
    foreach ($name in $paths.Keys) { $before[$name] = Get-DDLaunchLogStamp $paths[$name] }
    # Paths and process handle are private, never serialize this object.
    [pscustomobject]@{
        Paths = $paths; Before = $before; Handle = $null; Seen = $false; Exited = $false; ExitCode = $null
        CandidateObserved = $false; IdentityUnknown = $false; ForeignObserved = $false
        Timeline = [Collections.Generic.List[object]]::new(); LastState = ''; Ready = $false
    }
}

function Update-DDLaunchObservation($Observation,[string]$Directory,[string]$Token,[datetime]$After,$Installation,[int]$Session) {
    $state = 'no-editor'
    $processes = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    try {
        if ($processes.Count -gt 1) { $Observation.ForeignObserved = $true; $state = 'multiple-editors' }
        foreach ($process in $processes) {
            $Observation.CandidateObserved = $true
            try {
                $exe = $process.Path
                if (-not $exe) {
                    $Observation.IdentityUnknown = $true; $state = 'editor-identity-unavailable'; continue
                }
                if ($exe -ne $Installation.Exe -or $process.SessionId -ne $Session -or
                    $process.StartTime.ToUniversalTime() -lt $After) {
                    $Observation.ForeignObserved = $true; $state = 'foreign-editor'; continue
                }
                $matchesToken = $false
                $claim = 0
                $pidFile = Join-Path $Directory 'pid'
                if ((Test-Path -LiteralPath $pidFile -PathType Leaf) -and
                    [int]::TryParse([IO.File]::ReadAllText($pidFile),[ref]$claim) -and $claim -eq $process.Id) {
                    $matchesToken = $true
                } elseif ($Observation.Handle -and $Observation.Handle.Id -eq $process.Id) {
                    $matchesToken = $true
                } else {
                    $command = (Get-CimInstance Win32_Process -Filter ('ProcessId=' + $process.Id) -ErrorAction Stop).CommandLine
                    $matchesToken = $command -match ('(?:^|\s)-ddoptimizer-(?:scenario|status-live)\s+["]?' + $Token + '(?:["\s]|$)')
                }
                if (-not $matchesToken) { $Observation.IdentityUnknown = $true; $state = 'editor-token-unconfirmed'; continue }
                if (-not $Observation.Handle) {
                    # Retain a handle to this owned process to read its exit code.
                    $Observation.Handle = Get-Process -Id $process.Id -ErrorAction Stop
                    [void]$Observation.Handle.Handle
                    $Observation.Seen = $true
                }
                $state = 'owned-editor-running'
            } catch {
                $Observation.IdentityUnknown = $true
                if ($state -eq 'no-editor') { $state = 'editor-identity-unavailable' }
            }
        }
    } finally { foreach ($process in $processes) { $process.Dispose() } }
    if ($Observation.Handle) {
        try {
            if ($Observation.Handle.HasExited) {
                $Observation.Exited = $true
                $Observation.ExitCode = $Observation.Handle.ExitCode
                $state = 'owned-editor-exited'
            }
        } catch { $Observation.IdentityUnknown = $true }
    }
    $steamState = Get-DDSteamRunning
    $adapterReady = Test-Path -LiteralPath (Join-Path $Directory 'pid') -PathType Leaf
    $startupReady = Test-Path -LiteralPath (Join-Path $Directory 'startup-end') -PathType Leaf
    $Observation.Ready = $startupReady
    $key = "$state/$steamState/$adapterReady/$startupReady"
    if ($key -cne $Observation.LastState -and $Observation.Timeline.Count -lt 80) {
        $Observation.Timeline.Add([ordered]@{ Utc = [DateTime]::UtcNow.ToString('O'); Process = $state
            Steam = $steamState; AdapterSignal = $adapterReady; StartupSignal = $startupReady })
        $Observation.LastState = $key
    }
}

function Get-DDLaunchDiagnosis($Observation,$Logs) {
    $codes = @($Logs.Values | ForEach-Object { $_.Codes })
    if ($Observation.Ready) { return 'editor-startup-complete' }
    if ($Observation.ForeignObserved) { return 'unexpected-editor' }
    if ($Observation.Exited) { return 'owned-editor-exited-before-ready' }
    if ($Observation.Seen) {
        if ($codes -contains 'optimizer-init-rejected' -or $codes -contains 'observer-rejected' -or $codes -contains 'lazy-install-rejected') {
            return 'optimizer-initialization-rejected'
        }
        if ($codes -contains 'native-crash') { return 'native-crash-reported' }
        if ($codes -contains 'adapter-loading' -or $codes -contains 'optimizer-start-marker') { return 'adapter-or-scene-not-ready' }
        if ($codes -contains 'loader-start' -or $codes -contains 'optimizer-loading') { return 'loader-or-plugin-not-ready' }
        if ($codes -contains 'unity-engine' -or $codes -contains 'mono-init') { return 'unity-not-ready' }
        return 'owned-editor-no-startup-evidence'
    }
    if ($Observation.CandidateObserved) { return 'editor-identity-unconfirmed' }
    if ($codes -contains 'steam-already-running') { return 'steam-rejected-already-running' }
    if ($codes -contains 'steam-app-error') { return 'steam-launch-error-reported' }
    if ($codes -contains 'steam-process-added' -or $codes -contains 'unity-engine' -or $codes -contains 'loader-start') {
        return 'launch-evidence-without-live-process'
    }
    'no-editor-process-observed'
}

function Save-DDLaunchObservation($Observation,[datetime]$After,[string]$Destination,$Idle,$Request,[bool]$OrdinaryMonitorReady=$false) {
    $logs = [ordered]@{}
    foreach ($name in $Observation.Paths.Keys) {
        $logs[$name] = Read-DDLaunchLog $Observation.Paths[$name] $name $Observation.Before[$name] $After
    }
    $status=if($OrdinaryMonitorReady -and $Observation.Seen -and -not $Observation.ForeignObserved -and -not $Observation.IdentityUnknown){'owned-editor-monitor-confirmed'}else{Get-DDLaunchDiagnosis $Observation $logs}
    [ordered]@{ Schema = 1; Status = $status
        IdleGate = $Idle; SteamRequest = $Request; Seen = $Observation.Seen; Exited = $Observation.Exited
        ExitCode = $Observation.ExitCode; CandidateObserved = $Observation.CandidateObserved
        IdentityUnknown = $Observation.IdentityUnknown; ForeignObserved = $Observation.ForeignObserved
        Timeline = $Observation.Timeline.ToArray(); Logs = $logs } |
        ConvertTo-Json -Depth 9 | Set-Content -LiteralPath $Destination -Encoding UTF8
}
