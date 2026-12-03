[CmdletBinding()]
param([string]$GameRoot, [string]$BepInExZip, [string]$ResultsDirectory = (Join-Path $PSScriptRoot '..'),
    [switch]$Full, [switch]$RecoverPreviousTrial, [switch]$PrepareReference)
$scenarioName = if ($PrepareReference) { 'reference' } elseif ($Full) { 'auto' } else { 'catalog' }
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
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
    Remove-DDOwnedTree $data
    if (Test-Path -LiteralPath $prefs) { Remove-Item -LiteralPath $prefs -Recurse -Force }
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

try {
    Assert-DDWindows
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not [Environment]::UserInteractive) { throw 'No interactive Windows session.' }
    if ($Full -and $env:DDOPTIMIZER_ISOLATED_SID -cne $identity.User.Value) {
        $stage = 'isolated-profile'
        throw 'No explicitly provisioned isolated interactive Windows profile.'
    }
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'The test must run non-elevated.' }
    $stage = 'clean-installation'
    $installation = Find-DDInstallation $GameRoot
    $session = (Get-Process -Id $PID).SessionId
    if ($RecoverPreviousTrial) {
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
    if ($Full -and ($originalLoader -ne 'Absent' -or (Test-Path -LiteralPath (Get-DDSafePath $installation.Root 'BepInEx')))) {
        throw 'The full trial needs a clean isolated installation.'
    }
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
    foreach ($name in @('alpha.png','alpha.webm','video.mp4')) {
        if ((Get-DDHash (Join-Path $fixtures $name)) -cne $proof.Media.$name) { throw 'Fixture hash mismatch.' }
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
    $adapterPath = Get-DDSafePath $installation.Root 'BepInEx/plugins/DDScenario.dll'
    $build = Get-Content -LiteralPath (Join-Path $package 'build/build.json') -Raw | ConvertFrom-Json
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
                if ($detail -cmatch '^[a-zA-Z0-9-]{1,120}
        $stage = 'prepare-' + $phase
        $token = [guid]::NewGuid().ToString('N')
        $arm = Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-ab-' + $token)
        if (Test-Path -LiteralPath $arm) { throw 'Temporary directory exists.' }
        [void][IO.Directory]::CreateDirectory($arm)
        $params = @{ GameRoot = $installation.Root; Run = 1; Scenario = $scenarioName; Profile = 'Thumbnail'; VSync = 1; TargetFPS = -1
            OutputDirectory = $output; AutomationDirectory = $arm; ScenarioHash = $proof.ScenarioSHA256; SameWorkloadConfirmed = $true }
        $media = New-DDTrialMedia (Join-Path $arm 'media')
        if (-not $Full) {
            foreach ($name in @('alpha.png','alpha.webm')) { Remove-Item -LiteralPath (Join-Path $arm ('media/' + $name)) }
        }
        if ($Full) {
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
            [IO.File]::WriteAllText((Join-Path $arm 'manifest-key'), $manifestKey)
            [IO.File]::WriteAllText((Join-Path $arm 'permit'), 'catalog')
        }
        $job = Start-Job -ArgumentList (Join-Path $package 'tools/benchmark/Benchmark.ps1'),$params,$phase -ScriptBlock {
            param($benchmark,$options,$name)
            & $benchmark @options -Phase $name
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
            $launch = [DateTime]::UtcNow
            $stage = 'trial-' + $phase
            $owned = @{ Directory = $arm; Token = $token; After = $launch }
            [IO.File]::WriteAllText((Join-Path $arm 'launch'), $launch.ToString('O'))
            $mode = if ($phase -eq 'A1') { '-ddoptimizer-control' } else { '-ddoptimizer-trial' }
            $editorArgs = @('-applaunch','1694430',$mode,'-ddoptimizer-scenario',$token)
            if ($Full) { $editorArgs += @('-screen-width','1280','-screen-height','720','-screen-fullscreen','0') }
            Start-Process -FilePath $steam -ArgumentList $editorArgs
            Trace-DD $stage 'started'
            $finished = Wait-Job $job -Timeout 330
            if (-not $finished) { throw 'Scenario timed out.' }
            Receive-Job $job -ErrorAction Stop
            if ($job.State -ne 'Completed') { throw 'Sampler failed.' }
            Trace-DD $stage 'report-saved'
            if (-not $Full -and $phase -eq 'A1') {
                $controlReport = Get-Content -LiteralPath (Join-Path $output "$scenarioName-Thumbnail-1-A1.json") -Raw | ConvertFrom-Json
                if ($controlReport.Workload.Scope -ne 'catalog-scroll' -or $controlReport.ValidationStatus -ne 'valid') {
                    throw 'control-catalog-unverified'
                }
            }
        } finally {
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
            Remove-DDOwnedTree $arm
            $arm = $null
        }
    }

    $stage = 'comparison'
    $reports = @(Join-Path $output ("$scenarioName-Thumbnail-1-A1.json"); Join-Path $output ("$scenarioName-Thumbnail-1-B.json"))
    $comparison = Join-Path $output 'comparison.json'
    & (Join-Path $package 'tools/benchmark/Compare.ps1') -Pair -Report $reports -Output $comparison
    $status = (Get-Content -LiteralPath $comparison -Raw | ConvertFrom-Json).Status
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
            $rollbackStage = 'uninstall'
            & (Join-Path $PSScriptRoot 'Uninstall.ps1') -GameRoot $installation.Root
            if ($Full) {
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
if ($status -notin @('provisional','reference-prepared','reference-verified') -and ($Full -or $status -ne 'partial' -or $failure)) { throw ('Automatic scenario ' + $status + '. See the result ZIP.') }
) { Trace-DD 'reference-editor' $detail }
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
    foreach ($phase in @('A1', 'B')) {
        $stage = 'prepare-' + $phase
        $token = [guid]::NewGuid().ToString('N')
        $arm = Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-ab-' + $token)
        if (Test-Path -LiteralPath $arm) { throw 'Temporary directory exists.' }
        [void][IO.Directory]::CreateDirectory($arm)
        $params = @{ GameRoot = $installation.Root; Run = 1; Scenario = $scenarioName; Profile = 'Thumbnail'; VSync = 1; TargetFPS = -1
            OutputDirectory = $output; AutomationDirectory = $arm; ScenarioHash = $proof.ScenarioSHA256; SameWorkloadConfirmed = $true }
        $media = New-DDTrialMedia (Join-Path $arm 'media')
        if (-not $Full) {
            foreach ($name in @('alpha.png','alpha.webm')) { Remove-Item -LiteralPath (Join-Path $arm ('media/' + $name)) }
        }
        if ($Full) {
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
            [IO.File]::WriteAllText((Join-Path $arm 'manifest-key'), $manifestKey)
            [IO.File]::WriteAllText((Join-Path $arm 'permit'), 'catalog')
        }
        $job = Start-Job -ArgumentList (Join-Path $package 'tools/benchmark/Benchmark.ps1'),$params,$phase -ScriptBlock {
            param($benchmark,$options,$name)
            & $benchmark @options -Phase $name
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
            $launch = [DateTime]::UtcNow
            $stage = 'trial-' + $phase
            $owned = @{ Directory = $arm; Token = $token; After = $launch }
            [IO.File]::WriteAllText((Join-Path $arm 'launch'), $launch.ToString('O'))
            $mode = if ($phase -eq 'A1') { '-ddoptimizer-control' } else { '-ddoptimizer-trial' }
            $editorArgs = @('-applaunch','1694430',$mode,'-ddoptimizer-scenario',$token)
            if ($Full) { $editorArgs += @('-screen-width','1280','-screen-height','720','-screen-fullscreen','0') }
            Start-Process -FilePath $steam -ArgumentList $editorArgs
            Trace-DD $stage 'started'
            $finished = Wait-Job $job -Timeout 330
            if (-not $finished) { throw 'Scenario timed out.' }
            Receive-Job $job -ErrorAction Stop
            if ($job.State -ne 'Completed') { throw 'Sampler failed.' }
            Trace-DD $stage 'report-saved'
            if (-not $Full -and $phase -eq 'A1') {
                $controlReport = Get-Content -LiteralPath (Join-Path $output "$scenarioName-Thumbnail-1-A1.json") -Raw | ConvertFrom-Json
                if ($controlReport.Workload.Scope -ne 'catalog-scroll' -or $controlReport.ValidationStatus -ne 'valid') {
                    throw 'control-catalog-unverified'
                }
            }
        } finally {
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
            Remove-DDOwnedTree $arm
            $arm = $null
        }
    }

    $stage = 'comparison'
    $reports = @(Join-Path $output ("$scenarioName-Thumbnail-1-A1.json"); Join-Path $output ("$scenarioName-Thumbnail-1-B.json"))
    $comparison = Join-Path $output 'comparison.json'
    & (Join-Path $package 'tools/benchmark/Compare.ps1') -Pair -Report $reports -Output $comparison
    $status = (Get-Content -LiteralPath $comparison -Raw | ConvertFrom-Json).Status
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
            $rollbackStage = 'uninstall'
            & (Join-Path $PSScriptRoot 'Uninstall.ps1') -GameRoot $installation.Root
            if ($Full) {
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
        if ($arm) { Remove-DDOwnedTree $arm }
        $rollbackStage = $null
    } catch {
        $failure = 'rollback'
        $rollbackReason = $_.Exception.Message
        if ($rollbackReason -cnotmatch '^[a-z][a-z-]{2,63}$') { $rollbackReason = $_.Exception.GetType().Name }
        Trace-DD $rollbackStage ('failed-' + $rollbackReason)
    }
    if ($failure -and $status -ne 'blocked') { $status = 'invalid' }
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
if ($status -ne 'provisional' -and ($Full -or $status -ne 'partial' -or $failure)) { throw ('Automatic scenario ' + $status + '. See the result ZIP.') }
