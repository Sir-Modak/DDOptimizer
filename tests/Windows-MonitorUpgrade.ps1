[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$repo=Split-Path -Parent $PSScriptRoot
Assert-DDWindows
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$receipt=[ordered]@{Schema=1;Status='failed';Stage='input';RuntimeRebuilt=$false;PreviousArtifact=16088415467;BaselineArtifact=15944957087;OldSHA256='C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206';NewSHA256='66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3';CoreCollectorInstaller='passed-reused';Ordinary='not-run';Observations=@()}
$fixture=$null
function Get-PinnedArtifact([long]$Id,[string]$SHA,[string]$Name){
    $zip=Join-Path $RunDirectory ($Name+'.zip')
    Invoke-WebRequest -UseBasicParsing -Uri ('https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/'+$Id+'/zip') -Headers $headers -OutFile $zip -TimeoutSec 60
    if((Get-DDHash $zip) -cne $SHA){throw 'upgrade-artifact-hash'}
    $dir=Join-Path $RunDirectory $Name
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$dir)
    $dir
}
function Invoke-Cmd([string]$Command,[string]$Label){
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$env:ComSpec;$psi.Arguments='/d /s /c '+$Command;$psi.WorkingDirectory=$RunDirectory
    $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
    $p=[Diagnostics.Process]::Start($psi)
    try{
        $out=$p.StandardOutput.ReadToEndAsync();$err=$p.StandardError.ReadToEndAsync()
        if(-not $p.WaitForExit(120000)){throw 'upgrade-fixture-cmd-timeout'}
        $codes=@(foreach($line in (($out.GetAwaiter().GetResult()+[Environment]::NewLine+$err.GetAwaiter().GetResult()) -split '\r?\n')){
            if($line -cmatch '^(?:WARNING:\s*)?((?:upgrade|preset)-[A-Za-z0-9_.-]{2,240})\s*$'){$Matches[1]}
            elseif($line -match '^\s*\+\s*FullyQualifiedErrorId\s*:\s*([A-Za-z0-9_.-]{1,120})(?:,|$)'){'error-id-'+$Matches[1]}
        })
        $receipt.Observations+=@(@{Label=$Label;ExitCode=$p.ExitCode;Codes=@($codes|Select-Object -Unique -First 20)})
        $p.ExitCode
    }finally{$p.Dispose()}
}
try{
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or -not $env:DD_P5_TOKEN){throw 'upgrade-authorization'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $headers=@{Authorization='Bearer '+$env:DD_P5_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $old=Get-PinnedArtifact 15944957087 'D43BA3DD7F9B7E1D065F57E4950D0A0F96B5BA2D43A684B15CF8F370C510D73E' 'old'
    $new=Get-PinnedArtifact 16088415467 '9686B000931626DF88944937D8BD293060321F47C570F6FAFCB1919621ED6F86' 'new'
    $env:DD_P5_TOKEN=$null;$headers=$null
    $oldZip=Join-Path $old 'DDOptimizer-0.2.0-P5.0-user.zip'
    $newZip=Join-Path $new 'DDOptimizer-0.2.0-P5.M-user.zip'
    if((Get-DDHash $oldZip) -cne '65A3A2F30A80F5B06E0F010BE3B39729CC2AAE1830C457ED453F422A19975FFC' -or (Get-DDHash $newZip) -cne 'F742FD87085D6A2ACD8CBF0F1E56634A7A7771BC26D6A9582564138149F5E64B'){throw 'upgrade-package-hash'}
    $oldUser=Join-Path $RunDirectory 'old-user'
    $user=Join-Path $RunDirectory ('candidate '+(-join [char[]]@(1058,1077,1089,1090)))
    [IO.Compression.ZipFile]::ExtractToDirectory($oldZip,$oldUser)
    [IO.Compression.ZipFile]::ExtractToDirectory($newZip,$user)
    $oldPlugin=Join-Path $oldUser 'build/DDOptimizer.dll';$newPlugin=Join-Path $user 'build/DDOptimizer.dll'
    if((Get-DDHash $oldPlugin) -cne $receipt.OldSHA256 -or (Get-DDHash $newPlugin) -cne $receipt.NewSHA256){throw 'upgrade-runtime-hash'}
    [IO.File]::Copy((Join-Path $repo 'scripts/Update-UserPreset.ps1'),(Join-Path $user 'scripts/Update-UserPreset.ps1'),$false)
    [IO.File]::Copy((Join-Path $repo 'Update-DDOptimizer.cmd'),(Join-Path $user 'Update-DDOptimizer.cmd'),$false)
    [IO.File]::Copy((Join-Path $repo 'docs/USER_PRESET_RU.md'),(Join-Path $user 'README.txt'),$true)
    $receipt.Stage='fixture-preflight'
    $installation=Find-DDInstallation
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){$receipt.Status='blocked-editor-active';return}
    $loaderArea=Join-Path $RunDirectory 'loader-area';[void][IO.Directory]::CreateDirectory($loaderArea)
    $loader=Expand-DDLoader $loaderArea
    $loaderZip=Join-Path $loaderArea $script:DDDependencies.BepInExName
    $fixture=New-DDWorkDirectory
    $apps=Join-Path $fixture 'steamapps';$game=Join-Path $apps 'common/DDOptimizer Fixture'
    $managed=Join-Path $game $script:DDManaged;[void][IO.Directory]::CreateDirectory($managed)
    [IO.File]::WriteAllLines((Join-Path $apps 'appmanifest_1694430.acf'),@('"AppState"','{','"appid" "1694430"','"installdir" "DDOptimizer Fixture"','"buildid" "26266074"','}'))
    [IO.File]::WriteAllText((Join-Path $game "$script:DDEditor.exe"),'Not executable')
    $dlls=@(Get-ChildItem -LiteralPath (Split-Path -Parent $installation.Assembly) -File -Filter '*.dll')
    if(-not $dlls.Count -or $dlls.Count -gt 1000){throw 'upgrade-fixture-dll-count'}
    foreach($dll in $dlls){if($dll.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'upgrade-fixture-link'};[IO.File]::Copy($dll.FullName,(Join-Path $managed $dll.Name),$false)}
    $receipt.Stage='fixture-old-state'
    . (Join-Path $oldUser 'scripts/UserPreset.ps1')
    $cfg=Get-DDSafePath $game $script:DDPresetRelative
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cfg))
    [IO.File]::WriteAllText($cfg,"[Custom]"+[Environment]::NewLine+"FixtureValue = kept"+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))
    Invoke-DDInstall $game $oldPlugin $loader $receipt.OldSHA256
    $oldTxn=Invoke-DDPresetApply $game (Join-Path $loader 'BepInEx/core') $managed $false
    [IO.File]::WriteAllBytes($cfg,$oldTxn.Native.Bytes)
    $oldConfig=Get-DDHash $cfg
    $oldPreset=Get-DDHash (Join-Path $oldTxn.Dir 'transaction.json')
    $journal=Get-DDSafePath $game $script:DDJournal;$oldJournal=Get-DDHash $journal
    $installed=Get-DDSafePath $game $script:DDPlugin
    $log=Get-DDSafePath $game 'BepInEx/LogOutput.log'
    [IO.File]::WriteAllText($log,'fixture-log-preserve');$logHash=Get-DDHash $log
    $prefix='""'+(Join-Path $user 'Update-DDOptimizer.cmd')+'" -GameRoot "'+$game+'" -BepInExZip "'+$loaderZip+'" -Choice '
    function Assert-Old {
        if((Get-DDHash $installed) -cne $receipt.OldSHA256 -or (Get-DDHash $cfg) -cne $oldConfig -or (Get-DDHash $log) -cne $logHash -or (Get-DDLoaderState $game) -ne 'Pinned' -or (Read-DDJournal $game).PluginSHA256 -cne $receipt.OldSHA256 -or (Get-DDHash (Join-Path $oldTxn.Dir 'transaction.json')) -cne $oldPreset -or (Get-DDHash $journal) -cne $oldJournal){throw 'upgrade-old-state-changed'}
    }
    $receipt.Stage='cancel'
    if((Invoke-Cmd ($prefix+'Cancel < nul"') 'cancel') -ne 0){throw 'upgrade-cancel'}
    Assert-Old
    $receipt.Stage='conflict'
    [IO.File]::AppendAllText($installed,'fixture-conflict');$conflict=Get-DDHash $installed
    if((Invoke-Cmd ($prefix+'Apply < nul"') 'unknown-dll') -eq 0 -or (Get-DDHash $installed) -cne $conflict -or (Get-DDHash $cfg) -cne $oldConfig -or (Get-DDHash $journal) -cne $oldJournal){throw 'upgrade-unknown-guard'}
    [IO.File]::Copy($oldPlugin,$installed,$true)
    Assert-Old
    $receipt.Stage='locked-config'
    $held=[IO.File]::Open($cfg,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try{$code=Invoke-Cmd ($prefix+'Apply < nul"') 'locked-config'}finally{$held.Dispose()}
    if($code -eq 0){throw 'upgrade-locked-config-accepted'}
    Assert-Old
    if('upgrade-failed-old-restored' -notin @($receipt.Observations[-1].Codes)){throw 'upgrade-locked-recovery-status'}
    $receipt.Stage='apply'
    if((Invoke-Cmd ($prefix+'Apply < nul"') 'upgrade') -ne 0){throw 'upgrade-cmd'}
    . (Join-Path $user 'scripts/UserPreset.ps1')
    $txn=Get-DDPresetRecord $game
    if(-not $txn -or $txn.Record.BeforeHash -cne $oldConfig -or (Get-DDHash $cfg) -cne $txn.Record.AfterHash -or (Get-DDHash $installed) -cne $receipt.NewSHA256 -or (Read-DDJournal $game).PluginSHA256 -cne $receipt.NewSHA256 -or (Get-DDLoaderState $game) -ne 'Pinned' -or (Get-DDHash $log) -cne $logHash -or (Get-DDHash (Join-Path $oldTxn.Dir 'transaction.json')) -cne $oldPreset){throw 'upgrade-result-identity'}
    $backups=@(Get-ChildItem -LiteralPath $game -Directory -Filter 'DDOptimizer-0.2-upgrade-recovery-*')
    if($backups.Count -ne 2){throw 'upgrade-recovery-count'}
    foreach($backup in $backups){if((Get-DDHash (Join-Path $backup.FullName 'DDOptimizer-P5.0.dll')) -cne $receipt.OldSHA256 -or (Get-DDHash (Join-Path $backup.FullName 'before.cfg')) -cne $oldConfig){throw 'upgrade-recovery-backup'}}
    $receipt.Stage='already-current'
    if((Invoke-Cmd ($prefix+'Apply < nul"') 'already-current') -ne 0 -or (Get-DDHash $installed) -cne $receipt.NewSHA256 -or (Get-DDHash $cfg) -cne $txn.Record.AfterHash){throw 'upgrade-idempotence'}
    [IO.File]::WriteAllBytes($cfg,$txn.Native.Bytes)
    $receipt.Stage='disable-restore'
    if((Invoke-Cmd ('""'+(Join-Path $user 'Disable-DDOptimizer.cmd')+'" -GameRoot "'+$game+'" < nul"') 'disable') -ne 0 -or (Test-Path -LiteralPath $installed) -or (Get-DDHash $cfg) -cne $txn.Record.NativeHash){throw 'upgrade-disable'}
    if((Invoke-Cmd ('""'+(Join-Path $user 'Restore-Previous-Config.cmd')+'" -GameRoot "'+$game+'" < nul"') 'restore') -ne 0 -or (Get-DDHash $cfg) -cne $oldConfig -or (Get-DDHash $log) -cne $logHash -or (Get-DDHash (Join-Path $oldTxn.Dir 'transaction.json')) -cne $oldPreset -or (Get-DDLoaderState $game) -ne 'Absent' -or (Test-Path -LiteralPath $journal)){throw 'upgrade-restore'}
    $receipt.ConfigPreserved=$true;$receipt.OldPresetPreserved=$true;$receipt.LogPreserved=$true;$receipt.RecoveryBackupVerified=$true
    $receipt.Stage='package'
    $zip=Join-Path $PackageDirectory 'DDOptimizer-0.2.0-P5.M-upgrade.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($user,$zip)
    $receipt.UserZipSHA256=Get-DDHash $zip
    $receipt.Status='upgrade-fixture-passed'
    $receipt.Stage='complete'
}catch{
    $msg=$_.Exception.Message
    $receipt.Reason=if($msg -cmatch '^[A-Za-z0-9-]{2,150}$'){$msg}else{$_.Exception.GetType().Name}
    Write-Output ('Upgrade failure: '+$receipt.Stage+'; '+$receipt.Reason)
    throw 'upgrade-validation-failed'
}finally{
    $env:DD_P5_TOKEN=$null
    if($fixture){Assert-DDDirectoryTree $fixture;Remove-Item -LiteralPath $fixture -Recurse -Force}
    $receipt|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'upgrade-receipt.json') -Encoding UTF8
}
