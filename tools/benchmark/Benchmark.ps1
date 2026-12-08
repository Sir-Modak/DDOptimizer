[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('A1', 'B', 'A2')][string]$Phase,
    [Parameter(Mandatory)][ValidateRange(1, 1000)][int]$Run,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]{1,48}$')][string]$Scenario,
    [Parameter(Mandatory)][ValidateRange(0, 4)][int]$VSync,
    [Parameter(Mandatory)][ValidateRange(-1, 1000)][int]$TargetFPS,
    [switch]$ImportComplete,
    [ValidateRange(0, 100000)][int]$ImageCount,
    [ValidateRange(0, 100000)][int]$VideoCount,
    [ValidateRange(0, 1000000)][double]$AssetMiB,
    [ValidateRange(0, 16384)][int]$Width,
    [ValidateRange(0, 16384)][int]$Height,
    [ValidateRange(0, 16)][int]$DisplayCount,
    [ValidateRange(0, 86400)][double]$ImportSeconds,
    [ValidateSet('Thumbnail', 'FPS', 'Combined')][string]$Profile = 'Thumbnail',
    [string]$GameRoot,
    [string]$ConfirmationFile,
    [string]$AutomationDirectory,
    [string]$ScenarioHash,
    [string]$MediaHash,
    [string]$ReferenceSHA256,
    [string]$ReferenceWorkloadSHA256,
    [switch]$SameWorkloadConfirmed,
    [switch]$CpuAttribution,
    [switch]$VideoProbe,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../../artifacts/benchmark')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot 'Protocol.ps1')
. (Join-Path $PSScriptRoot 'GPU.ps1')
$automated = -not [string]::IsNullOrWhiteSpace($AutomationDirectory)
$referenceRun = $automated -and $Scenario -eq 'reference-ab'
$p4 = $referenceRun -and (Test-Path -LiteralPath (Join-Path $AutomationDirectory 'performance'))
$catalogRun = $automated -and $Scenario -in @('catalog','reference-ab')
if($CpuAttribution){
    if(-not $p4 -or $Phase -ne 'B' -or -not(Test-Path -LiteralPath (Join-Path $AutomationDirectory 'cpu-profile'))){throw 'cpu-attribution-scope'}
    . (Join-Path $PSScriptRoot 'CpuAttribution.ps1')
    Initialize-DDCpuAttribution
}
if($VideoProbe -and (-not $CpuAttribution -or -not(Test-Path -LiteralPath (Join-Path $AutomationDirectory 'c11-video')))){throw 'c11-sampler-scope'}
$c4=$VideoProbe -and (Test-Path -LiteralPath (Join-Path $AutomationDirectory 'c3-standard-latency'))
$c6=$VideoProbe -and (Test-Path -LiteralPath (Join-Path $AutomationDirectory 'c6-mask'))
$c6Confirm=$c6 -and (Test-Path -LiteralPath (Join-Path $AutomationDirectory 'c6-confirm'))
$videoSampleCount=if($c4 -or $c6Confirm){12}else{6}
$videoWindows=[ordered]@{}
if($VideoProbe){foreach($n in @('c11-a1','c11-b','c11-a2','c11-c','c11-a3')){$videoWindows[$n]=[Collections.Generic.List[object]]::new()}}
$terminalWindow=if($CpuAttribution){'animated'}else{'recovery'}
$sceneSamples = @{ static = [Collections.Generic.List[object]]::new(); animated = [Collections.Generic.List[object]]::new(); recovery = [Collections.Generic.List[object]]::new() }
$scope = if ($catalogRun) { 'unknown' } else { 'synthetic-full' }
$catalogCount = $catalogVideos = $catalogImages = $focus = $steadyFocus = $null
$catalogSamples = @()
$cycleEvidence = @()
$catalogViewport = 'unknown'
$sceneFocus = 'unknown'
$catalogFocusStable = $null
$catalogFocused = $null
$sceneFocusByWindow = @{}
$focusEpoch = 0
$focusValue = $null
$referenceFocusMode = $null
if ($automated) { $ConfirmationFile = Join-Path $AutomationDirectory 'steady-ready' }
if (-not $ImportComplete -and -not $ConfirmationFile) { throw 'Confirm completed import or supply the trial confirmation file.' }
$installation = Find-DDInstallation $GameRoot
$root = $installation.Root
if (Test-DDOtherExtensions $root $ScenarioHash) { throw 'Use an installation without other plugins or patchers.' }
$loader = Get-DDLoaderState $root
if ($loader -eq 'Conflict') { throw 'Unrecognized loader state.' }
$plugin = Get-DDSafePath $root $script:DDPlugin
$pluginHash = if (Test-Path -LiteralPath $plugin -PathType Leaf) { Get-DDHash $plugin } else { 'unavailable' }
$expectsPlugin = $Phase -eq 'B' -or $automated
$hasPlugin = $pluginHash -ne 'unavailable'
if ($expectsPlugin -ne $hasPlugin -or ($expectsPlugin -and $loader -ne 'Pinned')) {
    throw 'Expected no DDOptimizer plugin for A1/A2, and the pinned loader plus 0.2.0 for B.'
}
$armed = [DateTime]::UtcNow
if ($automated) {
    $expectedSession = (Get-Process -Id $PID).SessionId
    [IO.File]::WriteAllText((Join-Path $AutomationDirectory 'sampler'), $armed.ToString('O'))
}
$p = $null
do {
    $processes = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    try {
        if ($processes.Count -gt 1) { throw 'sampler-editor-multiple' }
        if ($processes.Count) {
            $candidate = $processes[0]
            try {
                # A new Unity process can be visible before its image path is readable.
                $path = $candidate.Path
                $candidateStart = $candidate.StartTime.ToUniversalTime()
                $candidateSession = $candidate.SessionId
            } catch [System.InvalidOperationException], [System.ComponentModel.Win32Exception] {
                $path = $null
            }
            if ($path) {
                if ($path -ne $installation.Exe -or ($automated -and
                    ($candidateSession -ne $expectedSession -or $candidateStart -lt $armed))) {
                    throw 'sampler-editor-identity'
                }
                $p = $candidate
                break
            }
        }
    } finally {
        foreach ($candidate in $processes) { if ($candidate -ne $p) { $candidate.Dispose() } }
    }
    if ($automated) { Start-Sleep -Milliseconds 100 }
} while ($automated -and [DateTime]::UtcNow -lt $armed.AddSeconds(90))
if (-not $p) { throw 'sampler-editor-not-identified' }

try {
    $editorPid = $p.Id
    $processStart = $p.StartTime.ToUniversalTime()
    $log = Get-DDSafePath $root 'BepInEx/LogOutput.log'
    $p.Refresh()
    $lastCpu = $p.TotalProcessorTime.TotalSeconds
    if($CpuAttribution){
        # The existing sampler path/session/start checks are supplemented by
        # exact owned token on this process before collecting thread data.
        $token=(Split-Path -Leaf $AutomationDirectory).Substring('ddoptimizer-ab-'.Length)
        if($token -cnotmatch '^[a-f0-9]{32}$'){throw 'cpu-sampler-token'}
        $cmd=(Get-CimInstance Win32_Process -Filter ('ProcessId='+$editorPid) -OperationTimeoutSec 5 -ErrorAction Stop).CommandLine
        if($cmd -notmatch ('(?:^|\s)-ddoptimizer-scenario\s+["]?'+$token+'(?:["\s]|$)') -or $cmd -match '(?i)-ddoptimizer-(?:control|trial|no-[a-z-]+)(?=[\s"]|$)'){throw 'cpu-sampler-ownership'}
        $cpuPrior=[DDCpuAttribution]::Read($p)
    }
    $fullBegin = [DateTime]::UtcNow
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if ($ConfirmationFile -and -not $automated) { [IO.File]::WriteAllText(($ConfirmationFile + ".ready"), "") }
    $startupEnd = $importStart = $importEnd = $null
    $steps = [ordered]@{}
    $display = @()
    $boundaries = [ordered]@{}
    function Parse-DDUtc([string]$Value) {
        [datetime]::ParseExact($Value, 'O', [cultureinfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    }
    function Read-DDTime([string]$Name) {
        $path = Join-Path $AutomationDirectory $Name
        if (Test-Path -LiteralPath $path) {
            Parse-DDUtc ([IO.File]::ReadAllText($path))
        }
    }
    $previous = 0.0
    $full = New-Object 'System.Collections.Generic.List[object]'
    $stable = New-Object 'System.Collections.Generic.List[object]'
    $begin = $null
    $confirmed = if (-not $ConfirmationFile) { $fullBegin } else { $null }
    $stability = 'timeout'
    $samplingStage = 'initialization'
    $issues = [Collections.Generic.List[string]]::new()
    $readMarkers = {
        if (Test-Path -LiteralPath $log -PathType Leaf) {
            Read-DDMarkers $log | Where-Object { $_.EditorPid -eq $editorPid -and $_.Utc -ge $processStart -and
                $_.PluginSHA256 -ceq $pluginHash -and $_.GameSHA256 -ceq $installation.GameHash }
        }
    }
    $deadline = $fullBegin.AddMinutes(25)
    try {
        for ($i = 1; $i -le 300; $i++) {
            $delay = [math]::Ceiling(1000 * (5 * $i - $watch.Elapsed.TotalSeconds))
            if ($delay -gt 0) { Start-Sleep -Milliseconds ([int]$delay) }
            $samplingStage = 'process-sample'
            $p.Refresh()
            if ($p.HasExited) { throw ('editor-exited-' + $p.ExitCode.ToString('X8')) }
            if ($p.StartTime.ToUniversalTime() -ne $processStart) { throw 'editor-identity-changed' }
            $cpu = $p.TotalProcessorTime.TotalSeconds
            $now = $watch.Elapsed.TotalSeconds
            $utc = $fullBegin.AddSeconds($now)
            $interval = $now - $previous
            if ($interval -lt 3 -or $interval -gt 8 -or $cpu -lt $lastCpu) { throw 'sampling-interval-invalid' }
            $samplingStage = 'gpu-sample'
            $gpu = Get-DDGpuSample $editorPid
            $sample = [pscustomobject]@{
                Utc = $utc.ToString('O'); Seconds = [math]::Round($now, 3); IntervalSeconds = [math]::Round($interval, 3)
                CPUSeconds = $cpu
                CPUPercent = [math]::Round(100 * ($cpu - $lastCpu) / $interval / [Environment]::ProcessorCount, 3)
                RAMPrivateMiB = if ($p.PrivateMemorySize64 -gt 0) { [math]::Round($p.PrivateMemorySize64 / 1MB, 2) } else { 'unavailable' }
                WorkingSetMiB = if ($p.WorkingSet64 -gt 0) { [math]::Round($p.WorkingSet64 / 1MB, 2) } else { 'unavailable' }
                GPUDedicatedMiB = $gpu.Dedicated; GPUSharedMiB = $gpu.Shared
                GPUSource = $gpu.Source; GPUValid = $gpu.Valid; GPUReason = $gpu.Reason; GPUInstances = $gpu.Instances
            }
            if($CpuAttribution){
                $self=[Diagnostics.Process]::GetCurrentProcess()
                try{
                    $overheadStart=$self.TotalProcessorTime.Ticks
                    $snapshot=[DDCpuAttribution]::Read($p)
                    $detail=Get-DDCpuDelta $cpuPrior $snapshot
                    $detail.GPU=Get-DDCpuEngineSample $editorPid
                    $self.Refresh();$detail.ExtraSamplerTicks=[math]::Max(0,$self.TotalProcessorTime.Ticks-$overheadStart)
                    $cpuPrior=$snapshot
                    $sample|Add-Member -NotePropertyName CPUAttribution -NotePropertyValue $detail
                }finally{$self.Dispose()}
            }
            $full.Add($sample)
            if ($p4) {
                [IO.File]::AppendAllText((Join-Path $OutputDirectory ('samples-' + $Phase + '.jsonl')), ($sample | ConvertTo-Json -Depth $(if($CpuAttribution){9}else{4}) -Compress) + [Environment]::NewLine)
            }
            $lastCpu = $cpu
            $previous = $now
            $samplingStage = 'scenario-signals'
            if($VideoProbe){
                if(Test-Path -LiteralPath (Join-Path $AutomationDirectory 'error')){throw 'c11-native-scenario'}
                foreach($window in $videoWindows.Keys){
                    if($videoWindows[$window].Count -ge $videoSampleCount){continue}
                    if(($c4 -or $c6) -and $window -ne 'c11-a1'){continue}
                    $ready=Read-DDTime ($window+'-ready')
                    if($ready -and $utc.AddSeconds(-$interval) -ge $ready -and
                       ([datetime]::Parse($detail.AfterUtc).ToUniversalTime().AddSeconds(-$detail.Seconds)) -ge $ready){
                        if(($c4 -or $c6) -and -not(Test-Path -LiteralPath (Join-Path $AutomationDirectory 'c11-ablation-skipped'))){throw 'factorial-unexpected-ablation-guard'}
                        $videoWindows[$window].Add($sample)
                        if($videoWindows[$window].Count -eq $videoSampleCount){[IO.File]::WriteAllText((Join-Path $AutomationDirectory ($window+'-done')),'')}
                    }
                }
                if(Test-Path -LiteralPath (Join-Path $AutomationDirectory 'steady-ready')){$stability='stable';break}
                if($watch.Elapsed.TotalSeconds -ge 540){break}
                continue
            }
            if ($automated) {
                $failure = Join-Path $AutomationDirectory 'error'
                if (Test-Path -LiteralPath $failure) {
                    $detail = [IO.File]::ReadAllText($failure)
                    if ($detail -cmatch '^[A-Za-z0-9-]{1,80}$') { $issues.Add($detail) }
                    throw 'Scenario failed.'
                }
                if (-not $startupEnd) {
                    $startupEnd = Read-DDTime 'startup-end'
                    if ($startupEnd) {
                        if ([int][IO.File]::ReadAllText((Join-Path $AutomationDirectory 'pid')) -ne $editorPid) {
                            throw 'Scenario process mismatch.'
                        }
                        $display = [IO.File]::ReadAllText((Join-Path $AutomationDirectory 'display')).Split(' ')
                        if ($catalogRun) {
                            $settings = [IO.File]::ReadAllText((Join-Path $AutomationDirectory 'settings'))
                            if ($settings -cnotmatch '^([0-4]) (-?\d{1,5}) ([01])$') { throw 'Invalid original frame settings.' }
                            $VSync = [int]$Matches[1]
                            $TargetFPS = [int]$Matches[2]
                            $focus = $Matches[3] -eq '1'
                            [IO.File]::WriteAllText((Join-Path $AutomationDirectory 'catalog'), '')
                        } else { [IO.File]::WriteAllText((Join-Path $AutomationDirectory 'import'), '') }
                    }
                }
                if (-not $importStart) { $importStart = Read-DDTime 'import-start' }
                if (-not $importEnd) { $importEnd = Read-DDTime 'import-end' }
            }
            $focusChanged = $false
            if ($referenceRun) {
                if ($null -eq $referenceFocusMode -and (Test-Path -LiteralPath ($gatePath = Join-Path $AutomationDirectory 'focus-gate'))) {
                    $gateValue = [IO.File]::ReadAllText($gatePath)
                    if ($gateValue -cmatch '^1 ([01])$') { $referenceFocusMode = $Matches[1] }
                }
                while (Test-Path -LiteralPath ($focusPath = Join-Path $AutomationDirectory ('focus-' + ($focusEpoch + 1)))) {
                    $focusValue = [IO.File]::ReadAllText($focusPath)
                    if ($focusValue -notin @('0','1')) { throw 'Invalid reference focus record.' }
                    $focusEpoch++
                    $focusChanged = $true
                }
                if ($p4) {
                    foreach ($window in @('static','animated','recovery')) {
                        if ($sceneSamples[$window].Count -ge 12) { continue }
                        $windowStart = Read-DDTime ($window + '-ready')
                        if ($windowStart -and $utc.AddSeconds(-$interval) -ge $windowStart) {
                            $sceneSamples[$window].Add($sample)
                            if ($sceneSamples[$window].Count -eq 12) { [IO.File]::WriteAllText((Join-Path $AutomationDirectory ($window + '-done')), '') }
                        }
                    }
                } else {
                foreach ($window in @('static','animated')) {
                    if ($sceneFocusByWindow.ContainsKey($window)) { continue }
                    $windowStart = Read-DDTime ($window + '-ready')
                    if ($focusChanged -or $focusValue -cne $referenceFocusMode) { $sceneSamples[$window].Clear() }
                    if ($windowStart -and $referenceFocusMode -in @('0','1') -and $focusValue -ceq $referenceFocusMode -and -not $focusChanged -and $utc.AddSeconds(-$interval) -ge $windowStart) {
                        $sceneSamples[$window].Add($sample)
                        if ($sceneSamples[$window].Count -eq 12) {
                            $sceneFocusByWindow[$window] = $focusValue
                            [IO.File]::WriteAllText((Join-Path $AutomationDirectory ($window + '-done')), '')
                        }
                    }
                }
                if ($focusChanged -and $begin) {
                    $stable.Clear()
                    $begin = $null
                    $steadyFocus = $null
                }
                }
            }
            if (-not $confirmed -and (Test-Path -LiteralPath $ConfirmationFile -PathType Leaf)) {
                $confirmed = if ($automated) { Read-DDTime 'steady-ready' } else { (Get-Item -LiteralPath $ConfirmationFile).LastWriteTimeUtc }
                $deadline = $confirmed.AddMinutes(5)
            }

            if ($p4) {
                if ($confirmed -and $sceneSamples[$terminalWindow].Count -eq 12) {
                    $begin = (Parse-DDUtc $sceneSamples[$terminalWindow][0].Utc).AddSeconds(-$sceneSamples[$terminalWindow][0].IntervalSeconds)
                    foreach ($item in $sceneSamples[$terminalWindow]) { $stable.Add($item) }
                    $stability = 'stable'; break
                }
                if ($utc -ge $deadline) { break }
                continue
            }
            if ($begin) {
                $copy = $sample | Select-Object *
                $copy.Seconds = [math]::Round(($utc - $begin).TotalSeconds, 3)
                $stable.Add($copy)
                if ($stable.Count -eq 12) { $stability = 'stable'; break }
            } elseif ($confirmed -and ($utc - $confirmed).TotalSeconds -ge 12) {
                $ready = $false
                if ($Phase -eq 'B') {
                    try { $epoch = @(& $readMarkers) } catch { $epoch = @() }
                    if ($epoch.Count -and $epoch[-1].Features -and $epoch[-1].Features.Lazy -eq 'active') {
                        $ready = Test-DDSettled $epoch $confirmed $utc
                    } else {
                        $ready = ($utc - $confirmed).TotalSeconds -ge 15
                    }
                } elseif ($automated) {
                    $ready = $true
                } elseif ($full.Count -ge 3) {
                    $tail = @($full | Select-Object -Last 3)
                    $ram = $tail | Measure-Object RAMPrivateMiB -Minimum -Maximum
                    $load = $tail | Measure-Object CPUPercent -Minimum -Maximum
                    $ready = $ram.Minimum -gt 0 -and ($ram.Maximum - $ram.Minimum) -le [math]::Max(64, 0.05 * $ram.Maximum) -and
                        ($load.Maximum - $load.Minimum) -le [math]::Max(3, 0.5 * $load.Maximum)
                }
                if ($ready -and (-not $referenceRun -or ($referenceFocusMode -in @('0','1') -and $focusValue -ceq $referenceFocusMode))) {
                    $begin = $utc
                    if ($referenceRun) { $steadyFocus = $focusValue -eq '1' }
                }
            }
            if ($utc -ge $deadline) { break }
        }
    } catch {
        $stability = 'interrupted'
        $issues.Add('sampling-interrupted')
        $detail = $_.Exception.Message
        if ($detail -cmatch '^(editor-exited-[A-F0-9]{8}|editor-identity-changed|sampling-interval-invalid)$') {
            $issues.Add($detail)
        } else { $issues.Add('sampling-stage-' + $samplingStage) }
    }
    if($VideoProbe){
        $skipped=Test-Path -LiteralPath (Join-Path $AutomationDirectory 'c11-ablation-skipped')
        $required=if($skipped){@('c11-a1')}else{@('c11-a1','c11-b','c11-a2','c11-c','c11-a3')}
        $windows=[ordered]@{}
        foreach($key in $videoWindows.Keys){$windows[$key]=$videoWindows[$key].ToArray()}
        $valid=$stability -eq 'stable' -and (-not $c4 -or $skipped) -and @($required|Where-Object {$windows[$_].Count -ne $videoSampleCount}).Count -eq 0
        [ordered]@{Schema=1;Status=if($valid){'complete'}else{'incomplete'};AblationSkipped=$skipped;EditorPid=$editorPid;LogicalProcessors=[Environment]::ProcessorCount;
            PluginSHA256=$pluginHash;GameSHA256=$installation.GameHash;ReferenceSHA256=$ReferenceSHA256;WorkloadSHA256=$ReferenceWorkloadSHA256;AdapterSHA256=$ScenarioHash;
            Issues=$issues.ToArray();Windows=$windows}|ConvertTo-Json -Depth 11|Set-Content -LiteralPath (Join-Path $OutputDirectory 'c11-video-samples.json') -Encoding UTF8
        return
    }
    $end = if ($p4 -and $sceneSamples[$terminalWindow].Count -eq 12) { Parse-DDUtc $sceneSamples[$terminalWindow][-1].Utc } else { $fullBegin.AddSeconds($previous) }
    $samples = @($stable.ToArray())
    if (-not $begin) { $begin = $end }
    $markers = @()
    $featureValidation = $null
    if ($Phase -eq 'B' -or $automated) {
        try {
            for ($i = 0; $i -lt 7; $i++) {
                $markers = @(& $readMarkers)
                if ($stability -ne 'stable' -or @($markers | Where-Object Utc -ge $end).Count) { break }
                Start-Sleep -Seconds 1
            }
        } catch { $issues.Add('marker-read-failed') }
        if ($stability -eq 'stable' -and -not $p4) {
            try {
                $validateProfile = if ($automated -and $Phase -eq 'A1') { 'control' } else { $Profile }
                $validated = @(Confirm-DDMarkers $markers $editorPid $processStart $begin $end $installation.GameHash $pluginHash $validateProfile -ObserveActivation:($catalogRun -and $Phase -eq 'B'))
                if ($validated[-1].VSync -ne $VSync -or $validated[-1].TargetFPS -ne $TargetFPS) {
                    $issues.Add('frame-settings-mismatch')
                }
            } catch { $issues.Add($_.Exception.Message) }
            if ($markers.Count -and $markers[-1].Features.Lazy -eq 'active') {
                $during = @($markers | Where-Object { $_.Utc -ge $begin -and $_.Utc -le $end })
                $firstState = $during[0].Features
                if ($during.Count -lt 3 -or @($during | Where-Object {
                    $_.Features.Pending -ne 0 -or $_.Features.Imports.Pending -gt 0 -or
                    $_.Features.Lazy -ne 'active' -or $_.Features.Started -ne $firstState.Started -or
                    $_.Features.Completed -ne $firstState.Completed -or $_.Features.Deferred -ne $firstState.Deferred -or
                    $_.Features.Cancelled -ne $firstState.Cancelled -or $_.Features.Failed -ne $firstState.Failed -or
                    $_.Features.Evicted -ne $firstState.Evicted -or
                    $_.Features.Imports.Started -ne $firstState.Imports.Started -or
                    $_.Features.Imports.Completed -ne $firstState.Imports.Completed -or
                    $_.Features.Imports.Failed -ne $firstState.Imports.Failed }).Count) {
                    $stability = 'transient'
                }
            }
        }
        if ($ConfirmationFile -and $Phase -eq 'B') {
            $featureStart = if ($catalogRun) { $processStart } elseif ($automated -and $importStart) { $importStart } else { $fullBegin }
            $featureValidation = Get-DDTrialFeatures $markers $featureStart -Catalog:$catalogRun
            if (-not $catalogRun) {
                foreach ($name in $featureValidation.Keys) {
                    if (-not $featureValidation[$name].Valid) { $issues.Add($name + ':' + $featureValidation[$name].Reason) }
                }
            }
        }
    }
    try {
        $p.Refresh()
        if ($p.HasExited -or $p.StartTime.ToUniversalTime() -ne $processStart -or
            (Get-DDHash $installation.Assembly) -ne $installation.GameHash -or (Get-DDLoaderState $root) -ne $loader -or
            (Test-DDOtherExtensions $root $ScenarioHash)) { $issues.Add('editor-installation-or-loader-changed') }
        if ((($Phase -eq 'B' -or $automated) -and (Get-DDHash $plugin) -ne $pluginHash) -or
            ($Phase -ne 'B' -and -not $automated -and (Test-Path -LiteralPath $plugin))) { $issues.Add('plugin-state-changed') }
    } catch { $issues.Add('installation-recheck-failed') }
    if ($automated) {
        $names = if ($catalogRun) {
            @('startup-end', 'catalog-start', 'catalog-ready', 'scroll-away-1', 'offscreen-1', 'scroll-return-1',
                'scroll-away-2', 'offscreen-2', 'scroll-return-2', 'steady-ready')
        } else {
            @('startup-end', 'import-start', 'import-end', 'first-frame', 'playback', 'alpha-playback',
                'alpha-thumbnail', 'scroll-return', 'reimport', 'steady-ready')
        }
        if ($referenceRun) {
            $names += @('static-ready','static-end','animated-ready','animated-end','animated-transition-1',
                'animated-verified-1','static-transition-1','static-verified-1','animated-transition-2','animated-verified-2',
                'static-transition-2','static-verified-2')
        }
        if ($p4) { $names += @('catalog-end','recovery-ready','recovery-end') }
        if($CpuAttribution){$names=@($names|Where-Object {$_ -notmatch '^recovery-|^static-(transition|verified)-|^animated-(transition|verified)-2$'})}
        foreach ($name in $names) {
            $time = Read-DDTime $name
            if ($time) {
                $steps[$name] = $time.ToString('O')
                $near = @($full | Where-Object { (Parse-DDUtc $_.Utc) -ge $time } | Select-Object -First 1)
                if ($near.Count -and ((Parse-DDUtc $near[0].Utc) - $time).TotalSeconds -le 8) {
                    $boundaries[$name] = $near[0]
                } else { $boundaries[$name] = 'unavailable' }
            } elseif (-not $catalogRun -or $name -in @('startup-end','steady-ready')) { $issues.Add('missing-' + $name) }
        }
        if ($catalogRun) {
            $steadyFocusPath = Join-Path $AutomationDirectory 'steady-focus'
            if (-not $referenceRun -and (Test-Path -LiteralPath $steadyFocusPath)) {
                $steadyFocusValue = [IO.File]::ReadAllText($steadyFocusPath)
                if ($steadyFocusValue -in @('0', '1')) { $steadyFocus = $steadyFocusValue -eq '1' }
            }
            $manifestPath = Join-Path $AutomationDirectory 'catalog-manifest'
            $scopePath = Join-Path $AutomationDirectory 'catalog-scope'
            if (Test-Path -LiteralPath $manifestPath) {
                $manifest = [IO.File]::ReadAllText($manifestPath)
                if ($manifest -cmatch '^([A-F0-9]{64}) (\d{1,8}) (\d{1,8}) (\d{1,8})$') {
                    $MediaHash = $Matches[1]; $catalogCount = [int]$Matches[2]
                    $catalogVideos = [int]$Matches[3]; $catalogImages = [int]$Matches[4]
                }
            }
            if (Test-Path -LiteralPath $scopePath) {
                $scopeValue = [IO.File]::ReadAllText($scopePath)
                if ($scopeValue -eq 'catalog-scroll') { $scope = $scopeValue }
            }
            if ($scope -eq 'catalog-scroll') {
                $viewportPath = Join-Path $AutomationDirectory 'catalog-viewport'
                if (Test-Path -LiteralPath $viewportPath) {
                    $value = [IO.File]::ReadAllText($viewportPath)
                    if ($value -cmatch '^[A-F0-9]{64} \d{1,8}$') { $catalogViewport = $value }
                }
                foreach ($cycle in 1..2) {
                    $cyclePath = Join-Path $AutomationDirectory ('cycle-' + $cycle)
                    if (Test-Path -LiteralPath $cyclePath) {
                        $bits = [IO.File]::ReadAllText($cyclePath)
                        if ($bits -cmatch '^([01]) ([01]) ([01])$') {
                            $cycleEvidence += [pscustomobject]@{ Cycle = $cycle; InitiallyGenerated = $Matches[1] -eq '1'
                                Released = $Matches[2] -eq '1'; GeneratedOnReturn = $Matches[3] -eq '1' }
                        }
                    }
                }
                if ($cycleEvidence.Count -ne 2 -or $catalogViewport -eq 'unknown' -or
                    @($names | Where-Object { -not $steps.Contains($_) }).Count) {
                    $issues.Add('missing-catalog-scroll-evidence')
                }
            }
            if ($startupEnd -le $processStart -or $MediaHash -cnotmatch '^[A-F0-9]{64}$' -or
                $display.Count -ne 3 -or $scope -ne 'catalog-scroll' -or $null -eq $focus -or (-not $p4 -and $null -eq $steadyFocus)) { $issues.Add('scenario-boundaries-invalid') }
        } else {
            $firstFramePath = Join-Path $AutomationDirectory 'first-frame-evidence'
            if ((Test-Path -LiteralPath $firstFramePath) -and [IO.File]::ReadAllText($firstFramePath) -eq 'generated-placeholder') {
                $steps['first-frame-evidence'] = 'generated-placeholder'
            } else {
                $steps['first-frame-evidence'] = 'not-observed'
                $issues.Add('first-frame-placeholder-not-observed')
            }
            $offscreen = Join-Path $AutomationDirectory 'offscreen-preview'
            if (Test-Path -LiteralPath $offscreen) { $steps['offscreen-preview'] = [IO.File]::ReadAllText($offscreen) }
            $expected = if ($Phase -eq 'B') { 'released' } else { 'resident' }
            if ($steps['offscreen-preview'] -ne $expected) { $issues.Add('offscreen-preview-' + $expected + '-unconfirmed') }
            if ($startupEnd -le $processStart -or $importStart -le $startupEnd -or $importEnd -lt $importStart -or
                $MediaHash -cnotmatch '^[A-F0-9]{64}$' -or $display.Count -ne 3) { $issues.Add('scenario-boundaries-invalid') }
        }
    }
    if ($catalogRun -and (Test-Path -LiteralPath (Join-Path $AutomationDirectory 'error')) -and
        -not $issues.Contains('sampling-interrupted')) { $issues.Add('catalog-interrupted') }
    if ($referenceRun) {
        $catalogFocusPath = Join-Path $AutomationDirectory 'catalog-focus'
        if (Test-Path -LiteralPath $catalogFocusPath -PathType Leaf) {
            $catalogFocusRecord = [IO.File]::ReadAllText($catalogFocusPath)
            if ($catalogFocusRecord -cmatch '^([01]) ([01])$') {
                $catalogFocusStable = $Matches[1] -eq '1'
                if ($catalogFocusStable) { $catalogFocused = $Matches[2] -eq '1' }
            } elseif ($catalogFocusRecord -ceq '1') {
                $catalogFocusStable = $true
                $catalogFocused = $false
            } else { $catalogFocusStable = $false }
        }
        if (-not $p4) {
        if ($referenceFocusMode -notin @('0','1') -or $catalogFocusStable -ne $true -or
            $null -eq $catalogFocused -or $catalogFocused -ne ($referenceFocusMode -eq '1')) { $issues.Add('reference-focus-gate-unverified') }
        if ($sceneFocusByWindow.Count -eq 2) {
            $sceneFocus = "$($sceneFocusByWindow.static) $($sceneFocusByWindow.animated)"
        } else { $issues.Add('reference-window-focus-unknown') }
        }
        if ($ReferenceSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $ReferenceWorkloadSHA256 -cnotmatch '^[A-F0-9]{64}$' -or
            $sceneSamples.static.Count -ne 12 -or $sceneSamples.animated.Count -ne 12 -or ($p4 -and -not $CpuAttribution -and $sceneSamples.recovery.Count -ne 12) -or
            @($names | Where-Object { -not $steps.Contains($_) }).Count) { $issues.Add('reference-window-incomplete') }
        if ($Phase -eq 'B' -and @($cycleEvidence | Where-Object { -not $_.Released -or -not $_.GeneratedOnReturn }).Count) {
            $issues.Add('reference-eviction-not-confirmed')
        }
        if (-not $p4 -and $Phase -eq 'B' -and (!$featureValidation -or @($featureValidation.Values | Where-Object { -not $_.Valid }).Count)) {
            $issues.Add('reference-feature-not-verified')
        }
    }
    if ($stability -ne 'stable') { $issues.Add('measurement-' + $stability) }
    if ($ConfirmationFile -and -not $SameWorkloadConfirmed) { $issues.Add('workload-not-confirmed') }
    $status = if ($issues.Count -eq 0) { 'valid' }
        elseif (-not $referenceRun -and $stability -eq 'stable' -and $featureValidation -and @($featureValidation.Values | Where-Object Valid).Count) { 'partial' }
        else { 'invalid' }
    $activity = $null
    $launchUtc = $null
    $startupSamples = @()
    $importSamples = @()
    if ($automated) {
        $activity = [ordered]@{
            Startup = (Get-DDActivityDelta $markers $processStart $startupEnd)
            Import = (Get-DDActivityDelta $markers $importStart $importEnd)
            Actions = (Get-DDActivityDelta $markers $importEnd $confirmed)
            Steady = (Get-DDActivityDelta $markers $begin $end)
        }
        $launchTime = Read-DDTime 'launch'
        if ($launchTime) { $launchUtc = $launchTime.ToString('O') }
        if ($startupEnd) {
            $startupSamples = @($full | Where-Object { (Parse-DDUtc $_.Utc) -le $startupEnd })
        }
        if ($importEnd -and $importStart) {
            $importSamples = @($full | Where-Object {
                $sampleUtc = Parse-DDUtc $_.Utc
                $sampleUtc -le $importEnd -and $sampleUtc.AddSeconds(-1 * $_.IntervalSeconds) -ge $importStart
            })
        }
    } elseif ($confirmed) {
        $importSamples = @($full | Where-Object { (Parse-DDUtc $_.Utc) -le $confirmed })
    }
    $catalogWindows = [ordered]@{}
    if ($catalogRun -and $scope -eq 'catalog-scroll' -and $steps.Contains('catalog-ready')) {
        $firstCatalog = Parse-DDUtc $steps[$(if ($p4) { 'catalog-start' } else { 'catalog-ready' })]
        $catalogEnd = if ($p4 -and $steps['catalog-end']) { Parse-DDUtc $steps['catalog-end'] } elseif ($steps['scroll-return-2']) { Parse-DDUtc $steps['scroll-return-2'] }
        if ($catalogEnd) {
            $catalogSamples = @($full | Where-Object {
                $sampleUtc = Parse-DDUtc $_.Utc
                $sampleUtc -le $catalogEnd -and $sampleUtc.AddSeconds(-1 * $_.IntervalSeconds) -ge $firstCatalog
            })
        }
        foreach ($cycle in 1..2) {
            $away = $steps['scroll-away-' + $cycle]
            $off = $steps['offscreen-' + $cycle]
            $back = $steps['scroll-return-' + $cycle]
            if ($away -and $off -and $back) {
                $awayUtc = Parse-DDUtc $away; $offUtc = Parse-DDUtc $off; $backUtc = Parse-DDUtc $back
                $catalogWindows['Offscreen' + $cycle] = @($full | Where-Object {
                    $t = Parse-DDUtc $_.Utc; $t -le $offUtc -and $t.AddSeconds(-1 * $_.IntervalSeconds) -ge $awayUtc
                })
                $catalogWindows['Returned' + $cycle] = @($full | Where-Object {
                    $t = Parse-DDUtc $_.Utc; $t -le $backUtc -and $t.AddSeconds(-1 * $_.IntervalSeconds) -ge $offUtc
                })
            }
        }
    }
    $startupSeconds = if ($startupEnd) { ($startupEnd - $processStart).TotalSeconds } else { 'unknown' }
    $importEvidence = 'unavailable'
    if ($automated -and $importEnd) { $importEvidence = 'harness-callbacks' }
    elseif ($Phase -eq 'B' -and $featureValidation -and $featureValidation.Lazy.Valid) { $importEvidence = 'operator-and-plugin' }
    elseif ($confirmed) { $importEvidence = 'operator-and-process' }
    $offscreenSamples = @((@($catalogWindows['Offscreen1']) + @($catalogWindows['Offscreen2'])) | Where-Object { $_ })
    $returnedSamples = @((@($catalogWindows['Returned1']) + @($catalogWindows['Returned2'])) | Where-Object { $_ })
    $notTested = if ($catalogRun) { @('import','drag','scene-first-frame','scene-geometry','reimport','alpha','playback') }
        else { @('scene-alpha-compositing') }
    if ($referenceRun) { $notTested = @('manual-drag','reimport','scene-alpha-compositing','webp-compatibility') }
    if ($catalogRun -and $scope -ne 'catalog-scroll') { $notTested += @('catalog-scroll','thumbnail-eviction','thumbnail-regeneration') }
    $report = [ordered]@{
        Schema = 3; CPUAttribution = [bool]$CpuAttribution; PerformanceVersion = if ($p4) { 1 } else { 0 }; Phase = $Phase; Run = $Run; Scenario = $Scenario; Profile = $Profile; ImportComplete = (-not $catalogRun -and $null -ne $confirmed)
        SteamBuildId = $installation.BuildId; GameSHA256 = $installation.GameHash; Loader = $loader; PluginSHA256 = $pluginHash
        EditorPid = $editorPid; ProcessStartUtc = $processStart.ToString('O'); BeginUtc = $begin.ToString('O'); EndUtc = $end.ToString('O')
        LogicalProcessors = [Environment]::ProcessorCount; VSync = $VSync; TargetFPS = $TargetFPS
        SettingsEvidence = if ($automated) { 'harness' } elseif ($Phase -eq 'B') { 'plugin' } else { 'operator' }
        Control = if ($automated) { 'same-loader-and-harness' } else { 'legacy' }
        ScenarioSHA256 = $ScenarioHash; StepEvidence = $steps; BoundaryCounters = $boundaries
        ReferenceSHA256 = $ReferenceSHA256; ReferenceWorkloadSHA256 = $ReferenceWorkloadSHA256
        StaticSamples = $sceneSamples.static.ToArray(); AnimatedSamples = $sceneSamples.animated.ToArray()
        RecoverySamples = $sceneSamples.recovery.ToArray()
        ReferenceFocusChanges = if ($referenceRun) { [Math]::Max(0, $focusEpoch - 1) } else { $null }
        CatalogSamples = $catalogSamples; CatalogWindows = $catalogWindows; CatalogCycles = $cycleEvidence
        OffscreenSamples = $offscreenSamples; ReturnedSamples = $returnedSamples
        Activity = $activity; LaunchUtc = $launchUtc; StartupSamples = $startupSamples
        StartupSeconds = $startupSeconds
        Stability = $stability; ValidationStatus = $status; ValidationIssues = $issues.ToArray(); FeatureValidation = $featureValidation
        ImportEvidence = if ($catalogRun) { 'not-tested' } else { $importEvidence }
        NotTested = $notTested
        OperatorConfirmedUtc = if ($confirmed) { $confirmed.ToString('O') } else { 'unavailable' }
        FullBeginUtc = $fullBegin.ToString('O'); FullSamples = $full.ToArray(); Samples = $samples; Markers = $markers
        ImportSamples = $importSamples
        Workload = [ordered]@{
            SameInBothArms = if ($automated) { 'manifest-verified' } elseif ($SameWorkloadConfirmed) { 'operator-confirmed' } else { 'unknown' }
            MediaSHA256 = $MediaHash; DisplayGeometry = $display -join ' '
            Scope = $scope; Items = $catalogCount; Focused = $focus; CatalogFocusStable = $catalogFocusStable; CatalogFocused = $catalogFocused
            SteadyFocused = $steadyFocus; SceneFocus = $sceneFocus; Viewport = $catalogViewport
            Images = if ($catalogRun) { $catalogImages } elseif ($PSBoundParameters.ContainsKey('ImageCount')) { $ImageCount } else { 'unknown' }
            Videos = if ($catalogRun) { $catalogVideos } elseif ($PSBoundParameters.ContainsKey('VideoCount')) { $VideoCount } else { 'unknown' }
            AssetMiB = if ($AssetMiB) { $AssetMiB } else { 'unknown' }
            Width = if ($Width) { $Width } else { 'unknown' }
            Height = if ($Height) { $Height } else { 'unknown' }
            Displays = if ($DisplayCount) { $DisplayCount } else { 'unknown' }
            ImportSeconds = if ($catalogRun) { 'not-tested' } elseif ($importEnd -and $importStart) { ($importEnd - $importStart).TotalSeconds } elseif ($ImportSeconds) { $ImportSeconds } elseif ($confirmed -and $ConfirmationFile) {
                [math]::Round(($confirmed - $fullBegin).TotalSeconds, 1)
            } else { 'unavailable' }
        }
        ObservedFPS = if ($Phase -eq 'B' -or $automated) { @($markers | Where-Object { $_.Utc -gt $begin -and $_.Utc -le $end } | ForEach-Object MeasuredFPS) } else { 'unavailable' }
    }
    [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)) | Out-Null
    $filename = Join-Path $OutputDirectory ("$Scenario-$Profile-$Run-$Phase.json")
    $data = [Text.Encoding]::UTF8.GetBytes(($report | ConvertTo-Json -Depth $(if($CpuAttribution){10}else{6})))
    $output = [IO.File]::Open($filename, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $output.Write($data, 0, $data.Length) } finally { $output.Dispose() }
    Write-Host ('Saved ' + [IO.Path]::GetFileName($filename))
    if ($status -ne 'valid') {
        Write-Warning ('Measurement ' + $status + '. See ValidationIssues in the saved report.')
        if (-not $ConfirmationFile) { throw 'Benchmark validation failed. See the saved report.' }
    }
} finally { $p.Dispose() }
