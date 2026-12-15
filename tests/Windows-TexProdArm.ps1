[CmdletBinding()]
param([Parameter(Mandatory)][string]$PreparedRun,[string]$ProbeSHA256,[string]$RuntimeHash,[ValidateSet('enabled','disabled')][string]$Mode='enabled',[switch]$Live,[switch]$CheckOnly)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/LaunchEvidence.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/GPU.ps1')
. (Join-Path $PSScriptRoot '../installer/payload/UserPreset.ps1')
$r=[ordered]@{Schema=1;Status='blocked';Stage='guards';Revision=$env:GITHUB_SHA;PreparedRun=$PreparedRun;Mode=$Mode;Requested=$false;ProbeInstalled=$false;ProbeRemoved=$false;OwnedProcess=$false;Exited=$false;RuntimeChanged=$false;ProfileRollback='not-claimed';GpuCounters=[ordered]@{};Signals=[ordered]@{};Issues=@()}
$arm=$null;$armCreated=$false;$token=$null;$root=$null;$adapter=$null;$observation=$null;$launch=$null;$ownedPid=0;$cfgBefore=$null;$installed=$false;$safe=$false
$accepted=if($Live){$RuntimeHash}else{'015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22'}
$referenceHash='50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702'
$workloadHash='F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63'
function OptionalHash([string]$Path){if(Test-Path -LiteralPath $Path -PathType Leaf){Get-DDHash $Path}else{'absent'}}
function Assert-Closed {
    Assert-DDEditorClosed $root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'tex-editor-active'}
}
function Assert-Install([bool]$AllowAdapter,[bool]$LockHeld=$false){
    Assert-Closed
    if((Get-DDHash $plugin) -cne $accepted -or (Read-DDJournal $root).PluginSHA256 -cne $accepted -or (Get-DDHash $journal) -cne $journalHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or
       (Get-DDHash $i.Assembly) -cne $gameHash -or (Test-DDOtherExtensions $root $(if($AllowAdapter){$probeHash}else{''}))){throw 'tex-install-conflict'}
    if(-not $LockHeld -and (Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock'))){throw 'tex-deployment-lock'}
    if((Get-DDHash $cfg) -cne $cfgBefore.Hash -or (OptionalHash $txn) -cne $txnHash){throw 'tex-config-concurrent-change'}
    if(Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-install.json')){throw 'tex-alpha-conflict'}
    $record=Read-DDJournal $root
    $stage=Get-DDSafePath $root $record.Stage
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($record.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1 -or @(Get-ChildItem -LiteralPath $root -Filter '.ddoptimizer-stage-*' -Force).Count -ne 1){throw 'tex-recovery-install'}
    Assert-DDDirectoryTree $dataRoot
    if((Test-Path -LiteralPath $dataRoot -PathType Container) -and @(Get-ChildItem -LiteralPath $dataRoot -Directory -Filter 'SaveFile_*' -Force).Count){throw 'tex-native-recovery'}
}
function OwnedCommand {
    if(-not $observation -or -not $observation.Handle -or $observation.Exited -or $observation.ForeignObserved -or $observation.IdentityUnknown){return $false}
    try{
        $p=$observation.Handle
        $cmd=(Get-CimInstance Win32_Process -Filter ('ProcessId='+$p.Id) -OperationTimeoutSec 5 -ErrorAction Stop).CommandLine
        return (-not $p.HasExited -and $p.Path -eq $i.Exe -and $p.SessionId -eq $session -and $p.StartTime.ToUniversalTime() -ge $launch -and
          $cmd -match ('(?:^|\s)-ddoptimizer-scenario\s+["]?'+$token+'(?:["\s]|$)') -and $cmd -notmatch '(?i)-ddoptimizer-(?:control|trial|no-[a-z-]+)(?=[\s"]|$)')
    }catch{return $false}
}
function Read-Marker([string]$Name,[int]$Max=20000){
    if(-not $arm){return $null}
    $path=Join-Path $arm $Name
    if(-not(Test-Path -LiteralPath $path -PathType Leaf)){return $null}
    $item=Get-Item -LiteralPath $path -Force
    if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -gt $Max){throw 'tex-marker-bound'}
    $v=[IO.File]::ReadAllText($path)
    if($v -cnotmatch '^[A-Za-z0-9 ._\r\n-]{1,20000}$'){throw 'tex-marker-format'}
    $v
}
function Read-Signals {
    foreach($name in @('features','badge','editor-badge','manifest-count','manifest','scope','eligible','eligible-list','eligible-payload','eligibility-debug','excluded-count','excluded-gpu','excluded-final-count','excluded-final-gpu','excluded-observed','cache-multiplicity','native-settle','native-settle-trace','stock-owner-shape','stock-stamp','product-instances','publication-identity','release-count','payload','phase-pre-load','catalog-work-menu','catalog-work-registration','catalog-work-window','focus-state','publication-memory','phase-after-register','phase-after-release','measurement-order','phase-after-window','phase-after-readback','gpu','alpha-before','alpha-after','ready-sanity','ready-diagnostics','ready-trace','samples','window-quiet','memory-quality','preview','drag','inspector','transition','log-counts','complete','error','quit-accepted','quit-refused')){
        $v=Read-Marker $name
        if($null -ne $v){$r.Signals[$name]=$v}
    }
}
function Remove-OwnScratch {
    if((Split-Path -Leaf $arm) -cne ('ddoptimizer-tex-prod-arm-'+$token)){throw 'tex-scratch-identity'}
    Assert-DDDirectoryTree $arm
    $items=@(Get-ChildItem -LiteralPath $arm -Force)
    if(@($items|Where-Object {$_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}).Count){throw 'tex-scratch-tree'}
    foreach($item in $items){[IO.File]::Delete($item.FullName)}
    [IO.Directory]::Delete($arm)
}
try{
    Assert-DDWindows
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not [Environment]::UserInteractive){throw 'tex-live-authorization'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'tex-elevated'}
    if(([bool]$Live -eq [bool]$CheckOnly) -or ($Live -and ($env:DD_TEX_PROD_LIVE_AUTH -cne '1' -or $ProbeSHA256 -cnotmatch '^[A-F0-9]{64}$'))){throw 'tex-live-mode'}
    if($PreparedRun -cnotmatch '^\d{1,20}$'){throw 'tex-prepared-run-id'}
    $prepared=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-qa-'+$PreparedRun)
    Assert-DDDirectoryTree $prepared
    $identity=Get-Content -LiteralPath (Get-DDSafePath $prepared 'identity.json') -Raw -Encoding UTF8|ConvertFrom-Json
    $source=Join-Path $PSScriptRoot 'TexProdProbe.cs'
    $probe=Get-DDSafePath $prepared 'DDScenario.dll'
    $probeHash=Get-DDHash $probe
    if($identity.PolicySHA256 -cne (Get-DDHash (Join-Path $PSScriptRoot 'TexV1Policy.cs'))){throw 'tex-policy-identity'}
    if($identity.ProbeSHA256 -cne $probeHash -or $identity.SourceSHA256 -cne (Get-DDHash $source) -or ($Live -and $ProbeSHA256 -cne $probeHash)){throw 'tex-prepared-identity'}
    $groupFile=Get-DDSafePath $prepared 'group.tsv'
    $keyFile=Get-DDSafePath $prepared 'manifest-key'
    $groupHash=Get-DDHash $groupFile
    if($identity.AllowlistSHA256 -cne $groupHash -or ($groupHash -cne '60B0F2B03151D81299D2D46C5271A37FABE69CBC8742E4D33A726AF01415DBC8') -or
       (Get-DDHash $keyFile) -cne $identity.ManifestKeySHA256 -or (Get-Item -LiteralPath $keyFile).Length -ne 32){throw 'tex-group-identity'}
    $r.AllowlistSHA256=$groupHash
    $r.ProbeSHA256=$probeHash;$r.SourceSHA256=$identity.SourceSHA256;$r.PolicySHA256=$identity.PolicySHA256
    if($identity.RuntimeSHA256 -cne $RuntimeHash -or $RuntimeHash -cnotmatch '^[A-F0-9]{64}$' -or $env:COMPUTERNAME -ine 'DESKTOP-CR6BKMP'){throw 'tex-product-arm-identity'}
    $r.Stage='fresh-read-only-gate'
    $gate=$null
    if($CheckOnly){
    $gateLines=@(& (Join-Path $PSScriptRoot 'Windows-TexV1Preflight.ps1') -GateOnly)
    $gateLine=@($gateLines|Where-Object {$_ -like 'TEX_RECEIPT *'})
    if($gateLine.Count -ne 1){throw 'tex-gate-receipt'}
    $gate=$gateLine[0].Substring(12)|ConvertFrom-Json
    $r.LiveBlockers=@($gate.LiveBlockers)
    # Steam process count is a launch-only precondition. Do not waive it
    # for -Live; offline owned-copy validation can run with Steam stopped.
    $preparationBlockers=@($gate.LiveBlockers|Where-Object {$_ -cne 'steam-not-unique'})
    if($gate.Status -cne 'gate-observed' -or $preparationBlockers.Count){throw 'tex-live-preflight'}
    }
    $i=Find-DDInstallation
    $root=$i.Root;$gameHash=$i.GameHash
    if($gameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or $i.BuildId -cne '26266074'){throw 'tex-live-game'}
    # Check every compiler reference against the exact compiled probe.
    foreach($property in $identity.ReferenceHashes.PSObject.Properties){
        $n=$property.Name
        if($n -cnotmatch '^[A-Za-z0-9._-]+\.dll$'){throw 'tex-reference-name'}
        $file=if($n -in @('BepInEx.dll','0Harmony.dll')){Get-DDSafePath $root ('BepInEx/core/'+$n)}else{Get-DDSafePath $root ($script:DDManaged+'/'+$n)}
        if((Get-DDHash $file) -cne $property.Value){throw 'tex-compiled-reference-changed'}
    }
    $plugin=Get-DDSafePath $root $script:DDPlugin;$journal=Get-DDSafePath $root $script:DDJournal
    $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $txn=Get-DDSafePath $root 'DDOptimizer-0.2-gui-preset/transaction.json'
    $adapter=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $journalHash=Get-DDHash $journal;$cfgBefore=Read-DDPresetBytes $cfg;$txnHash=OptionalHash $txn
    if($CheckOnly -and ($journalHash -cne $gate.JournalSHA256 -or $cfgBefore.Hash -cne $gate.CfgSHA256)){throw 'tex-gate-race'}
    if($Live -and $cfgBefore.Hash -cne $identity.ConfigSHA256.$Mode){throw 'tex-product-config-identity'}
    $info=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($info.Length -lt 2 -or @($info[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'tex-profile-identity'}
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent ([Environment]::GetFolderPath('LocalApplicationData'))) 'LocalLow') $info[0]) $info[1]
    Assert-Install $false
    $reference=Read-DDReferencePlan (Split-Path -Parent $PSScriptRoot) $i
    $story=Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.ddstory'
    if((Get-DDHash $story) -cne $referenceHash -or $reference.ManifestSHA256 -cne $workloadHash){throw 'tex-reference'}
    $r.GameSHA256=$gameHash;$r.RuntimeSHA256=$accepted;$r.ReferenceSHA256=$referenceHash;$r.WorkloadSHA256=$workloadHash
    $r.JournalBeforeSHA256=$journalHash;$r.CfgBeforeSHA256=$cfgBefore.Hash;$r.PresetTransactionBeforeSHA256=$txnHash
    $r.Stage='stock-source-recheck'
    $rows=[IO.File]::ReadAllLines($groupFile)
    if($rows.Length -ne 8){throw 'tex-group-count'}
    $dlc=(Get-DDSafePath $root 'dlc')+'\'
    foreach($line in $rows){
        $parts=$line.Split([char]9)
        if($parts.Length -ne 12 -or $parts[0] -cnotmatch '^stock-\d{2}$' -or $parts[1] -cne 'background' -or $parts[2] -cne 'DLC' -or $parts[10] -cnotmatch '^[A-F0-9]{64}$'){throw 'tex-group-row'}
        $path=[IO.Path]::GetFullPath([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($parts[3])))
        if(-not $path.StartsWith($dlc,[StringComparison]::OrdinalIgnoreCase)){throw 'tex-group-path'}
        $file=Get-DDReferenceFile ($dlc.TrimEnd('\')) ($path.Substring($dlc.Length))
        if((Get-Item -LiteralPath $file).Length -ne [long]$parts[9] -or (Get-DDHash $file) -cne $parts[10]){throw 'tex-group-content'}
    }
    $r.Stage='owned-copy'
    $token=[guid]::NewGuid().ToString('N')
    $arm=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-arm-'+$token)
    Assert-DDDirectoryTree (Split-Path -Parent $arm)
    if(Test-Path -LiteralPath $arm){throw 'tex-scratch-conflict'}
    [void][IO.Directory]::CreateDirectory($arm)
    $armCreated=$true
    [IO.File]::Copy($story,(Join-Path $arm 'scenario.ddstory'),$false)
    if((Get-DDHash (Join-Path $arm 'scenario.ddstory')) -cne $referenceHash){throw 'tex-copy'}
    [IO.File]::WriteAllLines((Join-Path $arm 'reference-plan'),[string[]]$reference.Lines,[Text.UTF8Encoding]::new($false))
    [IO.File]::Copy($groupFile,(Join-Path $arm 'group.tsv'),$false)
    [IO.File]::Copy($keyFile,(Join-Path $arm 'manifest-key'),$false)
    [IO.File]::WriteAllText((Join-Path $arm 'allowlist-hash'),$groupHash)
    [IO.File]::WriteAllText((Join-Path $arm 'candidate-hash'),$RuntimeHash)
    if((Get-DDHash (Join-Path $arm 'group.tsv')) -cne $groupHash -or (Get-DDHash (Join-Path $arm 'manifest-key')) -cne $identity.ManifestKeySHA256){throw 'tex-group-copy'}
    [IO.File]::WriteAllBytes((Join-Path $arm 'cfg-before.bin'),$cfgBefore.Bytes)
    if((Get-DDHash (Join-Path $arm 'cfg-before.bin')) -cne $cfgBefore.Hash){throw 'tex-backup'}
    [IO.File]::Copy($probe,(Join-Path $arm 'staged.dll'),$false)
    if((Get-DDHash (Join-Path $arm 'staged.dll')) -cne $probeHash){throw 'tex-staged-probe'}
    $r.OwnedCopyVerified=$true
    if($CheckOnly){
        $r.Status='prepared';$r.Stage='complete'
        $safe=$true
    } else {
    $r.Stage='install-probe'
    $session=(Get-Process -Id $PID).SessionId
    $clients=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)
    try{if($clients.Count -ne 1 -or -not $clients[0].Path){throw 'tex-steam'};$steam=$clients[0].Path}finally{foreach($client in $clients){$client.Dispose()}}
    if((Wait-DDSteamIdle $root).Status -ne 'ready'){throw 'tex-steam-busy'}
    [IO.File]::WriteAllText((Join-Path $arm 'permit'),('tex-prod-'+$Mode))
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-Install $false $true
        if(Test-Path -LiteralPath $adapter){throw 'tex-slot-conflict'}
        [IO.File]::Move((Join-Path $arm 'staged.dll'),$adapter)
        $installed=$true;$r.ProbeInstalled=$true
    }finally{$lock.Dispose()}
    Assert-Install $true
    if((Get-DDHash $adapter) -cne $probeHash){throw 'tex-adapter-hash'}
    $observation=New-DDLaunchObservation $arm $root $steam
    $launch=[datetime]::UtcNow
    $r.Stage='observe';$r.Requested=$true
    $launcher=Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-scenario',$token,'-logFile',('"'+(Join-Path $arm 'unity.log')+'"')) -PassThru
    try{}finally{$launcher.Dispose()}
    $deadline=$launch.AddSeconds(480)
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $arm $token $launch $i $session
        if($observation.ForeignObserved -or $observation.IdentityUnknown){throw 'tex-editor-identity'}
        if($observation.Handle -and -not $ownedPid -and (OwnedCommand)){
            $ownedPid=$observation.Handle.Id;$r.OwnedProcess=$true
        }
        if($ownedPid -and -not(Test-Path -LiteralPath (Join-Path $arm 'start'))){
            $claim=0
            if([int]::TryParse((Read-Marker 'pid' 32),[ref]$claim) -and $claim -eq $ownedPid){
                [IO.File]::Open((Join-Path $arm 'start'),[IO.FileMode]::CreateNew).Dispose()
            }
        }
        if($ownedPid -and (OwnedCommand)){
            foreach($phase in @('before','after')){
                if(-not $r.GpuCounters.Contains($phase) -and (Read-Marker ('gpu-'+$phase+'-ready')) -ceq 'sample'){
                    $sample=Get-DDGpuSample $ownedPid
                    $r.GpuCounters[$phase]=[ordered]@{Valid=$sample.Valid;Source=$sample.Source;DedicatedMiB=$sample.Dedicated;SharedMiB=$sample.Shared}
                }
            }
        }
        if($observation.Exited -or (Read-Marker 'error')){break}
        if((Read-Marker 'complete') -ceq 'product-functional'){
            if($observation.Handle -and -not $observation.Handle.HasExited){[void]$observation.Handle.WaitForExit(30000)}
            break
        }
        Start-Sleep -Milliseconds 500
    }
    Read-Signals
    $count=0
    if(-not [int]::TryParse([string]$r.Signals['eligible'],[ref]$count) -or $count -lt 1 -or $count -gt 7){throw 'tex-product-scope-count'}
    $expected=if($Mode -ceq 'enabled'){[string]$count}else{'0'}
    $logical=0L
    if(-not [long]::TryParse([string]$r.Signals['eligible-payload'],[ref]$logical) -or $logical -le 0){throw 'tex-product-scope-payload'}
    $expectedPayload=if($Mode -ceq 'enabled'){[string]$logical}else{'0'}
    $ids=@($r.Signals['eligible-list'] -split ' ')
    if($ids.Count -ne $count -or @($ids|Sort-Object -Unique).Count -ne $count -or @($ids|Where-Object {$_ -cnotmatch '^stock-0[2-8]$'}).Count){throw 'tex-product-scope-ids'}
    $features=if($Mode -ceq 'enabled'){'1 1 1 1 1 1'}else{'1 1 1 1 1 0'}
    if(-not $r.OwnedProcess -or $r.Signals['complete'] -cne 'product-functional' -or $r.Signals.Contains('error') -or
       $r.Signals['features'] -cne $features -or $r.Signals['release-count'] -cne $expected -or
       $r.Signals['publication-identity'] -cne "$count $count" -or $r.Signals['payload'] -cne $expectedPayload -or
       $r.Signals['scope'] -cne 'stock-02 stock-03 stock-04 stock-05 stock-06 stock-07 stock-08' -or
       $r.Signals['transition'] -cne "same $count" -or -not $r.Signals['excluded-gpu'] -or -not $r.Signals['excluded-final-gpu'] -or
       $r.Signals['inspector'] -cne 'native-selection-bound'){throw 'tex-product-functional-incomplete'}
    $r.Scope='product-native-acceptance'
    $r.Status='observed'
    }
}catch{
    $r.FailureLine=$_.InvocationInfo.ScriptLineNumber
    $r.Reason=if($_.Exception.Message -cmatch '^tex-[a-z0-9-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}
}finally{
    if($observation -and $launch){
        try{
            Update-DDLaunchObservation $observation $arm $token $launch $i $session
            if($ownedPid -and (OwnedCommand)){
                $claim=0
                if([int]::TryParse((Read-Marker 'pid' 32),[ref]$claim) -and $claim -eq $ownedPid){
                    $quit=Join-Path $arm 'quit'
                    if(-not(Test-Path -LiteralPath $quit)){[IO.File]::Open($quit,[IO.FileMode]::CreateNew).Dispose()}
                    [void]$observation.Handle.WaitForExit(20000)
                }
            }
            Update-DDLaunchObservation $observation $arm $token $launch $i $session
            Read-Signals
            $r.Exited=$observation.Exited;$r.ExitCode=$observation.ExitCode
            $safe=$observation.Exited -and -not $observation.ForeignObserved -and -not $observation.IdentityUnknown -and $r.OwnedProcess
            if(-not $safe -or $r.ExitCode -ne 0 -or $r.Signals['quit-accepted'] -cne 'native-force-quit'){$r.Issues+=@('normal-exit-unverified')}
        }catch{$r.Issues+=@('launch-final-evidence');$safe=$false}
        finally{if($observation.Handle){$observation.Handle.Dispose()}}
    }elseif(-not $r.Requested){$safe=$true}
    if($installed -and $safe){
        try{
            $lock=Enter-DDDeploymentLock $root
            try{
                Assert-Closed
                if((Get-DDHash $adapter) -cne $probeHash){throw 'tex-probe-ownership'}
                [IO.File]::Delete($adapter);$r.ProbeRemoved=$true
            }finally{$lock.Dispose()}
        }catch{$r.Issues+=@('probe-cleanup-deferred');$safe=$false}
    }
    if($r.Requested -and $safe){
        try{
            Assert-Closed
            $r.RuntimeUnchanged=(Get-DDHash $plugin) -ceq $accepted
            $r.JournalUnchanged=(Get-DDHash $journal) -ceq $journalHash
            $r.LoaderUnchanged=(Get-DDLoaderState $root) -ceq 'Pinned'
            $r.PresetTransactionUnchanged=(OptionalHash $txn) -ceq $txnHash
            $after=Read-DDPresetBytes $cfg
            $r.CfgByteIdentical=$after.Hash -ceq $cfgBefore.Hash
            # The exact prior public runtime-header normalization is the only allowed difference.
            # Do not write/restore over a concurrent user edit.
            $r.CfgEffectiveUnchanged=($r.CfgByteIdentical -or (Test-DDPresetRuntimeEquivalent $after.Bytes $cfgBefore.Bytes))
            $r.ReferenceUnchanged=(Get-DDHash $story) -ceq $referenceHash -and (Read-DDReferencePlan (Split-Path -Parent $PSScriptRoot) $i).ManifestSHA256 -ceq $workloadHash
            Assert-DDDirectoryTree $dataRoot
            $r.RecoveryClear=-not((Test-Path -LiteralPath $dataRoot -PathType Container) -and @(Get-ChildItem -LiteralPath $dataRoot -Directory -Filter 'SaveFile_*' -Force).Count)
            if(-not($r.RuntimeUnchanged -and $r.JournalUnchanged -and $r.LoaderUnchanged -and $r.PresetTransactionUnchanged -and $r.CfgEffectiveUnchanged -and $r.ReferenceUnchanged -and $r.RecoveryClear) -or (Test-DDOtherExtensions $root)){$r.Issues+=@('postcheck-incomplete');$safe=$false}
        }catch{$r.Issues+=@('postcheck-error');$safe=$false}
    }
    if($armCreated -and $safe){
        try{Remove-OwnScratch;$r.ScratchRemoved=$true}catch{$r.Issues+=@('scratch-cleanup-deferred')}
    }elseif($armCreated){
        # Revoke only our permit; retain private diagnostic scratch and any installed
        # inert adapter until its owned process exit is verified. Never kill a process.
        try{
            $permit=Join-Path $arm 'permit'
            if((Test-Path -LiteralPath $permit -PathType Leaf) -and ([IO.File]::ReadAllText($permit) -ceq ('tex-prod-'+$Mode))){[IO.File]::Delete($permit)}
        }catch{}
        $r.Issues+=@('owned-cleanup-deferred')
    }
    if($r.Status -ceq 'observed' -and -not $r.Issues.Count){$r.Status='product-functional';$r.Stage='complete'}
    elseif($r.Status -ceq 'observed' -or ($r.Status -ceq 'prepared' -and ($r.Issues.Count -or -not $r.ScratchRemoved))){$r.Status='incomplete'}
    Write-Output ('TEX_LIVE_RECEIPT '+($r|ConvertTo-Json -Depth 10 -Compress))
}
if($r.Status -cnotin @('prepared','product-functional')){throw 'tex-live-incomplete'}
