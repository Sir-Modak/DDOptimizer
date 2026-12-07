[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
# Launch only after explicit owner consent to this scenario.
# No adapter, installs, trial/control, input simulation, or campaign operations.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/LaunchEvidence.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/MonitorProtocol.ps1')
$env:DD_P5_TOKEN=$null
$pluginHash='66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3'
[void][IO.Directory]::CreateDirectory($PackageDirectory)
[void][IO.Directory]::CreateDirectory($RunDirectory)
$receipt=[ordered]@{Schema=1;Status='blocked';Stage='preflight';Requested=$false;OwnerInstallationModifiedByTest=$false;AdapterInstalled=$false;SceneOperations='not-run';ProfileRollback='not-claimed'}
$observation=$null;$launch=$null;$idle=$null;$request=@{Status='not-requested';Returned=$false}
$ownedPid=0;$monitor=$null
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
try{
    Assert-DDWindows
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
    $observation=New-DDLaunchObservation $RunDirectory $root $steam
    Assert-DDEditorClosed $root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'startup-editor-active'}
    Assert-DDStartupRecoveryClear $data 'RecoveryBeforeLaunch'
    $launch=[datetime]::UtcNow
    $receipt.Stage='launch';$request.Status='requested';$receipt.Requested=$true
    # The unique token only establishes ownership; no adapter is installed.
    $launcher=Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-scenario',$token,'-logFile',('"'+(Join-Path $RunDirectory 'unity.log')+'"')) -PassThru
    try{$request.Returned=$true}finally{$launcher.Dispose()}
    $deadline=$launch.AddSeconds(150)
    $receipt.Stage='observe'
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $RunDirectory $token $launch $installation $session
        if($observation.ForeignObserved -or $observation.Exited){break}
        if($observation.Handle -and -not $observation.IdentityUnknown){
            $ownedPid=$observation.Handle.Id
            $ev=Get-DDOwnedMonitor $ownedPid $launch $pluginHash
            $monitor=Test-DDMonitorObservation $ev $false
            if($monitor.Status -eq 'valid'){break}
        }elseif(-not $observation.CandidateObserved -and [datetime]::UtcNow -ge $launch.AddSeconds(60)){break}
        Start-Sleep -Seconds 2
    }
    $receipt.Status='startup-observed'
}catch{
    $receipt.Reason=if($_.Exception.Message -cmatch '^startup-[a-z-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}
}finally{
    if($observation -and $launch){
        # Request only normal window close of the proven owned process.
        # No force kill, input injection, or handling of a save/recovery dialog.
        try{
            if($ownedPid -and $observation.Handle -and -not $observation.Handle.HasExited -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown){
                $observation.Handle.Refresh()
                $receipt.CloseRequested=$observation.Handle.CloseMainWindow()
                if($receipt.CloseRequested){[void]$observation.Handle.WaitForExit(20000)}
            }
            Update-DDLaunchObservation $observation $RunDirectory $token $launch $installation $session
            Save-DDLaunchObservation $observation $launch (Join-Path $PackageDirectory 'launch.json') $idle $request
            $receipt.OwnedPid=$ownedPid;$receipt.Exited=$observation.Exited
            $ev=if($ownedPid){Get-DDOwnedMonitor $ownedPid $launch $pluginHash}else{$null}
            $receipt.Monitor=Test-DDMonitorObservation $ev $true
            if($receipt.Monitor.Status -eq 'valid' -and $receipt.Exited -and $observation.ExitCode -eq 0 -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown){$receipt.Status='startup-monitor-passed'}
        }catch{$receipt.FinalEvidence='unavailable'}finally{if($observation.Handle){$observation.Handle.Dispose()}}
    }
    $receipt|ConvertTo-Json -Depth 9|Set-Content -LiteralPath (Join-Path $PackageDirectory 'startup-receipt.json') -Encoding UTF8
    # Existing collector projects only sanitized session evidence.
    & (Join-Path $PSScriptRoot 'Windows-MonitorObserve.ps1') -RunDirectory $RunDirectory -PackageDirectory $PackageDirectory
}

# Owner consent received 2026-12-07 in developer chat: «Разрешаю сейчас и впредь.»
# Scope: this installed-editor Steam startup, bounded observation, normal close
# of the proven owned process only. No consent to imports, adapters or profile changes.
# Retain the active-editor and ownership guards; this record is not a launch trigger.
