[CmdletBinding()]
param([string]$Work,[string]$Core,[string]$Managed,[string]$Baseline)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../scripts/UserPreset.ps1')
function Assert-Preset($v,[string]$message){if(-not $v){throw $message}}
function Assert-Throws([scriptblock]$action,[string]$message) {
    $caught=$false
    try { & $action | Out-Null } catch { $caught=$true }
    Assert-Preset $caught $message
}
# Offline isolated transaction fixtures. No actual editor/game data writes here.
$root=Join-Path $Work 'preset-fixture'
[void][IO.Directory]::CreateDirectory($root)
$cfg=Get-DDSafePath $root $script:DDPresetRelative
$utf=[Text.UTF8Encoding]::new($false)
$clean=Convert-DDPresetBytes ([byte[]]@()) $false
$native=Get-DDPresetNativeBytes $clean $Core $Managed $false
Assert-Preset ($native.Length -gt 0) 'clean-parser-unverified'
$txn=Invoke-DDPresetApply $root $Core $Managed $false
Assert-Preset ((Get-DDHash $cfg) -ceq $txn.Record.AfterHash) 'clean-apply'
$again=Invoke-DDPresetApply $root $Core $Managed $false
Assert-Preset ($again.Record.AfterHash -ceq $txn.Record.AfterHash -and -not $again.Record.BeforeExists) 'repeat-apply'
Assert-Preset (Restore-DDPreset $root) 'clean-restore'
Assert-Preset (-not (Test-Path -LiteralPath $cfg)) 'clean-restore-absence'
$lines=@('# user comment','[General]','Enabled = false','UserKey = literal','# unknown comment','[Custom]','Unknown = 42','[Performance]','MaxFPS = 144','OverrideVSync = true')
$old=[byte[]](@(239,187,191)+$utf.GetBytes(($lines -join [Environment]::NewLine)+[Environment]::NewLine))
Write-DDPresetNew $cfg $old
$oldHash=Get-DDHash $cfg
$changed=Convert-DDPresetBytes $old $false
$decoded=[Text.Encoding]::UTF8.GetString($changed)
foreach($line in @('# user comment','UserKey = literal','# unknown comment','[Custom]','Unknown = 42')) {
    Assert-Preset ($decoded.Contains($line)) 'foreign-key-or-comment-changed'
}
Assert-Preset ($changed[0] -eq 239 -and $changed[1] -eq 187 -and $changed[2] -eq 191) 'bom-lost'
$txn=Invoke-DDPresetApply $root $Core $Managed $false
Assert-Preset ($txn.Record.BeforeHash -ceq $oldHash) 'backup-hash'
$nativeText=[Text.Encoding]::UTF8.GetString($txn.Native.Bytes)
Assert-Preset ($nativeText.Contains('UserKey = literal') -and $nativeText.Contains('Unknown = 42')) 'native-orphan-values-lost'
# Emulate exactly the native parser save, then verify byte-exact rollback.
[IO.File]::WriteAllBytes($cfg,$txn.Native.Bytes)
Assert-Preset (Restore-DDPreset $root) 'normalized-restore'
Assert-Preset ((Get-DDHash $cfg) -ceq $oldHash) 'old-config-not-exact'
$txn=Invoke-DDPresetApply $root $Core $Managed $true
# A prepared/partially committed transaction is recovered only using known bytes.
Write-DDPresetNew (Join-Path $txn.Dir 'pending.cfg') $txn.Before.Bytes
Assert-Preset (Restore-DDPreset $root) 'interrupted-pending-recovery'
Assert-Preset ((Get-DDHash $cfg) -ceq $oldHash) 'interrupted-old-hash'
$txn=Invoke-DDPresetApply $root $Core $Managed $false
# Simulated interruption just after File.Replace: displaced original remains.
Write-DDPresetNew (Join-Path $txn.Dir 'displaced.cfg') $txn.Before.Bytes
Assert-Preset (Restore-DDPreset $root) 'interrupted-displaced-recovery'
$txn=Invoke-DDPresetApply $root $Core $Managed $false
[IO.File]::AppendAllText($cfg,'# changed after install')
$conflict=Get-DDHash $cfg
Assert-Throws {Restore-DDPreset $root} 'modified-config-overwritten'
Assert-Preset ((Get-DDHash $cfg) -ceq $conflict -and (Get-DDHash (Join-Path $txn.Dir 'before.cfg')) -ceq $oldHash) 'conflict-backup-lost'
# Reset only our fixture to its known state to exercise a locked write.
[IO.File]::WriteAllBytes($cfg,$txn.After.Bytes)
$handle=[IO.File]::Open($cfg,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
try { Assert-Throws {Restore-DDPreset $root} 'locked-config-write-not-refused' } finally {$handle.Dispose()}
Assert-Preset (Restore-DDPreset $root) 'locked-write-recovery'
Assert-Preset ((Get-DDHash $cfg) -ceq $oldHash) 'locked-restore-hash'
$duplicate=$utf.GetBytes(('[General]','Enabled = true','Enabled = false') -join [Environment]::NewLine)
Assert-Throws {Convert-DDPresetBytes $duplicate $false} 'duplicate-managed-key-accepted'
$foreign=Get-DDSafePath $root $script:DDPresetJournal
[void][IO.Directory]::CreateDirectory($foreign)
[IO.File]::WriteAllText((Join-Path $foreign 'foreign.txt'),'keep')
Assert-Throws {Invoke-DDPresetApply $root $Core $Managed $false} 'unknown-journal-accepted'
Assert-Preset (Test-Path -LiteralPath (Join-Path $foreign 'foreign.txt')) 'foreign-file-deleted'
# No new build: existing original installer/uninstaller exercised with fixed baseline bytes.
# A fixture uses a unique fake Steam library and the licensed assembly as existing package tests do.
$installation=Find-DDInstallation
$steam=Join-Path $Work 'preset-steam'
$apps=Join-Path $steam 'steamapps'
$fixture=Join-Path $apps 'common/DDOptimizer P5 Fixture'
$managedFixture=Join-Path $fixture $script:DDManaged
[void][IO.Directory]::CreateDirectory($managedFixture)
[IO.File]::WriteAllText((Join-Path $apps 'appmanifest_1694430.acf'),('"AppState"'+[Environment]::NewLine+'{'+[Environment]::NewLine+'"appid" "1694430"'+[Environment]::NewLine+'"installdir" "DDOptimizer P5 Fixture"'+[Environment]::NewLine+'"buildid" "26266074"'+[Environment]::NewLine+'}'))
[IO.File]::WriteAllText((Join-Path $fixture "$script:DDEditor.exe"),'Not executable')
foreach($name in @('Assembly-CSharp.dll','UnityEngine.dll','UnityEngine.CoreModule.dll')) {
    [IO.File]::Copy((Join-Path $Managed $name),(Join-Path $managedFixture $name),$false)
}
$loaderRoot=Split-Path -Parent (Split-Path -Parent $Core)
$plugin=Join-Path $Baseline 'build/DDOptimizer.dll'
$target=Get-DDSafePath $fixture $script:DDPresetRelative
# Explicit cancellation and keep semantics at wrapper level, no setup if Cancel.
& (Join-Path $PSScriptRoot '../scripts/Install-UserPreset.ps1') -GameRoot $fixture -BuildDirectory (Join-Path $Baseline 'build') -Choice Cancel
Assert-Preset (-not (Test-Path -LiteralPath (Get-DDSafePath $fixture $script:DDPlugin))) 'cancel-installed'
$loaderArchive=Join-Path (Split-Path -Parent $loaderRoot) $script:DDDependencies.BepInExName
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
Write-DDPresetNew $target $old
& (Join-Path $PSScriptRoot '../scripts/Install-UserPreset.ps1') -GameRoot $fixture -BuildDirectory (Join-Path $Baseline 'build') -BepInExZip $loaderArchive -Choice Keep
Assert-Preset ((Get-DDHash $target) -ceq $oldHash -and (Get-DDHash (Get-DDSafePath $fixture $script:DDPlugin)) -ceq $script:DDPresetPlugin) 'keep-config-or-install-failed'
& (Join-Path $PSScriptRoot '../scripts/Install-UserPreset.ps1') -GameRoot $fixture -BuildDirectory (Join-Path $Baseline 'build') -BepInExZip $loaderArchive -Choice Apply
$t=Get-DDPresetRecord $fixture
$applied=Get-DDHash $target
Assert-Preset ($t.Record.BeforeHash -ceq $oldHash -and $applied -ceq $t.Record.AfterHash) 'wrapper-apply-failed'
& (Join-Path $PSScriptRoot '../scripts/Install-UserPreset.ps1') -GameRoot $fixture -BuildDirectory (Join-Path $Baseline 'build') -BepInExZip $loaderArchive -Choice Apply
Assert-Preset ((Get-DDHash $target) -ceq $applied) 'wrapper-repeat-changed'
& (Join-Path $PSScriptRoot '../scripts/Uninstall.ps1') -GameRoot $fixture
Assert-Preset ((Get-DDHash $target) -ceq $applied -and (Get-DDLoaderState $fixture) -eq 'Absent') 'uninstall-did-not-preserve-config'
Assert-Preset (Restore-DDPreset $fixture) 'explicit-restore-after-uninstall'
Assert-Preset ((Get-DDHash $target) -ceq $oldHash) 'explicit-restore-not-original'
Assert-Preset ((Get-DDHash (Join-Path $managedFixture 'Assembly-CSharp.dll')) -ceq $installation.GameHash) 'fixture-game-changed'
Write-Output 'PASS P5.0 native parser, no cap, clean/existing config, cancellation, repeat, normalized rollback, interrupted write, conflict, locked write, install/uninstall preservation.'
