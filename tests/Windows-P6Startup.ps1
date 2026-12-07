[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory,[string]$ScenarioDll,[string]$ScenarioSHA256)
# Launch only after explicit owner consent to this scenario.
# Requires separate owner consent for the exact close-only adapter and candidate runtime.
# No trial/control, input simulation, scene or campaign operations.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/LaunchEvidence.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/MonitorProtocol.ps1')
$pluginHash='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'
[void][IO.Directory]::CreateDirectory($PackageDirectory)
[void][IO.Directory]::CreateDirectory($RunDirectory)
$receipt=[ordered]@{Schema=1;Status='blocked';Stage='preflight';Requested=$false;OwnerInstallationModifiedByTest=$false;AdapterInstalled=$false;SceneOperations='not-run';ProfileRollback='not-claimed'}
$observation=$null;$launch=$null;$idle=$null;$request=@{Status='not-requested';Returned=$false}
$ownedPid=0;$monitor=$null;$launchDir=$null;$lastCompared=0;$scenarioRoot=$null;$adapter=$null;$adapterInstalled=$false
$receipt.OSComparisons=@()
$receipt.CloseOutcome='not-requested';$receipt.CleanupDeferred=$false
# Metadata only. SaveFile2.IsThereUnsavedOnDisk returns directories with .lock
# and recursively deletes those without it (pinned IL artifact 15890926734).
# Dispose removes .lock before saving ZIP: absence cannot prove saved data.
# Do not read marker contents, directory contents, or disclose names/paths.
function Assert-DDStartupRecoveryClear([string]$Data,[string]$ReceiptKey) {
    $recovery=[ordered]@{Root='unverified';PrefixDirectories=0;WithLock=0;WithoutLock=0;Unverified=0;Complete=$false}
    $receipt[$ReceiptKey]=$recovery
    Assert-DDDirectoryTree $Data
    try { $item=Get-Item -LiteralPath $Data -Force -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] {
        $recovery.Root='absent';$recovery.Complete=$true;return
    }
    if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
        throw 'startup-profile-root'
    }
    $recovery.Root='directory'
    # Keep the original conservative Windows filter; never narrow the gate.
    foreach($d in @(Get-ChildItem -LiteralPath $Data -Directory -Filter 'SaveFile_*' -Force -ErrorAction Stop)){
        $recovery.PrefixDirectories++
        if($d.Attributes -band [IO.FileAttributes]::ReparsePoint){$recovery.Unverified++;continue}
        try{
            $marker=Get-Item -LiteralPath (Join-Path $d.FullName '.lock') -Force -ErrorAction Stop
            if($marker.PSIsContainer -or ($marker.Attributes -band [IO.FileAttributes]::ReparsePoint)){$recovery.Unverified++}
            else{$recovery.WithLock++}
        }catch [System.Management.Automation.ItemNotFoundException]{$recovery.WithoutLock++}
        catch{$recovery.Unverified++}
    }
    $recovery.Complete=$true
    if($recovery.PrefixDirectories -gt 0){throw 'startup-existing-recovery-directory'}
}
function Get-DDMemoryComparison($Evidence,$Process) {
    if(-not $Evidence -or -not $Evidence.Log.Samples.Count){return $null}
    $sample=$Evidence.Log.Samples[-1]
    if($sample.seq -le $script:lastCompared){return $null}
    if($sample.pid -ne $Process.Id -or $Process.HasExited){return $null}
    $age=([datetime]::UtcNow-([datetime]$sample.utc).ToUniversalTime()).TotalSeconds
    if($age -lt 0 -or $age -gt 3){return $null}
    $script:lastCompared=$sample.seq
    $v=[ordered]@{Seq=$sample.seq;SampleUtc=$sample.utc;Status='unavailable';SamePID=$true;PrivateMiB=$sample.privateMiB;WorkingSetMiB=$sample.workingSetMiB}
    try {
        $os=@(Get-CimInstance -ClassName Win32_PerfRawData_PerfProc_Process -Filter ('IDProcess='+$Process.Id) -OperationTimeoutSec 5 -ErrorAction Stop)
        $v.OSUtc=[datetime]::UtcNow.ToString('O')
        if($os.Count -ne 1 -or $Process.HasExited -or $os[0].PrivateBytes -le 0 -or $os[0].WorkingSet -le 0){return $v}
        if(([datetime]::UtcNow-([datetime]$sample.utc).ToUniversalTime()).TotalSeconds -gt 5){$v.Status='stale';return $v}
        $v.OSPrivateMiB=$os[0].PrivateBytes/1048576.0;$v.OSWorkingSetMiB=$os[0].WorkingSet/1048576.0
        $v.Status=if($sample.memorySource -ceq 'PSAPI' -and $sample.memoryReason -ceq 'ok' -and $sample.privateMiB -gt 0 -and $sample.workingSetMiB -gt 0 -and
            [math]::Abs($v.OSPrivateMiB-$sample.privateMiB) -le [math]::Max(32,$v.OSPrivateMiB*.10) -and
            [math]::Abs($v.OSWorkingSetMiB-$sample.workingSetMiB) -le [math]::Max(32,$v.OSWorkingSetMiB*.10)){'matched'}else{'mismatch'}
    }catch{}
    $v
}
# Entry used by the existing authorized workflow. Reuse exact tested artifacts.
# Owner explicitly authorized runtime update + temporary close-only adapter + test.
# Never build, download arbitrary binaries, or repeat a test on Actions rerun.
if(-not $ScenarioDll -and -not $ScenarioSHA256){
    $updateReceipt=[ordered]@{Schema=1;Status='blocked';Stage='preflight';Requested=$false;OwnerConsent='P6-runtime-upgrade-and-idle-adapter';OldSHA256='66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3';NewSHA256=$pluginHash}
    try{
        Assert-DDWindows
        if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $env:DD_P5_TOKEN -or -not [Environment]::UserInteractive){throw 'startup-authorized-run-required'}
        $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'startup-non-elevated-required'}
        $installation=Find-DDInstallation
        $root=$installation.Root
        Assert-DDEditorClosed $root
        if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'startup-editor-active'}
        $installed=Get-DDSafePath $root $script:DDPlugin
        $record=Read-DDJournal $root
        $updateReceipt.BeforeSHA256=Get-DDHash $installed
        if($record.PluginSHA256 -cne $updateReceipt.OldSHA256 -or $updateReceipt.BeforeSHA256 -cne $updateReceipt.OldSHA256 -or (Get-DDLoaderState $root) -ne 'Pinned' -or (Test-DDOtherExtensions $root)){throw 'startup-update-existing-conflict'}
        $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
        if($metadata.Length -lt 2 -or @($metadata[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'startup-profile-identity'}
        $local=[Environment]::GetFolderPath('LocalApplicationData')
        if(-not [IO.Path]::IsPathRooted($local)){throw 'startup-profile-root'}
        $data=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
        Assert-DDStartupRecoveryClear $data 'RecoveryBeforeUpdate'
        $updateReceipt.Recovery=$receipt.RecoveryBeforeUpdate
        $updateReceipt.Stage='pinned-artifacts'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
        $ProgressPreference='SilentlyContinue'
        $headers=@{Authorization='Bearer '+$env:DD_P5_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
        $memoryZip=Join-Path $RunDirectory 'p6-memory.zip'
        $closeZip=Join-Path $RunDirectory 'p6-close.zip'
        foreach($item in @(@{Id=16103792381;Path=$memoryZip;Hash='6A6F9032A58384D590917624E0AF856D6EB11CDF014FC2EC04A392BBDCF79F3E'},@{Id=16103973974;Path=$closeZip;Hash='00AADA653B13997B710B3339518AE5B82021380A47226558D44F1713039721E4'})){
            Invoke-WebRequest -UseBasicParsing -Uri ('https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/'+$item.Id+'/zip') -Headers $headers -OutFile $item.Path -TimeoutSec 60
            if((Get-DDHash $item.Path) -cne $item.Hash){throw 'startup-artifact-hash'}
        }
        $env:DD_P5_TOKEN=$null;$headers=$null
        $memDir=Join-Path $RunDirectory 'memory'
        $closeDir=Join-Path $RunDirectory 'close'
        [IO.Compression.ZipFile]::ExtractToDirectory($memoryZip,$memDir)
        [IO.Compression.ZipFile]::ExtractToDirectory($closeZip,$closeDir)
        $candidateZip=Join-Path $memDir 'DDOptimizer-0.2.0-P6-memory-candidate.zip'
        if((Get-DDHash $candidateZip) -cne '23A82D34797F1875D4B9096B9D1C2340EB743BFD517329B623E70CFC7E991A3C'){throw 'startup-package-hash'}
        $candidate=Join-Path $RunDirectory 'candidate'
        [IO.Compression.ZipFile]::ExtractToDirectory($candidateZip,$candidate)
        if((Get-DDHash (Join-Path $candidate 'build/DDOptimizer.dll')) -cne $pluginHash){throw 'startup-candidate-hash'}
        $adapterFile=Join-Path $closeDir 'DDScenario.dll'
        $adapterHash='633D00243A7B100E8323F50BC4CE8F4BDEEC701210B63C754C3504A69333A746'
        if((Get-DDHash $adapterFile) -cne $adapterHash){throw 'startup-adapter-hash'}
        $updateReceipt.AdapterSHA256=$adapterHash
        $updateReceipt.Stage='runtime-update'
        Assert-DDStartupRecoveryClear $data 'RecoveryBeforeUpdate'
        $updateReceipt.Recovery=$receipt.RecoveryBeforeUpdate
        Assert-DDEditorClosed $root
        if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'startup-editor-active'}
        $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
        $configHash=Get-DDHash $cfg
        $updateReceipt.Requested=$true
        & (Join-Path $candidate 'scripts/Update-UserPreset.ps1') -GameRoot $root -BuildDirectory (Join-Path $candidate 'build') -Choice Apply
        $updateReceipt.AfterSHA256=Get-DDHash $installed
        if($updateReceipt.AfterSHA256 -cne $pluginHash -or (Read-DDJournal $root).PluginSHA256 -cne $pluginHash -or (Get-DDHash $cfg) -cne $configHash -or (Get-DDLoaderState $root) -ne 'Pinned'){throw 'startup-update-postcheck'}
        $updateReceipt.ConfigUnchanged=$true
        $updateReceipt.Status='updated-verified'
        $updateReceipt.Stage='complete'
    }catch{
        $msg=$_.Exception.Message
        $updateReceipt.Reason=if($msg -cmatch '^(startup|upgrade)-[a-z-]+$'){$msg}else{$_.Exception.GetType().Name}
        throw 'startup-update-not-complete'
    }finally{
        $env:DD_P5_TOKEN=$null
        $updateReceipt|ConvertTo-Json -Depth 9|Set-Content -LiteralPath (Join-Path $PackageDirectory 'update-receipt.json') -Encoding UTF8
    }
    & $PSCommandPath -RunDirectory $RunDirectory -PackageDirectory $PackageDirectory -ScenarioDll $adapterFile -ScenarioSHA256 $adapterHash
    return
}
$env:DD_P5_TOKEN=$null
try{
    Assert-DDWindows
    if($ScenarioSHA256 -cne '633D00243A7B100E8323F50BC4CE8F4BDEEC701210B63C754C3504A69333A746' -or -not $ScenarioDll -or (Get-DDHash $ScenarioDll) -cne $ScenarioSHA256){throw 'startup-scenario-pin'}
    if(-not [Environment]::UserInteractive){throw 'startup-interactive-required'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'startup-non-elevated-required'}
    $installation=Find-DDInstallation
    $root=$installation.Root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'startup-editor-active'}
    Assert-DDEditorClosed $root
    $plugin=Get-DDSafePath $root $script:DDPlugin
    $journal=Get-DDSafePath $root $script:DDJournal
    $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $record=Read-DDJournal $root
    if($record.PluginSHA256 -cne $pluginHash -or (Get-DDHash $plugin) -cne $pluginHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or (Test-DDOtherExtensions $root)){throw 'startup-installation-conflict'}
    $stage=Get-DDSafePath $root $record.Stage
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($record.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1 -or (Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock'))){throw 'startup-recovery-conflict'}
    $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($metadata.Length -lt 2 -or @($metadata[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'startup-profile-identity'}
    $local=[Environment]::GetFolderPath('LocalApplicationData')
    if(-not [IO.Path]::IsPathRooted($local)){throw 'startup-profile-root'}
    $data=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-DDStartupRecoveryClear $data 'RecoveryPreflight'
    $section='';$values=@{}
    foreach($line in [IO.File]::ReadLines($cfg)){
        if($line -cmatch '^\s*\[([A-Za-z]+)\]\s*$'){$section=$Matches[1];continue}
        if($line -cmatch '^\s*([A-Za-z]+)\s*=\s*(true|false|-?\d{1,8})\s*$'){$values[$section+'/'+$Matches[1]]=$Matches[2]}
    }
    foreach($key in @('General/Enabled','SessionMonitor/Enabled','Thumbnails/ExperimentalReleaseCpuCopy','Thumbnails/ExperimentalReleasePooledDecoder','Thumbnails/ExperimentalDirectAllocation','Catalog/ExperimentalDeferredLayout','Catalog/ExperimentalLazyVideoThumbnails')){if($values[$key] -ne 'true'){throw 'startup-preset-conflict'}}
    if($values['Diagnostics/Enabled'] -ne 'false' -or $values['Performance/MaxFPS'] -ne '0' -or $values['Performance/OverrideVSync'] -ne 'false'){throw 'startup-preset-conflict'}
    $receipt.PluginSHA256=$pluginHash;$receipt.GameSHA256=$installation.GameHash
    $session=(Get-Process -Id $PID).SessionId
    $clients=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)
    try{
        if($clients.Count -ne 1 -or -not $clients[0].Path){throw 'startup-steam-unavailable'}
        $steam=$clients[0].Path
    }finally{foreach($client in $clients){$client.Dispose()}}
    $idle=Wait-DDSteamIdle $root
    if($idle.Status -ne 'ready'){throw 'startup-steam-busy'}
    $token=[guid]::NewGuid().ToString('N')
    $scenarioRoot=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-ab-'+$token)
    Assert-DDDirectoryTree (Split-Path -Parent $scenarioRoot)
    if(Test-Path -LiteralPath $scenarioRoot){throw 'startup-scenario-root-conflict'}
    [void][IO.Directory]::CreateDirectory($scenarioRoot)
    [IO.File]::WriteAllText((Join-Path $scenarioRoot 'permit'),'p6-idle')
    $receipt.LocalScenarioDirectoryId=Split-Path -Leaf $scenarioRoot
    $adapter=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-DDEditorClosed $root
        if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -or (Test-DDOtherExtensions $root) -or (Test-Path -LiteralPath $adapter)){throw 'startup-adapter-conflict'}
        # Stage a complete verified file before publishing the loader-visible DLL.
        $staged=Join-Path $scenarioRoot 'adapter-staged.dll'
        [IO.File]::Copy($ScenarioDll,$staged,$false)
        if((Get-DDHash $staged) -cne $ScenarioSHA256){throw 'startup-adapter-stage-hash'}
        [IO.File]::WriteAllText((Join-Path $scenarioRoot 'adapter-owner.txt'),$ScenarioSHA256)
        [IO.File]::Move($staged,$adapter)
        $adapterInstalled=$true
        $receipt.AdapterInstalled=$true;$receipt.OwnerInstallationModifiedByTest=$true;$receipt.AdapterSHA256=$ScenarioSHA256
        if((Get-DDHash $adapter) -cne $ScenarioSHA256){throw 'startup-adapter-hash'}
    }finally{$lock.Dispose()}
    # Keep Unity's raw log outside workflow-owned scratch cleanup until a proven exit.
    $launchDir=New-DDWorkDirectory
    $receipt.LocalLogDirectoryId=Split-Path -Leaf $launchDir
    $observation=New-DDLaunchObservation $launchDir $root $steam
    Assert-DDEditorClosed $root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'startup-editor-active'}
    Assert-DDStartupRecoveryClear $data 'RecoveryBeforeLaunch'
    $launch=[datetime]::UtcNow
    $receipt.Stage='launch';$request.Status='requested';$receipt.Requested=$true
    # The command-line token establishes ownership independently of the adapter pid marker.
    $launcher=Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-scenario',$token,'-logFile',('"'+(Join-Path $launchDir 'unity.log')+'"')) -PassThru
    try{$request.Returned=$true}finally{$launcher.Dispose()}
    $deadline=$launch.AddSeconds(150)
    $receipt.Stage='observe'
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
        if($observation.ForeignObserved -or $observation.Exited){break}
        if($observation.Handle -and -not $observation.IdentityUnknown){
            $ownedPid=$observation.Handle.Id
            $ev=Get-DDOwnedMonitor $ownedPid $launch $pluginHash
            $monitor=Test-DDMonitorObservation $ev $false
            $comparison=Get-DDMemoryComparison $ev $observation.Handle
            if($comparison){$receipt.OSComparisons+=@($comparison)}
            if($monitor.Status -eq 'valid' -and @($receipt.OSComparisons|Where-Object Status -eq 'matched').Count -ge 3 -and -not @($receipt.OSComparisons|Where-Object Status -eq 'mismatch').Count){break}
        }elseif(-not $observation.CandidateObserved -and [datetime]::UtcNow -ge $launch.AddSeconds(60)){break}
        Start-Sleep -Seconds 2
    }
    $receipt.Status='startup-observed'
}catch{
    $receipt.Reason=if($_.Exception.Message -cmatch '^startup-[a-z-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}
}finally{
    if($observation -and $launch){
        # Request only native orderly exit of the proven owned idle process.
        # No force kill, input injection, or handling of a save/recovery dialog.
        try{
            if($ownedPid -and $observation.Handle -and -not $observation.Handle.HasExited -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown){
                # If an unexpected campaign/recovery directory appeared, do not close.
                $closeAllowed=$true
                try{Assert-DDStartupRecoveryClear $data 'RecoveryBeforeClose'}catch{$closeAllowed=$false;$receipt.CloseOutcome='recovery-conflict'}
                if($closeAllowed){
                    Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
                    if(-not $observation.ForeignObserved -and -not $observation.IdentityUnknown -and -not $observation.Handle.HasExited){
                        $pidFile=Join-Path $scenarioRoot 'pid'
                        $marker=Get-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
                        $claim=0
                        if(-not $marker -or $marker.PSIsContainer -or ($marker.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $marker.Length -gt 16 -or -not [int]::TryParse([IO.File]::ReadAllText($pidFile),[ref]$claim) -or $claim -ne $ownedPid){
                            $receipt.CloseOutcome='adapter-identity-unconfirmed'
                        }else{
                            $permit=Join-Path $scenarioRoot 'permit'
                            if([IO.File]::ReadAllText($permit) -cne 'p6-idle'){throw 'startup-permit-conflict'}
                            $quit=Join-Path $scenarioRoot 'quit'
                            [IO.File]::Open($quit,[IO.FileMode]::CreateNew).Dispose()
                            $receipt.CloseMethod='native-confirm-exit-owned-idle'
                            $receipt.CloseRequested=$true;$receipt.CloseOutcome='requested-no-exit'
                            [void]$observation.Handle.WaitForExit(20000)
                            $accepted=Join-Path $scenarioRoot 'quit-accepted'
                            $refused=Join-Path $scenarioRoot 'quit-refused'
                            $receipt.CloseAccepted=(Test-Path -LiteralPath $accepted -PathType Leaf) -and ([IO.File]::ReadAllText($accepted) -ceq 'native-force-quit')
                            if(Test-Path -LiteralPath $refused -PathType Leaf){
                                $receipt.CloseOutcome='native-close-refused'
                                $code=[IO.File]::ReadAllText($refused)
                                if($code -cin @('p6-not-idle','p6-close-exception')){$receipt.CloseRefusal=$code}
                            }elseif($observation.Handle.HasExited){$receipt.CloseOutcome='exited'}
                        }
                    }
                }
            }
            Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
            $receipt.OwnedPid=$ownedPid;$receipt.Exited=$observation.Exited;$receipt.ExitCode=$observation.ExitCode
            $ev=if($ownedPid){Get-DDOwnedMonitor $ownedPid $launch $pluginHash}else{$null}
            $receipt.Monitor=Test-DDMonitorObservation $ev $true
            $activeMonitor=($receipt.Monitor.FreshActive -ge 3)
            Save-DDLaunchObservation $observation $launch (Join-Path $PackageDirectory 'launch.json') $idle $request $activeMonitor
            $receipt.RAMVerified=(@($receipt.OSComparisons|Where-Object Status -eq 'matched').Count -ge 3 -and -not @($receipt.OSComparisons|Where-Object Status -eq 'mismatch').Count)
            if($receipt.Monitor.Status -eq 'valid' -and $receipt.RAMVerified -and $receipt.CloseRequested -and $receipt.CloseAccepted -and $receipt.CloseOutcome -ceq 'exited' -and $receipt.Exited -and $observation.ExitCode -eq 0 -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown){$receipt.Status='startup-monitor-passed'}
        }catch{$receipt.FinalEvidence='unavailable'}finally{if($observation.Handle){$observation.Handle.Dispose()}}
    }
    # Revoke the unique permit even if the native close failed. Never delete
    # a loaded adapter or its raw log; preserve the owned paths for recovery.
    $receipt.AdapterRemoved=(-not $adapterInstalled)
    $safeCleanup=(-not $receipt.Requested) -or ($observation.Exited -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown)
    if($scenarioRoot){
        try{
            Assert-DDDirectoryTree $scenarioRoot
            $permit=Join-Path $scenarioRoot 'permit'
            if(Test-Path -LiteralPath $permit -PathType Leaf){
                $pi=Get-Item -LiteralPath $permit -Force
                if(-not ($pi.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $pi.Length -eq 7 -and [IO.File]::ReadAllText($permit) -ceq 'p6-idle'){[IO.File]::Delete($permit);$receipt.PermitRevoked=$true}
            }
        }catch{}
        if($safeCleanup){
            try{
                $items=@(Get-ChildItem -LiteralPath $scenarioRoot -Force)
                if(-not @($items|Where-Object {$_.Name -cnotin @('pid','quit','quit-accepted','quit-refused','adapter-owner.txt','adapter-staged.dll') -or $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}).Count){
                    foreach($item in $items){[IO.File]::Delete($item.FullName)}
                    [IO.Directory]::Delete($scenarioRoot)
                }else{$receipt.ScenarioCleanupDeferred=$true}
            }catch{$receipt.ScenarioCleanupDeferred=$true}
        }else{$receipt.ScenarioCleanupDeferred=$true}
    }
    if($adapterInstalled -and $safeCleanup){
        try{
            $lock=Enter-DDDeploymentLock $root
            try{
                Assert-DDEditorClosed $root
                if(-not @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -and (Get-DDHash $adapter) -ceq $ScenarioSHA256){
                    [IO.File]::Delete($adapter);$receipt.AdapterRemoved=$true
                }
            }finally{$lock.Dispose()}
        }catch{}
    }
    if($receipt.Status -ceq 'startup-monitor-passed' -and -not $receipt.AdapterRemoved){$receipt.Status='startup-monitor-adapter-cleanup-incomplete'}
    if($launchDir){
        $receipt.CleanupDeferred=$true
        if(-not $receipt.Requested -or ($observation.Exited -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown)){
            # Only the single known file inside our fresh, randomly named directory.
            try{
                Assert-DDDirectoryTree $launchDir
                $items=@(Get-ChildItem -LiteralPath $launchDir -Force)
                if(-not @($items|Where-Object {$_.Name -cne 'unity.log' -or $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}).Count){
                    foreach($item in $items){[IO.File]::Delete($item.FullName)}
                    [IO.Directory]::Delete($launchDir)
                    $receipt.CleanupDeferred=$false
                }
            }catch{}
        }
    }
    $receipt|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $PackageDirectory 'startup-receipt.json') -Encoding UTF8
    # Existing collector projects only sanitized session evidence.
    & (Join-Path $PSScriptRoot 'Windows-MonitorObserve.ps1') -RunDirectory $RunDirectory -PackageDirectory $PackageDirectory
}
# The receipt is authoritative; never report green CI for an incomplete product test.
if($receipt.Status -cne 'startup-monitor-passed'){throw 'startup-test-incomplete'}

# Owner consent received 2026-12-07 in developer chat: «Разрешаю сейчас и впредь.»
# Owner subsequently explicitly authorized the candidate update, temporary close-only
# adapter, and one confirming startup/monitor/normal exit test. No imports, campaign
# operations, profile changes, input simulation, or foreign-process actions.
