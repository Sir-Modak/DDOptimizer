[CmdletBinding()]
param([string]$GameRoot, [string]$BepInExZip, [string]$ResultsDirectory = (Join-Path $PSScriptRoot '..'))
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem
$output = Join-Path ([IO.Path]::GetFullPath($ResultsDirectory)) ('results-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8))
[void][IO.Directory]::CreateDirectory($output)
$stage = 'isolated-profile'
$journal = [Collections.Generic.List[object]]::new()
$installed = $false
$owned = $null
$arm = $null
$status = 'blocked'
$failure = $null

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

function Find-DDTrialProcess([string]$Token, [datetime]$After) {
    foreach ($process in @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)) {
        try {
            if ($process.Path -cne $installation.Exe -or $process.SessionId -ne $session -or
                $process.StartTime.ToUniversalTime() -lt $After) { continue }
            $command = (Get-CimInstance Win32_Process -Filter ('ProcessId=' + $process.Id)).CommandLine
            if ($command -match ('(?:^|\s)-ddoptimizer-scenario\s+["]?' + $Token + '(?:["\s]|$)')) { return $process.Id }
        } finally { $process.Dispose() }
    }
}

function Stop-DDTrial([string]$Directory, [string]$Token, [datetime]$After) {
    $processId = Find-DDTrialProcess $Token $After
    if (-not $processId) {
        if (@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count) { throw 'Unowned editor must stay open.' }
        return
    }
    $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
    if (-not $process) { return }
    try {
        [IO.File]::WriteAllText((Join-Path $Directory 'quit'), '')
        if (-not $process.WaitForExit(3000)) { [void]$process.CloseMainWindow() }
        if (-not $process.WaitForExit(20000)) { throw 'Owned editor did not close normally.' }
    } finally { $process.Dispose() }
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
    # Dedicated runner/profile provisioning sets this for its own account. A normal user
    # session is deliberately ineligible even if this editor happens to be closed.
    if (-not [Environment]::UserInteractive -or $env:DDOPTIMIZER_ISOLATED_SID -cne $identity.User.Value) {
        throw 'No explicitly provisioned isolated interactive Windows profile.'
    }
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'The test must run non-elevated.' }
    $stage = 'clean-installation'
    $installation = Find-DDInstallation $GameRoot
    Assert-DDEditorClosed $installation.Root
    if (@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -or
        (Get-DDLoaderState $installation.Root) -ne 'Absent' -or
        (Test-Path -LiteralPath (Get-DDSafePath $installation.Root 'BepInEx')) -or
        (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDJournal))) { throw 'Expected a clean isolated installation.' }
    $stage = 'steam-session'
    $session = (Get-Process -Id $PID).SessionId
    $client = @(Get-Process -Name steam -ErrorAction SilentlyContinue | Where-Object SessionId -eq $session)
    if ($client.Count -ne 1 -or -not $client[0].Path -or
        -not (Get-ItemProperty -LiteralPath 'HKCU:/Software/Valve/Steam/ActiveProcess' -Name ActiveUser -ErrorAction SilentlyContinue).ActiveUser) {
        throw 'Expected Steam signed in within the isolated session.'
    }
    $steam = $client[0].Path
    $client[0].Dispose()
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

    $stage = 'package'
    $package = Split-Path -Parent $PSScriptRoot
    $fixtures = Join-Path $package 'tools/benchmark/fixtures'
    $adapter = Join-Path $package 'tools/benchmark/DDScenario.dll'
    $proof = Get-Content -LiteralPath (Join-Path $package 'tools/benchmark/scenario.json') -Raw | ConvertFrom-Json
    if ((Get-DDHash $adapter) -cne $proof.ScenarioSHA256) { throw 'Scenario hash mismatch.' }
    foreach ($name in @('alpha.png','alpha.webm','video.mp4')) {
        if ((Get-DDHash (Join-Path $fixtures $name)) -cne $proof.Media.$name) { throw 'Fixture hash mismatch.' }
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
            $installed = $transaction.OwnsLoader -and $transaction.PluginSHA256 -ceq $build.PluginSHA256
        }
        throw
    }
    [IO.File]::Copy($adapter, $adapterPath, $false)
    Trace-DD 'installation' 'test-installation-verified'
    $status = 'invalid'
    foreach ($phase in @('A1', 'B')) {
        $stage = 'prepare-' + $phase
        $token = [guid]::NewGuid().ToString('N')
        $arm = Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-ab-' + $token)
        if (Test-Path -LiteralPath $arm) { throw 'Temporary directory exists.' }
        $media = New-DDTrialMedia (Join-Path $arm 'media')
        $manifest = $media | ConvertTo-Json -Depth 3 -Compress
        $manifestFile = Join-Path $output 'manifest.json'
        if ($phase -eq 'A1') { [IO.File]::WriteAllText($manifestFile, $manifest) }
        elseif ([IO.File]::ReadAllText($manifestFile) -cne $manifest) { throw 'Workload changed between arms.' }
        $total = ($media | ForEach-Object { $_.Bytes } | Measure-Object -Sum).Sum
        [IO.File]::WriteAllText((Join-Path $arm 'permit'), '')
        $params = @{ GameRoot = $installation.Root; Run = 1; Scenario = 'auto'; Profile = 'Thumbnail'; VSync = 1; TargetFPS = -1
            OutputDirectory = $output; AutomationDirectory = $arm; ScenarioHash = $proof.ScenarioSHA256; MediaHash = Get-DDHash $manifestFile
            VideoCount = 49; ImageCount = 1; AssetMiB = $total / 1MB; SameWorkloadConfirmed = $true }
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
            $launch = [DateTime]::UtcNow
            $stage = 'trial-' + $phase
            $owned = @{ Directory = $arm; Token = $token; After = $launch }
            [IO.File]::WriteAllText((Join-Path $arm 'launch'), $launch.ToString('O'))
            $mode = if ($phase -eq 'A1') { '-ddoptimizer-control' } else { '-ddoptimizer-trial' }
            Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430',$mode,'-ddoptimizer-scenario',$token,
                '-screen-width','1280','-screen-height','720','-screen-fullscreen','0')
            Trace-DD $stage 'started'
            $finished = Wait-Job $job -Timeout 330
            if (-not $finished) { throw 'Scenario timed out.' }
            Receive-Job $job -ErrorAction Stop
            if ($job.State -ne 'Completed') { throw 'Sampler failed.' }
            Trace-DD $stage 'report-saved'
        } finally {
            if ($job.State -in @('Running', 'NotStarted')) { Stop-Job $job }
            Remove-Job $job -Force
            if ($owned) { Stop-DDTrial @owned; $owned = $null }
            Reset-DDTrialState
            Remove-DDOwnedTree (Get-DDSafePath $installation.Root 'BepInEx/cache')
            Remove-DDOwnedTree $arm
            $arm = $null
        }
    }

    $stage = 'comparison'
    $reports = @(Join-Path $output 'auto-Thumbnail-1-A1.json'; Join-Path $output 'auto-Thumbnail-1-B.json')
    $comparison = Join-Path $output 'comparison.json'
    & (Join-Path $package 'tools/benchmark/Compare.ps1') -Pair -Report $reports -Output $comparison
    $status = (Get-Content -LiteralPath $comparison -Raw | ConvertFrom-Json).Status
} catch {
    $failure = $stage
    Trace-DD $stage ('failed-' + $_.Exception.GetType().Name)
} finally {
    try {
        if ($owned) { Stop-DDTrial @owned; $owned = $null }
        if ($installed) {
            if (Test-Path -LiteralPath $adapterPath -PathType Leaf) {
                if ((Get-DDHash $adapterPath) -cne $proof.ScenarioSHA256) { throw 'Unexpected adapter change.' }
                Remove-Item -LiteralPath $adapterPath -Force
            }
            & (Join-Path $PSScriptRoot 'Uninstall.ps1') -GameRoot $installation.Root
            Reset-DDTrialState
            # This directory did not exist before the test and contains only this test's loader data.
            if (Test-DDOtherExtensions $installation.Root) { throw 'Unexpected test installation contents.' }
            Remove-DDOwnedTree (Get-DDSafePath $installation.Root 'BepInEx')
            if ((Get-DDLoaderState $installation.Root) -ne 'Absent' -or
                (Test-Path -LiteralPath $data) -or (Test-Path -LiteralPath $prefs) -or
                (Get-DDHash $installation.Assembly) -cne $installation.GameHash) { throw 'Rollback verification failed.' }
            Trace-DD 'rollback' 'verified'
        }
        if ($arm) { Remove-DDOwnedTree $arm }
    } catch {
        $failure = 'rollback'
        Trace-DD 'rollback' ('failed-' + $_.Exception.GetType().Name)
    }
    if ($failure -and $status -ne 'blocked') { $status = 'invalid' }
    if (-not (Test-Path -LiteralPath (Join-Path $output 'comparison.json'))) {
        [ordered]@{ Status = $status; FailureStage = $failure } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output 'comparison.json') -Encoding UTF8
    }
    [ordered]@{ Status = $status; FailureStage = $failure; Steps = $journal.ToArray() } |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $output 'execution.json') -Encoding UTF8
    $zip = $output + '.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($output, $zip)
    Remove-DDOwnedTree $output
    Write-Host ('Result: ' + $status + ' · ' + $zip)
}
if ($status -eq 'blocked') { throw ('Automatic scenario blocked at ' + $failure + '. See execution.json in the result ZIP.') }
if ($status -ne 'provisional') { throw ('Automatic scenario ' + $status + '. See the result ZIP.') }
