[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../scripts/UserPreset.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
$access=$env:DD_P5_TOKEN;$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$oldHash='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'
$newHash='6D49B7711657ED6DD71160088A3B7F740F6F4B56F67C7099B8FF1D09E9BEBEA7'
$adapterHash='8FD3EB222671E8C28D5DF21D974A2FAC409D3DBDD847B988AB299241701AF102'
$r=[ordered]@{Schema=1;Status='incomplete';Revision=$env:GITHUB_SHA;Stage='preflight';CandidateSHA256=$newHash;BaselineSHA256=$oldHash;AdapterSHA256=$adapterHash;RuntimeRebuilt=$false;Arms=@();Rollback='not-needed';Issues=@()}
$backup=$null;$mutated=$false;$root=$null;$expected=@{};$original=@{};$paths=@{};$presetStamp=$null;$safeCfg=@{}
function Assert-C4Closed {
    Assert-DDPresetClosed $root
    if(Test-Path -LiteralPath (Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll')){throw 'c4-adapter-conflict'}
}
# Existing preset atomic replacement pattern, generalized to just the three
# exact owned files. A displaced file whose hash differs is never deleted.
function Replace-C4File([string]$dest,[string]$source,[string]$expectedHash,[string]$scratch) {
    $incoming=Join-Path $scratch ('pending-'+[guid]::NewGuid().ToString('N'))
    $displaced=Join-Path $scratch ('displaced-'+[guid]::NewGuid().ToString('N'))
    $targetHash=Get-DDHash $source
    Write-DDPresetNew $incoming ([IO.File]::ReadAllBytes($source))
    if((Get-DDHash $incoming) -cne $targetHash -or (Get-DDHash $dest) -cne $expectedHash){throw 'c4-replace-conflict'}
    Assert-C4Closed
    [IO.File]::Replace($incoming,$dest,$displaced,$false)
    if((Get-DDHash $displaced) -cne $expectedHash -or (Get-DDHash $dest) -cne $targetHash){throw 'c4-displaced-conflict'}
    [IO.File]::Delete($displaced)
}
function Get-C4PresetStamp {
    $dir=Get-DDSafePath $root $script:DDPresetJournal
    if(Test-Path -LiteralPath $dir){
        if((Test-Path -LiteralPath (Join-Path $dir 'pending.cfg')) -or (Test-Path -LiteralPath (Join-Path $dir 'displaced.cfg'))){throw 'c4-preset-interrupted'}
        $txn=Get-DDPresetRecord $root
        return (Get-DDHash (Join-Path $txn.Dir 'transaction.json'))
    }
    return 'absent'
}
function Assert-C4Identity([string]$hash){
    Assert-C4Closed
    if((Get-DDHash $paths.Runtime) -cne $hash -or (Read-DDJournal $root).PluginSHA256 -cne $hash -or (Get-DDLoaderState $root) -ne 'Pinned' -or (Test-DDOtherExtensions $root)){throw 'c4-installation-conflict'}
    $j=Read-DDJournal $root
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($j.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath (Get-DDSafePath $root $j.Stage) -Force).Count -ne 1){throw 'c4-installation-interrupted'}
    if((Get-C4PresetStamp) -cne $presetStamp){throw 'c4-preset-concurrent-change'}
    if((Get-DDHash $i.Assembly) -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or
       (Get-DDHash $av) -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23' -or
       (Get-DDHash $native) -cne '9F030822D810FB2C771FE5935A5494F310C32789ECA8C55DB80B51B611CF5464'){throw 'c4-native-identity'}
}
function Config-C4Canonical([string]$path){
    $section=''
    $rows=[Collections.Generic.List[string]]::new()
    $keys=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($line in [IO.File]::ReadAllLines($path)){
        $v=$line.Trim()
        if(-not $v){continue}
        if($v -cmatch '^\[([^\]]+)\]$'){$section=$Matches[1];$rows.Add('section|'+$section);continue}
        if($v -cmatch '^([^#;=]+?)\s*=\s*(.*)$'){
            if(-not $keys.Add($section+'|'+$Matches[1].Trim())){throw 'c4-config-duplicate'}
            $rows.Add($section+'|value|'+$Matches[1].Trim()+'='+$Matches[2].Trim())
        }else{$rows.Add($section+'|line|'+$v)}
    }
    $a=$rows.ToArray();[Array]::Sort($a,[StringComparer]::Ordinal)
    return (Get-DDPresetHash ([Text.Encoding]::UTF8.GetBytes([string]::Join([char]10,$a))))
}

# Complete B only. A was already measured and the previous recovery restored
# the exact runtime/journal. The three added comments were identified from
# source and hashed diff, not from assumptions about config equivalence.
$r.PriorArtifactA=16152332789;$r.PriorRecoveryArtifact=16152134313
$r.RecoveryId='DDOptimizer-0.2-upgrade-recovery-32d1650f56204c39b5d24b222dc2f69e'
$original=@{Runtime=$oldHash;Config='981F9A38D4F3896EDF7C8965058B50227A6587B8FC1FD3F389A699789038E0A1';Journal='573F04B7CF23F2B0F8C6859F671D3D043A5224A87FBA2CE44AD1F6407B64E3D2'}
$r.Original=$original
$observedHash='179101E7305BF044E41DE2CABEBC8612B15A65980D1CAEB2139EE9F55F25D7E0'
$expectedAHash='D66A653863D16A9751485C79F29F1408BB70F42079355FBCC423E7FDA3D7D69E'
$ownedCfg=$null;$candidateJournalHash=$null;$backupVerified=$false
try{
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $access){throw 'c4-b-scope'}
    $i=Find-DDInstallation;$root=$i.Root
    $managed=Split-Path -Parent $i.Assembly
    $av=Join-Path $managed 'AVProVideo.Runtime.dll';$native=Join-Path (Split-Path -Parent $managed) 'Plugins/x86_64/AVProVideo.dll'
    $paths=@{Runtime=(Get-DDSafePath $root $script:DDPlugin);Config=(Get-DDSafePath $root $script:DDPresetRelative);Journal=(Get-DDSafePath $root $script:DDJournal)}
    Assert-C4Closed
    $backup=Get-DDSafePath $root $r.RecoveryId
    Assert-DDDirectoryTree $backup
    foreach($key in $original.Keys){if((Get-DDHash (Join-Path $backup ('before-'+$key))) -cne $original[$key]){throw 'c4-backup-hash'}}
    $presetStamp=Get-C4PresetStamp;Assert-C4Identity $oldHash
    if((Get-DDHash $paths.Journal) -cne $original.Journal -or (Get-DDHash $paths.Config) -cne $observedHash){throw 'c4-prior-state-changed'}
    $observed=Join-Path $backup 'observed-A.cfg'
    $aConfig=Join-Path $backup 'config-A.cfg'
    if((Get-DDHash $observed) -cne $observedHash -or (Get-DDHash $aConfig) -cne $expectedAHash){throw 'c4-observed-a-hash'}
    $r.Stage='verify-known-serialization'
    $comments=@('## Record local prerelease load samples every ten seconds; restart to change.','# Default value: true','# Setting type: Boolean')
    $section='';$removed=[Collections.Generic.List[string]]::new()
    $filtered=@(foreach($line in [IO.File]::ReadAllLines($observed)){
        if($line.Trim() -cmatch '^\[([^\]]+)\]$'){$section=$Matches[1]}
        if($section -ceq 'SessionMonitor' -and $line.Trim() -cin $comments){$removed.Add($line.Trim());continue}
        $line
    })
    $normalized=Join-Path $RunDirectory 'A-without-known-comments.cfg'
    [IO.File]::WriteAllLines($normalized,[string[]]$filtered,[Text.UTF8Encoding]::new($false))
    if($removed.Count -ne 3 -or @($comments|Where-Object {$_ -cnotin $removed}).Count -or (Config-C4Canonical $normalized) -cne (Config-C4Canonical $aConfig)){throw 'c4-serialization-not-exact'}
    $r.ConfigAChange='only-three-session-monitor-description-lines'
    $r.ConfigAOwnedTime=$true # already independently verified in pinned 16152134313
    $r.Stage='restore-original-config'
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-C4Identity $oldHash
        Replace-C4File $paths.Config (Join-Path $backup 'before-Config') $observedHash $backup
        if((Get-DDHash $paths.Config) -cne $original.Config){throw 'c4-original-config-restore'}
        $r.BaselineRestoredBeforeB=$true;$r.Rollback='byte-exact-restored'
    }finally{$lock.Dispose()}
    $r.Stage='prepare-B-only'
    $aText=[IO.File]::ReadAllText($observed)
    $flagPattern='(?m)^ExperimentalAvProStandardLatency[ \t]*=[ \t]*false(?=\r?$)'
    if([regex]::Matches($aText,$flagPattern).Count -ne 1){throw 'c4-flag-shape'}
    $bText=[regex]::Replace($aText,$flagPattern,'ExperimentalAvProStandardLatency = true')
    $bConfig=Join-Path $backup 'config-B-native-A.cfg'
    $bom=[IO.File]::ReadAllBytes($observed)
    $enc=[Text.UTF8Encoding]::new(($bom.Length -ge 3 -and $bom[0] -eq 239 -and $bom[1] -eq 187 -and $bom[2] -eq 191))
    [IO.File]::WriteAllText($bConfig,$bText,$enc)
    $bHash=Get-DDHash $bConfig
    $candidateJournal=Join-Path $backup 'candidate-Journal'
    $candidateJournalHash=Get-DDHash $candidateJournal
    $j=Get-Content -LiteralPath $candidateJournal -Raw|ConvertFrom-Json
    $priorJ=Read-DDJournal $root
    if($j.PluginSHA256 -cne $newHash -or $j.OwnsLoader -ne $priorJ.OwnsLoader -or $j.Stage -cne $priorJ.Stage){throw 'c4-candidate-journal'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $zip=Join-Path $RunDirectory 'candidate.zip'
    $headers=@{Authorization='Bearer '+$access;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    try{Invoke-WebRequest -UseBasicParsing -Uri 'https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/16149604237/zip' -Headers $headers -OutFile $zip -TimeoutSec 60}finally{$headers=$null}
    if((Get-DDHash $zip) -cne 'DEA0212C1A4808A2927A727F1EC29A034C4AF977CBB68E771BCDB961EA93E1F7'){throw 'c4-artifact-hash'}
    $z=[IO.Compression.ZipFile]::OpenRead($zip)
    try{
        foreach($n in @('DDOptimizer.dll','DDScenario.dll')){
            $e=@($z.Entries|Where-Object FullName -ceq $n)
            if($e.Count -ne 1 -or $e[0].Length -gt 1048576){throw 'c4-artifact-entry'}
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e[0],(Join-Path $RunDirectory $n),$false)
        }
    }finally{$z.Dispose()}
    $candidate=Join-Path $RunDirectory 'DDOptimizer.dll';$adapter=Join-Path $RunDirectory 'DDScenario.dll'
    if((Get-DDHash $candidate) -cne $newHash -or (Get-DDHash $adapter) -cne $adapterHash){throw 'c4-binary-hash'}
    # Reuse original proven rollback primitive and retained verified backups.
    # A has not been rerun. B is the second and final cold launch of the pair.
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-C4Identity $oldHash
        foreach($key in $paths.Keys){if((Get-DDHash $paths[$key]) -cne $original[$key]){throw 'c4-concurrent-before-b'}}
        $backupVerified=$true;$r.Rollback='recovery-required'
        Replace-C4File $paths.Runtime $candidate $original.Runtime $backup
        Replace-C4File $paths.Journal $candidateJournal $original.Journal $backup
        $ownedCfg=$bHash
        Replace-C4File $paths.Config $bConfig $original.Config $backup
        Assert-C4Identity $newHash
    }finally{$lock.Dispose()}
    $r.Stage='arm-B'
    $bStart=[datetime]::UtcNow
    $armPackage=Join-Path $PackageDirectory 'B'
    $env:DD_P5_TOKEN=$access
    try{& (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory (Join-Path $RunDirectory 'B') -PackageDirectory $armPackage -PreparedAdapter $adapter -PreparedAdapterSHA256 $adapterHash -VideoProbe -C4Arm B}catch{}
    $env:DD_P5_TOKEN=$null
    $bExit=[datetime]::UtcNow
    $file=Join-Path $armPackage 'reference-receipt.json'
    if(-not(Test-Path -LiteralPath $file -PathType Leaf)){throw 'c4-b-receipt-missing'}
    $receipt=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
    $r.Arms+=@(@{Arm='B';Status=$receipt.Status;Requested=$receipt.Requested;OwnedPid=$receipt.OwnedPid;ExitCode=$receipt.ExitCode;Exited=$receipt.Exited;ForwardingVerified=$receipt.ForwardingVerified;NativeReceipts=$receipt.NativeReceipts;Issues=$receipt.Issues;ConfigUnchanged=$receipt.ConfigUnchanged;AdapterRemoved=$receipt.AdapterRemoved;ReferenceUnchanged=$receipt.ReferenceUnchanged})
    Assert-C4Closed
    $r.ConfigBObserved=Get-DDHash $paths.Config
    $cfgInfo=Get-Item -LiteralPath $paths.Config
    if($r.ConfigBObserved -ceq $bHash){$ownedCfg=$bHash}
    elseif($receipt.Exited -and $receipt.AdapterRemoved -and (Config-C4Canonical $bConfig) -ceq (Config-C4Canonical $paths.Config) -and $cfgInfo.LastWriteTimeUtc -ge $bStart -and $cfgInfo.LastWriteTimeUtc -le $bExit){$ownedCfg=$r.ConfigBObserved}
    else{$ownedCfg=$null;throw 'c4-b-config-unclassified'}
    if(-not $receipt.Exited -or $receipt.ExitCode -ne 0 -or -not $receipt.AdapterRemoved -or -not $receipt.RuntimeUnchanged -or -not $receipt.ReferenceUnchanged -or -not $receipt.ForwardingVerified -or @($receipt.Issues|Where-Object {$_ -cne 'source-or-installation-unverified'}).Count){throw 'c4-b-functional-incomplete'}
    $r.Status='pair-measured'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^c4-[a-z-]+$'){$msg}else{$_.Exception.GetType().Name}
    $r.Issues+=@('experiment-incomplete')
}finally{
    $env:DD_P5_TOKEN=$null;$access=$null
    if($backupVerified){
        try{
            $lock=Enter-DDDeploymentLock $root
            try{
                Assert-C4Closed
                if((Get-DDLoaderState $root) -ne 'Pinned' -or (Test-DDOtherExtensions $root) -or (Get-C4PresetStamp) -cne $presetStamp){throw 'c4-rollback-ownership'}
                foreach($key in @('Runtime','Journal')){
                    $hash=Get-DDHash $paths[$key]
                    $expectedHash=if($key -eq 'Runtime'){$newHash}else{$candidateJournalHash}
                    if($hash -cne $original[$key] -and $hash -cne $expectedHash){throw 'c4-rollback-concurrent-change'}
                    if((Get-DDHash (Join-Path $backup ('before-'+$key))) -cne $original[$key]){throw 'c4-rollback-backup-hash'}
                }
                foreach($key in @('Runtime','Journal')){
                    $hash=Get-DDHash $paths[$key]
                    if($hash -cne $original[$key]){Replace-C4File $paths[$key] (Join-Path $backup ('before-'+$key)) $hash $backup}
                }
                Assert-C4Identity $oldHash
                $r.Rollback='runtime-journal-restored-config-preserved'
                $hash=Get-DDHash $paths.Config
                if($hash -ceq $original.Config){$r.Rollback='byte-exact-restored'}
                elseif($ownedCfg -and $hash -ceq $ownedCfg -and (Get-DDHash (Join-Path $backup 'before-Config')) -ceq $original.Config){
                    Replace-C4File $paths.Config (Join-Path $backup 'before-Config') $hash $backup
                    $r.Rollback='byte-exact-restored'
                }
                $r.Restored=@{}
                foreach($key in $paths.Keys){$r.Restored[$key]=Get-DDHash $paths[$key]}
                if($r.Restored.Runtime -cne $original.Runtime -or $r.Restored.Journal -cne $original.Journal -or $r.Restored.Config -cne $original.Config){$r.Issues+=@('rollback-config-preserved')}
            }finally{$lock.Dispose()}
        }catch{
            $msg=$_.Exception.Message;$r.RollbackReason=if($msg -cmatch '^c4-[a-z-]+$'){$msg}else{$_.Exception.GetType().Name};$r.Issues+=@('rollback-incomplete')
        }
    }
    $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C4-B-receipt.json') -Encoding UTF8
}
if($r.Status -cne 'pair-measured' -or $r.Rollback -cne 'byte-exact-restored'){throw 'c4-b-incomplete'}
