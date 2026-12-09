[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$SetupExe,
    [Parameter(Mandatory=$true)][string]$BepInExZip,
    [Parameter(Mandatory=$true)][string]$ExpectedRuntimeHash,
    [Parameter(Mandatory=$true)][string]$PreviousRuntime,
    [Parameter(Mandatory=$true)][string]$Legacy021Runtime,
    [Parameter(Mandatory=$true)][string]$Accepted021Runtime
)
$ErrorActionPreference='Stop'
$ExpectedRuntimeHash=$ExpectedRuntimeHash.ToUpperInvariant()
$oldRuntimeHash='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'
$legacy021RuntimeHash='7ACC140845D4C52BA750E5ADFAA8A1590445780D175A4086D29CE5219A75B811'
$accepted021RuntimeHash='B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289'
$bepHash='F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7'
$gameHash='A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A'
if((Get-FileHash -LiteralPath $BepInExZip -Algorithm SHA256).Hash -cne $bepHash){throw 'status-local-e2e-bep-hash'}
if(-not(Test-Path -LiteralPath $SetupExe -PathType Leaf)){throw 'status-local-e2e-setup-missing'}
if(-not(Test-Path -LiteralPath $PreviousRuntime -PathType Leaf) -or
   (Get-FileHash -LiteralPath $PreviousRuntime -Algorithm SHA256).Hash -cne $oldRuntimeHash){throw 'status-local-e2e-accepted-0.2.0-artifact'}
if(-not(Test-Path -LiteralPath $Legacy021Runtime -PathType Leaf) -or
   (Get-FileHash -LiteralPath $Legacy021Runtime -Algorithm SHA256).Hash -cne $legacy021RuntimeHash){throw 'status-local-e2e-original-0.2.1-artifact'}
if(-not(Test-Path -LiteralPath $Accepted021Runtime -PathType Leaf) -or
   (Get-FileHash -LiteralPath $Accepted021Runtime -Algorithm SHA256).Hash -cne $accepted021RuntimeHash){throw 'status-local-e2e-accepted-0.2.1-artifact'}

. (Join-Path $PSScriptRoot '..\scripts\Deployment.ps1')
$source=Find-DDInstallation ''
$managedSource=Split-Path -Parent $source.Assembly
if((Get-FileHash -LiteralPath $source.Assembly -Algorithm SHA256).Hash -cne $gameHash){throw 'status-local-e2e-source-game'}

$script:roots=@()
$oldEnv=@{
    DDOPTIMIZER_E2E_ROOT=$env:DDOPTIMIZER_E2E_ROOT
    DDOPTIMIZER_E2E_LOG=$env:DDOPTIMIZER_E2E_LOG
    HTTP_PROXY=$env:HTTP_PROXY;HTTPS_PROXY=$env:HTTPS_PROXY;ALL_PROXY=$env:ALL_PROXY;NO_PROXY=$env:NO_PROXY
}
function Restore-Env {
    foreach($key in $oldEnv.Keys){
        if($null -eq $oldEnv[$key]){Remove-Item -Path ('Env:'+$key) -ErrorAction SilentlyContinue}
        else{Set-Item -Path ('Env:'+$key) -Value $oldEnv[$key]}
    }
}
function Get-RegistrationFingerprint {
    $parts=[Collections.Generic.List[string]]::new()
    $key=$null
    try{
        $key=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Uninstall\DDOptimizer',$false)
        if($key){
            [void]$parts.Add('key=present')
            foreach($name in @($key.GetValueNames()|Sort-Object)){
                $kind=[int]$key.GetValueKind($name)
                $value=$key.GetValue($name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $encoded=if($value -is [byte[]]){[Convert]::ToBase64String($value)}
                    elseif($value -is [string[]]){[string]::Join([char]31,$value)}
                    else{[string]$value}
                [void]$parts.Add(($kind.ToString()+'|'+$name+'|'+$encoded))
            }
        }else{[void]$parts.Add('key=absent')}
    }finally{if($key){$key.Dispose()}}
    $manager=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DDOptimizer\DDOptimizer-Manager.exe'
    if(Test-Path -LiteralPath $manager -PathType Leaf){
        [void]$parts.Add('manager='+((Get-FileHash -LiteralPath $manager -Algorithm SHA256).Hash))
    }else{[void]$parts.Add('manager=absent')}
    $parts -join [Environment]::NewLine
}
$registrationBefore=Get-RegistrationFingerprint

function New-StatusFixture([string]$Name,[bool]$Steam=$false){
    $base=Join-Path $env:SystemDrive ('DDO-E2E-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $root=if($Steam){Join-Path $base 'steamapps\common\Dynamic Dungeons Editor'}else{Join-Path $base ($Name+'\Dynamic Dungeons Editor')}
    $managed=Join-Path $root 'Dynamic Dungeons Editor_Data\Managed'
    [void][IO.Directory]::CreateDirectory($managed)
    Copy-Item -LiteralPath $source.Exe -Destination (Join-Path $root 'Dynamic Dungeons Editor.exe')
    foreach($name in @('Assembly-CSharp.dll','UnityEngine.dll','UnityEngine.CoreModule.dll','UnityEngine.VideoModule.dll','UnityEngine.UIModule.dll')){
        $src=Join-Path $managedSource $name
        if(-not(Test-Path -LiteralPath $src -PathType Leaf)){throw ('status-local-e2e-fixture-missing-'+$name)}
        Copy-Item -LiteralPath $src -Destination (Join-Path $managed $name)
    }
    Copy-Item -LiteralPath (Join-Path $source.Root 'Dynamic Dungeons Editor_Data\Managed\UnityEngine.UI.dll') -Destination $managed
    $cfg=Join-Path $root 'BepInEx\config\org.ddoptimizer.core.cfg'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cfg))
    $nl=[Environment]::NewLine
    [IO.File]::WriteAllText($cfg,('# '+$Name+$nl+'[Custom]'+$nl+'Marker = '+$Name+$nl),[Text.UTF8Encoding]::new($false))
    if($Steam){
        $steamapps=Join-Path $base 'steamapps'
        @(
            '"AppState"',
            '{',
            '    "appid" "1694430"',
            '    "installdir" "Dynamic Dungeons Editor"',
            '    "buildid" "26266074"',
            '}'
        )|Set-Content -LiteralPath (Join-Path $steamapps 'appmanifest_1694430.acf') -Encoding ASCII
    }
    $script:roots += $base
    [pscustomobject]@{
        Base=$base;Root=$root;Managed=$managed;Config=$cfg;
        Assembly=(Join-Path $managed 'Assembly-CSharp.dll');
        Manifest=if($Steam){Join-Path $base 'steamapps\appmanifest_1694430.acf'}else{$null}
    }
}
function Invoke-FixturePresetApply($Fixture,[string]$Core){
    $saved=$env:DDOPTIMIZER_E2E_ROOT
    try{
        $env:DDOPTIMIZER_E2E_ROOT=$Fixture.Root
        [void](Invoke-DDPresetApply $Fixture.Root $Core $Fixture.Managed $false)
    }finally{
        if($null -eq $saved){Remove-Item Env:DDOPTIMIZER_E2E_ROOT -ErrorAction SilentlyContinue}
        else{$env:DDOPTIMIZER_E2E_ROOT=$saved}
    }
}

function Invoke-StatusSetup($Fixture,[string]$Mode,[int]$Expected,[string]$Label){
    $log=Join-Path $env:TEMP ('ddo-status-'+[guid]::NewGuid().ToString('N')+'.txt')
    try{
        $env:DDOPTIMIZER_E2E_ROOT=$Fixture.Root
        $env:DDOPTIMIZER_E2E_LOG=$log
        $env:HTTP_PROXY='http://127.0.0.1:9'
        $env:HTTPS_PROXY='http://127.0.0.1:9'
        $env:ALL_PROXY='http://127.0.0.1:9'
        $env:NO_PROXY=''
        $p=Start-Process -FilePath $SetupExe -ArgumentList $Mode -PassThru -Wait -WindowStyle Hidden
        if(Test-Path -LiteralPath $log){
            Get-Content -LiteralPath $log|ForEach-Object{Write-Host ($Label+'_RECEIPT='+$_)}
        }
        if($p.ExitCode -ne $Expected){throw ($Label+'-exit-'+$p.ExitCode+'-expected-'+$Expected)}
    }finally{
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
    }
}
function Assert-CleanProductRemoval($Fixture,[string]$OriginalCfgHash){
    if((Get-FileHash -LiteralPath $Fixture.Config -Algorithm SHA256).Hash -cne $OriginalCfgHash){throw 'status-local-e2e-config-not-restored'}
    foreach($rel in @('DDOptimizer-0.2-install.json','BepInEx\plugins\DDOptimizer.dll','winhttp.dll','BepInEx\core\BepInEx.dll')){
        if(Test-Path -LiteralPath (Join-Path $Fixture.Root $rel)){throw ('status-local-e2e-residual-'+$rel)}
    }
}

try{
    # 1. Exact user EXE: clean offline install + uninstall.
    $clean=New-StatusFixture 'clean' $false
    $cleanHash=(Get-FileHash -LiteralPath $clean.Config -Algorithm SHA256).Hash
    Invoke-StatusSetup $clean '/offline-e2e' 0 'CLEAN'
    Assert-CleanProductRemoval $clean $cleanHash
    Write-Host 'STATUS_LOCAL_CLEAN_E2E=PASS'

    # 2. Install on the verified baseline, then simulate a DD/Steam update.
    # Reinstall must remain allowed because BuildID/game hash are diagnostics only.
    $updated=New-StatusFixture 'post-update' $true
    $updatedCfg=(Get-FileHash -LiteralPath $updated.Config -Algorithm SHA256).Hash
    Invoke-StatusSetup $updated '/install-only-e2e' 0 'UPDATE_INSTALL'
    $plugin=Join-Path $updated.Root 'BepInEx\plugins\DDOptimizer.dll'
    if((Get-FileHash -LiteralPath $plugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw 'status-local-e2e-update-runtime'}
    $file=[IO.File]::Open($updated.Assembly,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{$file.WriteByte(0)}finally{$file.Dispose()}
    $mutatedHash=(Get-FileHash -LiteralPath $updated.Assembly -Algorithm SHA256).Hash
    if($mutatedHash -ceq $gameHash){throw 'status-local-e2e-game-not-mutated'}
    (Get-Content -LiteralPath $updated.Manifest -Raw).Replace('"buildid" "26266074"','"buildid" "99999999"') |
        Set-Content -LiteralPath $updated.Manifest -Encoding ASCII
    Invoke-StatusSetup $updated '/install-only-e2e' 0 'UPDATE_REINSTALL_ALLOWED'
    if((Get-FileHash -LiteralPath $plugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw 'status-local-e2e-update-reinstall-runtime'}
    Invoke-StatusSetup $updated '/uninstall-only-e2e' 0 'UPDATE_REMOVE'
    Assert-CleanProductRemoval $updated $updatedCfg
    if((Get-FileHash -LiteralPath $updated.Assembly -Algorithm SHA256).Hash -cne $mutatedHash){throw 'status-local-e2e-updated-game-changed'}
    if((Get-Content -LiteralPath $updated.Manifest -Raw) -notmatch '"buildid"\s+"99999999"'){throw 'status-local-e2e-updated-manifest-changed'}
    Write-Host 'STATUS_LOCAL_POST_UPDATE_E2E=PASS'

    # 2b. A Setup/Manager-only reinstall over the exact target runtime must not
    # re-apply or byte-compare the cfg. Preserve an arbitrary user/BepInEx rewrite.
    $managerOnly=New-StatusFixture 'manager-only-same-runtime' $false
    Invoke-StatusSetup $managerOnly '/install-only-e2e' 0 'MANAGER_ONLY_INITIAL'
    $managerPlugin=Join-Path $managerOnly.Root 'BepInEx\plugins\DDOptimizer.dll'
    if((Get-FileHash -LiteralPath $managerPlugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw 'status-local-e2e-manager-only-runtime-initial'}
    Add-Content -LiteralPath $managerOnly.Config -Value ([Environment]::NewLine+'# user-or-bepinex-rewrite-preserve')
    $managerCfgChanged=(Get-FileHash -LiteralPath $managerOnly.Config -Algorithm SHA256).Hash
    Invoke-StatusSetup $managerOnly '/install-only-e2e' 0 'MANAGER_ONLY_REINSTALL'
    if((Get-FileHash -LiteralPath $managerPlugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw 'status-local-e2e-manager-only-runtime-changed'}
    if((Get-FileHash -LiteralPath $managerOnly.Config -Algorithm SHA256).Hash -cne $managerCfgChanged){throw 'status-local-e2e-manager-only-config-changed'}
    Write-Host 'STATUS_LOCAL_MANAGER_ONLY_PRESERVE_CFG_E2E=PASS'

    # 2c. Uninstall with restore enabled after cfg was modified. The uninstall
    # must preserve the current cfg, retire the active preset transaction, and
    # still remove the plugin/install journal.
    $managerPreset=Join-Path $managerOnly.Root 'DDOptimizer-0.2-gui-preset'
    if(-not(Test-Path -LiteralPath $managerPreset -PathType Container)){throw 'status-local-e2e-uninstall-modified-preset-missing'}
    Invoke-StatusSetup $managerOnly '/uninstall-only-e2e' 0 'UNINSTALL_MODIFIED_CFG'
    if((Get-FileHash -LiteralPath $managerOnly.Config -Algorithm SHA256).Hash -cne $managerCfgChanged){throw 'status-local-e2e-uninstall-modified-config-overwritten'}
    if(Test-Path -LiteralPath $managerPlugin -PathType Leaf){throw 'status-local-e2e-uninstall-modified-plugin-remains'}
    if(Test-Path -LiteralPath (Join-Path $managerOnly.Root 'DDOptimizer-0.2-install.json') -PathType Leaf){throw 'status-local-e2e-uninstall-modified-journal-remains'}
    if(Test-Path -LiteralPath $managerPreset -PathType Container){throw 'status-local-e2e-uninstall-modified-active-preset-remains'}
    $preserved=@(Get-ChildItem -LiteralPath $managerOnly.Root -Directory -Force -Filter 'DDOptimizer-0.2-preset-preserved-*' -ErrorAction SilentlyContinue)
    if($preserved.Count -ne 1){throw 'status-local-e2e-uninstall-modified-backup-not-preserved'}
    Write-Host 'STATUS_LOCAL_UNINSTALL_MODIFIED_CFG_PRESERVE_E2E=PASS'

    # 3. Upgrade the exact accepted 0.2.0 runtime from its pinned artifact,
    # never from whatever happens to be installed in the runner's personal DD.
    $oldInstalled=$PreviousRuntime
    $upgrade=New-StatusFixture 'upgrade' $false
    $upgradeOriginal=(Get-FileHash -LiteralPath $upgrade.Config -Algorithm SHA256).Hash
    $oldPresetDir=Join-Path $env:RUNNER_TEMP ('DDOptimizer-020-Preset-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($oldPresetDir)
    try{
        foreach($name in @('UserPreset.ps1','Test-PresetParser.ps1','Common.ps1','Dependencies.psd1')){
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot ('fixtures\gui-0.2.0\'+$name)) -Destination (Join-Path $oldPresetDir $name)
        }
        . (Join-Path $oldPresetDir 'UserPreset.ps1')
        $work=New-DDWorkDirectory
        try{
            $loader=Expand-DDLoader $work $BepInExZip
            Invoke-DDInstall $upgrade.Root $oldInstalled $loader $oldRuntimeHash
            Invoke-FixturePresetApply $upgrade (Join-Path $loader 'BepInEx\core')
        }finally{Remove-Item -LiteralPath $work -Recurse -Force}
    }finally{Remove-Item -LiteralPath $oldPresetDir -Recurse -Force -ErrorAction SilentlyContinue}
    if((Get-FileHash -LiteralPath (Join-Path $upgrade.Root 'BepInEx\plugins\DDOptimizer.dll') -Algorithm SHA256).Hash -cne $oldRuntimeHash){throw 'status-local-e2e-old-install'}
    Invoke-StatusSetup $upgrade '/install-only-e2e' 0 'UPGRADE'
    if((Get-FileHash -LiteralPath (Join-Path $upgrade.Root 'BepInEx\plugins\DDOptimizer.dll') -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw 'status-local-e2e-new-runtime'}
    $journal=Get-Content -LiteralPath (Join-Path $upgrade.Root 'DDOptimizer-0.2-install.json') -Raw|ConvertFrom-Json
    if($journal.PluginSHA256 -cne $ExpectedRuntimeHash){throw 'status-local-e2e-new-journal'}
    Invoke-StatusSetup $upgrade '/uninstall-only-e2e' 0 'UPGRADE_REMOVE'
    Assert-CleanProductRemoval $upgrade $upgradeOriginal
    $recovery=@(Get-ChildItem -LiteralPath $upgrade.Root -Directory -Force -Filter 'DDOptimizer-0.2-upgrade-recovery-*' -ErrorAction SilentlyContinue)
    if($recovery.Count){throw 'status-local-e2e-upgrade-recovery-residual'}
    Write-Host 'STATUS_LOCAL_UPGRADE_E2E=PASS'
    # 4. Upgrade the exact original 0.2.1 user predecessor that exposed the
    # compatibility/status defects. Preserve its preset transaction and config.
    $legacy=New-StatusFixture 'upgrade-021-predecessor' $false
    $legacyOriginal=(Get-FileHash -LiteralPath $legacy.Config -Algorithm SHA256).Hash
    . (Join-Path $PSScriptRoot '..\installer\payload\UserPreset.ps1')
    $script:DDPresetPlugin=$legacy021RuntimeHash
    $legacyWork=New-DDWorkDirectory
    try{
        $legacyLoader=Expand-DDLoader $legacyWork $BepInExZip
        Invoke-DDInstall $legacy.Root $Legacy021Runtime $legacyLoader $legacy021RuntimeHash
        Invoke-FixturePresetApply $legacy (Join-Path $legacyLoader 'BepInEx\core')
    }finally{Remove-Item -LiteralPath $legacyWork -Recurse -Force}
    $legacyPlugin=Join-Path $legacy.Root 'BepInEx\plugins\DDOptimizer.dll'
    $legacyTxn=Join-Path $legacy.Root 'DDOptimizer-0.2-gui-preset\transaction.json'
    if((Get-FileHash -LiteralPath $legacyPlugin -Algorithm SHA256).Hash -cne $legacy021RuntimeHash){throw 'status-local-e2e-legacy021-install'}
    $legacyTxnData=Get-Content -LiteralPath $legacyTxn -Raw|ConvertFrom-Json
    if([string]$legacyTxnData.PluginSHA256 -cne $legacy021RuntimeHash){throw 'status-local-e2e-legacy021-preset-pin'}
    $legacyConfigured=(Get-FileHash -LiteralPath $legacy.Config -Algorithm SHA256).Hash

    Invoke-StatusSetup $legacy '/install-only-e2e' 0 'UPGRADE_021_PREDECESSOR'
    if((Get-FileHash -LiteralPath $legacyPlugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw 'status-local-e2e-legacy021-new-runtime'}
    $legacyJournal=Get-Content -LiteralPath (Join-Path $legacy.Root 'DDOptimizer-0.2-install.json') -Raw|ConvertFrom-Json
    if([string]$legacyJournal.PluginSHA256 -cne $ExpectedRuntimeHash){throw 'status-local-e2e-legacy021-new-journal'}
    if((Get-FileHash -LiteralPath $legacy.Config -Algorithm SHA256).Hash -cne $legacyConfigured){throw 'status-local-e2e-legacy021-config-changed'}
    $legacyTxnAfter=Get-Content -LiteralPath $legacyTxn -Raw|ConvertFrom-Json
    if([string]$legacyTxnAfter.PluginSHA256 -cne $legacy021RuntimeHash){throw 'status-local-e2e-legacy021-transaction-changed'}

    Invoke-StatusSetup $legacy '/uninstall-only-e2e' 0 'UPGRADE_021_REMOVE'
    Assert-CleanProductRemoval $legacy $legacyOriginal
    $legacyRecovery=@(Get-ChildItem -LiteralPath $legacy.Root -Directory -Force -Filter 'DDOptimizer-0.2-upgrade-recovery-*' -ErrorAction SilentlyContinue)
    if($legacyRecovery.Count){throw 'status-local-e2e-legacy021-recovery-residual'}
    Write-Host 'STATUS_LOCAL_UPGRADE_021_PREDECESSOR_E2E=PASS'

    # 4b. Upgrade the currently accepted 0.2.1 runtime used by public Setup 0.2.4.
    # This is the real public predecessor for 0.2.5 and must preserve cfg/transaction.
    $accepted=New-StatusFixture 'upgrade-accepted-021' $false
    $acceptedOriginal=(Get-FileHash -LiteralPath $accepted.Config -Algorithm SHA256).Hash
    . (Join-Path $PSScriptRoot '..\installer\payload\UserPreset.ps1')
    $script:DDPresetPlugin=$accepted021RuntimeHash
    $acceptedWork=New-DDWorkDirectory
    try{
        $acceptedLoader=Expand-DDLoader $acceptedWork $BepInExZip
        Invoke-DDInstall $accepted.Root $Accepted021Runtime $acceptedLoader $accepted021RuntimeHash
        Invoke-FixturePresetApply $accepted (Join-Path $acceptedLoader 'BepInEx\core')
    }finally{Remove-Item -LiteralPath $acceptedWork -Recurse -Force}
    $acceptedPlugin=Join-Path $accepted.Root 'BepInEx\plugins\DDOptimizer.dll'
    $acceptedTxn=Join-Path $accepted.Root 'DDOptimizer-0.2-gui-preset\transaction.json'
    if((Get-FileHash -LiteralPath $acceptedPlugin -Algorithm SHA256).Hash -cne $accepted021RuntimeHash){throw 'status-local-e2e-accepted021-install'}
    $acceptedConfigured=(Get-FileHash -LiteralPath $accepted.Config -Algorithm SHA256).Hash
    $acceptedTxnBefore=(Get-FileHash -LiteralPath $acceptedTxn -Algorithm SHA256).Hash

    Invoke-StatusSetup $accepted '/install-only-e2e' 0 'UPGRADE_ACCEPTED_021'
    if((Get-FileHash -LiteralPath $acceptedPlugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw 'status-local-e2e-accepted021-new-runtime'}
    if((Get-FileHash -LiteralPath $accepted.Config -Algorithm SHA256).Hash -cne $acceptedConfigured){throw 'status-local-e2e-accepted021-config-changed'}
    if((Get-FileHash -LiteralPath $acceptedTxn -Algorithm SHA256).Hash -cne $acceptedTxnBefore){throw 'status-local-e2e-accepted021-transaction-changed'}
    Invoke-StatusSetup $accepted '/uninstall-only-e2e' 0 'UPGRADE_ACCEPTED_021_REMOVE'
    Assert-CleanProductRemoval $accepted $acceptedOriginal
    Write-Host 'STATUS_LOCAL_UPGRADE_ACCEPTED_021_E2E=PASS'

    # 5. A refused runtime upgrade must leave the exact predecessor usable.
    # Hold the predecessor DLL without FileShare.Delete so the transactional remover
    # fails after preflight; recovery must preserve runtime, journal, cfg and loader.
    $failed=New-StatusFixture 'upgrade-refused-preserves-old' $false
    $failedOriginal=(Get-FileHash -LiteralPath $failed.Config -Algorithm SHA256).Hash
    $failedPresetDir=Join-Path $env:RUNNER_TEMP ('DDOptimizer-020-Failure-Preset-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($failedPresetDir)
    try{
        foreach($name in @('UserPreset.ps1','Test-PresetParser.ps1','Common.ps1','Dependencies.psd1')){
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot ('fixtures\gui-0.2.0\'+$name)) -Destination (Join-Path $failedPresetDir $name)
        }
        . (Join-Path $failedPresetDir 'UserPreset.ps1')
        $failedWork=New-DDWorkDirectory
        try{
            $failedLoader=Expand-DDLoader $failedWork $BepInExZip
            Invoke-DDInstall $failed.Root $PreviousRuntime $failedLoader $oldRuntimeHash
            Invoke-FixturePresetApply $failed (Join-Path $failedLoader 'BepInEx\core')
        }finally{Remove-Item -LiteralPath $failedWork -Recurse -Force}
    }finally{Remove-Item -LiteralPath $failedPresetDir -Recurse -Force -ErrorAction SilentlyContinue}

    $failedPlugin=Join-Path $failed.Root 'BepInEx\plugins\DDOptimizer.dll'
    $failedCfgHash=(Get-FileHash -LiteralPath $failed.Config -Algorithm SHA256).Hash
    $failedJournal=Join-Path $failed.Root 'DDOptimizer-0.2-install.json'
    $failedJournalHash=(Get-FileHash -LiteralPath $failedJournal -Algorithm SHA256).Hash
    $lockStream=[IO.File]::Open($failedPlugin,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try{
        Invoke-StatusSetup $failed '/install-only-e2e' 62 'UPGRADE_REFUSED'
    }finally{$lockStream.Dispose()}

    if((Get-FileHash -LiteralPath $failedPlugin -Algorithm SHA256).Hash -cne $oldRuntimeHash){throw 'status-local-e2e-refused-runtime-changed'}
    if((Get-FileHash -LiteralPath $failedJournal -Algorithm SHA256).Hash -cne $failedJournalHash){throw 'status-local-e2e-refused-journal-changed'}
    if((Get-FileHash -LiteralPath $failed.Config -Algorithm SHA256).Hash -cne $failedCfgHash){throw 'status-local-e2e-refused-config-changed'}
    if((Get-DDLoaderState $failed.Root) -ne 'Pinned'){throw 'status-local-e2e-refused-loader-changed'}
    Write-Host 'STATUS_LOCAL_REFUSED_UPGRADE_PRESERVES_PREDECESSOR=PASS'
} finally {
    Restore-Env
    foreach($root in $script:roots){
        if($root -and (Test-Path -LiteralPath $root)){Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}
    }
}
if((Get-RegistrationFingerprint) -cne $registrationBefore){throw 'status-local-e2e-registration-side-effect'}
Write-Host 'STATUS_LOCAL_REGISTRATION_ISOLATION=PASS'
