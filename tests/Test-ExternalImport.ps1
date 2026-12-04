[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../tools/benchmark/ImportProtocol.ps1')
function Assert-Import($Value,[string]$Message) { if (-not $Value) { throw $Message } }
function New-Isolation {
    [ordered]@{ SID='matched'; Interactive=$true; NonElevated=$true; GameSHA256=$script:DDImportGameHash
        Data='absent'; Prefs='absent'; Cache='absent'; CacheApproved=$true; InstallationClean=$true; EditorClosed=$true }
}
Assert-Import (@(Get-DDImportIssues (New-Isolation)).Count -eq 0) 'Clean profile rejected.'
foreach ($case in @(@('SID','missing'),@('SID','mismatch'),@('Data','present'),@('Prefs','present'),@('Data','unreadable'),
    @('Cache','reparse'),@('CacheApproved',$false),@('InstallationClean',$false),@('EditorClosed',$false),@('GameSHA256','bad'),
    @('Interactive',$false),@('NonElevated',$false))) {
    $s=New-Isolation; $s[$case[0]]=$case[1]
    Assert-Import (@(Get-DDImportIssues $s).Count -gt 0) 'Unsafe profile accepted.'
}
function New-Arm {
    $s=[ordered]@{ 'import-roots-verified'='1'; 'import-native-png'=$script:DDImportMedia.png
        'import-native-webm'=$script:DDImportMedia.webm; 'import-saved'='2026-12-05T00:00:00.0000000Z'; 'import-ready'='2026-12-05T00:00:01.0000000Z'
        display='1920 1080 1'; settings='1 -1'; 'import-focus-initial'='0'; 'import-focus-final'='1' }
    foreach($stage in @('initial','reopened')){
        $s["import-render-$stage"]='3';$s["import-playback-$stage"]='1';$s["import-grid-$stage"]='0.0400 12 7';$s["import-grid-config-$stage"]='1.0000 0.0000 0.0000'
        $s["import-alpha-png-$stage"]='0.050 0.250 0.500 0.750 0.950';$s["import-alpha-webm-$stage"]=$s["import-alpha-png-$stage"]
        $s["import-geometry-png-$stage"]='101 512 512 -2.0000 0.0000 2.0000 2.0000 0.1500 0.3500 0.3900 0.7500'
        $s["import-geometry-webm-$stage"]='102 640 360 2.0000 0.0000 2.0000 1.1250 0.4400 0.4300 0.6800 0.6700'
    }
    [pscustomobject]@{Status='valid';Signals=$s}
}
$a=New-Arm;$b=New-Arm;$b.Signals['import-focus-initial']='1';$b.Signals['import-focus-final']='0'
Assert-Import ((Compare-DDExternalImport $a $b).Passed) 'Valid pair or changed focus rejected.'
foreach ($case in @(@('import-roots-verified','0'),@('import-native-png','BAD'),@('import-render-initial','0'),
    @('import-playback-reopened','0'),@('import-alpha-webm-reopened','1 1 1 1 1'),@('import-grid-initial','0 0 0'),
    @('import-grid-config-reopened','2.0000 0.0000 0.0000'),@('import-geometry-png-reopened','101 512 512 -1.0000 0 2 2 0.15 0.35 0.39 0.75'),
    @('settings','0 60'),@('import-geometry-webm-initial','102 640 360 2 0 0 1 0.44 0.43 0.68 0.67'))) {
    $b=New-Arm;$b.Signals[$case[0]]=$case[1]
    Assert-Import (-not (Compare-DDExternalImport $a $b).Passed) 'Bad actual evidence accepted.'
}
$b=New-Arm;$b.Signals.Remove('import-native-webm')
Assert-Import (-not (Compare-DDExternalImport $a $b).Passed) 'Missing asset accepted.'
Assert-Import (-not (Compare-DDExternalImport $a $null).Passed) 'Incomplete pair accepted.'
$b=New-Arm;$b.Signals['import-alpha-png-initial']='0.140 0.250 0.500 0.750 0.950'
Assert-Import (-not (Compare-DDExternalImport $a $b).Passed) 'A/B alpha discrepancy accepted.'
$c=[pscustomobject]@{Status='external-import-passed';RollbackVerified=$true}
$e=[pscustomobject]@{Status='external-import-passed';FailureStage=$null;Steps=@(
    [pscustomobject]@{Step='profile-A1';Result='verified'},[pscustomobject]@{Step='profile-B';Result='verified'},
    [pscustomobject]@{Step='rollback';Result='verified'})}
Assert-Import (Test-DDExternalImportCompletion $c $e) 'Verified rollback rejected.'
$c.RollbackVerified=$false
Assert-Import (-not (Test-DDExternalImportCompletion $c $e)) 'Rollback failure accepted.'
$c.RollbackVerified=$true;$e.Steps=@($e.Steps | Where-Object Step -ne 'profile-B')
Assert-Import (-not (Test-DDExternalImportCompletion $c $e)) 'Missing phase cleanup accepted.'
$files=@('scripts/Measure.ps1','scripts/Windows-QA.ps1','tools/benchmark/ImportProtocol.ps1','tests/Test-ExternalImport.ps1')
foreach ($rel in $files) {
    $tokens=$null;$errors=$null
    [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot ('../'+$rel)),[ref]$tokens,[ref]$errors)
    Assert-Import ($errors.Count -eq 0) ('Parse failure: '+$rel)
}
Write-Output 'PASS P2 external import isolation, required asset/render/alpha/geometry/grid evidence, focus independence and rollback fixtures.'
