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
try{
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $access){throw 'c4-authorized-scope'}
    $i=Find-DDInstallation
    $root=$i.Root
    $managed=Split-Path -Parent $i.Assembly
    $av=Join-Path $managed 'AVProVideo.Runtime.dll'
    $native=Join-Path (Split-Path -Parent $managed) 'Plugins/x86_64/AVProVideo.dll'
    $core=Get-DDSafePath $root 'BepInEx/core'
    $paths=@{Runtime=(Get-DDSafePath $root $script:DDPlugin);Config=(Get-DDSafePath $root $script:DDPresetRelative);Journal=(Get-DDSafePath $root $script:DDJournal)}
    Assert-C4Closed
    $presetStamp=Get-C4PresetStamp
    Assert-C4Identity $oldHash
    $reference=Read-DDReferencePlan (Split-Path -Parent $PSScriptRoot) $i
    if($reference.ManifestSHA256 -cne 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63' -or
       (Get-DDHash (Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.ddstory')) -cne '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702'){throw 'c4-reference-identity'}
    $meta=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($meta.Length -lt 2 -or @($meta[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'c4-profile-identity'}
    $local=[Environment]::GetFolderPath('LocalApplicationData')
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $meta[0]) $meta[1]
    Assert-DDDirectoryTree $dataRoot
    if((Test-Path -LiteralPath $dataRoot) -and @(Get-ChildItem -LiteralPath $dataRoot -Directory -Filter 'SaveFile_*' -Force).Count){throw 'c4-existing-recovery'}
    $r.Stage='retrieve-frozen-candidate'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $headers=@{Authorization='Bearer '+$access;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    $zip=Join-Path $RunDirectory 'candidate.zip'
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
    $r.Stage='backup-and-prepare-config'
    $backup=Get-DDSafePath $root ('DDOptimizer-0.2-upgrade-recovery-'+[guid]::NewGuid().ToString('N'))
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-C4Identity $oldHash
        [void][IO.Directory]::CreateDirectory($backup)
        $r.RecoveryId=Split-Path -Leaf $backup
        foreach($key in @('Runtime','Config','Journal')){
            $original[$key]=Get-DDHash $paths[$key]
            $expected[$key]=$original[$key]
            $b=Join-Path $backup ('before-'+$key)
            Write-DDPresetNew $b ([IO.File]::ReadAllBytes($paths[$key]))
            if((Get-DDHash $b) -cne $original[$key]){throw 'c4-backup-hash'}
        }
        $r.Original=$original.Clone()
        Write-DDPresetNew (Join-Path $backup 'recovery.json') ([Text.Encoding]::UTF8.GetBytes((@{Schema=1;Original=$original;Candidate=$newHash;Scope='C4-temporary'}|ConvertTo-Json -Compress)))
    }finally{$lock.Dispose()}
    $originalConfig=Join-Path $backup 'before-Config'
    $originalText=[IO.File]::ReadAllText($originalConfig)
    if($originalText -match '(?im)^\s*\[Video\]\s*$'){throw 'c4-existing-video-config'}
    $cfgPaths=@{}
    foreach($arm in @('A','B')){
        $bool=if($arm -eq 'A'){'false'}else{'true'}
        $input=Join-Path $RunDirectory ('input-'+$arm+'.cfg')
        $out=Join-Path $backup ('config-'+$arm+'.cfg')
        $nl=[Environment]::NewLine
        Write-DDPresetNew $input ([Text.UTF8Encoding]::new($false).GetBytes($originalText+$nl+'[Video]'+$nl+'ExperimentalAvProStandardLatency = '+$bool+$nl))
        $result=@(& "$PSHOME/powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '../scripts/Test-PresetParser.ps1') -InputFile $input -OutputFile $out -Core $core -Managed $managed -Mode User -C4Latency $(if($arm -eq 'A'){'Off'}else{'On'}) 2>&1)
        if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath $out -PathType Leaf)){throw 'c4-config-native-parser'}
        $cfgPaths[$arm]=$out;$safeCfg[$arm]=Get-DDHash $out
    }
    if($safeCfg.A -ceq $safeCfg.B){throw 'c4-config-not-distinct'}
    $newJournal=Join-Path $backup 'candidate-Journal'
    $j=Read-DDJournal $root
    $j.PluginSHA256=$newHash
    Write-DDPresetNew $newJournal ([Text.UTF8Encoding]::new($false).GetBytes(($j|ConvertTo-Json -Depth 10 -Compress)))
    $newJournalHash=Get-DDHash $newJournal
    # Narrow exact rollback exercise, same volume and same atomic primitive.
    $r.Stage='scratch-rollback'
    $trial=Join-Path $backup 'scratch'
    [void][IO.Directory]::CreateDirectory($trial)
    foreach($key in @('Runtime','Config','Journal')){
        $dest=Join-Path $trial $key
        $before=Join-Path $backup ('before-'+$key)
        [IO.File]::Copy($before,$dest,$false)
        $next=switch($key){Runtime{$candidate};Config{$cfgPaths.A};Journal{$newJournal}}
        Replace-C4File $dest $next $original[$key] $trial
        Replace-C4File $dest $before (Get-DDHash $next) $trial
        if((Get-DDHash $dest) -cne $original[$key]){throw 'c4-scratch-rollback'}
        [IO.File]::Delete($dest)
    }
    [IO.Directory]::Delete($trial)
    $r.ScratchRollback='passed'
    $r.Stage='temporary-candidate'
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-C4Identity $oldHash
        foreach($key in $paths.Keys){if((Get-DDHash $paths[$key]) -cne $original[$key]){throw 'c4-concurrent-before-swap'}}
        $mutated=$true
        $expected.Runtime=$newHash
        Replace-C4File $paths.Runtime $candidate $original.Runtime $backup
        $expected.Journal=$newJournalHash
        Replace-C4File $paths.Journal $newJournal $original.Journal $backup
        $expected.Config=$safeCfg.A
        Replace-C4File $paths.Config $cfgPaths.A $original.Config $backup
        Assert-C4Identity $newHash
    }finally{$lock.Dispose()}
    foreach($arm in @('A','B')){
        $r.Stage='arm-'+$arm
        if($arm -eq 'B'){
            $lock=Enter-DDDeploymentLock $root
            try{
                Assert-C4Identity $newHash
                if((Get-DDHash $paths.Config) -cne $safeCfg.A -or (Get-DDHash $paths.Journal) -cne $newJournalHash){throw 'c4-between-arm-conflict'}
                $expected.Config=$safeCfg.B
                Replace-C4File $paths.Config $cfgPaths.B $safeCfg.A $backup
            }finally{$lock.Dispose()}
        }
        $armPackage=Join-Path $PackageDirectory $arm
        $env:DD_P5_TOKEN=$access
        try{
            & (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory (Join-Path $RunDirectory $arm) -PackageDirectory $armPackage -PreparedAdapter $adapter -PreparedAdapterSHA256 $adapterHash -VideoProbe -C4Arm $arm
        }catch{}
        $env:DD_P5_TOKEN=$null
        $file=Join-Path $armPackage 'reference-receipt.json'
        if(-not(Test-Path -LiteralPath $file -PathType Leaf)){throw 'c4-arm-receipt-missing'}
        $receipt=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        $r.Arms+=@(@{Arm=$arm;Status=$receipt.Status;Requested=$receipt.Requested;OwnedPid=$receipt.OwnedPid;ExitCode=$receipt.ExitCode;Exited=$receipt.Exited;ForwardingVerified=$receipt.ForwardingVerified;NativeReceipts=$receipt.NativeReceipts;Issues=$receipt.Issues;ConfigUnchanged=$receipt.ConfigUnchanged;AdapterRemoved=$receipt.AdapterRemoved;ReferenceUnchanged=$receipt.ReferenceUnchanged})
        if(-not $receipt.Exited -or $receipt.ExitCode -ne 0 -or -not $receipt.AdapterRemoved -or -not $receipt.ConfigUnchanged -or -not $receipt.RuntimeUnchanged -or -not $receipt.ReferenceUnchanged){throw 'c4-arm-cleanup-or-identity'}
        if(-not $receipt.ForwardingVerified -or $receipt.Status -cne 'c11-video-observed'){throw 'c4-arm-functional-incomplete'}
    }
    $r.Status='pair-measured'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^c4-[a-z-]+$'){$msg}else{$_.Exception.GetType().Name}
    $r.Issues+=@('experiment-incomplete')
}finally{
    $env:DD_P5_TOKEN=$null;$access=$null
    if($mutated){
        $r.Rollback='recovery-required'
        try{
            $lock=Enter-DDDeploymentLock $root
            try{
                Assert-C4Closed
                if((Get-DDLoaderState $root) -ne 'Pinned' -or (Test-DDOtherExtensions $root) -or (Get-C4PresetStamp) -cne $presetStamp){throw 'c4-rollback-ownership'}
                foreach($key in $paths.Keys){
                    $hash=Get-DDHash $paths[$key]
                    if($hash -cne $original[$key] -and $hash -cne $expected[$key]){throw 'c4-rollback-concurrent-change'}
                    if((Get-DDHash (Join-Path $backup ('before-'+$key))) -cne $original[$key]){throw 'c4-rollback-backup-hash'}
                }
                foreach($key in @('Runtime','Journal','Config')){
                    $hash=Get-DDHash $paths[$key]
                    if($hash -cne $original[$key]){
                        Replace-C4File $paths[$key] (Join-Path $backup ('before-'+$key)) $hash $backup
                    }
                }
                Assert-C4Identity $oldHash
                $r.Restored=@{}
                foreach($key in $paths.Keys){$r.Restored[$key]=Get-DDHash $paths[$key];if($r.Restored[$key] -cne $original[$key]){throw 'c4-rollback-hash'}}
                $r.Rollback='byte-exact-restored'
            }finally{$lock.Dispose()}
        }catch{
            $msg=$_.Exception.Message
            $r.RollbackReason=if($msg -cmatch '^c4-[a-z-]+$'){$msg}else{$_.Exception.GetType().Name}
            $r.Issues+=@('rollback-incomplete')
        }
    }
    $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C4-receipt.json') -Encoding UTF8
}
if($r.Status -cne 'pair-measured' -or $r.Rollback -cne 'byte-exact-restored'){throw 'c4-screen-incomplete'}
