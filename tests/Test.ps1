[CmdletBinding()]
param([string]$BepInExZip, [switch]$BenchmarkOnly)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/Protocol.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/GPU.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/LaunchEvidence.ps1')

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-Throws([scriptblock]$Action, [string]$Pattern) {
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected error matching $Pattern"
}

$repository = Split-Path -Parent $PSScriptRoot
foreach ($directory in @('scripts', 'tools', 'tests')) {
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $repository $directory) -Recurse -File | Where-Object Extension -in @('.ps1', '.psd1')) {
        $tokens = $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        if ($errors.Count) {
            foreach ($parseError in $errors) {
                Write-Host ('Parse error {0}:{1}:{2} {3}' -f $file.Name, $parseError.Extent.StartLineNumber,
                    $parseError.Extent.StartColumnNumber, $parseError.ErrorId)
            }
            throw ('PowerShell parse failure in ' + $file.Name)
        }
    }
}

$work = New-DDWorkDirectory
try {
    # P3: exercise the exact short-pair validator without launching Unity.
    function New-SmokeFixture {
        $hash = 'A' * 64
        $signals = [ordered]@{ 'catalog-manifest' = "$hash 3 2 1"; 'catalog-viewport' = "$hash 3";
            'smoke-manifest' = "$hash 3 2 1"; display = '1920 1129 1'; settings = '1 -1 0' }
        foreach ($name in @('focus-gate','catalog-focus','smoke-render-catalog','smoke-render-static','smoke-render-animated','smoke-render-recovery')) { $signals[$name] = '1 0' }
        foreach ($name in @('catalog','static','animated','recovery')) {
            $counts = if ($name -eq 'animated') { '11 8' } else { '3 0' }
            $signals['smoke-view-' + $name] = "1 $hash $counts 1920 1129 1 1 -1"
        }
        [pscustomobject]@{ Status = 'valid'; Signals = $signals; Features = @{ Imports = @{ NonMedia = 0 } }
            ImportOutcomes = @([pscustomobject]@{ Identity = $hash; Outcome = 'completed' },
                [pscustomobject]@{ Identity = ('B' * 64); Outcome = 'sprite-request-protocol' }) }
    }
    $left = New-SmokeFixture; $right = New-SmokeFixture
    $pair = Compare-DDReferenceSmoke $left $right
    Assert-True ($pair.SmokePassed -and $pair.FocusIssues.Count -eq 0) 'P3 valid background pair rejected.'
    foreach ($signal in @('focus-gate','catalog-focus','smoke-render-catalog','smoke-render-static','smoke-render-animated','smoke-render-recovery')) {
        $right = New-SmokeFixture; $right.Signals[$signal] = '1 1'
        $pair = Compare-DDReferenceSmoke $left $right
        Assert-True ($pair.SmokePassed -and $pair.FocusIssues.Count -gt 0) 'P3 focus mismatch blocked smoke or was hidden.'
        $right.Signals[$signal] = '0 0'
        $pair = Compare-DDReferenceSmoke $left $right
        Assert-True ($pair.SmokePassed -and $pair.FocusIssues.Count -gt 0) 'P3 unstable focus blocked smoke or was hidden.'
    }
    # Observed 47423185647 pattern: all A1 unstable foreground, all B stable background.
    $left = New-SmokeFixture; $right = New-SmokeFixture
    foreach ($signal in @('focus-gate','catalog-focus','smoke-render-catalog','smoke-render-static','smoke-render-animated','smoke-render-recovery')) { $left.Signals[$signal] = '0 1' }
    $pair = Compare-DDReferenceSmoke $left $right
    Assert-True ($pair.SmokePassed -and $pair.FocusIssues.Count -eq 6) 'Historical focus-only failure still blocks functional smoke.'
    $right.Signals['smoke-view-animated'] = '0 ' + ('A' * 64) + ' 11 8 1920 1129 1 1 -1'
    Assert-True (-not (Compare-DDReferenceSmoke $left $right).SmokePassed) 'Actual render failure masked by focus policy.'
    $left = New-SmokeFixture; $right = New-SmokeFixture; $right.Signals.Remove('smoke-view-animated')
    Assert-True (-not (Compare-DDReferenceSmoke $left $right).SmokePassed) 'P3 missing render evidence accepted.'
    $right = New-SmokeFixture; $right.Signals['smoke-view-static'] = "1 $('C' * 64) 3 0 1920 1129 1 1 -1"
    Assert-True (-not (Compare-DDReferenceSmoke $left $right).SmokePassed) 'P3 changed camera accepted.'
    $right = New-SmokeFixture; $right.Signals['settings'] = '0 60 0'
    Assert-True (-not (Compare-DDReferenceSmoke $left $right).SmokePassed) 'P3 changed frame settings accepted.'
    $right = New-SmokeFixture; $right.ImportOutcomes += [pscustomobject]@{ Identity = ('A' * 64); Outcome = 'sprite-duplicate-current' }
    Assert-True ((Compare-DDReferenceSmoke $left $right).Issues.Count -eq 0) 'P3 verified repeat request rejected.'
    $right.ImportOutcomes += [pscustomobject]@{ Identity = ('C' * 64); Outcome = 'sprite-duplicate-current' }
    Assert-True ((Compare-DDReferenceSmoke $left $right).Issues -contains 'native-unverified-duplicate') 'P3 unverified duplicate accepted.'
    $right = New-SmokeFixture; $right.ImportOutcomes += [pscustomobject]@{ Identity = ('C' * 64); Outcome = 'sprite-request-decode' }
    Assert-True ((Compare-DDReferenceSmoke $left $right).Issues -contains 'native-genuine-failure-mismatch') 'P3 genuine extra failure accepted.'
    $right = New-SmokeFixture; $right.Signals['smoke-manifest'] = "$('C' * 64) 3 2 1"
    Assert-True ((Compare-DDReferenceSmoke $left $right).Issues -contains 'smoke-manifest-mismatch') 'P3 changed final catalog accepted.'
    Write-Host 'PASS P3 short smoke pair validator.'
    # Never export arbitrary log text, personal paths, arguments or other app IDs.
    $codes = @(Get-DDLaunchLineCodes '[2026] AppID 1694430 already running' 'steam')
    Assert-True ($codes.Count -eq 1 -and $codes[0] -eq 'steam-already-running') 'Steam rejection was not classified.'
    Assert-True (@(Get-DDLaunchLineCodes 'AppID 16944301 error private-data' 'steam').Count -eq 0) 'Unrelated Steam app was included.'
    $codes = @(Get-DDLaunchLineCodes 'NullReferenceException: C:\Users\Private\secret' 'unity')
    Assert-True ($codes.Count -eq 1 -and $codes[0] -eq 'exception-NullReferenceException') 'Raw log text was exported or exception type lost.'
    $probe = [pscustomobject]@{ Ready = $false; ForeignObserved = $false; Exited = $false; Seen = $false; CandidateObserved = $false }
    $logs = [ordered]@{ steam = @{ Codes = @('steam-already-running') }; unity = @{ Codes = @() } }
    Assert-True ((Get-DDLaunchDiagnosis $probe $logs) -eq 'steam-rejected-already-running') 'Steam rejection was mislabeled.'
    $logs.steam.Codes = @()
    Assert-True ((Get-DDLaunchDiagnosis $probe $logs) -eq 'no-editor-process-observed') 'Missing process was mislabeled.'
    $probe.Seen = $true; $probe.Exited = $true
    Assert-True ((Get-DDLaunchDiagnosis $probe $logs) -eq 'owned-editor-exited-before-ready') 'Early exit was mislabeled.'
    $probe.Exited = $false; $logs.unity.Codes = @('loader-start','optimizer-init-rejected')
    Assert-True ((Get-DDLaunchDiagnosis $probe $logs) -eq 'optimizer-initialization-rejected') 'Initialization rejection was mislabeled.'
    $probe.Ready = $true
    Assert-True ((Get-DDLaunchDiagnosis $probe $logs) -eq 'editor-startup-complete') 'Completed startup was mislabeled.'
    $fixture = Join-Path $work 'launch.log'
    [IO.File]::WriteAllText($fixture,'old private log')
    $stamp = Get-DDLaunchLogStamp $fixture
    Assert-True ((Read-DDLaunchLog $fixture 'unity' $stamp ([DateTime]::UtcNow)).State -eq 'unchanged') 'Old log was treated as current evidence.'
    $after = [DateTime]::UtcNow.AddSeconds(-1)
    [IO.File]::AppendAllText($fixture, [Environment]::NewLine + 'AppID 1694430 game process added')
    $fresh = Read-DDLaunchLog $fixture 'steam' $stamp $after
    Assert-True ($fresh.State -eq 'changed' -and $fresh.Codes.Count -eq 1 -and $fresh.Codes[0] -eq 'steam-process-added') 'New Steam evidence was not isolated.'
    $fixture = Join-Path $work 'loader.log'
    [IO.File]::WriteAllText($fixture,'Loading [DD Optimizer old]')
    $stamp = Get-DDLaunchLogStamp $fixture
    [IO.File]::AppendAllText($fixture,[Environment]::NewLine + 'NullReferenceException: private data')
    $fresh = Read-DDLaunchLog $fixture 'loader' $stamp $after
    Assert-True ($fresh.Codes.Count -eq 1 -and $fresh.Codes[0] -eq 'exception-NullReferenceException') 'A1 startup log leaked into B evidence.'
    Write-Host 'PASS launch evidence: missing process, early exit, initialization rejection, append epochs and private log filtering.'
    if (-not $BenchmarkOnly) {
        $loader = Expand-DDLoader $work $BepInExZip
        foreach ($entry in Get-DDLoaderEntries) {
            Assert-True ((Get-DDHash (Join-Path $loader $entry.Relative)) -eq $entry.SHA256) 'Pinned archive inventory mismatch.'
        }
        $plugin = Join-Path $work 'fixture.dll'
        [IO.File]::WriteAllText($plugin, 'synthetic fixture only')
        $hash = Get-DDHash $plugin
        $root = Join-Path $work 'fake editor'
        [IO.Directory]::CreateDirectory($root) | Out-Null
        $original = Join-Path $root 'Original.dll'
        [IO.File]::WriteAllText($original, 'original')
        $originalHash = Get-DDHash $original
        $pluginPath = Get-DDSafePath $root $script:DDPlugin
        $journal = Get-DDSafePath $root $script:DDJournal
        $proxy = Join-Path $root 'winhttp.dll'

        $lock = Enter-DDDeploymentLock $root
        try { Assert-Throws { Enter-DDDeploymentLock $root } '*' }
        finally { $lock.Dispose() }
        $lockPath = Join-Path $root 'DDOptimizer-0.2.lock'
        [IO.File]::WriteAllText($lockPath, 'foreign file')
        Assert-Throws { Enter-DDDeploymentLock $root } '*'
        Assert-True ([IO.File]::ReadAllText($lockPath) -eq 'foreign file') 'Foreign lock file changed.'
        Remove-Item -LiteralPath $lockPath
        Assert-Throws { Get-DDSafePath $root '../Original.dll' } '*Invalid installation path*'
        Assert-Throws { Get-DDSafePath $root 'BepInEx//plugins' } '*Empty installation path*'
        $link = Join-Path $root 'linked'
        if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            New-Item -Path $link -ItemType Junction -Target $work | Out-Null
        } else { New-Item -Path $link -ItemType SymbolicLink -Target $work | Out-Null }
        Assert-Throws { Get-DDSafePath $root 'linked/file.dll' } '*Reparse points*'
        [IO.Directory]::Delete($link)

        Invoke-DDInstall $root $plugin $loader $hash
        Assert-True ((Get-DDLoaderState $root) -eq 'Pinned' -and (Get-DDHash $pluginPath) -eq $hash) 'Fresh install failed.'
        Assert-Throws { Invoke-DDInstall $root $plugin $loader $hash } '*Existing installation*'
        [IO.File]::WriteAllText($pluginPath, 'modified')
        Assert-Throws { Undo-DDInstall $root } '*Plugin differs*'
        [IO.File]::Copy($plugin, $pluginPath, $true)
        Undo-DDInstall $root
        Assert-True ((Get-DDLoaderState $root) -eq 'Absent' -and -not (Test-Path -LiteralPath $journal)) 'Fresh removal failed.'

        [IO.File]::WriteAllText($proxy, 'foreign')
        Assert-Throws { Invoke-DDInstall $root $plugin $loader $hash } '*incomplete or modified*'
        Assert-True ([IO.File]::ReadAllText($proxy) -eq 'foreign') 'Foreign proxy was changed.'
        Remove-Item -LiteralPath $proxy
        foreach ($entry in Get-DDLoaderEntries) {
            $path = Get-DDSafePath $root $entry.Relative
            [IO.Directory]::CreateDirectory((Split-Path -Parent $path)) | Out-Null
            [IO.File]::Copy((Join-Path $loader $entry.Relative), $path)
        }
        Invoke-DDInstall $root $plugin $loader $hash
        Undo-DDInstall $root
        Assert-True ((Get-DDLoaderState $root) -eq 'Pinned' -and -not (Test-Path -LiteralPath $pluginPath)) 'Pre-existing loader was affected.'

        foreach ($entry in Get-DDLoaderEntries) { Remove-Item -LiteralPath (Get-DDSafePath $root $entry.Relative) -Force }
        Assert-Throws { Invoke-DDInstall $root $plugin (Join-Path $work 'missing loader') $hash } '*did not complete*'
        Assert-True (Test-Path -LiteralPath $journal -PathType Leaf) 'Interrupted installation lost its journal.'
        Undo-DDInstall $root
        Assert-True (-not (Test-Path -LiteralPath $journal)) 'An interrupted installation could not recover.'
        # Model interruption after some promotions and a collision on a later move.
        $stageName = '.ddoptimizer-stage-' + [guid]::NewGuid().ToString('N')
        $stage = Join-Path $root $stageName
        [IO.Directory]::CreateDirectory($stage) | Out-Null
        $loaderEntries = @(Get-DDLoaderEntries)
        for ($i = 1; $i -lt $loaderEntries.Count; $i++) {
            [IO.File]::Copy((Join-Path $loader $loaderEntries[$i].Relative), (Join-Path $stage "$i.new"))
        }
        [IO.File]::Copy($plugin, (Join-Path $stage "$($loaderEntries.Count).new"))
        $firstFile = Get-DDSafePath $root $loaderEntries[0].Relative
        $colliding = Get-DDSafePath $root $loaderEntries[1].Relative
        [IO.File]::Copy((Join-Path $loader $loaderEntries[0].Relative), $firstFile)
        [IO.File]::Copy((Join-Path $loader $loaderEntries[1].Relative), $colliding)
        [IO.File]::WriteAllText((Join-Path $stage 'ready'), '')
        @{ Version = '0.2.0'; Stage = $stageName; OwnsLoader = $true; PluginSHA256 = $hash } |
            ConvertTo-Json | Set-Content -LiteralPath $journal
        Undo-DDInstall $root
        Assert-True (-not (Test-Path -LiteralPath $firstFile) -and (Test-Path -LiteralPath $colliding)) 'Recovery removed a same-hash collision or retained a promoted file.'
        Remove-Item -LiteralPath $colliding

        Invoke-DDInstall $root $plugin $loader $hash
        $shared = Join-Path $root 'BepInEx/plugins/other-mod.dll'
        [IO.File]::WriteAllText($shared, 'shared')
        Undo-DDInstall $root
        Assert-True ((Get-DDLoaderState $root) -eq 'Pinned' -and (Test-Path -LiteralPath $shared)) 'Shared loader was affected.'
        Assert-True ((Get-DDHash $original) -eq $originalHash) 'Original file was changed.'
        Write-Host 'PASS deployment: fresh, existing, conflicts, path containment, interrupted install, and shared loader.'

    }
    $gameHash = 'A' * 64
    $pluginHash = 'B' * 64
    $origin = [datetime]::SpecifyKind([datetime]::new(2026, 1, 1), [DateTimeKind]::Utc)
    $log = Join-Path $work 'synthetic.log'
    $reportPaths = @(foreach ($run in 1..3) {
        $phaseNumber = 0
        foreach ($phase in @('A1', 'B', 'A2')) {
            $phaseNumber++
            $editorPid = 100 * $run + $phaseNumber
            $processStart = $origin.AddSeconds($run * 1000 + $phaseNumber * 100)
            $begin = $processStart.AddSeconds(15)
            $end = $begin.AddSeconds(60)
            $window = @()
            if ($phase -eq 'B') {
                $lines = @(0..16 | ForEach-Object {
                    $kind = if ($_ -eq 0) { 'start' } else { 'sample' }
                    $utc = $processStart.AddSeconds(5 * $_).ToString('O')
                    "[Info: DD Optimizer] DDOPT03 $kind $utc $editorPid 0.2.0 $gameHash $pluginHash active 1 -1 4 0 59900 9 active active active active active 4 12 3 19 18 0 1 0"
                })
                @('C:/private path must not be copied') + $lines | Set-Content -LiteralPath $log
                $markers = @(Read-DDMarkers $log)
                Assert-True ($markers.Count -eq 17) 'Marker parser retained private text or lost records.'
                Assert-Throws { Confirm-DDMarkers $markers 999 $processStart $begin $end $gameHash $pluginHash } '*startup marker*'
                Assert-Throws { Confirm-DDMarkers $markers $editorPid $processStart $begin $end ($gameHash.ToLowerInvariant()) $pluginHash } '*startup marker*'
                Assert-Throws { Confirm-DDMarkers $markers $editorPid $processStart $begin ($end.AddSeconds(30)) $gameHash $pluginHash } '*bracket*'
                $window = @(Confirm-DDMarkers $markers $editorPid $processStart $begin $end $gameHash $pluginHash)
                Assert-True (Test-DDSettled $markers $processStart $end) 'Completed import was not recognized.'
                $markers[14].Features.Pending = 1
                Assert-True (-not (Test-DDSettled $markers $processStart $end)) 'Pending work was ignored.'
                $markers[14].Features.Pending = 0
                $revised = @(0..16 | ForEach-Object {
                    $count = if ($_ -eq 0) { 0 } else { 1 }
                    $lines[$_] -replace '4 0 59900 9 active active active active active 4 12 3 19 18 0 1 0$',
                        "$count 0 59900 $count active active active active active $count $count $count $count $count 0 0 0 $count $count 0 0 $count 0 0 none"
                })
                $revised | Set-Content -LiteralPath $log
                $trial = @(Read-DDMarkers $log)
                # Round-trip the current complete marker suffix, without relying on
                # live log output or dropping backward-compatible legacy markers.
                $fullLine = $revised[-1] + ' 1 0 none complete 0 none 0 ' + ('C' * 64) + ' missing-path:2,excluded-extension:1'
                $fullLine | Set-Content -LiteralPath $log
                $newMarkers = @(Read-DDMarkers $log)
                Assert-True ($newMarkers.Count -eq 1 -and $newMarkers[0].Features.Imports.FailureFingerprint -eq ('C' * 64) -and
                    $newMarkers[0].Features.Imports.FailureKinds -eq 'missing-path:2,excluded-extension:1') 'Native failure evidence was lost in marker parsing.'
                $revised | Set-Content -LiteralPath $log
                $features = Get-DDTrialFeatures $trial $processStart
                Assert-True ($trial.Count -eq 17 -and $trial[-1].Features.Evicted -eq 1 -and
                    @($features.Values | Where-Object Valid).Count -eq 5) 'Separated trial counters did not validate.'
                $trial[-1].Features.Evicted = 0
                $features = Get-DDTrialFeatures $trial $processStart
                Assert-True (-not $features.Lazy.Valid -and $features.Lazy.Reason -eq 'workload-did-not-exercise-eviction') 'Trial passed without exercising eviction.'
                $trial[-1].Features.Evicted = 1
                $trial[-1].Features.Allocation = 'rejected'
                $trial[-1].Features.Lazy = 'fallback'
                $trial[-1].Features.LazyError = 'catalog-tick'
                $features = Get-DDTrialFeatures $trial $processStart
                Assert-True (-not $features.Allocation.Valid -and $features.Lazy.Reason -eq 'catalog-tick') 'Trial masked isolated rejection or fallback.'
                $trial[-1].Features.Lazy = 'active'
                $trial[-1].Features.Imports.Failed = 1
                $features = Get-DDTrialFeatures $trial $processStart
                Assert-True ($features.Lazy.Reason -eq 'import-or-decoder-failed') 'Zero pending masked a failed import.'

                $markers[6].Patch = 'fallback'
                Assert-Throws { Confirm-DDMarkers $markers $editorPid $processStart $begin $end $gameHash $pluginHash } '*patch or frame settings changed*'
                $markers[6].Patch = 'active'
                $capOnly = @($markers | ForEach-Object {
                    $copy = $_.PSObject.Copy()
                    $copy.Patch = 'disabled'
                    $copy.CapApplied = $true
                    $copy.VSync = 0
                    $copy.TargetFPS = 45
                    $copy.Released = 0
                    $copy
                })
                Assert-True (@(Confirm-DDMarkers $capOnly $editorPid $processStart $begin $end $gameHash $pluginHash 'FPS').Count -gt 1) 'FPS-only profile was rejected.'
                Assert-Throws { Confirm-DDMarkers $capOnly $editorPid $processStart $begin $end $gameHash $pluginHash 'Combined' } '*patch or frame settings changed*'

            }
            $rows = @(1..12 | ForEach-Object {
                @{ Seconds = 5 * $_; IntervalSeconds = 5; CPUPercent = $phaseNumber
                    RAMPrivateMiB = if ($phase -eq 'B') { 80 } else { 100 }; WorkingSetMiB = 60
                    GPUDedicatedMiB = 'unavailable'; GPUSharedMiB = 'unavailable' }
            })
            $file = Join-Path $work "$run-$phase.json"
            @{
                Schema = 3; Phase = $phase; Run = $run; Scenario = 'synthetic'; Profile = 'Thumbnail'; ImportComplete = $true
                SteamBuildId = '26266074'; GameSHA256 = $gameHash; Loader = 'Pinned'
                PluginSHA256 = if ($phase -eq 'B') { $pluginHash } else { 'unavailable' }
                EditorPid = $editorPid; ProcessStartUtc = $processStart.ToString('O'); BeginUtc = $begin.ToString('O'); EndUtc = $end.ToString('O')
                LogicalProcessors = 8; VSync = 1; TargetFPS = -1; Samples = $rows; FullSamples = $rows; Stability = 'stable'; Markers = $window
                SettingsEvidence = if ($phase -eq 'B') { 'plugin' } else { 'operator' }
            } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file
            $file
        }
    })
    $summary = Join-Path $work 'summary.json'
    $compare = Join-Path $repository 'tools/benchmark/Compare.ps1'
    & $compare -Report $reportPaths -Output $summary
    $result = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
    Assert-True ($result.Summary.RAMPrivateMiB.Median -eq -20 -and $result.Summary.GPUSharedMiB -eq 'unavailable') 'Incorrect comparison aggregation.'
    Assert-Throws { & $compare -Report $reportPaths[0..5] -Output $summary } '*three independent*'
    foreach ($path in $reportPaths[0..1]) {
        $item = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        foreach ($sample in @($item.Samples) + @($item.FullSamples)) {
            $sample | Add-Member -NotePropertyName GPUSource -NotePropertyValue 'CIM'
            $sample | Add-Member -NotePropertyName GPUValid -NotePropertyValue $true
            $sample.GPUDedicatedMiB = if ($item.Phase -eq 'A1') { 100 } else { 75 }
        }
        $item | ConvertTo-Json -Depth 7 | Set-Content -LiteralPath $path
    }
    & $compare -Pair -Report $reportPaths[0..1] -Output $summary
    $pair = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
    Assert-True ($pair.Status -eq 'provisional' -and $pair.Summary.GPUDedicatedMiB.RelativePercent -eq -25 -and
        $pair.Summary.GPUDedicatedMiB.GPUSource -eq 'CIM' -and $pair.Runs[0].FullMetrics.RAMPrivateMiB.RelativePercent -eq -20) 'Incorrect pair or GPU difference.'
    $wrong = Get-Content -LiteralPath $reportPaths[1] -Raw | ConvertFrom-Json
    $wrong.Scenario = 'wrong'
    $wrongFile = Join-Path $work 'wrong.json'
    $wrong | ConvertTo-Json -Depth 7 | Set-Content -LiteralPath $wrongFile
    Assert-Throws { & $compare -Pair -Report @($reportPaths[0], $wrongFile) -Output $summary } '*not independent*'
    Assert-True ((Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json).Status -eq 'invalid') 'Invalid pair report was lost.'
    $wrong | Add-Member -NotePropertyName ValidationStatus -NotePropertyValue 'partial'
    $wrong | Add-Member -NotePropertyName ValidationIssues -NotePropertyValue @('Lazy:patch-fallback')
    $wrong | ConvertTo-Json -Depth 7 | Set-Content -LiteralPath $wrongFile
    & $compare -Pair -Report @($reportPaths[0], $wrongFile) -Output $summary
    $partial = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
    Assert-True ($partial.Status -eq 'partial' -and $partial.Phases[1].ValidationIssues[0] -eq 'Lazy:patch-fallback') 'Partial trial evidence was lost.'


    $automaticPaths = @(foreach ($path in $reportPaths[0..1]) {
        $item = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $start = if ($item.ProcessStartUtc -is [datetime]) { $item.ProcessStartUtc.ToUniversalTime() } else {
            [datetime]::Parse($item.ProcessStartUtc, [cultureinfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        }
        $isControl = $item.Phase -eq 'A1'
        $item.PluginSHA256 = $pluginHash
        $item.SettingsEvidence = 'harness'
        $item | Add-Member -NotePropertyName Control -NotePropertyValue 'same-loader-and-harness'
        $item | Add-Member -NotePropertyName ScenarioSHA256 -NotePropertyValue $pluginHash
        $item | Add-Member -NotePropertyName ValidationStatus -NotePropertyValue 'valid'
        $item | Add-Member -NotePropertyName StepEvidence -NotePropertyValue @{ 'import-start' = $start.AddSeconds(1).ToString('O') }
        $item | Add-Member -NotePropertyName Workload -NotePropertyValue @{ SameInBothArms = 'manifest-verified'
            MediaSHA256 = $gameHash; DisplayGeometry = '1280 720 1'; ImportSeconds = if ($isControl) { 4 } else { 3 } }
        $item | Add-Member -NotePropertyName StartupSeconds -NotePropertyValue 10
        $item | Add-Member -NotePropertyName BoundaryCounters -NotePropertyValue @{
            'import-start' = @{ CPUSeconds = 10 }; 'import-end' = @{ CPUSeconds = if ($isControl) { 14 } else { 12 } }
        }
        $outputLog = Join-Path $work 'auto.log'
        @(0..16 | ForEach-Object {
            $kind = if ($_ -eq 0) { 'start' } else { 'sample' }
            $utc = $start.AddSeconds(5 * $_).ToString('O')
            $count = if ($_ -eq 0 -or $isControl) { 0 } else { 1 }
            $state = if ($isControl) { 'disabled' } else { 'active' }
            "DDOPT03 $kind $utc $($item.EditorPid) 0.2.0 $gameHash $pluginHash $state 1 -1 $count 0 59900 $count $state $state $state $state $state $count $count $count $count $count 0 0 0 $count $count 0 0 $count 0 0 none $count 0 none complete"
        }) | Set-Content -LiteralPath $outputLog
        $item.Markers = @(Read-DDMarkers $outputLog)
        $end = $start.AddSeconds(5)
        if (-not $isControl) {
            $catalogFeatures = Get-DDTrialFeatures $item.Markers ($start.AddMilliseconds(-500)) -Catalog
            Assert-True ($catalogFeatures.Lazy.Valid -and $catalogFeatures.CPUCopy.Valid) 'The catalog trial lost startup feature activity.'
        }
        $delta = Get-DDActivityDelta $item.Markers $start $end
        Assert-True ($delta.LayoutCalls -eq $(if ($isControl) { 0 } else { 1 })) 'Phase delta used old layout totals.'
        $autoPath = Join-Path $work ('auto-' + $item.Phase + '.json')
        $item | ConvertTo-Json -Depth 9 | Set-Content -LiteralPath $autoPath
        $autoPath
    })
    & $compare -Pair -Report $automaticPaths -Output $summary
    $automatic = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
    Assert-True ($automatic.Control -eq 'same-loader-and-harness' -and
        $automatic.Runs[0].Timings.ImportCPUSeconds.RelativePercent -eq -50) 'Automatic control and phase timings were not compared.'

    $catalogPaths = @(foreach ($path in $automaticPaths) {
        $item = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $item.Scenario = 'catalog'
        $item.ImportComplete = $false
        $item.Workload | Add-Member -NotePropertyName Scope -NotePropertyValue 'catalog-scroll'
        $item.Workload | Add-Member -NotePropertyName Focused -NotePropertyValue $true
        $item | Add-Member -NotePropertyName NotTested -NotePropertyValue @('import', 'alpha')
        $item.StepEvidence | Add-Member -NotePropertyName 'catalog-start' -NotePropertyValue '2026-01-01T00:00:00.0000000Z'
        $item.StepEvidence | Add-Member -NotePropertyName 'catalog-ready' -NotePropertyValue '2026-01-01T00:00:10.0000000Z'
        $catalogPath = Join-Path $work ('catalog-' + $item.Phase + '.json')
        $item | ConvertTo-Json -Depth 9 | Set-Content -LiteralPath $catalogPath
        $catalogPath
    })
    & $compare -Pair -Report $catalogPaths -Output $summary
    $catalog = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
    Assert-True ($catalog.Status -eq 'partial' -and $catalog.WorkloadMode -eq 'startup/catalog-only' -and
        $catalog.Runs[0].Workload.Scope -eq 'catalog-scroll' -and $catalog.Summary.RAMPrivateMiB.RelativePercent -eq -20 -and
        $catalog.Runs[0].Phases[0].NotTested -contains 'alpha') 'Catalog trial was discarded or passed as a full trial.'
    $distinct = Get-Content -LiteralPath $catalogPaths[1] -Raw | ConvertFrom-Json
    $distinct.Workload.Scope = 'startup-only'
    $distinct | ConvertTo-Json -Depth 9 | Set-Content -LiteralPath $catalogPaths[1]
    Assert-Throws { & $compare -Pair -Report $catalogPaths -Output $summary } '*Workload properties differed*'
    $distinct.Workload.Scope = 'catalog-scroll'
    $distinct.Workload.MediaSHA256 = 'C' * 64
    $distinct | ConvertTo-Json -Depth 9 | Set-Content -LiteralPath $catalogPaths[1]
    Assert-Throws { & $compare -Pair -Report $catalogPaths -Output $summary } '*Workload properties differed*'

    # Synthetic reference fixtures, independent of expiring Actions artifacts.
    $referencePaths = @(foreach ($path in $automaticPaths) {
        $item = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $item.Scenario = 'reference-ab'
        $item.ImportComplete = $false
        foreach ($prop in @{ Scope = 'catalog-scroll'; Focused = $false; CatalogFocusStable = $true
            CatalogFocused = $false; SteadyFocused = $false; SceneFocus = '0 0' }.GetEnumerator()) {
            $item.Workload | Add-Member -NotePropertyName $prop.Key -NotePropertyValue $prop.Value -Force
        }
        $item | Add-Member -NotePropertyName ReferenceSHA256 -NotePropertyValue ('D' * 64)
        $item | Add-Member -NotePropertyName ReferenceWorkloadSHA256 -NotePropertyValue ('E' * 64)
        $item | Add-Member -NotePropertyName ValidationIssues -NotePropertyValue @()
        $item | Add-Member -NotePropertyName CatalogCycles -NotePropertyValue @(
            @{ Cycle = 1; InitiallyGenerated = $true; Released = ($item.Phase -eq 'B'); GeneratedOnReturn = $true },
            @{ Cycle = 2; InitiallyGenerated = $true; Released = ($item.Phase -eq 'B'); GeneratedOnReturn = $true }
        )
        $start = if ($item.ProcessStartUtc -is [datetime]) { $item.ProcessStartUtc.ToUniversalTime() } else {
            [datetime]::Parse($item.ProcessStartUtc, [cultureinfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        }
        $rows = @(for ($i = 1; $i -le 12; $i++) {
            [pscustomobject]@{ Utc = $start.AddSeconds(5 * $i).ToString('O'); Seconds = 5 * $i; IntervalSeconds = 5
                CPUPercent = 1; RAMPrivateMiB = if ($item.Phase -eq 'B') { 80 } else { 100 }
                WorkingSetMiB = 60; GPUSource = 'CIM'; GPUValid = $true; GPUDedicatedMiB = 100; GPUSharedMiB = 10 }
        })
        foreach ($name in @('StaticSamples','AnimatedSamples','CatalogSamples','OffscreenSamples','ReturnedSamples','StartupSamples')) {
            $item | Add-Member -NotePropertyName $name -NotePropertyValue $rows -Force
        }
        $item.StepEvidence | Add-Member -NotePropertyName 'catalog-start' -NotePropertyValue $start.ToString('O')
        $item.StepEvidence | Add-Member -NotePropertyName 'catalog-ready' -NotePropertyValue $start.AddSeconds(10).ToString('O')
        foreach ($m in $item.Markers) {
            $m.Features.Imports.Started = 1
            $m.Features.Imports.Completed = 1
            $m.Features.Imports.Failed = 0
            $m.Features.Imports.Pending = 0
            $m.Features.Imports | Add-Member -NotePropertyName NonMedia -NotePropertyValue 0 -Force
        }
        $f = Join-Path $work ('reference-' + $item.Phase + '.json')
        $item | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $f
        $f
    })
    & $compare -Pair -Report $referencePaths -Output $summary
    $result = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
    Assert-True ($result.Status -eq 'provisional' -and $result.FocusWindows.static.State -eq 'matched' -and
        $result.FocusWindows.startup.State -eq 'unknown' -and $result.Runs[0].StaticMetrics.RAMPrivateMiB.RelativePercent -eq -20 -and
        $result.Runs[0].StartupMetrics.RAMPrivateMiB -eq 'unavailable') 'Reference positive fixture failed.'
    $originalB = Get-Content -LiteralPath $referencePaths[1] -Raw
    foreach ($case in @('focus','unknown','empty','workload','feature')) {
        $referenceB = $originalB | ConvertFrom-Json
        switch ($case) {
            'focus' { $referenceB.Workload.SceneFocus = '1 0'; $expected = 'reference-window-focus-mismatch' }
            'unknown' { $referenceB.Workload.CatalogFocused = $null; $expected = 'reference-window-focus-unknown' }
            'empty' { $referenceB.AnimatedSamples = @(); $expected = 'reference-windows-or-identity-mismatch' }
            'workload' { $referenceB.Workload.MediaSHA256 = 'F' * 64; $expected = 'workload-mismatch' }
            'feature' {
                $referenceB.ValidationStatus = 'invalid'
                $referenceB.ValidationIssues = @('reference-feature-not-verified')
                $referenceB.Markers[-1].Features.Lazy = 'fallback'
                $expected = 'reference-feature-not-verified'
            }
        }
        $referenceB | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $referencePaths[1]
        & $compare -Pair -Report $referencePaths -Output $summary
        $result = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
        Assert-True ($result.Status -eq 'invalid' -and $result.Reason -eq $expected -and -not $result.Summary -and
            $result.Observations[1].Windows.static.Metrics.RAMPrivateMiB.Median -eq 80) ('Reference regression: ' + $case)
        if ($case -eq 'empty') {
            Assert-True ($result.ExecutionStatus -eq 'incomplete' -and
                $result.Observations[1].Windows.animated.Metrics.GPUDedicatedMiB -eq 'unavailable') 'Empty window became zero.'
        }
        if ($case -eq 'feature') { Assert-True ($result.FunctionalStatus -eq 'invalid') 'Feature failure hidden.' }
    }
    & $compare -Pair -Report @($referencePaths[0]) -Output $summary
    Assert-True ((Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json).Reason -eq 'pair-incomplete') 'Incomplete pair not classified.'
    Write-Host 'PASS reference comparison: valid fixture, focus mismatch/unknown, empty window, workload mismatch, feature failure, incomplete pair.'

    $script:gpuCalls = 0
    function Get-CimInstance {
        $script:gpuCalls++
        if ($script:gpuCalls -eq 1) { throw 'Synthetic transient CIM failure.' }
        [pscustomobject]@{ Name = 'pid_2147483647_luid_0x00000000_0x00000001_phys_0'; DedicatedUsage = 1MB; SharedUsage = 2MB }
    }
    Assert-True (-not (Get-DDGpuSample 2147483647).Valid) 'Missing GPU counter must be unavailable.'
    $resumed = Get-DDGpuSample 2147483647
    Assert-True ($resumed.Valid -and $resumed.Dedicated -eq 1 -and $resumed.Shared -eq 2) 'CIM did not retry after an error.'

    foreach ($path in $reportPaths) {
        $item = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $item.Profile = 'FPS'
        if ($item.Phase -eq 'B') {
            $item.TargetFPS = 45
            $item.VSync = 0
            foreach ($marker in $item.Markers) {
                $marker.Patch = 'disabled'
                $marker.CapApplied = $true
                $marker.TargetFPS = 45
                $marker.VSync = 0
                $marker.Released = 0
            }
        }
        $item | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path
    }
    & $compare -Report $reportPaths -Output $summary
    $capResult = Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json
    Assert-True ($capResult.SettingsByArm.control -eq '1/-1' -and $capResult.SettingsByArm.optimizer -eq '0/45') 'Separate cap settings were not retained.'
    $last = Get-Content -LiteralPath $reportPaths[-1] -Raw | ConvertFrom-Json
    $last.TargetFPS = 30
    $last | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPaths[-1]
    Assert-Throws { & $compare -Report $reportPaths -Output $summary } '*settings varied*'
    Write-Host 'PASS benchmark: process/interval markers, profiles, fallback, three triplets, unavailable GPU and summary math.'
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
