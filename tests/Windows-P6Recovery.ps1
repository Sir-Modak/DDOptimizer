[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$repo=Split-Path -Parent $PSScriptRoot
Assert-DDWindows
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$receipt=[ordered]@{Schema=1;Status='failed';Stage='input';RuntimeRebuilt=$false;PreviousArtifact=16089851836;BaselineArtifact=15944957087;OldSHA256='C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206';NewSHA256='66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3';CoreCollectorInstaller='passed-reused';Ordinary='not-run';Observations=@()}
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
    $new=Get-PinnedArtifact 16089851836 '3CD1F1A164262D54B74CA9979C555FD584BF3200CAFCBA6A83E81CEC696F75F4' 'new'
    $env:DD_P5_TOKEN=$null;$headers=$null
    $oldZip=Join-Path $old 'DDOptimizer-0.2.0-P5.0-user.zip'
    $newZip=Join-Path $new 'DDOptimizer-0.2.0-P5.M-upgrade.zip'
    if((Get-DDHash $oldZip) -cne '65A3A2F30A80F5B06E0F010BE3B39729CC2AAE1830C457ED453F422A19975FFC' -or (Get-DDHash $newZip) -cne '0646F42BE5A8AC335EDBDDD8C7EB1B08B93F6A34D5D106308D7F98DA6FEAF433'){throw 'upgrade-package-hash'}
    $oldUser=Join-Path $RunDirectory 'old-user'
    $user=Join-Path $RunDirectory ('candidate '+(-join [char[]]@(1058,1077,1089,1090)))
    [IO.Compression.ZipFile]::ExtractToDirectory($oldZip,$oldUser)
    [IO.Compression.ZipFile]::ExtractToDirectory($newZip,$user)
    $oldPlugin=Join-Path $oldUser 'build/DDOptimizer.dll';$newPlugin=Join-Path $user 'build/DDOptimizer.dll'
    if((Get-DDHash $oldPlugin) -cne $receipt.OldSHA256 -or (Get-DDHash $newPlugin) -cne $receipt.NewSHA256){throw 'upgrade-runtime-hash'}
    # Use exact accepted package; inject only in a private scratch copy.
    $updateScript=Join-Path $user 'scripts/Update-UserPreset.ps1'
    $receipt.AcceptedUpdateSHA256=Get-DDHash $updateScript
    if($receipt.AcceptedUpdateSHA256 -cne (Get-DDHash (Join-Path $repo 'scripts/Update-UserPreset.ps1'))){throw 'upgrade-script-drift'}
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
    $receipt.Stage='inject-after-undo'
    $source=[IO.File]::ReadAllText($updateScript)
    $anchor='            Invoke-DDInstall $root $newPlugin $loader $newHash'
    if([regex]::Matches($source,[regex]::Escape($anchor)).Count -ne 1){throw 'upgrade-fault-anchor'}
    # This replaces ONLY the new install call after successful Undo-DDInstall.
    # No production hook/test switch. Verify absence of old payload AND journal,
    # and absence of loader that old transaction owned. Then throw deliberately.
    $injection=@'
            if((Test-Path -LiteralPath $plugin) -or (Test-Path -LiteralPath $journal) -or (Get-DDLoaderState $root) -ne 'Absent'){throw 'upgrade-fault-boundary-unverified'}
            Write-Host 'upgrade-fault-after-undo-observed'
            throw 'upgrade-fault-injected-before-new-install'
'@
    $faulted=$source.Replace($anchor,$injection)
    [IO.File]::WriteAllText($updateScript,$faulted,[Text.UTF8Encoding]::new($false))
    $receipt.InjectedUpdateSHA256=Get-DDHash $updateScript
    $code=Invoke-Cmd ($prefix+'Apply < nul"') 'failure-after-old-removed'
    $receipt.Stage='verify-recovery'
    # The unique injection marker identifies the exact failure boundary. The terminal
    # old-restored error is machine-readable; host-formatted Write-Warning is not.
    # Require actual recovered file/journal/config state below, not warning text.
    if($code -eq 0 -or 'upgrade-fault-after-undo-observed' -notin @($receipt.Observations[-1].Codes) -or 'upgrade-failed-old-restored' -notin @($receipt.Observations[-1].Codes)){throw 'upgrade-fault-recovery-status'}
    . (Join-Path $user 'scripts/UserPreset.ps1')
    $j=Read-DDJournal $game
    if($j.PluginSHA256 -cne $receipt.OldSHA256 -or -not $j.OwnsLoader -or (Get-DDHash $installed) -cne $receipt.OldSHA256 -or (Get-DDLoaderState $game) -ne 'Pinned' -or (Get-DDHash $cfg) -cne $oldConfig -or (Get-DDHash $log) -cne $logHash -or (Get-DDHash (Join-Path $oldTxn.Dir 'transaction.json')) -cne $oldPreset -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDPresetJournal))){throw 'upgrade-fault-recovery-state'}
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $game ($j.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath (Get-DDSafePath $game $j.Stage) -Force).Count -ne 1){throw 'upgrade-fault-recovery-journal'}
    $backups=@(Get-ChildItem -LiteralPath $game -Directory -Filter 'DDOptimizer-0.2-upgrade-recovery-*')
    if($backups.Count -ne 1){throw 'upgrade-fault-backup-count'}
    $backup=$backups[0].FullName
    if((Get-DDHash (Join-Path $backup 'DDOptimizer-P5.0.dll')) -cne $receipt.OldSHA256 -or (Get-DDHash (Join-Path $backup 'before.cfg')) -cne $oldConfig){throw 'upgrade-fault-backup-hash'}
    $receipt.OldRemovalObserved=$true
    $receipt.OldRuntimeRestored=$true
    $receipt.LoaderRestored=$true
    $receipt.ValidOwnedJournal=$true
    $receipt.JournalRecreated=(Get-DDHash $journal) -cne $oldJournal
    $receipt.ConfigRestored=$true
    $receipt.LogPreserved=$true
    $receipt.OldPresetPreserved=$true
    $receipt.RecoveryBackupVerified=$true
    $receipt.OwnerInstallationModified=$false
    $receipt.AtomicRecoveryClaim=$false
    $receipt.Status='post-undo-recovery-passed'
    $receipt.Stage='complete'
}catch{
    $msg=$_.Exception.Message
    $receipt.Reason=if($msg -cmatch '^[A-Za-z0-9-]{2,150}$'){$msg}else{$_.Exception.GetType().Name}
    Write-Output ('Upgrade failure: '+$receipt.Stage+'; '+$receipt.Reason)
    throw 'upgrade-validation-failed'
}finally{
    $env:DD_P5_TOKEN=$null
    if($fixture){Assert-DDDirectoryTree $fixture;Remove-Item -LiteralPath $fixture -Recurse -Force}
    $receipt|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'post-undo-recovery.json') -Encoding UTF8
}
