[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory,[switch]$Edit,[switch]$BindingProbe,[switch]$Control,[switch]$ColdOnly,[string]$PreparedAdapter,[switch]$CpuProfile,[string]$PreparedAdapterSHA256,[switch]$VideoProbe,[ValidateSet('None','A','B')][string]$C4Arm='None',[ValidateSet('None','0000','1000','0010','1010')][string]$C6Mask='None',[switch]$C6Confirm)
$c4=$C4Arm -ne 'None'
$c6=$C6Mask -ne 'None'
if(($c6 -and ($c4 -or -not $VideoProbe)) -or ($C6Confirm -and -not $c6)){throw 'c6-reference-scope'}
if($c4 -and (-not $VideoProbe -or $PreparedAdapterSHA256 -cne '8FD3EB222671E8C28D5DF21D974A2FAC409D3DBDD847B988AB299241701AF102')){throw 'c4-reference-scope'}
if($VideoProbe){$CpuProfile=$true}
if($Control -and -not $BindingProbe){throw 'reference-control-scope'}
if($ColdOnly -and (-not $BindingProbe -or $Control)){throw 'reference-cold-scope'}
if($BindingProbe){$Edit=$true}
if($CpuProfile -and ($Edit -or $BindingProbe -or $Control -or -not $PreparedAdapter -or $PreparedAdapterSHA256 -cnotmatch '^[A-F0-9]{64}$')){throw 'reference-cpu-scope'}
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/LaunchEvidence.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/MonitorProtocol.ps1')
$repo=Split-Path -Parent $PSScriptRoot
$pluginHash='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'
$adapterHash=$null
if($c4){$pluginHash='6D49B7711657ED6DD71160088A3B7F740F6F4B56F67C7099B8FF1D09E9BEBEA7'}
$storyHash='50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702'
$workloadHash='F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63'
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$r=[ordered]@{Schema=1;Status='blocked';Stage='preflight';Requested=$false;RuntimeSHA256=$pluginHash;AdapterSHA256=$adapterHash;RuntimeRebuilt=$false;AdapterRebuilt=$false;AdapterInstalled=$false;AdapterRemoved=$false;ProfileRollback='not-claimed';Scope='owned-reference-copy';ExternalImport='not-run';PixelAlpha='not-tested';Grid='not-tested';NewSaveReopen='not-tested';CloseOutcome='not-requested';Issues=@();Signals=[ordered]@{};ReferenceEvidence=@()}
$arm=$null;$adapter=$null;$job=$null;$observation=$null;$launch=$null;$ownedPid=0;$adapterInstalled=$false;$root=$null;$dataRoot=$null;$idle=$null;$request=[ordered]@{Status='not-requested';Returned=$false}
if($Edit){$r.Scope='owned-reference-edit';$r.ExternalImport='not-tested-shared-write-set';$r.RegisteredDrag='not-tested';$r.Transform='not-tested'}
if($BindingProbe){$r.Scope='preserved-archive-binding';$r.Control=[bool]$Control;$r.ColdOnly=[bool]$ColdOnly;$r.RegisteredDrag='previously-accepted';$r.Transform='previously-accepted'}
if($CpuProfile){$r.Scope='C1-cpu-attribution';$r.Ablation='not-run';$r.Profile='unchanged-ordinary-0.2.0'}
if($VideoProbe){$r.Scope='C1.1-video-path';$r.Ablation='conditional-owned-silent-video-only'}
if($c4){$r.Scope='C4-standard-latency';$r.Arm=$C4Arm}
if($c6){$r.Scope='C6-owned-factorial';$r.Mask=$C6Mask;$r.Confirm=[bool]$C6Confirm}
$cleanupSafe=$false;$scopeHealthy=$false;$cfgHash=$null;$sourceStory=$null
function Assert-ReferenceRecoveryClear {
    Assert-DDDirectoryTree $dataRoot
    $item=$null
    try{$item=Get-Item -LiteralPath $dataRoot -Force -ErrorAction Stop}catch [System.Management.Automation.ItemNotFoundException]{}
    if($item){
        if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'reference-profile-invalid'}
        if(@(Get-ChildItem -LiteralPath $dataRoot -Directory -Filter 'SaveFile_*' -Force -ErrorAction Stop).Count){throw 'reference-existing-recovery'}
    }
}
function Assert-ReferenceInstall([bool]$AllowAdapter){
    Assert-DDEditorClosed $root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'reference-editor-active'}
    if((Read-DDJournal $root).PluginSHA256 -cne $pluginHash -or (Get-DDHash (Get-DDSafePath $root $script:DDPlugin)) -cne $pluginHash -or
       (Get-DDLoaderState $root) -ne 'Pinned' -or (Get-DDHash $installation.Assembly) -cne $installation.GameHash -or
       (Test-DDOtherExtensions $root $(if($AllowAdapter){$adapterHash}else{''}))){throw 'reference-installation-conflict'}
    $record=Read-DDJournal $root
    $stage=Get-DDSafePath $root $record.Stage
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($record.Stage+'/ready')) -PathType Leaf) -or
       @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1 -or (Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock'))){throw 'reference-installation-recovery'}
}
function Test-OwnedCommand {
    if(-not $observation.Handle -or $observation.Exited -or $observation.ForeignObserved -or $observation.IdentityUnknown){return $false}
    $p=$observation.Handle
    try{
        $cmd=(Get-CimInstance Win32_Process -Filter ('ProcessId='+$p.Id) -OperationTimeoutSec 5 -ErrorAction Stop).CommandLine
        $hasControl=$cmd -match '(?i)-ddoptimizer-control(?=[\s"]|$)'
        return ($hasControl -eq [bool]$Control -and -not $p.HasExited -and $p.Path -eq $installation.Exe -and $p.SessionId -eq $session -and
            $p.StartTime.ToUniversalTime() -ge $launch -and $cmd -match ('(?:^|\s)-ddoptimizer-scenario\s+["]?'+$token+'(?:["\s]|$)') -and
            $cmd -notmatch '(?i)-ddoptimizer-(?:trial|no-[a-z-]+)(?=[\s"]|$)')
    }catch{return $false}
}
function Read-ReferenceSignals {
    $names=@('startup-end','catalog-start','catalog-ready','scroll-away-1','offscreen-1','scroll-return-1','scroll-away-2','offscreen-2','scroll-return-2','catalog-end','static-ready','static-end','animated-transition-1','animated-verified-1','animated-ready','animated-end','static-transition-1','static-verified-1','animated-transition-2','animated-verified-2','static-transition-2','static-verified-2','recovery-ready','recovery-end','steady-ready','catalog-manifest','catalog-viewport','catalog-focus','catalog-scope','cycle-1','cycle-2','display','settings','focus-gate','smoke-manifest','error','error-stack')
    if($CpuProfile){$names+=@('cpu-catalog-after')}
    if($c4){$names+=@('c3-scope')}
    if($c6){$names+=@('c6-scope','c6-gate-before','c6-gate-after')}
    $names+=@(foreach($n in @('catalog','static','animated','recovery')){'smoke-render-'+$n;'smoke-view-'+$n;'p4-window-'+$n;'p4-fps-'+$n})
    if($Edit){$names=@('startup-end','error','error-stack','edit-drag','edit-before','edit-after','edit-geometry-initial','edit-story-saved','edit-campaign-saved','edit-archive-sha256','edit-reopened','edit-geometry-reopened','edit-grid-types','edit-grid-initial','edit-grid-reopened','edit-grid-pixels','edit-grid-error','edit-grid-config-error','edit-grid-persistence-error','edit-persisted','edit-ready')}
    if($BindingProbe){$names+=@('probe-mode','probe-cold-binding','probe-warm-binding','probe-cold-error','probe-warm-error','probe-cold-render','probe-warm-render','probe-cold-render-error','probe-warm-render-error','probe-grid-stamp','edit-render-cold','edit-render-warm')}
    if($Edit){
        # Allow only fixed labels and numeric prop IDs; do not export raw archive,
        # paths, arbitrary filenames or Unity logs.
        $names+=@(Get-ChildItem -LiteralPath $arm -File -ErrorAction Stop|Where-Object {
            $_.Name -cmatch '^edit-(?:(?:serialized-(?:before|saved|reopened|cold|warm)|verified-(?:before|reopened|cold|warm))-(?:ship|leviathan|static-background)-\d+|live-(?:before|reopened|cold|warm)-(?:ok|failed)(?:-(?:ship|leviathan|static-background)-\d+)?|native-ids-(?:before|reopened|cold|warm)-(?:ok|failed)|render)$'
        }|Select-Object -ExpandProperty Name)
    }
    foreach($name in $names){
        $p=Join-Path $arm $name
        if(-not(Test-Path -LiteralPath $p -PathType Leaf)){continue}
        $item=Get-Item -LiteralPath $p -Force
        if($item.Length -gt 12000 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){continue}
        $v=[IO.File]::ReadAllText($p)
        if($v -cmatch '^[A-Za-z0-9 ._:|+<>-]{1,12000}$'){$r.Signals[$name]=$v}
    }
    $p=Join-Path $arm 'reference-evidence'
    if(Test-Path -LiteralPath $p -PathType Leaf){
        $item=Get-Item -LiteralPath $p -Force
        if($item.Length -le 65536 -and -not($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
            $r.ReferenceEvidence=@([IO.File]::ReadAllLines($p)|Where-Object {$_ -cmatch '^[a-z0-9-]{1,160}=[a-z0-9-]{1,100}$'}|Select-Object -First 500)
        }
    }
}
function Remove-ReferenceArm {
    # Never touch LocalLow/recovery, registry, the original reference or the asset library.
    # A fresh unique scratch directory belongs solely to this invocation.
    if((Split-Path -Leaf $arm) -cne ('ddoptimizer-ab-'+$token)){throw 'reference-cleanup-identity'}
    Assert-DDDirectoryTree $arm
    $items=@(Get-ChildItem -LiteralPath $arm -Force)
    if(@($items|Where-Object {$_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}).Count){throw 'reference-cleanup-unexpected-tree'}
    foreach($item in $items){[IO.File]::Delete($item.FullName)}
    [IO.Directory]::Delete($arm)
}
try{
    Assert-DDWindows
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $env:DD_P5_TOKEN -or -not [Environment]::UserInteractive){throw 'reference-authorization'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'reference-non-elevated'}
    $installation=Find-DDInstallation
    $root=$installation.Root
    $r.GameSHA256=$installation.GameHash;$r.SteamBuild=$installation.BuildId
    Assert-ReferenceInstall $false
    $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($metadata.Length -lt 2 -or @($metadata[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'reference-profile-identity'}
    $local=[Environment]::GetFolderPath('LocalApplicationData')
    if(-not [IO.Path]::IsPathRooted($local)){throw 'reference-profile-root'}
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-ReferenceRecoveryClear
    $r.RecoveryBefore='clear'
    $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $cfgHash=Get-DDHash $cfg
    $section='';$values=@{}
    foreach($line in [IO.File]::ReadLines($cfg)){
        if($line -cmatch '^\s*\[([A-Za-z]+)\]\s*$'){$section=$Matches[1];continue}
        if($line -cmatch '^\s*([A-Za-z]+)\s*=\s*(true|false|-?\d{1,8})\s*$'){$values[$section+'/'+$Matches[1]]=$Matches[2]}
    }
    foreach($key in @('General/Enabled','SessionMonitor/Enabled','Thumbnails/ExperimentalReleaseCpuCopy','Thumbnails/ExperimentalReleasePooledDecoder','Thumbnails/ExperimentalDirectAllocation','Catalog/ExperimentalDeferredLayout','Catalog/ExperimentalLazyVideoThumbnails')){if($values[$key] -ne 'true'){throw 'reference-preset-conflict'}}
    if($values['Diagnostics/Enabled'] -ne 'false' -or $values['Performance/MaxFPS'] -ne '0' -or $values['Performance/OverrideVSync'] -ne 'false' -or ($CpuProfile -and $values['Thumbnails/MinimumEdgeToReleaseCpuCopy'] -ne '512')){throw 'reference-preset-conflict'}
    if($c4 -and $values['Video/ExperimentalAvProStandardLatency'] -cne $(if($C4Arm -eq 'B'){'true'}else{'false'})){throw 'c4-config-flag'}
    $r.Stage='fixed-reference'
    $reference=Read-DDReferencePlan $repo $installation
    $sourceStory=Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.ddstory'
    $refReceipt=Get-Content -LiteralPath (Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.json') -Raw|ConvertFrom-Json
    if($reference.ManifestSHA256 -cne $workloadHash -or $refReceipt.StorySHA256 -cne $storyHash -or (Get-DDHash $sourceStory) -cne $storyHash -or $refReceipt.WorkloadSHA256 -cne $workloadHash -or $refReceipt.GameSHA256 -cne $installation.GameHash){throw 'reference-source-hash'}
    $r.ReferenceSHA256=$storyHash;$r.WorkloadSHA256=$workloadHash;$r.FixedAssets=$reference.Lines.Count
    $r.Stage='compile-adapter-only'
    # The first run verified the owned reference and catalog, then failed on
    # a duplicate signal. Recompile only the existing test adapter with that
    # one-line fix; the installed runtime is never built or replaced.
    $env:DD_P5_TOKEN=$null
    if($PreparedAdapter){
        if(-not $BindingProbe -and -not $CpuProfile){throw 'reference-prepared-adapter-scope'}
        $sourceAdapter=$PreparedAdapter
    }else{
        $sourceAdapter=Join-Path $RunDirectory 'DDScenario.dll'
        & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $root -ScenarioOnly -ScenarioOutput $sourceAdapter
    }
    $adapterHash=Get-DDHash $sourceAdapter
    if($adapterHash -cnotmatch '^[A-F0-9]{64}$'){throw 'reference-adapter-hash'}
    if($CpuProfile -and $adapterHash -cne $PreparedAdapterSHA256){throw 'reference-cpu-adapter-pin'}
    $r.AdapterSHA256=$adapterHash;$r.AdapterRebuilt=(-not $PreparedAdapter)
    $session=(Get-Process -Id $PID).SessionId
    $clients=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)
    try{
        if($clients.Count -ne 1 -or -not $clients[0].Path){throw 'reference-steam-unavailable'}
        $steam=$clients[0].Path
    }finally{foreach($p in $clients){$p.Dispose()}}
    $idle=Wait-DDSteamIdle $root
    if($idle.Status -ne 'ready'){throw 'reference-steam-busy'}
    $r.Stage='owned-copy'
    $token=[guid]::NewGuid().ToString('N')
    $arm=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-ab-'+$token)
    Assert-DDDirectoryTree (Split-Path -Parent $arm)
    if(Test-Path -LiteralPath $arm){throw 'reference-scratch-conflict'}
    [void][IO.Directory]::CreateDirectory($arm)
    $r.LocalScratchId=Split-Path -Leaf $arm
    $copy=Join-Path $arm 'scenario.ddstory'
    if($BindingProbe){
        $preserved=Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'ddoptimizer-ab-bab426d38e564e329f69b505b286ce64') 'saved-edit.ddstory'
        $preservedHash='8E0FA21C9DF35007811AA9458FA994202D83409E6101F19C7EBFAD06C5020A97'
        Assert-DDDirectoryTree (Split-Path -Parent $preserved)
        if((Get-DDHash $preserved) -cne $preservedHash){throw 'reference-preserved-archive-hash'}
        [IO.File]::Copy($preserved,$copy,$false)
        [IO.File]::Copy($preserved,(Join-Path $arm 'probe-source.ddstory'),$false)
        if((Get-DDHash $copy) -cne $preservedHash -or (Get-DDHash (Join-Path $arm 'probe-source.ddstory')) -cne $preservedHash){throw 'reference-copy-hash'}
        $r.PreservedSourceSHA256=$preservedHash
    }else{
        [IO.File]::Copy($sourceStory,$copy,$false)
        if((Get-DDHash $copy) -cne $storyHash){throw 'reference-copy-hash'}
    }
    [IO.File]::WriteAllLines((Join-Path $arm 'reference-plan'),[string[]]$reference.Lines,[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $arm 'manifest-key'),[guid]::NewGuid().ToString('N')+[guid]::NewGuid().ToString('N'))
    [IO.File]::WriteAllText((Join-Path $arm 'permit'),$(if($BindingProbe){'p6-edit-probe'}elseif($Edit){'p6-edit'}else{'reference-benchmark'}))
    if($ColdOnly){[IO.File]::Open((Join-Path $arm 'probe-cold-only'),[IO.FileMode]::CreateNew).Dispose()}
    if($CpuProfile){[IO.File]::Open((Join-Path $arm 'cpu-profile'),[IO.FileMode]::CreateNew).Dispose()}
    if($VideoProbe){[IO.File]::Open((Join-Path $arm 'c11-video'),[IO.FileMode]::CreateNew).Dispose()}
    if($c4){[IO.File]::Open((Join-Path $arm 'c3-standard-latency'),[IO.FileMode]::CreateNew).Dispose()}
    if($c6){[IO.File]::WriteAllText((Join-Path $arm 'c6-mask'),$C6Mask);if($C6Confirm){[IO.File]::Open((Join-Path $arm 'c6-confirm'),[IO.FileMode]::CreateNew).Dispose()}}
    # No benchmark or repeated scene workload in edit mode.
    if(-not $Edit){foreach($name in @('user-preset','smoke','performance')){[IO.File]::Open((Join-Path $arm $name),[IO.FileMode]::CreateNew).Dispose()}}
    $adapter=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    Assert-ReferenceInstall $false
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-DDEditorClosed $root
        if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -or (Test-DDOtherExtensions $root) -or (Test-Path -LiteralPath $adapter)){throw 'reference-adapter-conflict'}
        $stageAdapter=Join-Path $arm 'adapter-staged.dll'
        [IO.File]::Copy($sourceAdapter,$stageAdapter,$false)
        if((Get-DDHash $stageAdapter) -cne $adapterHash){throw 'reference-adapter-stage'}
        [IO.File]::WriteAllText((Join-Path $arm 'adapter-owner.txt'),$adapterHash)
        [IO.File]::Move($stageAdapter,$adapter)
        $adapterInstalled=$true;$r.AdapterInstalled=$true
    }finally{$lock.Dispose()}
    if(-not $Edit){
    $r.Stage='arm-existing-sampler'
    $params=@{GameRoot=$root;Run=1;Scenario='reference-ab';Profile='Thumbnail';VSync=1;TargetFPS=-1;OutputDirectory=$PackageDirectory;AutomationDirectory=$arm;ScenarioHash=$adapterHash;SameWorkloadConfirmed=$true;ReferenceSHA256=$storyHash;ReferenceWorkloadSHA256=$workloadHash}
    if($CpuProfile){$params.CpuAttribution=$true}
    if($VideoProbe){$params.VideoProbe=$true}
    $job=Start-Job -ArgumentList (Join-Path $repo 'tools/benchmark/Benchmark.ps1'),$params -ScriptBlock {
        param($benchmark,$options)
        try{& $benchmark @options -Phase B}
        catch{
            # Never publish a private path or raw exception.
            $reason=$_.Exception.Message
            if($reason -cnotmatch '^sampler-editor-(multiple|identity|not-identified)$'){$reason='sampler-'+$_.Exception.GetType().Name}
            [IO.File]::WriteAllText((Join-Path $options.AutomationDirectory 'sampler-error'),$reason)
            throw 'reference-sampler-failed'
        }
    }
    $armDeadline=[datetime]::UtcNow.AddSeconds(35)
    while($job.State -in @('Running','NotStarted') -and -not(Test-Path -LiteralPath (Join-Path $arm 'sampler')) -and [datetime]::UtcNow -lt $armDeadline){Start-Sleep -Milliseconds 100}
    if(-not(Test-Path -LiteralPath (Join-Path $arm 'sampler'))){throw 'reference-sampler-not-armed'}
    }
    Assert-ReferenceInstall $true
    Assert-ReferenceRecoveryClear
    if((Get-DDHash $cfg) -cne $cfgHash){throw 'reference-config-changed'}
    $observation=New-DDLaunchObservation $arm $root $steam
    $launch=[datetime]::UtcNow
    [IO.File]::WriteAllText((Join-Path $arm 'launch'),$launch.ToString('O'))
    $request.Status='requested';$r.Requested=$true;$r.Stage=if($Edit){'edit-workload'}else{'reference-workload'}
    $launchArgs=@('-applaunch','1694430','-ddoptimizer-scenario',$token,'-logFile',('"'+(Join-Path $arm 'unity.log')+'"'))
    if($Control){$launchArgs+=@('-ddoptimizer-control')}
    $launcher=Start-Process -FilePath $steam -ArgumentList $launchArgs -PassThru
    try{$request.Returned=$true}finally{$launcher.Dispose()}
    # A single bounded content run; three original 60-second windows, plus
    # native loading, catalog cycles and switching. No new focus requirement.
    $deadline=$launch.AddSeconds($(if($Edit){360}else{660}))
    $ordinaryVerified=$false
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $arm $token $launch $installation $session
        if($observation.ForeignObserved -or $observation.Exited -or $observation.IdentityUnknown){break}
        if($observation.Handle){
            if(-not $ordinaryVerified){
                if(-not(Test-OwnedCommand)){throw 'reference-ordinary-identity'}
                $ordinaryVerified=$true;$ownedPid=$observation.Handle.Id;$r.OwnedPid=$ownedPid;$r.OrdinaryArgumentsVerified=(-not $Control);$r.OwnedArgumentsVerified=$true
            }
        }elseif(-not $observation.CandidateObserved -and [datetime]::UtcNow -ge $launch.AddSeconds(60)){break}
        if(Test-Path -LiteralPath (Join-Path $arm 'error') -PathType Leaf){break}
        if($Edit){
            if(Test-Path -LiteralPath (Join-Path $arm 'edit-ready') -PathType Leaf){break}
            Start-Sleep -Milliseconds 500;continue
        }
        if(Test-Path -LiteralPath (Join-Path $arm 'sampler-error') -PathType Leaf){break}
        if($job.State -notin @('Running','NotStarted') -and (Test-Path -LiteralPath (Join-Path $arm 'steady-ready') -PathType Leaf)){break}
        if($job.State -notin @('Running','NotStarted')){break}
        [void](Wait-Job $job -Timeout 2)
    }
    if(-not $Edit){$r.SamplerJobState=[string]$job.State}
    Read-ReferenceSignals
    $r.ScenarioComplete=$r.Signals.Contains($(if($Edit){'edit-ready'}else{'steady-ready'}))
    $r.Stage=if($Edit){'evaluate-edit'}else{'evaluate-reference'}
    if(-not $ordinaryVerified -or $observation.ForeignObserved -or $observation.IdentityUnknown){$r.Issues+=@('identity-unverified')}
    if(-not $r.ScenarioComplete -or $r.Signals.Contains('error')){$r.Issues+=@('native-scenario-incomplete')}
    if($VideoProbe){
        $file=Join-Path $PackageDirectory 'c11-video-samples.json'
        if(Test-Path -LiteralPath $file -PathType Leaf){
            $b=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
            $r.BenchmarkStatus=$b.Status
            if($b.Status -cne 'complete' -or $b.EditorPid -ne $ownedPid -or $b.PluginSHA256 -cne $pluginHash -or $b.ReferenceSHA256 -cne $storyHash -or $b.WorkloadSHA256 -cne $workloadHash){$r.Issues+=@('c11-sampler-incomplete')}
            if($c4 -and (-not $b.AblationSkipped -or @($b.Windows.'c11-a1').Count -ne 12 -or $r.Signals['c3-scope'] -cne 'two-fixed-h264-owned-copy')){$r.Issues+=@('c4-window-or-scope')}
            if($c6){
                $r.ForwardingVerified=$r.Signals['c6-scope'] -ceq 'two-fixed-h264-owned-copy' -and $r.Signals['c6-gate-before'] -ceq ('verified-'+$C6Mask) -and $r.Signals['c6-gate-after'] -ceq ('verified-'+$C6Mask)
                if(-not $r.ForwardingVerified -or -not $b.AblationSkipped -or @($b.Windows.'c11-a1').Count -ne $(if($C6Confirm){12}else{6})){$r.Issues+=@('c6-functional-or-window')}
            }
            $r.Ablation=if($b.AblationSkipped){'skipped-safety'}else{'five-windows'}
            $required=if($b.AblationSkipped){@('c11-a1')}else{@('c11-a1','c11-b','c11-a2','c11-c','c11-a3')}
            foreach($window in $required){
                $w=Join-Path $arm ('p4-window-'+$window)
                $view=Join-Path $arm ('smoke-view-'+$window)
                if(-not(Test-Path -LiteralPath $w -PathType Leaf) -or -not(Test-Path -LiteralPath $view -PathType Leaf)){$r.Issues+=@('c11-window-'+$window);continue}
                if([IO.File]::ReadAllText($w) -cnotmatch '^[01] [01] 1 1 1 1 \d+(?:\.\d+)? \d+ \d+(?:\.\d+)? \d+ \d+ \d+$'){$r.Issues+=@('c11-playback-'+$window)}
            }
        }else{$r.Issues+=@('c11-samples-missing')}
        if(-not(Test-Path -LiteralPath (Join-Path $arm 'c11-restored') -PathType Leaf)){$r.Issues+=@('c11-restore-unverified')}
    }elseif($BindingProbe){
        $expectedMode=if($Control){'^1 0 [01]$'}else{'^0 3 0$'}
        $r.ModeVerified=$r.Signals['probe-mode'] -cmatch $expectedMode
        if(-not $r.ModeVerified){$r.Issues+=@('probe-mode-unverified')}
        $r.BindingCold=$r.Signals['probe-cold-binding'];$r.BindingWarm=$r.Signals['probe-warm-binding']
        $r.RenderCold=$r.Signals['probe-cold-render'];$r.RenderWarm=$r.Signals['probe-warm-render']
        $coldPassed=$r.BindingCold -eq 'passed' -and $r.RenderCold -eq 'passed'
        $warmPassed=$r.BindingWarm -eq 'passed' -and $r.RenderWarm -eq 'passed'
        if(-not $coldPassed -or (-not $ColdOnly -and -not $warmPassed)){$r.Issues+=@('probe-binding-or-render-failed')}
        $r.NewSaveReopen=if($ColdOnly -and $coldPassed){'preserved-archive-cold-load-passed'}elseif($coldPassed -and $warmPassed){'preserved-archive-load-passed'}else{'not-confirmed'}
        if(-not $Control){
            $grid=$r.Signals['probe-grid-stamp'] -ceq 'QuadThick 11.33716 0.00000 0.00000 1.000 1.000 1.000 1.000 0'
            $r.Grid=if($grid -and $r.Signals['edit-grid-pixels'] -cmatch '^\d+\.\d+ \d+ \d+$'){'pixels-and-persistence-passed'}elseif($grid){'persistence-passed-pixels-unverified'}else{'not-confirmed'}
            if($r.Grid -ne 'pixels-and-persistence-passed'){$r.Issues+=@('edit-grid-pixels-unverified')}
        }
    }elseif($Edit){
        $r.RegisteredDrag=if($r.Signals['edit-drag'] -ceq 'native-catalog-registered-resource'){'passed'}else{'not-confirmed'}
        $r.Transform=if($r.Signals.Contains('edit-before') -and $r.Signals.Contains('edit-after') -and $r.Signals['edit-before'] -cne $r.Signals['edit-after']){'passed'}else{'not-confirmed'}
        $r.NewSaveReopen=if($r.Signals['edit-persisted'] -ceq 'ids-content-geometry-verified' -and
            $r.Signals['edit-story-saved'] -ceq 'native' -and $r.Signals['edit-campaign-saved'] -ceq 'native-closed' -and
            $r.Signals['edit-render'] -cmatch '^[3-9]\d* 4 [A-F0-9]{64}$|^[1-2]\d+ 4 [A-F0-9]{64}$' -and
            $r.Signals['edit-archive-sha256'] -cmatch '^[A-F0-9]{64}$' -and $r.Signals['edit-archive-sha256'] -cne $storyHash){'passed'}else{'not-confirmed'}
        $gridPersisted=$r.Signals.Contains('edit-grid-initial') -and $r.Signals['edit-grid-initial'] -ceq $r.Signals['edit-grid-reopened']
        $r.Grid=if($gridPersisted -and $r.Signals['edit-grid-pixels'] -cmatch '^\d+\.\d+ \d+ \d+$' -and $r.NewSaveReopen -eq 'passed'){'pixels-and-persistence-passed'}elseif($gridPersisted){'persistence-passed-pixels-unverified'}else{'not-confirmed'}
        foreach($key in @('RegisteredDrag','Transform','NewSaveReopen')){if($r[$key] -ne 'passed'){$r.Issues+=@('edit-'+$key+'-unverified')}}
        if($r.Grid -ne 'pixels-and-persistence-passed'){$r.Issues+=@('edit-grid-pixels-unverified')}
    }else{
    $sampleFile=Join-Path $PackageDirectory 'reference-ab-Thumbnail-1-B.json'
    if(Test-Path -LiteralPath $sampleFile -PathType Leaf){
        $b=Get-Content -LiteralPath $sampleFile -Raw|ConvertFrom-Json
        $r.BenchmarkStatus=$b.ValidationStatus;$r.BenchmarkIssues=$b.ValidationIssues
        $r.WindowSamples=@{Static=@($b.StaticSamples).Count;Animated=@($b.AnimatedSamples).Count;Recovery=@($b.RecoverySamples).Count;Catalog=@($b.CatalogSamples).Count}
        if($b.PluginSHA256 -cne $pluginHash -or $b.EditorPid -ne $ownedPid -or $b.ReferenceSHA256 -cne $storyHash -or $b.ReferenceWorkloadSHA256 -cne $workloadHash -or $b.ValidationStatus -cne 'valid'){$r.Issues+=@('benchmark-invalid')}
    }else{$r.Issues+=@('benchmark-report-missing')}
    foreach($n in 1..2){if($r.Signals['cycle-'+$n] -cne '1 1 1'){$r.Issues+=@('catalog-cycle-'+$n)}}
    if($r.Signals['catalog-viewport'] -cnotmatch '^[A-F0-9]{64} 3$' -or $r.Signals['catalog-scope'] -cne 'catalog-scroll' -or $r.Signals['catalog-manifest'] -cne $r.Signals[$(if($CpuProfile){'cpu-catalog-after'}else{'smoke-manifest'})]){$r.Issues+=@('catalog-manifest')}
    foreach($n in $(if($CpuProfile){@('catalog','static','animated')}else{@('catalog','static','animated','recovery')})){
        $view=$r.Signals['smoke-view-'+$n]
        $counts=if($n -eq 'animated'){'11 8'}else{'3 0'}
        if($view -cnotmatch ('^1 [A-F0-9]{64} '+$counts+' [1-9]\d* [1-9]\d* [1-9]\d* [0-4] -?\d+$')){$r.Issues+=@('view-'+$n)}
        $w=$r.Signals['p4-window-'+$n]
        # Focus can change. Rendering, playback and stable view must be observed.
        if($w -cnotmatch '^[01] [01] [01] 1 1 1 \d+(?:\.\d+)? \d+ \d+(?:\.\d+)? \d+ \d+ \d+$'){$r.Issues+=@('camera-'+$n)}
    }
    if($CpuProfile){
        if(-not $r.Signals.Contains('animated-verified-1') -or @($r.ReferenceEvidence|Where-Object {$_ -ceq 'reopen-background=verified-videos-8-assets-11'}).Count -ne 1 -or @($r.ReferenceEvidence|Where-Object {$_ -ceq 'reopen-static-background=verified-videos-0-assets-3'}).Count -ne 1){$r.Issues+=@('reference-cpu-bindings-incomplete')}
        if($b -and (-not $b.CPUAttribution -or $b.StaticSamples.Count -ne 12 -or $b.AnimatedSamples.Count -ne 12)){$r.Issues+=@('reference-cpu-samples-incomplete')}
    }else{
        foreach($name in @('animated-verified-1','animated-verified-2','static-verified-1','static-verified-2')){if(-not $r.Signals.Contains($name)){$r.Issues+=@('missing-'+$name)}}
        if(@($r.ReferenceEvidence|Where-Object {$_ -ceq 'reopen-background=verified-videos-8-assets-11'}).Count -ne 2 -or @($r.ReferenceEvidence|Where-Object {$_ -ceq 'reopen-static-background=verified-videos-0-assets-3'}).Count -ne 3){$r.Issues+=@('reference-bindings-incomplete')}
    }
    }
    $r.Status='observed'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^reference-[a-z0-9-]{2,100}$'){$msg}elseif($msg -cmatch '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name}
    $r.Issues+=@('scenario-exception')
}finally{
    $env:DD_P5_TOKEN=$null
    if($job){
        # Only the owned sampler job, never terminate the editor.
        if($job.State -in @('Running','NotStarted')){Stop-Job $job -ErrorAction SilentlyContinue}
        Remove-Job $job -Force -ErrorAction SilentlyContinue
    }
    if($arm -and (Test-Path -LiteralPath $arm -PathType Container)){try{Read-ReferenceSignals}catch{}}
    if($CpuProfile -and $arm){
        # Only bounded, fixed-format adapter aggregates; no raw Unity log.
        $r.CpuSignals=[ordered]@{}
        $names=@('cpu-main-tid','cpu-video-before','cpu-video-after')
        if($c6){$names+=@('c6-native')}
        if($VideoProbe){
            $names+=@('c11-main-tid','c11-topology-initial','c11-players','c11-flags-initial','c11-flags-final','c11-counter-available','c11-counter-values','c11-restored','c11-ablation-skipped')
            foreach($n in @('c11-a1','c11-b','c11-a2','c11-c','c11-a3')){
                foreach($suffix in @('-before','-after','-topology-before','-topology-after','-ready','-end')){$names+=@($n+$suffix)}
                foreach($prefix in @('p4-window-','p4-fps-','smoke-view-')){$names+=@($prefix+$n)}
            }
        }
        foreach($phase in @('catalog','static','animated')){foreach($kind in @('available','markers','recorder-start','recorder-end')){$names+=@('cpu-'+$kind+'-'+$phase)}}
        foreach($name in $names){
            try{
                $f=Get-Item -LiteralPath (Join-Path $arm $name) -Force -ErrorAction Stop
                if(-not $f.PSIsContainer -and $f.Length -le 32768 -and -not($f.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                    $v=[IO.File]::ReadAllText($f.FullName)
                    if($v -cmatch '^[A-Za-z0-9_.:|+()= \r\n-]{0,32768}$'){$r.CpuSignals[$name]=$v}
                }
            }catch{}
        }
    }
    if($observation -and $launch){
        try{
            Update-DDLaunchObservation $observation $arm $token $launch $installation $session
            if($ownedPid -and (Test-OwnedCommand)){
                $claim=0;$pidPath=Join-Path $arm 'pid'
                if((Test-Path -LiteralPath $pidPath -PathType Leaf) -and [int]::TryParse([IO.File]::ReadAllText($pidPath),[ref]$claim) -and $claim -eq $ownedPid){
                    # Existing adapter refuses foreign campaigns. Native OnQuit saves only the owned copy.
                    # Do not gate on recovery directories while the owned campaign is open.
                    [IO.File]::Open((Join-Path $arm 'quit'),[IO.FileMode]::CreateNew).Dispose()
                    $r.CloseOutcome='requested-no-exit'
                    [void]$observation.Handle.WaitForExit(20000)
                    $accepted=Join-Path $arm 'quit-accepted'
                    $r.CloseAccepted=(Test-Path -LiteralPath $accepted -PathType Leaf) -and ([IO.File]::ReadAllText($accepted) -ceq 'native-force-quit')
                    if($observation.Handle.HasExited){$r.CloseOutcome='exited'}
                    elseif(Test-Path -LiteralPath (Join-Path $arm 'quit-refused') -PathType Leaf){$r.CloseOutcome='refused'}
                }
            }
            Update-DDLaunchObservation $observation $arm $token $launch $installation $session
            Save-DDLaunchObservation $observation $launch (Join-Path $PackageDirectory 'launch.json') $idle $request
            $r.Exited=$observation.Exited;$r.ExitCode=$observation.ExitCode
            $ev=if($ownedPid){Get-DDOwnedMonitor $ownedPid $launch $pluginHash}else{$null}
            $r.Monitor=Test-DDMonitorObservation $ev $true
            if($c4 -and $observation.Exited -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown -and -not @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){
                $log=Get-DDSafePath $root 'BepInEx/LogOutput.log'
                $li=Get-Item -LiteralPath $log -Force
                if($li.Length -le 1048576 -and $li.LastWriteTimeUtc -ge $launch -and -not($li.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                    $r.NativeReceipts=@([IO.File]::ReadLines($log)|ForEach-Object{
                        if($_ -cmatch '^\[Info\s*:\s*DD Optimizer\]\s+(DDOPTAVPRO (?:armed configured=[01]|rejected|teardown-fallback|open asset=[12] original=[01] forwarded=[01] begin=(?:zero|nonzero|exception)))\s*$'){$Matches[1]}
                    })
                }
                $want=if($C4Arm -eq 'B'){'1'}else{'0'}
                $forward=if($C4Arm -eq 'B'){'0'}else{'1'}
                $opens=@($r.NativeReceipts|Where-Object {$_ -clike 'DDOPTAVPRO open *'})
                $r.ForwardingVerified=(@($r.NativeReceipts|Where-Object {$_ -ceq ('DDOPTAVPRO armed configured='+$want)}).Count -eq 1 -and
                    @($opens|Where-Object {$_ -ceq ('DDOPTAVPRO open asset=1 original=1 forwarded='+$forward+' begin=nonzero')}).Count -ge 1 -and
                    @($opens|Where-Object {$_ -ceq ('DDOPTAVPRO open asset=2 original=1 forwarded='+$forward+' begin=nonzero')}).Count -ge 1 -and
                    -not @($opens|Where-Object {$_ -cnotmatch ('^DDOPTAVPRO open asset=[12] original=1 forwarded='+$forward+' begin=nonzero$')}).Count)
                if(-not $r.ForwardingVerified){$r.Issues+=@('c4-native-forwarding-unverified')}
            }
            $cleanupSafe=$observation.Exited -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown
            if(-not $cleanupSafe -or -not $r.CloseAccepted -or $r.ExitCode -ne 0){$r.Issues+=@('normal-close-unverified')}
            # Existing monitor is contextual in edit mode, not a repeated acceptance gate.
            if(-not $Edit -and -not $c6 -and $r.Monitor.Status -cne 'valid'){$r.Issues+=@('monitor-invalid')}
        }catch{$r.Issues+=@('final-evidence-unavailable')}
        finally{if($observation.Handle){$observation.Handle.Dispose()}}
    }else{$cleanupSafe=-not $r.Requested}
    if($root -and $cleanupSafe){
        try{
            Assert-ReferenceInstall $adapterInstalled
            Assert-ReferenceRecoveryClear
            $r.RecoveryAfter='clear';$scopeHealthy=$true
            $r.ConfigUnchanged=($cfgHash -and (Get-DDHash $cfg) -ceq $cfgHash)
            $r.RuntimeUnchanged=(Get-DDHash (Get-DDSafePath $root $script:DDPlugin)) -ceq $pluginHash
            if($sourceStory){
                $after=Read-DDReferencePlan $repo $installation
                $r.ReferenceUnchanged=(Get-DDHash $sourceStory) -ceq $storyHash -and $after.ManifestSHA256 -ceq $workloadHash
                if($BindingProbe){$r.PreservedSourceUnchanged=(Get-DDHash $preserved) -ceq $preservedHash;if(-not $r.PreservedSourceUnchanged){$r.Issues+=@('probe-source-changed')}}
            }
        }catch{$r.Issues+=@('postcheck-incomplete')}
    }
    if($adapterInstalled -and $cleanupSafe){
        try{
            $lock=Enter-DDDeploymentLock $root
            try{
                Assert-DDEditorClosed $root
                if(-not @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -and (Get-DDHash $adapter) -ceq $adapterHash){
                    [IO.File]::Delete($adapter);$r.AdapterRemoved=$true
                }
            }finally{$lock.Dispose()}
        }catch{}
    }elseif(-not $adapterInstalled){$r.AdapterRemoved=$true}
    if($arm){
        # Revoke the edit permit if exit/ownership is unconfirmed; never delete a
        # loaded adapter or native recovery directory. Keep owned scratch on failure.
        if(($Edit -or $CpuProfile) -and -not $cleanupSafe){
            try{
                $permit=Join-Path $arm 'permit'
                $pi=Get-Item -LiteralPath $permit -Force -ErrorAction Stop
                if(-not $pi.PSIsContainer -and -not($pi.Attributes -band [IO.FileAttributes]::ReparsePoint) -and [IO.File]::ReadAllText($permit) -cin @('p6-edit','p6-edit-probe','reference-benchmark')){[IO.File]::Delete($permit);$r.PermitRevoked=$true}
            }catch{}
        }
        $r.CleanupDeferred=$true
        if($cleanupSafe -and ($scopeHealthy -or -not $r.Requested) -and $r.AdapterRemoved -and (-not $CpuProfile -or -not $r.Requested -or -not $r.Issues.Count)){
            try{
                if($Edit -and -not $BindingProbe -and $r.Requested -and $r.NewSaveReopen -ne 'passed'){
                    $keep=Join-Path $arm 'saved-edit.ddstory'
                    if(Test-Path -LiteralPath $keep -PathType Leaf){
                        Assert-DDDirectoryTree $arm
                        if((Get-DDHash $keep) -cne $r.Signals['edit-archive-sha256']){throw 'reference-preserve-hash'}
                        # Revoke permit and remove only our own transient files, leaving
                        # the closed immutable test archive and no active adapter.
                        $items=@(Get-ChildItem -LiteralPath $arm -Force)
                        if(@($items|Where-Object {$_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}).Count){throw 'reference-preserve-tree'}
                        foreach($item in $items){if($item.Name -cne 'saved-edit.ddstory'){[IO.File]::Delete($item.FullName)}}
                        $r.PreservedOwnedArchive=$true;$r.PreservedArchiveSHA256=Get-DDHash $keep
                        $r.CleanupDeferred=$false
                    }else{Remove-ReferenceArm;$r.CleanupDeferred=$false}
                }else{Remove-ReferenceArm;$r.CleanupDeferred=$false}
            }catch{}
        }
    }
    if(-not $r.AdapterRemoved -or $r.CleanupDeferred){$r.Issues+=@('owned-cleanup-deferred')}
    if($r.Requested -and (-not $r.ConfigUnchanged -or -not $r.RuntimeUnchanged -or -not $r.ReferenceUnchanged)){$r.Issues+=@('source-or-installation-unverified')}
    $passed=if($VideoProbe){'c11-video-observed'}elseif($ColdOnly){'preserved-archive-cold-grid-passed'}elseif($Edit){'edit-workload-passed'}else{'reference-workload-passed'}
    if($r.Status -eq 'observed' -and -not $r.Issues.Count){$r.Status=$passed}elseif($r.Requested){$r.Status=if($Edit){'edit-workload-incomplete'}else{'reference-workload-incomplete'}}
    $r|ConvertTo-Json -Depth 14|Set-Content -LiteralPath (Join-Path $PackageDirectory $(if($BindingProbe){if($Control){'binding-control.json'}else{'binding-optimized.json'}}elseif($Edit){'edit-receipt.json'}else{'reference-receipt.json'})) -Encoding UTF8
    # Existing read-only, bounded, sanitized JSONL collection; no raw Unity log.
    if(-not $BindingProbe -and -not $CpuProfile){& (Join-Path $PSScriptRoot 'Windows-MonitorObserve.ps1') -RunDirectory $RunDirectory -PackageDirectory $PackageDirectory}
}
if($r.Status -cne $passed){throw 'reference-workload-incomplete'}
