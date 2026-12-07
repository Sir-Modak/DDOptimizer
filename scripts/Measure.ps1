[CmdletBinding()]
param([string]$GameRoot, [string]$BepInExZip, [string]$ResultsDirectory = (Join-Path $PSScriptRoot '..'),
    [switch]$Full, [switch]$RecoverPreviousTrial, [switch]$PrepareReference, [switch]$OptimizedDiagnostic, [switch]$ReferenceSmoke, [switch]$ImportProbe, [switch]$ExternalImport, [switch]$UserPresetSmoke, [switch]$Residual, [switch]$MonitorSmoke)
if($Residual -or $MonitorSmoke){$UserPresetSmoke=$true}
$p4 = -not ($Full -or $PrepareReference -or $ReferenceSmoke -or $ImportProbe -or $ExternalImport -or $OptimizedDiagnostic -or $UserPresetSmoke)
$scenarioName = if ($MonitorSmoke) {'monitor-smoke'} elseif ($Residual) { 'residual' } elseif ($UserPresetSmoke) { 'user-preset' } elseif ($ExternalImport) { 'external-import' } elseif ($PrepareReference) { 'reference' } elseif ($Full) { 'auto' } else { 'reference-ab' }
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/LaunchEvidence.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/Protocol.ps1')
if ($UserPresetSmoke) { . (Join-Path $PSScriptRoot 'UserPreset.ps1') }
if($MonitorSmoke){. (Join-Path $PSScriptRoot '../tools/benchmark/MonitorProtocol.ps1');if(-not $script:DDPresetMonitor){throw 'monitor-package-pin-missing'}}
if($Residual){. (Join-Path $PSScriptRoot '../tools/benchmark/ResidualProtocol.ps1');. (Join-Path $PSScriptRoot '../tools/benchmark/GPU.ps1')}
if ($ExternalImport) { . (Join-Path $PSScriptRoot '../tools/benchmark/ImportProtocol.ps1') }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$output = Join-Path ([IO.Path]::GetFullPath($ResultsDirectory)) ('results-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8))
[void][IO.Directory]::CreateDirectory($output)
$stage = 'interactive-session'
$journal = [Collections.Generic.List[object]]::new()
$installed = $false
$adapterInstalled = $false
$owned = $null
$arm = $null
$status = 'blocked'
$failure = $null
$rollbackStage = $null
$rollbackReason = $null
$referenceStage = $null
$referenceTarget = $null
$smokeReports = @()
$presetAttempted=$false
$presetRestored=$false
$presetReceipt=$null

function Trace-DD([string]$Step, [string]$Result) {
    $journal.Add([ordered]@{ Utc = [DateTime]::UtcNow.ToString('O'); Step = $Step; Result = $Result })
}

function Remove-DDOwnedTree([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected reparse point.' }
    if ($item.PSIsContainer) {
        foreach ($child in $item.EnumerateFileSystemInfos()) { Remove-DDOwnedTree $child.FullName }
    }
    Remove-Item -LiteralPath $item.FullName -Force
}

function Reset-DDTrialState {
    if ($ExternalImport) {
        Assert-DDImportCleanupRoot $importGate
        if (-not $importGate.CacheInsideData) { Remove-DDOwnedTree $importGate.Cache }
    }
    Remove-DDOwnedTree $data
    if (Test-Path -LiteralPath $prefs -ErrorAction Stop) { Remove-Item -LiteralPath $prefs -Recurse -Force }
    if ($ExternalImport) { Assert-DDImportFresh $importGate }
}

function Stop-DDTrial([string]$Directory, [string]$Token, [datetime]$After) {
    $processes = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    try {
        $claimedId = 0
        $signal = Join-Path $Directory 'pid'
        if (Test-Path -LiteralPath $signal -PathType Leaf) {
            [void][int]::TryParse([IO.File]::ReadAllText($signal), [ref]$claimedId)
        }
        foreach ($process in $processes) {
            if ($process.Path -ne $installation.Exe -or $process.SessionId -ne $session -or
                $process.StartTime.ToUniversalTime() -lt $After) { continue }
            if ($claimedId -ne $process.Id) {
                try { $command = (Get-CimInstance Win32_Process -Filter ('ProcessId=' + $process.Id)).CommandLine }
                catch { continue }
                if ($command -notmatch ('(?:^|\s)-ddoptimizer-scenario\s+["]?' + $Token + '(?:["\s]|$)')) { continue }
            }
            [IO.File]::WriteAllText((Join-Path $Directory 'quit'), '')
            if (-not $process.WaitForExit(20000)) {
                if (Test-Path -LiteralPath (Join-Path $Directory 'quit-refused')) { throw 'owned-editor-foreign-campaign' }
                if (Test-Path -LiteralPath (Join-Path $Directory 'quit-accepted')) { throw 'owned-editor-native-quit-pending' }
                throw 'owned-editor-quit-not-acknowledged'
            }
        }
        if (@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count) {
            throw 'unowned-editor-present'
        }
    } finally { foreach ($process in $processes) { $process.Dispose() } }
}

function Repair-DDPreviousTrial {
    # Only the two recorded interrupted QA trials are eligible for automatic recovery.
    $previousPlugin = '173757867ED9ADE882F84C05054E374C506913D88EBBC65D2D7D67A3180E0C2E'
    $knownTrials = @(
        @{ Hash = '0999B06F63DA19CD14CF963C2DC946311DEFBD148B0BFF73C9043634A0840ABD'
            From = '2026-12-03T11:03:02Z'; To = '2026-12-03T11:05:12Z' },
        @{ Hash = '860FC1696C85808537B6B521C6EFD0D5875223A3817AD9FE8130F2C7A248BD5A'
            From = '2026-12-03T11:11:33Z'; To = '2026-12-03T11:14:35Z' }
    )
    $oldAdapter = Get-DDSafePath $installation.Root 'BepInEx/plugins/DDScenario.dll'
    $oldJournal = Get-DDSafePath $installation.Root $script:DDJournal
    $oldPlugin = Get-DDSafePath $installation.Root $script:DDPlugin
    if (-not (Test-Path -LiteralPath $oldAdapter) -and -not (Test-Path -LiteralPath $oldJournal)) { return }
    if (-not (Test-Path -LiteralPath $oldJournal -PathType Leaf)) { throw 'previous-journal-missing' }
    $record = Read-DDJournal $installation.Root
    if ($record.PluginSHA256 -cne $previousPlugin) { throw 'previous-journal-not-owned' }
    if ((Test-Path -LiteralPath $oldPlugin) -and (Get-DDHash $oldPlugin) -cne $previousPlugin) { throw 'previous-plugin-changed' }
    $adapterPresent = Test-Path -LiteralPath $oldAdapter -PathType Leaf
    if ($adapterPresent) {
        $observedHash = Get-DDHash $oldAdapter
        $knownTrials = @($knownTrials | Where-Object Hash -CEQ $observedHash)
        if (-not $knownTrials.Count) { throw 'previous-adapter-changed' }
    }
    $arms = @(foreach ($dir in Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'ddoptimizer-ab-*') {
        if ($dir.Name -cnotmatch '^ddoptimizer-ab-([a-f0-9]{32})$' -or
            ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        $token = $dir.Name.Substring('ddoptimizer-ab-'.Length)
        $permit = Get-DDSafePath $dir.FullName 'permit'
        $launch = Get-DDSafePath $dir.FullName 'launch'
        if (-not (Test-Path -LiteralPath $permit -PathType Leaf) -or [IO.File]::ReadAllText($permit) -cne 'catalog' -or
            -not (Test-Path -LiteralPath $launch -PathType Leaf)) { continue }
        $started = [DateTimeOffset]::Parse([IO.File]::ReadAllText($launch)).UtcDateTime
        foreach ($trial in $knownTrials) {
            $from = [DateTimeOffset]::Parse($trial.From).UtcDateTime
            $to = [DateTimeOffset]::Parse($trial.To).UtcDateTime
            if ($started -ge $from -and $started -le $to) {
                @{ Directory = $dir.FullName; Token = $token; After = $started }
            }
        }
    })
    if (-not $adapterPresent -and -not $arms.Count) { throw 'previous-ownership-unconfirmed' }
    if (@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count) {
        if ($arms.Count -ne 1) { throw 'previous-editor-ownership-unconfirmed' }
        $oldArm = $arms[0]
        Stop-DDTrial @oldArm
    }
    Assert-DDEditorClosed $installation.Root
    if ($adapterPresent) { Remove-Item -LiteralPath $oldAdapter -Force }
    & (Join-Path $PSScriptRoot 'Uninstall.ps1') -GameRoot $installation.Root
    $expectedLoader = if ($record.OwnsLoader) { 'Absent' } else { 'Pinned' }
    if ((Test-Path -LiteralPath $oldJournal) -or (Test-Path -LiteralPath $oldPlugin) -or
        (Test-Path -LiteralPath $oldAdapter) -or (Get-DDLoaderState $installation.Root) -ne $expectedLoader) {
        throw 'previous-installation-not-clean'
    }
    foreach ($oldArm in $arms) { Remove-DDOwnedTree $oldArm.Directory }
    Trace-DD 'previous-rollback' 'verified'
}

function New-DDTrialMedia([string]$Directory) {
    [void][IO.Directory]::CreateDirectory($Directory)
    foreach ($name in @('alpha.png','alpha.webm')) {
        [IO.File]::Copy((Join-Path $fixtures $name), (Join-Path $Directory $name))
    }
    $mp4 = [IO.File]::ReadAllBytes((Join-Path $fixtures 'video.mp4'))
    # A valid ISO BMFF free atom makes each test video a distinct file.
    foreach ($index in 1..48) {
        $tail = [byte[]](0,0,0,9,102,114,101,101,$index)
        [IO.File]::WriteAllBytes((Join-Path $Directory ('video-{0:d2}.mp4' -f $index)), [byte[]]($mp4 + $tail))
    }
    @(Get-ChildItem -LiteralPath $Directory -File | Sort-Object Name | ForEach-Object {
        [ordered]@{ File = $_.Name; Bytes = $_.Length; SHA256 = Get-DDHash $_.FullName }
    })
}

# Functional smoke shares the exact native adapter, owned installation and
# reference copies. It does not collect performance data or open other saves.
function Get-DDReferenceSmokeEvidence([string]$Directory, [string]$Phase, [datetime]$After) {
    $id = 0
    $identityValid = $false
    $pidPath = Join-Path $Directory 'pid'
    if ((Test-Path -LiteralPath $pidPath -PathType Leaf) -and
        [int]::TryParse([IO.File]::ReadAllText($pidPath), [ref]$id)) {
        $process = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($process) {
            try { $identityValid = $process.Path -eq $installation.Exe -and $process.SessionId -eq $session -and
                $process.StartTime.ToUniversalTime() -ge $After }
            finally { $process.Dispose() }
        }
    }
    $required = @('startup-end','catalog-start','catalog-ready','scroll-away-1','offscreen-1','scroll-return-1',
        'scroll-away-2','offscreen-2','scroll-return-2','static-ready','static-end','animated-transition-1',
        'animated-verified-1','animated-ready','animated-end','static-transition-1','static-verified-1',
        'animated-transition-2','animated-verified-2','static-transition-2','static-verified-2','steady-ready',
        'smoke-render-static','smoke-render-animated','smoke-render-recovery','catalog-manifest','catalog-viewport',
        'catalog-focus','cycle-1','cycle-2','display','settings','focus-gate','smoke-render-catalog',
        'smoke-view-catalog','smoke-view-static','smoke-view-animated','smoke-view-recovery','smoke-manifest')
    if ($p4) { $required += @('catalog-end','recovery-ready','recovery-end') + @(foreach ($name in @('catalog','static','animated','recovery')) { 'p4-window-' + $name; 'p4-fps-' + $name }) }
    $optional = @()
    if ($UserPresetSmoke) { $optional = @(foreach ($n in 1..2) { foreach ($a in 0..3) { 'ordinary-scroll-'+$n+'-'+$a; 'ordinary-return-'+$n+'-'+$a } }) }
    if ($ImportProbe) { $required = @('startup-end','probe-ready','probe-manifest','smoke-render-probe','display','settings') }
    $signals = [ordered]@{}
    foreach ($name in ($required + $optional + @('error','error-stack'))) {
        $file = Join-Path $Directory $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        $value = [IO.File]::ReadAllText($file)
        if ($value -cmatch '^[A-Za-z0-9 ._:|+<>-]{1,8000}$') { $signals[$name] = $value }
    }
    $markers = @()
    $log = Get-DDSafePath $installation.Root 'BepInEx/LogOutput.log'
    if ($identityValid -and (Test-Path -LiteralPath $log -PathType Leaf)) {
        $markers = @(Read-DDMarkers $log | Where-Object {
            $_.EditorPid -eq $id -and $_.Utc -ge $After -and $_.GameSHA256 -ceq $installation.GameHash -and
            $_.PluginSHA256 -ceq $build.PluginSHA256
        } | Sort-Object Utc)
    }
    $issues = [Collections.Generic.List[string]]::new()
    if (-not $identityValid) { $issues.Add('editor-identity-unverified') }
    $ordinaryArgs=$null
    if ($UserPresetSmoke -and $identityValid) {
        try {
            $command=(Get-CimInstance Win32_Process -Filter ('ProcessId='+$id) -ErrorAction Stop).CommandLine
            $ordinaryArgs = -not [string]::IsNullOrWhiteSpace($command) -and $command -notmatch '(?i)-ddoptimizer-(?:trial|control|no-[a-z-]+)(?=[\s"]|$)' -and $command -match ('(?:^|\s)-ddoptimizer-scenario\s+["]?'+$token+'(?:["\s]|$)')
        } catch { $ordinaryArgs=$false }
        if (-not $ordinaryArgs) { $issues.Add('ordinary-arguments-unverified') }
        if (@($markers | Where-Object CapApplied).Count) { $issues.Add('fps-cap-observed') }
        $display=$signals['display']
        $settings=$signals['settings']
        if ($display -cnotmatch '^[1-9]\d* [1-9]\d* [1-9]\d*$' -or $settings -cnotmatch '^([0-4]) (-?\d+) [01]$') { $issues.Add('settings-unverified') }
        else {
            $tail=$Matches[1]+' '+$Matches[2]
            foreach($name in @('catalog','static','animated','recovery')) {
                $counts=if($name -eq 'animated'){'11 8'}else{'3 0'}
                if ($signals['smoke-view-'+$name] -cnotmatch ('^1 [A-F0-9]{64} '+[regex]::Escape($counts+' '+$display+' '+$tail)+'$')) { $issues.Add('view-unverified-'+$name) }
            }
        }
        $cfg=Read-DDPresetBytes (Get-DDSafePath $installation.Root $script:DDPresetRelative)
        if (-not $presetReceipt -or $cfg.Hash -notin @($presetReceipt.AfterHash,$presetReceipt.NativeHash)) { $issues.Add('preset-config-unverified') }
    }
    if ($signals.Contains('error')) { $issues.Add('native-scenario-error') }
    foreach ($name in $required) { if (-not $signals.Contains($name)) { $issues.Add('missing-' + $name) } }
    if ($ImportProbe) {
        if ($signals['probe-manifest'] -cnotmatch '^[A-F0-9]{64} \d+ \d+ \d+$' -or
            $signals['smoke-render-probe'] -cnotmatch '^[01] [01]$') { $issues.Add('probe-identity-unverified') }
    } else {
        if ($signals['catalog-manifest'] -cnotmatch '^[A-F0-9]{64} \d+ \d+ \d+$' -or
            $signals['catalog-viewport'] -cnotmatch '^[A-F0-9]{64} 3$') { $issues.Add('catalog-identity-unverified') }
        foreach ($name in @('smoke-render-catalog','smoke-render-static','smoke-render-animated','smoke-render-recovery')) {
            if ($signals[$name] -cnotmatch '^[01] [01]$') { $issues.Add('render-unverified-' + $name) }
        }
        $cycle = if ($Phase -eq 'B') { '1 1 1' } else { '1 0 1' }
        foreach ($n in 1..2) { if ($signals['cycle-' + $n] -cne $cycle) { $issues.Add('cycle-' + $n + '-unverified') } }
    }
    $f = if ($markers.Count) { $markers[-1].Features }
    if (@($markers | Where-Object Kind -eq 'start').Count -ne 1 -or -not $f) { $issues.Add('markers-unverified') }
    else {
        $expected = if ($Phase -eq 'B') { 'active' } else { 'disabled' }
        foreach ($name in @('CPUCopy','Decoder','Allocation','Lazy','Layout')) {
            if (@($markers | Where-Object { $_.Features.$name -ne $expected }).Count) { $issues.Add('feature-' + $name) }
        }
        $i = $f.Imports
        if (-not $i -or $i.Started -le 0 -or $i.Pending -ne 0 -or $i.Started -ne ($i.Completed + $i.Failed) -or
            (-not $UserPresetSmoke -and ($i.FailureFingerprint -cnotmatch '^[A-F0-9]{64}$' -or $i.FailureKinds -eq 'unavailable')) -or ($UserPresetSmoke -and $i.Failed -ne 0)) {
            $issues.Add('import-observation-incomplete')
        }
        if (-not $ImportProbe -and $Phase -eq 'B' -and ($f.Pending -ne 0 -or $f.Waiting -ne 0 -or $f.Failed -ne 0 -or
            $f.RefreshCallbackFailures -ne 0 -or $f.Started -ne ($f.Completed + $f.Cancelled + $f.Failed) -or
            $f.Completed -le 0 -or $f.Evicted -le 0 -or $f.Deferred -le 0 -or $markers[-1].Released -le 0 -or
            $markers[-1].DecodersReleased -le 0 -or $f.DirectAllocations -le 0 -or $f.LayoutQueued -le 0)) {
            $issues.Add('optimized-lifecycle-unverified')
        }
    }
    $outcomes = @()
    if ($ReferenceSmoke -or $p4) {
        $path = Join-Path $Directory 'import-outcomes'
        if ((Test-Path -LiteralPath $path -PathType Leaf) -and (Get-Item -LiteralPath $path).Length -le 400000) {
            $lines = @([IO.File]::ReadAllLines($path))
            if ($lines.Count -gt 0 -and $lines.Count -le 4096 -and
                @($lines | Where-Object { $_ -cnotmatch '^[A-F0-9]{64} [a-z-]{1,48}$' }).Count -eq 0) {
                $outcomes = @(foreach ($line in $lines) {
                    $parts = $line.Split(' ')
                    [pscustomobject]@{ Identity = $parts[0]; Outcome = $parts[1] }
                })
            }
        }
        if (-not $f -or $outcomes.Count -ne $f.Imports.Started -or
            @($outcomes | Where-Object Outcome -eq 'completed').Count -ne $f.Imports.Completed -or
            @($outcomes | Where-Object Outcome -ne 'completed').Count -ne $f.Imports.Failed) {
            $issues.Add('native-outcome-ledger-incomplete')
        }
    }
    [pscustomobject]@{ Phase = $Phase; Status = if ($issues.Count) { 'invalid' } else { 'valid' }; Issues = $issues.ToArray()
        Signals = $signals; Markers = $markers; Features = $f; ImportOutcomes = $outcomes; OrdinaryArgumentsVerified = $ordinaryArgs }
}

function Assert-DDP4RecoveryClear {
    Assert-DDEditorClosed $installation.Root
    $metadata = [IO.File]::ReadAllLines((Get-DDSafePath $installation.Root 'Dynamic Dungeons Editor_Data/app.info'))
    if ($metadata.Length -lt 2 -or @($metadata[0..1] | Where-Object { $_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$' }).Count) { throw 'p4-profile-identity-unverified' }
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not [IO.Path]::IsPathRooted($local)) { throw 'p4-profile-root-unverified' }
    $dataRoot = Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-DDDirectoryTree $dataRoot
    $item = $null
    try { $item = Get-Item -LiteralPath $dataRoot -Force -ErrorAction Stop } catch [System.Management.Automation.ItemNotFoundException] { }
    if ($item) {
        if (-not $item.PSIsContainer) { throw 'p4-profile-root-invalid' }
        if (@($item.EnumerateDirectories() | Where-Object { $_.Name.StartsWith('SaveFile_',[StringComparison]::Ordinal) }).Count) {
            throw 'p4-existing-recovery-directory'
        }
    }
    Trace-DD 'recovery-gate' 'clear'
}

try {
    Assert-DDWindows
    if ($UserPresetSmoke -and ($Full -or $PrepareReference -or $ReferenceSmoke -or $ImportProbe -or $ExternalImport -or $OptimizedDiagnostic -or $RecoverPreviousTrial)) { throw 'incompatible-user-preset-mode' }
    if ($ExternalImport -and ($Full -or $PrepareReference -or $OptimizedDiagnostic -or $ReferenceSmoke -or $ImportProbe -or $RecoverPreviousTrial)) { throw 'incompatible-external-import-mode' }
    if ($ReferenceSmoke -and ($Full -or $PrepareReference -or $OptimizedDiagnostic)) { throw 'incompatible-smoke-mode' }
    if ($ImportProbe -and -not $ReferenceSmoke) { throw 'probe-requires-smoke-mode' }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not [Environment]::UserInteractive) { throw 'No interactive Windows session.' }
    if (($Full -or ($ReferenceSmoke -and -not $ImportProbe -and $env:GITHUB_ACTIONS -ne 'true')) -and
        $env:DDOPTIMIZER_ISOLATED_SID -cne $identity.User.Value) {
        $stage = 'isolated-profile'
        throw 'No explicitly provisioned isolated interactive Windows profile.'
    }
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'The test must run non-elevated.' }
    $stage = 'clean-installation'
    $installation = Find-DDInstallation $GameRoot
    $session = (Get-Process -Id $PID).SessionId
    if ($ExternalImport) {
        $stage = 'external-isolation'
        $importGate = Get-DDImportGate $installation
        $importGate.Report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $output 'import-preflight.json') -Encoding UTF8
        if ($importGate.Report.Issues.Count) { throw 'external-isolation-blocked' }
        $data = $importGate.Data; $prefs = $importGate.Prefs
    }
    if ($RecoverPreviousTrial -and -not $p4) {
        $stage = 'previous-rollback'
        Repair-DDPreviousTrial
        $stage = 'clean-installation'
    }
    Assert-DDEditorClosed $installation.Root
    $originalLoader = Get-DDLoaderState $installation.Root
    if (@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -or
        $originalLoader -notin @('Absent', 'Pinned') -or (Test-DDOtherExtensions $installation.Root) -or
        (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDPlugin)) -or
        (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDJournal))) {
        throw 'The trial needs a closed editor and an installation free of other mods.'
    }
    if (($Full -or $ExternalImport) -and ($originalLoader -ne 'Absent' -or (Test-Path -LiteralPath (Get-DDSafePath $installation.Root 'BepInEx')))) {
        throw 'The full trial needs a clean isolated installation.'
    }
    if ($p4 -or $UserPresetSmoke) { $stage = 'recovery-gate'; Assert-DDP4RecoveryClear }
    if ($UserPresetSmoke -and (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDPresetJournal))) { throw 'existing-preset-transaction' }
    $stage = 'steam-session'
    $session = (Get-Process -Id $PID).SessionId
    $clients = @(Get-Process -Name steam -ErrorAction SilentlyContinue)
    if (-not $clients.Count) {
        $steamExe = (Get-ItemProperty -LiteralPath 'HKCU:/Software/Valve/Steam' -Name SteamExe -ErrorAction SilentlyContinue).SteamExe
        if ($steamExe -and [IO.Path]::IsPathRooted($steamExe) -and [IO.Path]::GetFileName($steamExe) -eq 'steam.exe') {
            $steamExe = Get-DDSafePath (Split-Path -Parent $steamExe) (Split-Path -Leaf $steamExe)
            if (Test-Path -LiteralPath $steamExe -PathType Leaf) {
                Start-Process -FilePath $steamExe -ArgumentList '-silent'
            }
        }
    }
    $steamDeadline = [DateTime]::UtcNow.AddSeconds(35)
    do {
        $clients = @(Get-Process -Name steam -ErrorAction SilentlyContinue | Where-Object SessionId -eq $session)
        $activeUser = (Get-ItemProperty -LiteralPath 'HKCU:/Software/Valve/Steam/ActiveProcess' -Name ActiveUser -ErrorAction SilentlyContinue).ActiveUser
        if ($clients.Count -eq 1 -and $clients[0].Path -and $activeUser) { break }
        foreach ($client in $clients) { $client.Dispose() }
        $clients = @()
        Start-Sleep -Seconds 1
    } while ([DateTime]::UtcNow -lt $steamDeadline)
    if ($clients.Count -ne 1) { throw 'Steam session unavailable or signed out.' }
    $steam = $clients[0].Path
    $clients[0].Dispose()
    if ($Full) {
        $stage = 'clean-editor-profile'
        $metadata = [IO.File]::ReadAllLines((Get-DDSafePath $installation.Root 'Dynamic Dungeons Editor_Data/app.info'))
        if ($metadata.Length -lt 2 -or @($metadata[0..1] | Where-Object { $_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$' }).Count) {
            throw 'Unexpected Unity profile identity.'
        }
        $localLow = Join-Path (Split-Path -Parent ([Environment]::GetFolderPath('LocalApplicationData'))) 'LocalLow'
        $data = Join-Path (Join-Path $localLow $metadata[0]) $metadata[1]
        Assert-DDDirectoryTree (Split-Path -Parent $data)
        $prefs = 'HKCU:/Software/' + $metadata[0] + '/' + $metadata[1]
        if ((Test-Path -LiteralPath $data) -or (Test-Path -LiteralPath $prefs)) { throw 'Existing editor data in the isolated account.' }

    }

    $stage = 'package'
    $package = Split-Path -Parent $PSScriptRoot
    $fixtures = Join-Path $package 'tools/benchmark/fixtures'
    $adapter = Join-Path $package 'tools/benchmark/DDScenario.dll'
    $proof = Get-Content -LiteralPath (Join-Path $package 'tools/benchmark/scenario.json') -Raw | ConvertFrom-Json
    if ((Get-DDHash $adapter) -cne $proof.ScenarioSHA256) { throw 'Scenario hash mismatch.' }
    if ($Full -or $ExternalImport) {
        foreach ($name in $(if ($ExternalImport) { @('alpha.png','alpha.webm') } else { @('alpha.png','alpha.webm','video.mp4') })) {
            if ((Get-DDHash (Join-Path $fixtures $name)) -cne $proof.Media.$name) { throw 'Fixture hash mismatch.' }
        }
    }
    if (-not $Full -and -not $PrepareReference -and -not $ExternalImport) {
        $stage = 'reference-preflight'
        . (Join-Path $package 'tools/benchmark/ReferencePlan.ps1')
        $reference = Read-DDReferencePlan $package $installation
        $referenceDirectory = Join-Path $reference.Root 'reference-story'
        $sourceStory = Get-DDReferenceFile $referenceDirectory 'reference.ddstory'
        $referenceReceipt = Get-Content -LiteralPath (Get-DDReferenceFile $referenceDirectory 'reference.json') -Raw | ConvertFrom-Json
        $storyHash = '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702'
        if ($referenceReceipt.StorySHA256 -cne $storyHash -or (Get-DDHash $sourceStory) -cne $storyHash -or
            $referenceReceipt.WorkloadSHA256 -cne $reference.ManifestSHA256 -or $referenceReceipt.GameSHA256 -cne $installation.GameHash) {
            throw 'reference-integrity-mismatch'
        }
        [ordered]@{ StorySHA256 = $storyHash; WorkloadSHA256 = $reference.ManifestSHA256; GameSHA256 = $installation.GameHash } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output 'manifest.json') -Encoding UTF8
    }
    $manifestKey = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
    if ($PrepareReference) {
        if ($Full) { throw 'reference-and-full-incompatible' }
        $stage = 'reference-preflight'
        . (Join-Path $package 'tools/benchmark/ReferencePlan.ps1')
        $reference = Read-DDReferencePlan $package $installation
        $referenceTarget = Join-Path $reference.Root 'reference-story'
        Assert-DDDirectoryTree $referenceTarget
        if (Test-Path -LiteralPath $referenceTarget) {
            $existingProof = Get-DDReferenceFile $referenceTarget 'reference.json'
            $existingStory = Get-DDReferenceFile $referenceTarget 'reference.ddstory'
            $record = Get-Content -LiteralPath $existingProof -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($record.WorkloadSHA256 -cne $reference.ManifestSHA256 -or $record.GameSHA256 -cne $installation.GameHash -or
                $record.StorySHA256 -cne (Get-DDHash $existingStory) -or $record.Evidence -cne 'native-saved-reopened;animated-videos=8;animated-props=10;static-props=2') {
                throw 'reference-existing-mismatch'
            }
            $status = 'reference-verified'
            Trace-DD 'reference-existing' 'verified'
            [IO.File]::Copy($existingProof, (Join-Path $output 'reference.json'), $false)
            return
        }
    }

    $stage = 'installation'
    if ($ExternalImport) { Assert-DDImportFresh $importGate }
    $adapterPath = Get-DDSafePath $installation.Root 'BepInEx/plugins/DDScenario.dll'
    $build = Get-Content -LiteralPath (Join-Path $package 'build/build.json') -Raw | ConvertFrom-Json
    $expectedRuntime=if($MonitorSmoke){$script:DDPresetPlugin}else{'C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206'}
    if (($p4 -or $UserPresetSmoke) -and ($build.PluginSHA256 -cne $expectedRuntime -or $reference.ManifestSHA256 -cne 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63')) { throw 'p4-input-identity-mismatch' }
    try {
        & (Join-Path $PSScriptRoot 'Setup.ps1') -GameRoot $installation.Root -BepInExZip $BepInExZip
        $installed = $true
    } catch {
        if (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDJournal)) {
            $transaction = Read-DDJournal $installation.Root
            $installed = $transaction.PluginSHA256 -ceq $build.PluginSHA256 -and $transaction.OwnsLoader -eq ($originalLoader -eq 'Absent')
        }
        throw
    }
    [IO.File]::Copy($adapter, $adapterPath, $false)
    $adapterInstalled = $true
    if ($UserPresetSmoke) {
        $stage='user-preset-apply'
        Assert-DDP4RecoveryClear
        $lock=Enter-DDDeploymentLock $installation.Root
        try {
            if (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDPresetJournal)) { throw 'existing-preset-transaction' }
            $presetAttempted=$true
            $txn=Invoke-DDPresetApply $installation.Root (Get-DDSafePath $installation.Root 'BepInEx/core') (Join-Path $installation.Root $script:DDManaged) (-not $MonitorSmoke)
            $presetReceipt=$txn.Record
            [ordered]@{PresetSHA256=$presetReceipt.AfterHash;NativeConfigSHA256=$presetReceipt.NativeHash;Diagnostics=(-not $MonitorSmoke);MinEdge=512;FPSCap=0;OverrideVSync=$false;ExistingConfig=$presetReceipt.BeforeExists} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output 'preset-test.json') -Encoding UTF8
            Trace-DD 'preset' 'applied'
        } finally { $lock.Dispose() }
    }
    Trace-DD 'installation' 'test-installation-verified'
    $status = 'invalid'
    if ($PrepareReference) {
        $stage = 'reference-launch'
        $token = [guid]::NewGuid().ToString('N')
        $arm = Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-ab-' + $token)
        if (Test-Path -LiteralPath $arm) { throw 'reference-arm-exists' }
        [void][IO.Directory]::CreateDirectory($arm)
        [IO.File]::WriteAllLines((Join-Path $arm 'reference-plan'), [string[]]$reference.Lines, [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $arm 'permit'), 'reference')
        Assert-DDEditorClosed $installation.Root
        $launch = [DateTime]::UtcNow
        $owned = @{ Directory = $arm; Token = $token; After = $launch }
        [IO.File]::WriteAllText((Join-Path $arm 'launch'), $launch.ToString('O'))
        Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-control','-ddoptimizer-scenario',$token)
        Trace-DD 'reference-launch' 'started'
        $deadline = [DateTime]::UtcNow.AddSeconds(420)
        $ready = Join-Path $arm 'reference-ready'
        $errorSignal = Join-Path $arm 'error'
        while (-not (Test-Path -LiteralPath $ready -PathType Leaf)) {
            if (Test-Path -LiteralPath $errorSignal -PathType Leaf) {
                $detail = [IO.File]::ReadAllText($errorSignal)
                if ($detail -cmatch '^[a-zA-Z0-9-]{1,120}$') { Trace-DD 'reference-editor' $detail }
                $stackFile = Join-Path $arm 'error-stack'
                if (Test-Path -LiteralPath $stackFile -PathType Leaf) {
                    $stack = [IO.File]::ReadAllText($stackFile)
                    if ($stack -cmatch '^[a-zA-Z0-9_.|+<>]{1,1000}$') { Trace-DD 'reference-stack' $stack }
                }
                throw 'reference-editor-failed'
            }
            if ([DateTime]::UtcNow -ge $deadline) { throw 'reference-timeout' }
            Start-Sleep -Milliseconds 250
        }
        $evidence = [IO.File]::ReadAllText($ready)
        if ($evidence -cne 'native-saved-reopened;animated-videos=8;animated-props=10;static-props=2') { throw 'reference-evidence-invalid' }
        $stage = 'reference-shutdown'
        Stop-DDTrial @owned
        $owned = $null
        $stage = 'reference-stage'
        $story = Get-DDReferenceFile $arm 'scenario.ddstory'
        $archive = [IO.Compression.ZipFile]::OpenRead($story)
        try { if ($archive.Entries.Count -lt 3) { throw 'reference-archive-empty' } }
        finally { $archive.Dispose() }
        if ((Get-DDHash $reference.ManifestPath) -cne $reference.ManifestSHA256) { throw 'reference-workload-changed' }
        $referenceStage = Join-Path $reference.Root ('reference-story.build-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($referenceStage)
        $destination = Join-Path $referenceStage 'reference.ddstory'
        [IO.File]::Copy($story, $destination, $false)
        $storyHash = Get-DDHash $destination
        if ($storyHash -cne (Get-DDHash $story)) { throw 'reference-copy-failed' }
        $record = [ordered]@{ Schema = 1; WorkloadSHA256 = $reference.ManifestSHA256; GameSHA256 = $installation.GameHash;
            StorySHA256 = $storyHash; StoryBytes = (Get-Item -LiteralPath $destination).Length; Evidence = $evidence }
        $json = ConvertTo-Json -InputObject $record -Depth 4
        [IO.File]::WriteAllText((Join-Path $referenceStage 'reference.json'), $json, [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $output 'reference.json'), $json, [Text.UTF8Encoding]::new($false))
        $status = 'reference-prepared'
        Trace-DD 'reference-stage' 'verified'
    } else {
    $phases = if ($OptimizedDiagnostic -or $UserPresetSmoke) { @('B') } else { @('A1', 'B') }
    foreach ($phase in $phases) {
        $stage = 'prepare-' + $phase
        $token = [guid]::NewGuid().ToString('N')
        $arm = Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-ab-' + $token)
        if (Test-Path -LiteralPath $arm) { throw 'Temporary directory exists.' }
        [void][IO.Directory]::CreateDirectory($arm)
        $params = @{ GameRoot = $installation.Root; Run = 1; Scenario = $scenarioName; Profile = 'Thumbnail'; VSync = 1; TargetFPS = -1
            OutputDirectory = $output; AutomationDirectory = $arm; ScenarioHash = $proof.ScenarioSHA256; SameWorkloadConfirmed = $true }
        if ($ExternalImport) {
            Assert-DDImportFresh $importGate
            $folder1 = -join [char[]]@(1042,1083,1086,1078,1077,1085,1085,1072,1103,32,1087,1072,1087,1082,1072)
            $folder2 = -join [char[]]@(1058,1077,1089,1090,32,1080,1084,1087,1086,1088,1090,1072)
            $nested = Join-Path (Join-Path (Join-Path $arm 'media') $folder1) $folder2
            [void][IO.Directory]::CreateDirectory($nested)
            foreach ($pair in @(@('alpha.png','png.png'),@('alpha.webm','webm.webm'))) {
                [IO.File]::Copy((Join-Path $fixtures $pair[0]),(Join-Path $nested $pair[1]),$false)
                if ((Get-DDHash (Join-Path $nested $pair[1])) -cne $proof.Media.($pair[0])) { throw 'external-fixture-copy' }
            }
            [IO.File]::WriteAllLines((Join-Path $arm 'import-roots'), [string[]]@($importGate.Data,$importGate.Cache), [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $arm 'manifest-key'), $manifestKey)
            [IO.File]::WriteAllText((Join-Path $arm 'permit'), 'external-import')
        } elseif ($Full) {
            $media = New-DDTrialMedia (Join-Path $arm 'media')
            $manifest = $media | ConvertTo-Json -Depth 3 -Compress
            $manifestFile = Join-Path $output 'manifest.json'
            if ($phase -eq 'A1') { [IO.File]::WriteAllText($manifestFile, $manifest) }
            elseif ([IO.File]::ReadAllText($manifestFile) -cne $manifest) { throw 'Workload changed between arms.' }
            $params.MediaHash = Get-DDHash $manifestFile
            $params.VideoCount = 49
            $params.ImageCount = 1
            $params.AssetMiB = ($media | ForEach-Object { $_.Bytes } | Measure-Object -Sum).Sum / 1MB
            [IO.File]::WriteAllText((Join-Path $arm 'permit'), 'synthetic')
        } else {
            if ($phase -eq 'B') {
                $next = Read-DDReferencePlan $package $installation
                if ($next.ManifestSHA256 -cne $reference.ManifestSHA256 -or (Get-DDHash $sourceStory) -cne $storyHash) {
                    throw 'reference-changed-between-arms'
                }
            }
            $copy = Join-Path $arm 'scenario.ddstory'
            [IO.File]::Copy($sourceStory, $copy, $false)
            if ((Get-DDHash $copy) -cne $storyHash) { throw 'reference-copy-failed' }
            $params.ReferenceSHA256 = $storyHash
            $params.ReferenceWorkloadSHA256 = $reference.ManifestSHA256
            [IO.File]::WriteAllLines((Join-Path $arm 'reference-plan'), [string[]]$reference.Lines, [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $arm 'manifest-key'), $manifestKey)
            [IO.File]::WriteAllText((Join-Path $arm 'permit'), 'reference-benchmark')
            if ($p4) { [IO.File]::WriteAllText((Join-Path $arm 'performance'), '') }
            if ($phase -eq 'B' -and -not $ImportProbe -and -not $OptimizedDiagnostic -and -not $p4 -and -not $UserPresetSmoke) {
                if (-not $ReferenceSmoke) {
                    $control = Get-Content -LiteralPath (Join-Path $output "$scenarioName-Thumbnail-1-A1.json") -Raw | ConvertFrom-Json
                    if ($control.Workload.CatalogFocused -is [bool]) {
                        [IO.File]::WriteAllText((Join-Path $arm 'requested-focus'), $(if ($control.Workload.CatalogFocused) { '1' } else { '0' }))
                    }
                }
            }
        }
        if ($ReferenceSmoke -or $ExternalImport -or $UserPresetSmoke) {
            . (Join-Path $package 'tools/benchmark/Protocol.ps1')
            if (-not $ExternalImport) {
                [IO.File]::WriteAllText((Join-Path $arm 'smoke'), '')
                [IO.File]::WriteAllText((Join-Path $arm 'catalog'), '')
                if ($ImportProbe) { [IO.File]::WriteAllText((Join-Path $arm 'import-probe'), '') }
                if ($UserPresetSmoke) { [IO.File]::WriteAllText((Join-Path $arm 'user-preset'), '') }
                if ($Residual) { [IO.File]::WriteAllText((Join-Path $arm 'residual'), '') }
                if ($MonitorSmoke) { [IO.File]::WriteAllText((Join-Path $arm 'monitor-smoke'), '') }
            }
            $readySignal = if ($MonitorSmoke) {'monitor-ready'} elseif ($UserPresetSmoke) { 'steady-ready' } elseif ($ExternalImport) { 'import-ready' } elseif ($ImportProbe) { 'probe-ready' } else { 'steady-ready' }
            $stage = 'smoke-launch-' + $phase
            $idle = Wait-DDSteamIdle $installation.Root
            if ($UserPresetSmoke) { Assert-DDP4RecoveryClear }
            $observation = New-DDLaunchObservation $arm $installation.Root $steam
            $request = [ordered]@{ Status = 'not-requested'; Returned = $false }
            $monitorOwnedPid=0; $monitorReady=$false; $monitorOrdinary=$false
            $launch = [DateTime]::UtcNow
            $launchEvidence = Join-Path $output ('launch-' + $phase + '.json')
            try {
                if ($idle.Status -ne 'ready') { throw 'steam-previous-session-active' }
                Assert-DDEditorClosed $installation.Root
                $stage = $(if ($ExternalImport) { 'external-import-' } else { 'smoke-' }) + $phase
                $owned = @{ Directory = $arm; Token = $token; After = $launch }
                [IO.File]::WriteAllText((Join-Path $arm 'launch'), $launch.ToString('O'))
                $mode = if ($phase -eq 'A1') { '-ddoptimizer-control' } else { '-ddoptimizer-trial' }
                $request.Status = 'requested'
                $args = @('-applaunch','1694430')
                if (-not $UserPresetSmoke) { $args += $mode }
                $args += @('-ddoptimizer-scenario',$token,'-logFile', ('"' + (Join-Path $arm 'unity.log') + '"'))
                $launcher = Start-Process -FilePath $steam -ArgumentList $args -PassThru
                try { $request.Returned = $true } finally { $launcher.Dispose() }
                Trace-DD $stage 'started'
                $deadline = $launch.AddSeconds($(if ($MonitorSmoke) { 240 } elseif ($Residual) { 480 } elseif ($ExternalImport) { 360 } else { 240 }))
                $processDeadline = $launch.AddSeconds(60)
                $settleDeadline = $null
                while ([DateTime]::UtcNow -lt $deadline) {
                    Update-DDLaunchObservation $observation $arm $token $launch $installation $session
                    if ($observation.ForeignObserved -or $observation.Exited) { break }
                    if($MonitorSmoke -and $observation.Handle -and -not $observation.IdentityUnknown){$monitorOwnedPid=$observation.Handle.Id}
                    if($Residual){Receive-DDResidual $arm $output $observation $launch $installation $session}
                    if (-not $observation.CandidateObserved -and [DateTime]::UtcNow -ge $processDeadline) { break }
                    if (Test-Path -LiteralPath (Join-Path $arm 'error') -PathType Leaf) { break }
                    if (Test-Path -LiteralPath (Join-Path $arm $readySignal) -PathType Leaf) {
                        if($MonitorSmoke){
                            if($monitorOwnedPid){$ev=Get-DDOwnedMonitor $monitorOwnedPid $launch $build.PluginSHA256; $monitorReport=Test-DDMonitorObservation $ev $false; if($monitorReport.Status -eq 'valid'){break}}
                            Start-Sleep -Milliseconds 500;continue
                        }
                        $report = if ($ExternalImport) { Get-DDExternalImportEvidence $arm $phase $launch } else { Get-DDReferenceSmokeEvidence $arm $phase $launch }
                        if ($report.Status -eq 'valid') { break }
                        if ($null -eq $settleDeadline) {
                            # Ordinary recovery can enqueue visible previews after steady-ready.
                            # Allow the existing 30-second decoder deadline plus observation
                            # margin; never accept outstanding leases, failures or missing views.
                            $settleDeadline = [DateTime]::UtcNow.AddSeconds($(if($UserPresetSmoke){40}else{15}))
                            if ($UserPresetSmoke -and $deadline -lt $settleDeadline) { $deadline = $settleDeadline }
                        }
                        if ([DateTime]::UtcNow -ge $settleDeadline) { break }
                    }
                    Start-Sleep -Milliseconds 500
                }
                if($MonitorSmoke){
                    $monitorReady=Test-Path -LiteralPath (Join-Path $arm 'monitor-ready') -PathType Leaf
                    $monitorOrdinary=$false
                    if($monitorOwnedPid -and $observation.Handle){
                        try{$command=(Get-CimInstance Win32_Process -Filter ('ProcessId='+$monitorOwnedPid) -ErrorAction Stop).CommandLine;$monitorOrdinary=$command -match ('(?:^|\s)-ddoptimizer-scenario\s+["]?'+$token+'(?:["\s]|$)') -and $command -notmatch '(?i)-ddoptimizer-(?:trial|control)(?:\s|$)'}catch{}
                    }
                }else{
                $report = if ($ExternalImport) { Get-DDExternalImportEvidence $arm $phase $launch } else { Get-DDReferenceSmokeEvidence $arm $phase $launch }
                $smokeReports += $report
                $report | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath (Join-Path $output ($(if ($ExternalImport) { 'import-' } else { 'smoke-' }) + $phase + '.json')) -Encoding UTF8
                Trace-DD $stage $report.Status
                if ($report.Status -ne 'valid' -and -not $UserPresetSmoke) { throw 'functional-smoke-invalid' }
                }
            } finally {
                # Save launch evidence before closing/deleting anything. Keep
                # rollback independent of diagnostic errors and preserve status.
                try {
                    Save-DDLaunchObservation $observation $launch $launchEvidence $idle $request
                    $launchResult = Get-Content -LiteralPath $launchEvidence -Raw | ConvertFrom-Json
                    Trace-DD ('launch-' + $phase) $launchResult.Status
                } catch { Trace-DD ('launch-' + $phase) 'evidence-write-failed' }
                finally { if ($observation.Handle) { $observation.Handle.Dispose() } }
                if ($owned) {
                    $rollbackStage = 'phase-shutdown'
                    Stop-DDTrial @owned
                    $owned = $null
                    $rollbackStage = $null
                }
                if($MonitorSmoke){
                    $ev=if($monitorOwnedPid){Get-DDOwnedMonitor $monitorOwnedPid $launch $build.PluginSHA256}else{$null}
                    $monitorReport=Test-DDMonitorObservation $ev $true
                    if($ev){[IO.File]::Copy($ev.Path,(Join-Path $output ([IO.Path]::GetFileName($ev.Path))),$false)}
                    if(Test-Path -LiteralPath (Join-Path $arm 'error') -PathType Leaf){$monitorReport.Status='invalid';$monitorReport.Issues+=@('adapter-error')}
                    $monitorReport|Add-Member -NotePropertyName OrdinaryArgumentsVerified -NotePropertyValue $monitorOrdinary
                    $monitorReport|Add-Member -NotePropertyName ReferenceReady -NotePropertyValue $monitorReady
                    if(-not $monitorOrdinary -or -not $monitorReady){$monitorReport.Status='invalid';$monitorReport.Issues+=@('ordinary-reference-unverified')}
                    $smokeReports+=@($monitorReport)
                }
                if ($ExternalImport) {
                    $rollbackStage = 'external-profile'
                    Reset-DDTrialState
                    Remove-DDOwnedTree (Get-DDSafePath $installation.Root 'BepInEx/cache')
                    Trace-DD ('profile-' + $phase) 'verified'
                    $rollbackStage = $null
                }
                if ($UserPresetSmoke) { Assert-DDP4RecoveryClear }
                Remove-DDOwnedTree $arm
                $arm = $null
            }
            continue
        }
        if ($p4) {
            $stage = 'p4-steam-idle-' + $phase
            $idle = Wait-DDSteamIdle $installation.Root
            if ($idle.Status -ne 'ready') { throw 'steam-previous-session-active' }
            Assert-DDP4RecoveryClear
        }
        $launch = [DateTime]::UtcNow
        $p4Observation = $null
        $p4Request = [ordered]@{Status='not-requested';Returned=$false}
        $job = Start-Job -ArgumentList (Join-Path $package 'tools/benchmark/Benchmark.ps1'),$params,$phase -ScriptBlock {
            param($benchmark,$options,$name)
            try {
                & $benchmark @options -Phase $name
            } catch {
                $reason = $_.Exception.Message
                if ($reason -cnotmatch '^sampler-editor-(multiple|identity|not-identified)$') {
                    $scriptName = [IO.Path]::GetFileName($_.InvocationInfo.ScriptName)
                    if ($scriptName -notin @('Benchmark.ps1','Deployment.ps1','Protocol.ps1','GPU.ps1','Common.ps1')) { $scriptName = 'job' }
                    $reason = "sampler-$scriptName-$($_.InvocationInfo.ScriptLineNumber)-$($_.Exception.GetType().Name)"
                }
                [IO.File]::WriteAllText((Join-Path $options.AutomationDirectory 'sampler-error'), $reason)
                throw
            }
        }
        try {
            $stage = 'sampler-' + $phase
            $armed = Join-Path $arm 'sampler'
            $deadline = [DateTime]::UtcNow.AddSeconds(35)
            while ($job.State -in @('Running','NotStarted') -and -not (Test-Path -LiteralPath $armed) -and [DateTime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 100
            }
            if (-not (Test-Path -LiteralPath $armed)) { throw 'Sampler did not arm.' }
            Assert-DDEditorClosed $installation.Root
            if ($p4) { Assert-DDP4RecoveryClear }
            $launch = [DateTime]::UtcNow
            $stage = 'trial-' + $phase
            $owned = @{ Directory = $arm; Token = $token; After = $launch }
            [IO.File]::WriteAllText((Join-Path $arm 'launch'), $launch.ToString('O'))
            $mode = if ($phase -eq 'A1') { '-ddoptimizer-control' } else { '-ddoptimizer-trial' }
            $editorArgs = @('-applaunch','1694430',$mode,'-ddoptimizer-scenario',$token,
                '-logFile', ('"' + (Join-Path $arm 'unity.log') + '"'))
            if ($Full) { $editorArgs += @('-screen-width','1280','-screen-height','720','-screen-fullscreen','0') }
            if ($p4) { $p4Observation = New-DDLaunchObservation $arm $installation.Root $steam; $p4Request.Status='requested' }
            Start-Process -FilePath $steam -ArgumentList $editorArgs
            $p4Request.Returned=$true
            Trace-DD $stage 'started'
            if ($p4) {
                $jobDeadline=$launch.AddSeconds(900)
                while ($job.State -in @('Running','NotStarted') -and [DateTime]::UtcNow -lt $jobDeadline) {
                    Update-DDLaunchObservation $p4Observation $arm $token $launch $installation $session
                    if ($p4Observation.ForeignObserved -or $p4Observation.Exited) { break }
                    [void](Wait-Job $job -Timeout 5)
                }
                $finished = $job.State -eq 'Completed' -or $job.State -eq 'Failed'
            } else { $finished = Wait-Job $job -Timeout 540 }
            if (-not $finished) { throw 'Scenario timed out.' }
            Receive-Job $job -ErrorAction Stop
            if ($job.State -ne 'Completed') { throw 'Sampler failed.' }
            Trace-DD $stage 'report-saved'
            if (-not $p4 -and -not $Full -and $phase -eq 'A1') {
                $controlReport = Get-Content -LiteralPath (Join-Path $output "$scenarioName-Thumbnail-1-A1.json") -Raw | ConvertFrom-Json
                if ($controlReport.Workload.Scope -ne 'catalog-scroll' -or $controlReport.ValidationStatus -ne 'valid') {
                    throw 'control-catalog-unverified'
                }
            }
        } finally {
            if ($p4) {
                if ($p4Observation) {
                    try { Save-DDLaunchObservation $p4Observation $launch (Join-Path $output ('launch-' + $phase + '.json')) $idle $p4Request }
                    catch { Trace-DD ('launch-' + $phase) 'evidence-write-failed' }
                    finally { if ($p4Observation.Handle) { $p4Observation.Handle.Dispose() } }
                }
                try {
                    $e = Get-DDReferenceSmokeEvidence $arm $phase $launch
                    $e | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath (Join-Path $output ('functional-' + $phase + '.json')) -Encoding UTF8
                } catch { Trace-DD ('evidence-' + $phase) 'unavailable' }
            }
            $samplerError = Join-Path $arm 'sampler-error'
            if (Test-Path -LiteralPath $samplerError -PathType Leaf) {
                $detail = [IO.File]::ReadAllText($samplerError)
                if ($detail -cmatch '^sampler-[A-Za-z0-9.-]{1,110}$') {
                    Trace-DD ('sampler-' + $phase) $detail
                }
            }
            if ($job.State -in @('Running', 'NotStarted')) { Stop-Job $job }
            Remove-Job $job -Force
            if ($owned) {
                $rollbackStage = 'phase-shutdown'
                Stop-DDTrial @owned
                $owned = $null
                $rollbackStage = $null
            }
            if ($Full) {
                Reset-DDTrialState
                Remove-DDOwnedTree (Get-DDSafePath $installation.Root 'BepInEx/cache')
            }
            if ($p4) { Assert-DDP4RecoveryClear }
            Remove-DDOwnedTree $arm
            $arm = $null
        }
    }

    if ($ExternalImport) {
        $stage = 'external-comparison'
        $pair = Compare-DDExternalImport $smokeReports[0] $smokeReports[1]
        $status = if ($pair.Passed) { 'external-import-passed' } else { 'invalid' }
        [ordered]@{ Status = $status; Issues = $pair.Issues; Focus = $pair.Focus; PerformanceMeasured = $false; FunctionalAcceptance = $false
            PluginSHA256 = $build.PluginSHA256; ScenarioSHA256 = $proof.ScenarioSHA256; Media = $proof.Media } |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
        Trace-DD $stage $status
    } elseif ($ImportProbe) {
        # This is diagnostic evidence, not acceptance of either the optimizer
        # or performance. Do not waive differing genuine failures.
        $stage = 'import-probe-comparison'
        $a = $smokeReports[0]; $b = $smokeReports[1]
        $successA = @($a.ImportOutcomes | Where-Object Outcome -eq 'completed' | ForEach-Object Identity | Sort-Object -Unique)
        $successB = @($b.ImportOutcomes | Where-Object Outcome -eq 'completed' | ForEach-Object Identity | Sort-Object -Unique)
        $failA = @($a.ImportOutcomes | Where-Object Outcome -notin @('completed','sprite-duplicate-current') |
            ForEach-Object { $_.Identity + ' ' + $_.Outcome } | Sort-Object)
        $failB = @($b.ImportOutcomes | Where-Object Outcome -notin @('completed','sprite-duplicate-current') |
            ForEach-Object { $_.Identity + ' ' + $_.Outcome } | Sort-Object)
        $duplicatesA = @($a.ImportOutcomes | Where-Object Outcome -eq 'sprite-duplicate-current')
        $duplicatesB = @($b.ImportOutcomes | Where-Object Outcome -eq 'sprite-duplicate-current')
        $issues = @(
            if ($a.Signals['probe-manifest'] -cne $b.Signals['probe-manifest']) { 'cache-manifest-mismatch' }
            if (($successA -join "\n") -cne ($successB -join "\n")) { 'unique-success-mismatch' }
            if (($failA -join "\n") -cne ($failB -join "\n")) { 'genuine-failure-mismatch' }
            if (@($duplicatesA | Where-Object { $_.Identity -notin $successA }).Count -or
                @($duplicatesB | Where-Object { $_.Identity -notin $successB }).Count) { 'duplicate-without-completed-identity' }
        )
        $status = 'import-probe-complete'
        [ordered]@{ Status = $status; WorkloadMode = 'fixed-reference-startup-probe'; Issues = $issues
            PluginSHA256 = $build.PluginSHA256; ScenarioSHA256 = $proof.ScenarioSHA256
            ImportsA1 = $a.Features.Imports; ImportsB = $b.Features.Imports
            UniqueSuccessA1 = $successA.Count; UniqueSuccessB = $successB.Count
            VerifiedDuplicatesA1 = $duplicatesA; VerifiedDuplicatesB = $duplicatesB
            GenuineFailuresA1 = $failA; GenuineFailuresB = $failB
            PerformanceMeasured = $false; FunctionalAcceptance = $false } |
            ConvertTo-Json -Depth 7 | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
        Trace-DD $stage $status
    } elseif ($UserPresetSmoke) {
        $stage='user-preset-evidence'
        $report=$smokeReports[0]
        $afterReference=Read-DDReferencePlan $package $installation
        if ($afterReference.ManifestSHA256 -cne $reference.ManifestSHA256 -or (Get-DDHash $sourceStory) -cne $storyHash) { throw 'user-reference-changed' }
        Trace-DD 'reference-source' 'verified'
        if($MonitorSmoke){
            $status=if($report.Status -eq 'valid'){'monitor-passed'}else{'invalid'}
            [ordered]@{Status=$status;Monitor=$report;PluginSHA256=$build.PluginSHA256;ReferenceSHA256=$storyHash;WorkloadSHA256=$reference.ManifestSHA256;Diagnostics=$false;ExternalImport='not-tested';PerformanceMeasured=$false;ProfileRollback='not-verified'}|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
        }else{
        $residualCompletion=if($Residual){Get-DDResidualCompletion $output}else{$null}
        $status=if($report.Status -eq 'valid' -and (-not $Residual -or $residualCompletion.Status -eq 'observed')){'user-preset-passed'}else{'invalid'}
        [ordered]@{Status=$status;Issues=$report.Issues;OrdinaryArgumentsVerified=$report.OrdinaryArgumentsVerified;PluginSHA256=$build.PluginSHA256;ScenarioSHA256=$proof.ScenarioSHA256;ReferenceSHA256=$storyHash;WorkloadSHA256=$reference.ManifestSHA256;DiagnosticPresetSHA256=$presetReceipt.AfterHash;NativeConfigSHA256=$presetReceipt.NativeHash;Diagnostics=$true;Ledger='unavailable-without-trial';CompletionBoundary='ordinary-steady-ready-without-trial-only-ledger';PerformanceMeasured=$false;FunctionalAcceptance=$false;ExternalImport='not-tested';ProfileRollback='not-verified';Residual=$residualCompletion} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
        }
    } elseif ($ReferenceSmoke) {
        $stage = 'smoke-comparison'
        $a = $smokeReports[0]
        $b = $smokeReports[1]
        $ai = $a.Features.Imports
        $bi = $b.Features.Imports
        $pair = Compare-DDReferenceSmoke $a $b
        $status = if ($pair.SmokePassed) { 'smoke-passed' } else { 'invalid' }
        [ordered]@{ Status = $status; WorkloadMode = 'fixed-reference-smoke'; Issues = $pair.Issues
            PluginSHA256 = $build.PluginSHA256; ScenarioSHA256 = $proof.ScenarioSHA256
            ReferenceSHA256 = $storyHash; WorkloadSHA256 = $reference.ManifestSHA256
            ImportsA1 = $ai; ImportsB = $bi; PerformanceMeasured = $false
            FunctionalSmokeStatus = if ($pair.SmokePassed) { 'passed' } else { 'invalid' }
            FunctionalAcceptance = $false; NewImportStatus = 'not-tested-isolation-unverified'
            FocusWindows = $pair.FocusWindows; ShortConditionsStatus = if ($pair.ConditionIssues.Count) { 'not-matched' } else { 'matched' }
            ConditionIssues = $pair.ConditionIssues; FocusIssues = $pair.FocusIssues
            FocusStatus = if ($pair.FocusIssues.Count) { 'unmatched-or-unverified' } else { 'matched' }
            ImportComparison = $pair.ImportComparison } |
            ConvertTo-Json -Depth 9 | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
        Trace-DD $stage $status
    } elseif ($OptimizedDiagnostic) {
        $stage = 'optimized-diagnostic'
        $phaseReport = Get-Content -LiteralPath (Join-Path $output "$scenarioName-Thumbnail-1-B.json") -Raw | ConvertFrom-Json
        $status = if ($phaseReport.ValidationStatus -eq 'valid') { 'partial' } else { 'invalid' }
        [ordered]@{ Status = $status; WorkloadMode = 'fixed-reference'; Reason = 'optimized-arm-only'
            ValidationIssues = $phaseReport.ValidationIssues } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
        Trace-DD $stage $phaseReport.ValidationStatus
    } elseif ($p4) {
        $stage = 'p4-source-verification'
        $afterReference = Read-DDReferencePlan $package $installation
        if ($afterReference.ManifestSHA256 -cne $reference.ManifestSHA256 -or (Get-DDHash $sourceStory) -cne $storyHash) { throw 'p4-reference-changed' }
        Trace-DD 'reference-source' 'verified'
        $status = 'invalid'
    } else {
        $stage = 'comparison'
        $reports = @(Join-Path $output ("$scenarioName-Thumbnail-1-A1.json"); Join-Path $output ("$scenarioName-Thumbnail-1-B.json"))
        $comparison = Join-Path $output 'comparison.json'
        & (Join-Path $package 'tools/benchmark/Compare.ps1') -Pair -Report $reports -Output $comparison
        $status = (Get-Content -LiteralPath $comparison -Raw | ConvertFrom-Json).Status
    }
    if (-not $Full -and -not $ExternalImport -and ((Get-DDHash $sourceStory) -cne $storyHash -or (Get-DDHash $reference.ManifestPath) -cne $reference.ManifestSHA256)) {
        throw 'reference-changed-during-trial'
    }
    }
} catch {
    $failure = $stage
    $reason = $_.Exception.Message
    if ($reason -cnotmatch '^[a-z][a-z-]{2,63}$') { $reason = $_.Exception.GetType().Name }
    Trace-DD $stage ('failed-' + $reason)
} finally {
    try {
        if ($owned) {
            $rollbackStage = 'shutdown'
            Stop-DDTrial @owned
            $owned = $null
        }
        if ($installed) {
            $rollbackStage = 'verify-closed'
            Assert-DDEditorClosed $installation.Root
            $rollbackStage = 'adapter'
            if ($adapterInstalled -and (Test-Path -LiteralPath $adapterPath -PathType Leaf)) {
                if ((Get-DDHash $adapterPath) -cne $proof.ScenarioSHA256) { throw 'Unexpected adapter change.' }
                Remove-Item -LiteralPath $adapterPath -Force
            }
            if ($UserPresetSmoke -and $presetAttempted) {
                $rollbackStage='preset-restore'
                try {
                    $lock=Enter-DDDeploymentLock $installation.Root
                    try { $presetRestored=Restore-DDPreset $installation.Root } finally { $lock.Dispose() }
                    if (-not $presetRestored) { throw 'preset-restore-missing' }
                    Trace-DD 'preset-rollback' 'verified'
                } catch { $failure='preset-rollback'; Trace-DD 'preset-rollback' 'failed' }
            }
            $rollbackStage = 'uninstall'
            & (Join-Path $PSScriptRoot 'Uninstall.ps1') -GameRoot $installation.Root
            if ($Full -or $ExternalImport) {
                Reset-DDTrialState
                if (Test-DDOtherExtensions $installation.Root) { throw 'Unexpected test installation contents.' }
                Remove-DDOwnedTree (Get-DDSafePath $installation.Root 'BepInEx')
                if ((Test-Path -LiteralPath $data) -or (Test-Path -LiteralPath $prefs)) { throw 'Isolated profile rollback failed.' }
            }
            $rollbackStage = 'verify-installation'
            if ((Get-DDLoaderState $installation.Root) -ne $originalLoader -or
                (Test-Path -LiteralPath $adapterPath) -or
                (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDPlugin)) -or
                (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDJournal)) -or
                (Get-DDHash $installation.Assembly) -cne $installation.GameHash) { throw 'Rollback verification failed.' }
            Trace-DD 'rollback' 'verified'
        }
        $rollbackStage = 'temporary-fixture'
        if ($PrepareReference -and $arm) {
            $evidencePath = Join-Path $arm 'reference-evidence'
            if (Test-Path -LiteralPath $evidencePath -PathType Leaf) {
                $lines = @(Get-Content -LiteralPath $evidencePath -Encoding UTF8)
                if ($lines.Count -le 100 -and @($lines | Where-Object { $_ -cnotmatch '^[a-z0-9-]{1,100}=[a-z0-9-]{1,100}$' }).Count -eq 0) {
                    [IO.File]::WriteAllLines((Join-Path $output 'reference-evidence.txt'), [string[]]$lines, [Text.UTF8Encoding]::new($false))
                }
            }
        }
        if ($arm) { Remove-DDOwnedTree $arm }
        $rollbackStage = $null
        if ($PrepareReference -and $status -eq 'reference-prepared' -and -not $failure) {
            $rollbackStage = 'reference-publish'
            [IO.Directory]::Move($referenceStage, $referenceTarget)
            $referenceStage = $null
            $rollbackStage = $null
            Trace-DD 'reference-publish' 'verified'
        }
    } catch {
        $failure = 'rollback'
        $rollbackReason = $_.Exception.Message
        if ($rollbackReason -cnotmatch '^[a-z][a-z-]{2,63}$') { $rollbackReason = $_.Exception.GetType().Name }
        Trace-DD $rollbackStage ('failed-' + $rollbackReason)
    }
    if ($referenceStage -and (Test-Path -LiteralPath $referenceStage)) { Remove-DDOwnedTree $referenceStage }
    if ($failure -and $status -ne 'blocked') { $status = 'invalid' }
    if ($p4) {
        try {
            $verified = -not $failure -and @($journal | Where-Object { $_.Step -eq 'rollback' -and $_.Result -eq 'verified' }).Count -eq 1 -and @($journal | Where-Object { $_.Step -eq 'reference-source' -and $_.Result -eq 'verified' }).Count -eq 1
            $reports = @(Get-ChildItem -LiteralPath $output -Filter 'reference-ab-Thumbnail-1-*.json' -File | ForEach-Object FullName)
            if ($reports.Count -gt 0) {
                & (Join-Path $package 'tools/benchmark/Compare.ps1') -Pair -Report $reports -Output (Join-Path $output 'comparison.json') -P4 -VerifiedRollbackAndSource:$verified
                $status = (Get-Content -LiteralPath (Join-Path $output 'comparison.json') -Raw | ConvertFrom-Json).Status
            }
        } catch { $status = 'invalid'; Trace-DD 'p4-comparison' 'failed' }
    }
    if ($UserPresetSmoke -and (Test-Path -LiteralPath (Join-Path $output 'comparison.json'))) {
        $result=Get-Content -LiteralPath (Join-Path $output 'comparison.json') -Raw|ConvertFrom-Json
        $result.Status=$status
        $result|Add-Member -NotePropertyName PresetRollbackVerified -NotePropertyValue $presetRestored -Force
        $result|Add-Member -NotePropertyName InstallationRollbackVerified -NotePropertyValue (@($journal|Where-Object {$_.Step -eq 'rollback' -and $_.Result -eq 'verified'}).Count -eq 1) -Force
        $result|Add-Member -NotePropertyName SourceVerified -NotePropertyValue (@($journal|Where-Object {$_.Step -eq 'reference-source' -and $_.Result -eq 'verified'}).Count -eq 1) -Force
        $result|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
    }
    if ($ExternalImport -and (Test-Path -LiteralPath (Join-Path $output 'comparison.json'))) {
        $result = Get-Content -LiteralPath (Join-Path $output 'comparison.json') -Raw | ConvertFrom-Json
        $result.Status = $status
        $result | Add-Member -NotePropertyName RollbackVerified -NotePropertyValue ($failure -ne 'rollback' -and @($journal | Where-Object { $_.Step -eq 'rollback' -and $_.Result -eq 'verified' }).Count -eq 1) -Force
        $result | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
    }
    if (-not (Test-Path -LiteralPath (Join-Path $output 'comparison.json'))) {
        [ordered]@{ Status = $status; FailureStage = $failure } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
    }
    [ordered]@{ Status = $status; Scenario = $scenarioName; FailureStage = $failure; RollbackStage = $rollbackStage
        RollbackReason = $rollbackReason; Steps = $journal.ToArray() } |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $output 'execution.json') -Encoding UTF8
    $zip = $output + '.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($output, $zip)
    Remove-DDOwnedTree $output
    Write-Host ('Result: ' + $status + ' - ' + $zip)
}
if ($status -eq 'blocked') { throw ('Automatic scenario blocked at ' + $failure + '. See execution.json in the result ZIP.') }
if ($status -notin @('provisional','reference-prepared','reference-verified','smoke-passed','import-probe-complete','external-import-passed','user-preset-passed','monitor-passed') -and ($Full -or $status -ne 'partial' -or $failure)) { throw ('Automatic scenario ' + $status + '. See the result ZIP.') }
