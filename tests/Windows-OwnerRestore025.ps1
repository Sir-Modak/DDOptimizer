[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$target='015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22'
$known=@('E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033','E002ECCA5B995FE05C6A2DA83052497C95A487DD83087F29786E97EE50099E7D','D865969EF9B5DC595BBA7118365A66044A36B75C6BF73B4D7E6D428E4B940076')
$r=[ordered]@{Status='blocked';Stage='guards';Host=$env:COMPUTERNAME;Before=$null;After=$null;EditorRunning=$null;ConfigUnchanged=$null;PresetUnchanged=$null;Loader=$null;Changed=$false;Recovery='not-needed'}
$work=$null;$lock=$null;$backup=$null
function Stamp([string]$p){if(Test-Path -LiteralPath $p -PathType Leaf){Get-DDHash $p}else{'absent'}}
function AssertComplete([string]$hash){
 $j=Read-DDJournal $root
 if($j.PluginSHA256 -cne $hash -or (Get-DDHash $plugin) -cne $hash -or (Get-DDLoaderState $root) -cne 'Pinned'){throw 'restore-install-conflict'}
 $stage=Get-DDSafePath $root $j.Stage
 if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($j.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1){throw 'restore-incomplete-install'}
 $j
}
try{
 Assert-DDWindows
 if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:COMPUTERNAME -ine 'DESKTOP-CR6BKMP' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not [Environment]::UserInteractive){throw 'restore-host-guard'}
 $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
 if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'restore-elevated'}
 $r.Stage='identify';$i=Find-DDInstallation;$root=$i.Root
 $plugin=Get-DDSafePath $root $script:DDPlugin;$journal=Get-DDSafePath $root $script:DDJournal
 $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
 $txn=Get-DDSafePath $root 'DDOptimizer-0.2-gui-preset/transaction.json'
 $r.Before=Stamp $plugin;$r.After=$r.Before
 $r.EditorRunning=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -gt 0
 $r.Loader=Get-DDLoaderState $root
 $r.JournalHash=if(Test-Path -LiteralPath $journal -PathType Leaf){(Read-DDJournal $root).PluginSHA256}else{'absent'}
 $r.HasStaticSetting=$false
 if(Test-Path -LiteralPath $cfg -PathType Leaf){$r.HasStaticSetting=[regex]::IsMatch([IO.File]::ReadAllText($cfg),'(?im)^\s*ReleaseStockCpuCopy\s*=')}
 if($r.Before -ceq $target){
   [void](AssertComplete $target);$r.Status='already-025';$r.Stage='complete'
 }else{
   if($r.Before -cnotin $known -or $r.JournalHash -cne $r.Before){throw 'restore-unrecognized-runtime'}
   if($r.EditorRunning){throw 'restore-editor-running'}
   if(Test-DDOtherExtensions $root){throw 'restore-other-extensions'}
   if(@(Get-ChildItem -LiteralPath $root -Directory -Force | Where-Object {$_.Name -like 'DDOptimizer-0.2-*-recovery-*'}).Count){throw 'restore-existing-recovery'}
   $original=AssertComplete $r.Before
   $r.Stage='find-accepted'
   $source=$null;$bep=$null
   foreach($run in @('49523138583','49405735535','49169340733')){
      $dir=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-'+$run)
      if(-not(Test-Path -LiteralPath $dir -PathType Container)){continue}
      Assert-DDDirectoryTree $dir
      $p=Get-DDSafePath $dir 'accepted.dll';$z=Get-DDSafePath $dir $script:DDDependencies.BepInExName
      if((Stamp $p) -ceq $target -and (Stamp $z) -ceq $script:DDDependencies.BepInExHash){$source=$p;$bep=$z;break}
   }
   if(-not $source){throw 'restore-accepted-payload-missing'}
   $work=New-DDWorkDirectory
   $oldCopy=Join-Path $work 'accepted.dll';[IO.File]::Copy($source,$oldCopy,$false)
   if((Get-DDHash $oldCopy) -cne $target){throw 'restore-payload-hash'}
   $loader=Expand-DDLoader $work $bep
   $cfgHash=Stamp $cfg;$txnHash=Stamp $txn;$journalHash=Get-DDHash $journal
   $lock=Enter-DDDeploymentLock $root
   Assert-DDEditorClosed $root
   if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -or (Get-DDHash $journal) -cne $journalHash -or (Stamp $cfg) -cne $cfgHash -or (Stamp $txn) -cne $txnHash -or (Test-DDOtherExtensions $root)){throw 'restore-race'}
   [void](AssertComplete $r.Before)
   $backup=Get-DDSafePath $root ('DDOptimizer-0.2-owner-rollback-recovery-'+[guid]::NewGuid().ToString('N'))
   [void][IO.Directory]::CreateDirectory($backup)
   $previous=Join-Path $backup 'previous.dll'
   [IO.File]::Copy($plugin,$previous,$false)
   [IO.File]::Copy($journal,(Join-Path $backup 'previous.json'),$false)
   if($cfgHash -ne 'absent'){[IO.File]::Copy($cfg,(Join-Path $backup 'previous.cfg'),$false)}
   if((Get-DDHash $previous) -cne $r.Before -or (Get-DDHash (Join-Path $backup 'previous.json')) -cne $journalHash){throw 'restore-backup-hash'}
   $r.Stage='rollback';$r.Recovery='backup-retained'
   try{
      $r.Changed=$true
      Undo-DDInstall $root
      Invoke-DDInstall $root $oldCopy $loader $target
      $restored=AssertComplete $target
      if($restored.OwnsLoader -ne $original.OwnsLoader -or (Stamp $cfg) -cne $cfgHash -or (Stamp $txn) -cne $txnHash){throw 'restore-postcheck'}
      $r.After=Get-DDHash $plugin;$r.ConfigUnchanged=$true;$r.PresetUnchanged=$true;$r.Status='restored-025';$r.Stage='complete'
   }catch{
      $r.Recovery='unverified-backup-retained'
      try{
        Assert-DDEditorClosed $root
        if(Test-Path -LiteralPath $journal -PathType Leaf){
          $j=Read-DDJournal $root
          if($j.PluginSHA256 -ceq $target){Undo-DDInstall $root}
          elseif($j.PluginSHA256 -cne $r.Before){throw 'restore-recovery-conflict'}
        }
        if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){Invoke-DDInstall $root $previous $loader $r.Before}
        $recovered=AssertComplete $r.Before
        if($recovered.OwnsLoader -ne $original.OwnsLoader -or (Stamp $cfg) -cne $cfgHash -or (Stamp $txn) -cne $txnHash){throw 'restore-recovery-postcheck'}
        $r.After=Get-DDHash $plugin;$r.Recovery='previous-restored'
      }catch{}
      throw 'restore-failed'
   }
 }
}catch{$r.Reason=if($_.Exception.Message -cmatch '^restore-[a-z-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name};$r.FailureLine=$_.InvocationInfo.ScriptLineNumber}
finally{
 if($lock){$lock.Dispose()}
 if($work){Remove-Item -LiteralPath $work -Recurse -Force}
 Write-Output ('OWNER_RESTORE_025 '+($r|ConvertTo-Json -Compress))
}
if($r.Status -cnotin @('already-025','restored-025')){throw 'restore-blocked'}
