[CmdletBinding()]
param([string]$GameRoot,[string]$BepInExZip,[string]$BuildDirectory,[ValidateSet('Ask','Apply','Cancel')][string]$Choice='Ask')
$ErrorActionPreference='Stop'
$here=$PSScriptRoot
if(-not $here){$here=Split-Path -Parent $MyInvocation.MyCommand.Path}
if(-not $here){throw 'upgrade-script-directory'}
if(-not $BuildDirectory){$BuildDirectory=Join-Path $here '../build'}
. (Join-Path $here 'Deployment.ps1')
. (Join-Path $here 'UserPreset.ps1')
$oldHash='C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206'
$newHash='66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3'
$previousPlugins=@()
if($script:DDPresetPreviousPlugin){$previousPlugins+=([string]$script:DDPresetPreviousPlugin)}
$previousList=Get-Variable -Name DDPresetPreviousPlugins -Scope Script -ErrorAction SilentlyContinue
if($previousList){$previousPlugins+=@($previousList.Value|ForEach-Object{[string]$_})}
$previousPlugins=@($previousPlugins|Where-Object{$_}|Select-Object -Unique)
$runtimeOnlyUpgrade=$previousPlugins.Count -gt 0
if($runtimeOnlyUpgrade){$newHash=$script:DDPresetPlugin}
if($script:DDPresetPlugin -cne $newHash){throw 'upgrade-target-pin'}
foreach($candidate in $previousPlugins){
    if($candidate -cnotmatch '^[A-F0-9]{64}
$installation=Find-DDInstallation $GameRoot
$root=$installation.Root
Assert-DDPresetClosed $root
$build=Get-Content -LiteralPath (Join-Path $BuildDirectory 'build.json') -Raw|ConvertFrom-Json
$newPlugin=Join-Path $BuildDirectory 'DDOptimizer.dll'
if($build.PluginSHA256 -cne $newHash -or (Get-DDHash $newPlugin) -cne $newHash -or $build.BepInExSHA256 -cne $script:DDDependencies.BepInExHash){throw 'upgrade-build-identity'}
$journal=Get-DDSafePath $root $script:DDJournal
$plugin=Get-DDSafePath $root $script:DDPlugin
$cfg=Get-DDSafePath $root $script:DDPresetRelative
function Assert-CompleteInstall([string]$Hash) {
    Assert-DDPresetClosed $root
    if(-not(Test-Path -LiteralPath $journal -PathType Leaf) -or -not(Test-Path -LiteralPath $plugin -PathType Leaf)){throw 'upgrade-installation-missing'}
    $record=Read-DDJournal $root
    if($record.PluginSHA256 -cne $Hash -or (Get-DDHash $plugin) -cne $Hash -or (Get-DDLoaderState $root) -ne 'Pinned'){throw 'upgrade-existing-conflict'}
    $stage=Get-DDSafePath $root $record.Stage
    $ready=Get-DDSafePath $root ($record.Stage+'/ready')
    if(-not(Test-Path -LiteralPath $ready -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1){throw 'upgrade-interrupted-install'}
    $record
}
if(-not(Test-Path -LiteralPath $journal -PathType Leaf)){throw 'upgrade-installation-missing'}
$current=Read-DDJournal $root
if($current.PluginSHA256 -ceq $newHash){[void](Assert-CompleteInstall $newHash);Write-Host 'Target DDOptimizer runtime already installed; no changes.';return}
if($runtimeOnlyUpgrade){
    $installedHash=Get-DDHash $plugin
    if($current.PluginSHA256 -cne $installedHash -or -not ($previousPlugins -ccontains $installedHash)){throw 'upgrade-existing-conflict'}
    $oldHash=$installedHash
}
[void](Assert-CompleteInstall $oldHash)
if($runtimeOnlyUpgrade){
    # Same preset and loader, only the runtime hash changes. Preserve the active
    # monitor preset transaction byte-for-byte; the new package recognizes its exact predecessor.
    $presetDir=Get-DDSafePath $root $script:DDPresetJournal
    if((Test-Path -LiteralPath (Join-Path $presetDir 'pending.cfg')) -or (Test-Path -LiteralPath (Join-Path $presetDir 'displaced.cfg'))){throw 'upgrade-preset-interrupted'}
    $txn=Get-DDPresetRecord $root
    $before=Read-DDPresetBytes $cfg
    $beforeJournal=Get-DDHash $journal
    $presetStamp=if($txn){Get-DDHash (Join-Path $txn.Dir 'transaction.json')}else{'absent'}
    if($Choice -eq 'Ask'){
        Write-Host 'Update DDOptimizer runtime only. Existing config and preset backup are preserved. Restart required.'
        $Choice=if((Read-Host 'Apply this upgrade? Y/N') -ieq 'Y'){'Apply'}else{'Cancel'}
    }
    if($Choice -eq 'Cancel'){Write-Host 'Cancelled; no changes.';return}
    $work=New-DDWorkDirectory
    try{
        $loader=Expand-DDLoader $work $BepInExZip
        $lock=Enter-DDDeploymentLock $root
        try{
            $old=Assert-CompleteInstall $oldHash
            if((Get-DDHash $journal) -cne $beforeJournal -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash -or (Get-DDHash $installation.Assembly) -cne $installation.GameHash){throw 'upgrade-concurrent-change'}
            if((Test-Path -LiteralPath (Join-Path $presetDir 'pending.cfg')) -or (Test-Path -LiteralPath (Join-Path $presetDir 'displaced.cfg'))){throw 'upgrade-preset-interrupted'}
            $checkTxn=Get-DDPresetRecord $root
            $checkStamp=if($checkTxn){Get-DDHash (Join-Path $checkTxn.Dir 'transaction.json')}else{'absent'}
            if($checkStamp -cne $presetStamp){throw 'upgrade-preset-concurrent-change'}
            $backup=Get-DDSafePath $root ('DDOptimizer-0.2-upgrade-recovery-'+[guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($backup)
            $oldPlugin=Join-Path $backup 'DDOptimizer-previous.dll'
            [IO.File]::Copy($plugin,$oldPlugin,$false)
            if((Get-DDHash $oldPlugin) -cne $oldHash){throw 'upgrade-backup-hash'}
            Write-DDPresetNew (Join-Path $backup 'before-install.json') ([IO.File]::ReadAllBytes($journal))
            if($before.Exists){Write-DDPresetNew (Join-Path $backup 'before.cfg') $before.Bytes}
            $rec=[ordered]@{Schema=1;FromSHA256=$oldHash;ToSHA256=$newHash;OriginalConfigSHA256=$before.Hash;OriginalJournalSHA256=$beforeJournal;OwnsLoader=$old.OwnsLoader}
            Write-DDPresetNew (Join-Path $backup 'recovery.json') ([Text.Encoding]::UTF8.GetBytes(($rec|ConvertTo-Json -Compress)))
            try{
                Undo-DDInstall $root
                Invoke-DDInstall $root $newPlugin $loader $newHash
                $new=Assert-CompleteInstall $newHash
                if($new.OwnsLoader -ne $old.OwnsLoader -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash){throw 'upgrade-state-changed'}
            }catch{
                $recovered=$false
                try{
                    Assert-DDPresetClosed $root
                    if(Test-Path -LiteralPath $journal -PathType Leaf){
                        $j=Read-DDJournal $root
                        if($j.PluginSHA256 -ceq $newHash){Undo-DDInstall $root}
                        elseif($j.PluginSHA256 -cne $oldHash){throw 'upgrade-recovery-conflict'}
                    }
                    if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){
                        Invoke-DDInstall $root $oldPlugin $loader $oldHash
                    }
                    $restored=Assert-CompleteInstall $oldHash
                    if($restored.OwnsLoader -ne $old.OwnsLoader -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash){throw 'upgrade-recovery-state'}
                    $recovered=$true
                }catch{}
                if($recovered){throw 'upgrade-failed-old-restored'}
                throw 'upgrade-recovery-required'
            }
            try{
                Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Stop
                if(Test-Path -LiteralPath $backup){throw 'upgrade-recovery-cleanup-incomplete'}
            }catch{
                Write-Warning 'upgrade-complete-recovery-retained'
            }
            Write-Host 'upgrade-complete'
        }finally{$lock.Dispose()}
    }finally{Remove-Item -LiteralPath $work -Recurse -Force}
    return
}
$before=Read-DDPresetBytes $cfg
$beforeJournal=Get-DDHash $journal
if(Test-Path -LiteralPath (Get-DDSafePath $root $script:DDPresetJournal)){throw 'upgrade-existing-monitor-preset'}
if($Choice -eq 'Ask'){
    Write-Host 'Upgrade verified P5.0 to P5.M; preserve prior configuration, backups and logs. Apply enables the monitor. Restart required.'
    $Choice=if((Read-Host 'Apply this upgrade? Y/N') -ieq 'Y'){'Apply'}else{'Cancel'}
}
if($Choice -eq 'Cancel'){Write-Host 'Cancelled; no changes.';return}
$work=New-DDWorkDirectory
try{
    $loader=Expand-DDLoader $work $BepInExZip
    $lock=Enter-DDDeploymentLock $root
    try{
        $old=Assert-CompleteInstall $oldHash
        if((Get-DDHash $journal) -cne $beforeJournal -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash -or (Get-DDHash $installation.Assembly) -cne $installation.GameHash){throw 'upgrade-concurrent-change'}
        if(Test-Path -LiteralPath (Get-DDSafePath $root $script:DDPresetJournal)){throw 'upgrade-existing-monitor-preset'}
        $after=Convert-DDPresetBytes $before.Bytes $false
        [void](Get-DDPresetNativeBytes $after (Join-Path $loader 'BepInEx/core') (Join-Path $root $script:DDManaged) $false)
        $backup=Get-DDSafePath $root ('DDOptimizer-0.2-upgrade-recovery-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($backup)
        $oldPlugin=Join-Path $backup 'DDOptimizer-P5.0.dll'
        [IO.File]::Copy($plugin,$oldPlugin,$false)
        if((Get-DDHash $oldPlugin) -cne $oldHash){throw 'upgrade-backup-hash'}
        if($before.Exists){Write-DDPresetNew (Join-Path $backup 'before.cfg') $before.Bytes}
        $record=[ordered]@{Schema=1;FromSHA256=$oldHash;ToSHA256=$newHash;OriginalConfigSHA256=$before.Hash;OriginalJournalSHA256=$beforeJournal;OwnsLoader=$old.OwnsLoader}
        Write-DDPresetNew (Join-Path $backup 'recovery.json') ([Text.Encoding]::UTF8.GetBytes(($record|ConvertTo-Json -Compress)))
        $stage='preset'
        try{
            # Config first: a locked config must not remove the old DLL.
            $txn=Invoke-DDPresetApply $root (Join-Path $loader 'BepInEx/core') (Join-Path $root $script:DDManaged) $false
            [void](Assert-CompleteInstall $oldHash)
            $stage='remove-old'
            Undo-DDInstall $root
            $stage='install-new'
            Invoke-DDInstall $root $newPlugin $loader $newHash
            [void](Assert-CompleteInstall $newHash)
            if((Read-DDPresetBytes $cfg).Hash -cne $txn.Record.AfterHash){throw 'upgrade-config-changed'}
            Write-Host 'upgrade-complete'
        }catch{
            $failure=$stage
            $recovered=$false
            try{
                Assert-DDPresetClosed $root
                if(Test-Path -LiteralPath $journal -PathType Leaf){
                    $j=Read-DDJournal $root
                    if($j.PluginSHA256 -ceq $newHash -and $failure -eq 'install-new'){Undo-DDInstall $root}
                    elseif($j.PluginSHA256 -cne $oldHash){throw 'upgrade-recovery-conflict'}
                }
                if(Test-Path -LiteralPath (Get-DDSafePath $root $script:DDPresetJournal)){
                    if(-not(Restore-DDPreset $root)){throw 'upgrade-preset-recovery'}
                }
                if((Read-DDPresetBytes $cfg).Hash -cne $before.Hash){throw 'upgrade-recovery-config'}
                if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){
                    Invoke-DDInstall $root $oldPlugin $loader $oldHash
                }
                [void](Assert-CompleteInstall $oldHash)
                $recovered=$true
            }catch{}
            if($recovered){Write-Warning ('upgrade-failed-'+$failure+'-old-restored');throw 'upgrade-failed-old-restored'}
            Write-Warning ('upgrade-failed-'+$failure+'-recovery-required')
            throw 'upgrade-recovery-required'
        }
    }finally{$lock.Dispose()}
}finally{Remove-Item -LiteralPath $work -Recurse -Force}
 -or $candidate -ceq $newHash){throw 'upgrade-predecessor-pin'}
}
$installation=Find-DDInstallation $GameRoot
$root=$installation.Root
Assert-DDPresetClosed $root
$build=Get-Content -LiteralPath (Join-Path $BuildDirectory 'build.json') -Raw|ConvertFrom-Json
$newPlugin=Join-Path $BuildDirectory 'DDOptimizer.dll'
if($build.PluginSHA256 -cne $newHash -or (Get-DDHash $newPlugin) -cne $newHash -or $build.BepInExSHA256 -cne $script:DDDependencies.BepInExHash){throw 'upgrade-build-identity'}
$journal=Get-DDSafePath $root $script:DDJournal
$plugin=Get-DDSafePath $root $script:DDPlugin
$cfg=Get-DDSafePath $root $script:DDPresetRelative
function Assert-CompleteInstall([string]$Hash) {
    Assert-DDPresetClosed $root
    if(-not(Test-Path -LiteralPath $journal -PathType Leaf) -or -not(Test-Path -LiteralPath $plugin -PathType Leaf)){throw 'upgrade-installation-missing'}
    $record=Read-DDJournal $root
    if($record.PluginSHA256 -cne $Hash -or (Get-DDHash $plugin) -cne $Hash -or (Get-DDLoaderState $root) -ne 'Pinned'){throw 'upgrade-existing-conflict'}
    $stage=Get-DDSafePath $root $record.Stage
    $ready=Get-DDSafePath $root ($record.Stage+'/ready')
    if(-not(Test-Path -LiteralPath $ready -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1){throw 'upgrade-interrupted-install'}
    $record
}
if(-not(Test-Path -LiteralPath $journal -PathType Leaf)){throw 'upgrade-installation-missing'}
$current=Read-DDJournal $root
if($current.PluginSHA256 -ceq $newHash){[void](Assert-CompleteInstall $newHash);Write-Host 'Target DDOptimizer runtime already installed; no changes.';return}
[void](Assert-CompleteInstall $oldHash)
if($runtimeOnlyUpgrade){
    # Same preset and loader, only the runtime hash changes. Preserve the active
    # monitor preset transaction byte-for-byte; the new package recognizes its exact predecessor.
    $presetDir=Get-DDSafePath $root $script:DDPresetJournal
    if((Test-Path -LiteralPath (Join-Path $presetDir 'pending.cfg')) -or (Test-Path -LiteralPath (Join-Path $presetDir 'displaced.cfg'))){throw 'upgrade-preset-interrupted'}
    $txn=Get-DDPresetRecord $root
    $before=Read-DDPresetBytes $cfg
    $beforeJournal=Get-DDHash $journal
    $presetStamp=if($txn){Get-DDHash (Join-Path $txn.Dir 'transaction.json')}else{'absent'}
    if($Choice -eq 'Ask'){
        Write-Host 'Update DDOptimizer runtime only. Existing config and preset backup are preserved. Restart required.'
        $Choice=if((Read-Host 'Apply this upgrade? Y/N') -ieq 'Y'){'Apply'}else{'Cancel'}
    }
    if($Choice -eq 'Cancel'){Write-Host 'Cancelled; no changes.';return}
    $work=New-DDWorkDirectory
    try{
        $loader=Expand-DDLoader $work $BepInExZip
        $lock=Enter-DDDeploymentLock $root
        try{
            $old=Assert-CompleteInstall $oldHash
            if((Get-DDHash $journal) -cne $beforeJournal -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash -or (Get-DDHash $installation.Assembly) -cne $installation.GameHash){throw 'upgrade-concurrent-change'}
            if((Test-Path -LiteralPath (Join-Path $presetDir 'pending.cfg')) -or (Test-Path -LiteralPath (Join-Path $presetDir 'displaced.cfg'))){throw 'upgrade-preset-interrupted'}
            $checkTxn=Get-DDPresetRecord $root
            $checkStamp=if($checkTxn){Get-DDHash (Join-Path $checkTxn.Dir 'transaction.json')}else{'absent'}
            if($checkStamp -cne $presetStamp){throw 'upgrade-preset-concurrent-change'}
            $backup=Get-DDSafePath $root ('DDOptimizer-0.2-upgrade-recovery-'+[guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($backup)
            $oldPlugin=Join-Path $backup 'DDOptimizer-previous.dll'
            [IO.File]::Copy($plugin,$oldPlugin,$false)
            if((Get-DDHash $oldPlugin) -cne $oldHash){throw 'upgrade-backup-hash'}
            Write-DDPresetNew (Join-Path $backup 'before-install.json') ([IO.File]::ReadAllBytes($journal))
            if($before.Exists){Write-DDPresetNew (Join-Path $backup 'before.cfg') $before.Bytes}
            $rec=[ordered]@{Schema=1;FromSHA256=$oldHash;ToSHA256=$newHash;OriginalConfigSHA256=$before.Hash;OriginalJournalSHA256=$beforeJournal;OwnsLoader=$old.OwnsLoader}
            Write-DDPresetNew (Join-Path $backup 'recovery.json') ([Text.Encoding]::UTF8.GetBytes(($rec|ConvertTo-Json -Compress)))
            try{
                Undo-DDInstall $root
                Invoke-DDInstall $root $newPlugin $loader $newHash
                $new=Assert-CompleteInstall $newHash
                if($new.OwnsLoader -ne $old.OwnsLoader -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash){throw 'upgrade-state-changed'}
            }catch{
                $recovered=$false
                try{
                    Assert-DDPresetClosed $root
                    if(Test-Path -LiteralPath $journal -PathType Leaf){
                        $j=Read-DDJournal $root
                        if($j.PluginSHA256 -ceq $newHash){Undo-DDInstall $root}
                        elseif($j.PluginSHA256 -cne $oldHash){throw 'upgrade-recovery-conflict'}
                    }
                    if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){
                        Invoke-DDInstall $root $oldPlugin $loader $oldHash
                    }
                    $restored=Assert-CompleteInstall $oldHash
                    if($restored.OwnsLoader -ne $old.OwnsLoader -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash){throw 'upgrade-recovery-state'}
                    $recovered=$true
                }catch{}
                if($recovered){throw 'upgrade-failed-old-restored'}
                throw 'upgrade-recovery-required'
            }
            try{
                Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Stop
                if(Test-Path -LiteralPath $backup){throw 'upgrade-recovery-cleanup-incomplete'}
            }catch{
                Write-Warning 'upgrade-complete-recovery-retained'
            }
            Write-Host 'upgrade-complete'
        }finally{$lock.Dispose()}
    }finally{Remove-Item -LiteralPath $work -Recurse -Force}
    return
}
$before=Read-DDPresetBytes $cfg
$beforeJournal=Get-DDHash $journal
if(Test-Path -LiteralPath (Get-DDSafePath $root $script:DDPresetJournal)){throw 'upgrade-existing-monitor-preset'}
if($Choice -eq 'Ask'){
    Write-Host 'Upgrade verified P5.0 to P5.M; preserve prior configuration, backups and logs. Apply enables the monitor. Restart required.'
    $Choice=if((Read-Host 'Apply this upgrade? Y/N') -ieq 'Y'){'Apply'}else{'Cancel'}
}
if($Choice -eq 'Cancel'){Write-Host 'Cancelled; no changes.';return}
$work=New-DDWorkDirectory
try{
    $loader=Expand-DDLoader $work $BepInExZip
    $lock=Enter-DDDeploymentLock $root
    try{
        $old=Assert-CompleteInstall $oldHash
        if((Get-DDHash $journal) -cne $beforeJournal -or (Read-DDPresetBytes $cfg).Hash -cne $before.Hash -or (Get-DDHash $installation.Assembly) -cne $installation.GameHash){throw 'upgrade-concurrent-change'}
        if(Test-Path -LiteralPath (Get-DDSafePath $root $script:DDPresetJournal)){throw 'upgrade-existing-monitor-preset'}
        $after=Convert-DDPresetBytes $before.Bytes $false
        [void](Get-DDPresetNativeBytes $after (Join-Path $loader 'BepInEx/core') (Join-Path $root $script:DDManaged) $false)
        $backup=Get-DDSafePath $root ('DDOptimizer-0.2-upgrade-recovery-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($backup)
        $oldPlugin=Join-Path $backup 'DDOptimizer-P5.0.dll'
        [IO.File]::Copy($plugin,$oldPlugin,$false)
        if((Get-DDHash $oldPlugin) -cne $oldHash){throw 'upgrade-backup-hash'}
        if($before.Exists){Write-DDPresetNew (Join-Path $backup 'before.cfg') $before.Bytes}
        $record=[ordered]@{Schema=1;FromSHA256=$oldHash;ToSHA256=$newHash;OriginalConfigSHA256=$before.Hash;OriginalJournalSHA256=$beforeJournal;OwnsLoader=$old.OwnsLoader}
        Write-DDPresetNew (Join-Path $backup 'recovery.json') ([Text.Encoding]::UTF8.GetBytes(($record|ConvertTo-Json -Compress)))
        $stage='preset'
        try{
            # Config first: a locked config must not remove the old DLL.
            $txn=Invoke-DDPresetApply $root (Join-Path $loader 'BepInEx/core') (Join-Path $root $script:DDManaged) $false
            [void](Assert-CompleteInstall $oldHash)
            $stage='remove-old'
            Undo-DDInstall $root
            $stage='install-new'
            Invoke-DDInstall $root $newPlugin $loader $newHash
            [void](Assert-CompleteInstall $newHash)
            if((Read-DDPresetBytes $cfg).Hash -cne $txn.Record.AfterHash){throw 'upgrade-config-changed'}
            Write-Host 'upgrade-complete'
        }catch{
            $failure=$stage
            $recovered=$false
            try{
                Assert-DDPresetClosed $root
                if(Test-Path -LiteralPath $journal -PathType Leaf){
                    $j=Read-DDJournal $root
                    if($j.PluginSHA256 -ceq $newHash -and $failure -eq 'install-new'){Undo-DDInstall $root}
                    elseif($j.PluginSHA256 -cne $oldHash){throw 'upgrade-recovery-conflict'}
                }
                if(Test-Path -LiteralPath (Get-DDSafePath $root $script:DDPresetJournal)){
                    if(-not(Restore-DDPreset $root)){throw 'upgrade-preset-recovery'}
                }
                if((Read-DDPresetBytes $cfg).Hash -cne $before.Hash){throw 'upgrade-recovery-config'}
                if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){
                    Invoke-DDInstall $root $oldPlugin $loader $oldHash
                }
                [void](Assert-CompleteInstall $oldHash)
                $recovered=$true
            }catch{}
            if($recovered){Write-Warning ('upgrade-failed-'+$failure+'-old-restored');throw 'upgrade-failed-old-restored'}
            Write-Warning ('upgrade-failed-'+$failure+'-recovery-required')
            throw 'upgrade-recovery-required'
        }
    }finally{$lock.Dispose()}
}finally{Remove-Item -LiteralPath $work -Recurse -Force}
