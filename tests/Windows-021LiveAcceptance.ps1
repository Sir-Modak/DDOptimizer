[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
    [Parameter(Mandatory=$true)][string]$BepInExZip,
    [Parameter(Mandatory=$true)][string]$PreviousRuntime,
    [Parameter(Mandatory=$true)][string]$OutputDirectory
)
# Owner live acceptance authorization: 2026-12-08. Final trigger after probe ownership-gate correction; execution remains commit-message gated.
$ErrorActionPreference='Stop'
# Live execution is authorized only by a fresh push; Actions reruns remain fail-closed.
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/LaunchEvidence.ps1')

$oldHash='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'
$newHash='B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289'
$bepHash='F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7'
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$receipt=[ordered]@{
    Schema=1;Status='blocked';Stage='preflight';Reason=$null;Authorized=$false
    FromSHA256=$oldHash;ToSHA256=$newHash;RuntimeUpdated=$false;Rollback='not-required'
    PreTestSHA256=$null;PreTestOwnsLoader=$null;NormalizedToStable=$false;NormalizedFromSHA256=$null
    ProbeSHA256=$null;ProbeInstalled=$false;ProbeRemoved=$false;ConfigUnchanged=$false
    Requested=$false;OwnedProcess=$false;Exited=$false;ExitCode=$null
    Features=$null;MenuBefore=$null;Editor=$null;PlayerOutput=$null;MenuReturn=$null
    Baseline=$null
}
$installation=$null;$root=$null;$cfg=$null;$cfgHash=$null;$plugin=$null;$journal=$null
$originalBackup=$null;$originalHash=$null;$originalOwnsLoader=$null;$work=$null;$loader=$null;$installerScripts=$null;$probe=$null;$probeHash=$null;$probeInstalled=$false
$installationTouched=$false;$normalized=$false;$upgraded=$false;$arm=$null;$launchDir=$null;$observation=$null;$launch=$null;$ownedPid=0;$ownedCommand=$false
$dataRoot=$null;$steam=$null;$session=0;$token=$null

function Save-Receipt {
    $receipt|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $OutputDirectory 'live-acceptance.json') -Encoding UTF8
}
function Read-Marker([string]$Name) {
    if(-not $arm){return $null}
    $path=Join-Path $arm $Name
    if(-not(Test-Path -LiteralPath $path -PathType Leaf)){return $null}
    $item=Get-Item -LiteralPath $path -Force
    if($item.Attributes -band [IO.FileAttributes]::ReparsePoint -or $item.Length -gt 1024){throw 'live-marker-invalid'}
    [IO.File]::ReadAllText($path)
}
function Assert-NoRecovery([string]$Phase) {
    if(-not $dataRoot){throw 'live-profile-root'}
    Assert-DDDirectoryTree $dataRoot
    $item=$null
    try{$item=Get-Item -LiteralPath $dataRoot -Force -ErrorAction Stop}catch [System.Management.Automation.ItemNotFoundException]{}
    if(-not $item){return}
    if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'live-profile-root'}
    if(@(Get-ChildItem -LiteralPath $dataRoot -Directory -Filter 'SaveFile_*' -Force -ErrorAction Stop).Count){throw ('live-recovery-'+$Phase)}
}
function Assert-Preset([string]$Path) {
    $section='';$values=@{}
    foreach($line in [IO.File]::ReadLines($Path)){
        if($line -cmatch '^\s*\[([A-Za-z]+)\]\s*$'){$section=$Matches[1];continue}
        if($line -cmatch '^\s*([A-Za-z]+)\s*=\s*(true|false|-?\d{1,8})\s*$'){$values[$section+'/'+$Matches[1]]=$Matches[2]}
    }
    foreach($key in @('General/Enabled','Thumbnails/ExperimentalReleaseCpuCopy','Thumbnails/ExperimentalReleasePooledDecoder','Thumbnails/ExperimentalDirectAllocation','Catalog/ExperimentalDeferredLayout','Catalog/ExperimentalLazyVideoThumbnails')){
        if($values[$key] -ne 'true'){throw 'live-preset-five'}
    }
    if($values['Diagnostics/Enabled'] -ne 'false' -or $values['Performance/MaxFPS'] -ne '0' -or $values['Performance/OverrideVSync'] -ne 'false'){throw 'live-preset-quality'}
}
function New-InstallerUpdatePayload {
    if(-not $work){throw 'live-payload-work'}
    $dir=Join-Path $work 'installer-payload'
    $scripts=Join-Path $dir 'scripts'
    [void][IO.Directory]::CreateDirectory($scripts)
    $map=@(
        @('../installer/payload/Common.ps1','Common.ps1'),
        @('../installer/payload/Dependencies.psd1','Dependencies.psd1'),
        @('../scripts/LoaderFiles.json','LoaderFiles.json'),
        @('../scripts/Deployment.ps1','Deployment.ps1'),
        @('../installer/payload/UserPreset.ps1','UserPreset.ps1'),
        @('../installer/payload/Test-PresetParser.ps1','Test-PresetParser.ps1'),
        @('../scripts/Update-UserPreset.ps1','Update-UserPreset.ps1')
    )
    foreach($pair in $map){
        $source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot $pair[0]))
        if(-not(Test-Path -LiteralPath $source -PathType Leaf)){throw 'live-payload-source'}
        [IO.File]::Copy($source,(Join-Path $scripts $pair[1]),$false)
    }
    $preset=Get-Content -LiteralPath (Join-Path $scripts 'UserPreset.ps1') -Raw
    if($preset -notmatch [regex]::Escape("$script:DDPresetPlugin='B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289'") -or
       $preset -notmatch [regex]::Escape("$script:DDPresetPreviousPlugin='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'") -or
       $preset -notmatch [regex]::Escape("SessionMonitor=[ordered]@{Enabled='false'}")){throw 'live-payload-preset-pin'}
    $scripts
}

function Compile-Probe {
    $csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    if(-not(Test-Path -LiteralPath $csc -PathType Leaf)){throw 'live-csc-missing'}
    $managed=Split-Path -Parent $installation.Assembly
    $references=@(
        'mscorlib.dll','System.dll','System.Core.dll','netstandard.dll','UnityEngine.dll','UnityEngine.CoreModule.dll',
        'UnityEngine.IMGUIModule.dll','UnityEngine.UI.dll','UnityEngine.UIModule.dll','Unity.RenderPipelines.Universal.Runtime.dll'
    )|ForEach-Object{Join-Path $managed $_}
    $references+=@(
        (Join-Path $root 'BepInEx/core/BepInEx.dll'),
        (Join-Path $root 'BepInEx/core/0Harmony.dll'),
        $installation.Assembly
    )
    foreach($ref in $references){if(-not(Test-Path -LiteralPath $ref -PathType Leaf)){throw ('live-reference-missing-'+[IO.Path]::GetFileName($ref))}}
    $out=Join-Path $work 'DDStatusLiveProbe.dll'
    $args=@('/nologo','/noconfig','/nostdlib+','/target:library','/platform:anycpu','/langversion:7.3','/optimize+','/debug-',('/out:'+$out))
    $args+=@($references|ForEach-Object{'/reference:'+$_})
    $source=Join-Path $PSScriptRoot 'StatusLiveProbe.cs'
    $diag=@(& $csc @args $source 2>&1)
    if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath $out -PathType Leaf)){
        $codes=@([regex]::Matches(($diag -join [Environment]::NewLine),'\bCS\d{4}\b')|ForEach-Object Value|Select-Object -Unique)
        $receipt.CompileCodes=$codes
        throw 'live-probe-compile'
    }
    $out
}
function Test-OwnedCommand {
    if(-not $observation -or -not $observation.Handle -or $observation.Exited -or $observation.ForeignObserved -or $observation.IdentityUnknown){return $false}
    try{
        $p=$observation.Handle
        $cmd=(Get-CimInstance Win32_Process -Filter ('ProcessId='+$p.Id) -OperationTimeoutSec 5 -ErrorAction Stop).CommandLine
        return (-not $p.HasExited -and $p.Path -eq $installation.Exe -and $p.SessionId -eq $session -and
            $p.StartTime.ToUniversalTime() -ge $launch -and $cmd -match ('(?:^|\s)-ddoptimizer-status-live\s+["'']?'+([regex]::Escape($token))+'(?:["''\s]|$)'))
    }catch{return $false}
}
function Remove-Probe {
    if(-not $probeInstalled -or -not $probe){return}
    Assert-DDEditorClosed $root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'live-probe-remove-editor-active'}
    $lock=Enter-DDDeploymentLock $root
    try{
        if((Get-DDHash $probe) -cne $probeHash){throw 'live-probe-ownership'}
        [IO.File]::Delete($probe)
        $script:probeInstalled=$false
        $receipt.ProbeRemoved=$true
    }finally{$lock.Dispose()}
}
function Restore-Original {
    if(-not $installationTouched -or -not $originalBackup -or -not $originalHash){return}
    Assert-DDEditorClosed $root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){$receipt.Rollback='blocked-editor-active';return}
    try{
        $lock=Enter-DDDeploymentLock $root
        try{
            $journalExists=Test-Path -LiteralPath $journal -PathType Leaf
            $pluginExists=Test-Path -LiteralPath $plugin -PathType Leaf
            if($journalExists -or $pluginExists){
                if(-not($journalExists -and $pluginExists)){throw 'live-rollback-partial-install'}
                $current=Read-DDJournal $root
                $currentPlugin=Get-DDHash $plugin
                if($current.PluginSHA256 -cne $currentPlugin){throw 'live-rollback-conflict'}
                if($currentPlugin -ceq $originalHash){
                    $receipt.Rollback='already-pretest'
                }elseif($currentPlugin -ceq $oldHash -or $currentPlugin -ceq $newHash){
                    Undo-DDInstall $root
                }else{throw 'live-rollback-conflict'}
            }
            if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){
                Invoke-DDInstall $root $originalBackup $loader $originalHash
            }
        }finally{$lock.Dispose()}
        $restored=Read-DDJournal $root
        if($restored.PluginSHA256 -cne $originalHash -or (Get-DDHash $plugin) -cne $originalHash -or
           (Get-DDLoaderState $root) -ne 'Pinned' -or (Get-DDHash $cfg) -cne $cfgHash -or
           [bool]$restored.OwnsLoader -ne [bool]$originalOwnsLoader){throw 'live-rollback-postcheck'}
        if($receipt.Rollback -ne 'already-pretest'){$receipt.Rollback='restored-pretest'}
    }catch{
        $receipt.Rollback='failed'
        $receipt.RollbackReason=if($_.Exception.Message -cmatch '^live-[a-z0-9.-]+
function Assert-Phase([string]$Name,[string]$Value,[bool]$Menu,[bool]$Player) {
    if([string]::IsNullOrWhiteSpace($Value)){throw ('live-marker-'+$Name)}
    if($Menu){
        if($Value -notmatch '^true=(\d+) false=(\d+) eligible=(\d+) rendered=(\d+) active=1$'){throw ('live-marker-'+$Name)}
        if([int]$Matches[1] -lt 1 -or [int]$Matches[3] -lt 2 -or [int]$Matches[4] -lt 2){throw ('live-marker-'+$Name)}
    }else{
        $suffix=if($Player){' shown=1 displays=(\d+)'}else{''}
        if($Value -notmatch ('^true=0 false=(\d+) eligible=0 rendered=0 active=0'+$suffix+'$')){throw ('live-marker-'+$Name)}
        if([int]$Matches[1] -lt 1){throw ('live-marker-'+$Name)}
    }
}

try{
    if($env:DD_STATUS_LIVE_AUTH -cne '1' -or $env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or
       $env:GITHUB_REF -cne 'refs/heads/release/ddoptimizer-0.2.1-status' -or $env:GITHUB_RUN_ATTEMPT -cne '1'){throw 'live-authorization'}
    $receipt.Authorized=$true
    Assert-DDWindows
    if(-not [Environment]::UserInteractive){throw 'live-interactive'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'live-elevated'}
    if((Get-FileHash -LiteralPath (Join-Path $RuntimeDirectory 'DDOptimizer.dll') -Algorithm SHA256).Hash -cne $newHash){throw 'live-runtime-artifact'}
    $build=Get-Content -LiteralPath (Join-Path $RuntimeDirectory 'build.json') -Raw|ConvertFrom-Json
    if($build.PluginSHA256 -cne $newHash -or $build.Version -cne '0.2.1'){throw 'live-runtime-metadata'}
    if((Get-FileHash -LiteralPath $BepInExZip -Algorithm SHA256).Hash -cne $bepHash){throw 'live-bepinex-artifact'}
    if(-not(Test-Path -LiteralPath $PreviousRuntime -PathType Leaf) -or
       (Get-FileHash -LiteralPath $PreviousRuntime -Algorithm SHA256).Hash -cne $oldHash){throw 'live-stable-artifact'}

    $installation=Find-DDInstallation ''
    $root=$installation.Root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'live-editor-active'}
    Assert-DDEditorClosed $root
    $plugin=Get-DDSafePath $root $script:DDPlugin
    $journal=Get-DDSafePath $root $script:DDJournal
    $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $record=Read-DDJournal $root
    $installedHash=Get-DDHash $plugin
    $loaderState=Get-DDLoaderState $root
    $otherExtensions=Test-DDOtherExtensions $root
    $scenarioProbe=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $statusProbe=Get-DDSafePath $root 'BepInEx/plugins/DDStatusLiveProbe.dll'
    $receipt.Baseline=[ordered]@{
        JournalPluginSHA256=$record.PluginSHA256
        InstalledPluginSHA256=$installedHash
        LoaderState=$loaderState
        OtherExtensions=$otherExtensions
        DDScenarioSHA256=if(Test-Path -LiteralPath $scenarioProbe -PathType Leaf){Get-DDHash $scenarioProbe}else{'absent'}
        DDStatusLiveProbeSHA256=if(Test-Path -LiteralPath $statusProbe -PathType Leaf){Get-DDHash $statusProbe}else{'absent'}
    }
    if($record.PluginSHA256 -cne $installedHash -or $installedHash -cnotmatch '^[A-F0-9]{64}
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($record.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1 -or (Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock'))){throw 'live-install-recovery'}
    Assert-Preset $cfg
    $cfgHash=Get-DDHash $cfg

    $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($metadata.Length -lt 2 -or @($metadata[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'live-profile-identity'}
    $local=[Environment]::GetFolderPath('LocalApplicationData')
    if(-not [IO.Path]::IsPathRooted($local)){throw 'live-profile-root'}
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-NoRecovery 'before'

    $work=New-DDWorkDirectory
    $originalBackup=Join-Path $work 'DDOptimizer-pretest.dll'
    [IO.File]::Copy($plugin,$originalBackup,$false)
    if((Get-DDHash $originalBackup) -cne $originalHash){throw 'live-pretest-backup'}
    $loader=Expand-DDLoader $work $BepInExZip
    $installerScripts=New-InstallerUpdatePayload

    if($originalHash -cne $oldHash){
        $receipt.Stage='normalize-stable'
        $receipt.NormalizedFromSHA256=$originalHash
        $lock=Enter-DDDeploymentLock $root
        try{
            Assert-DDEditorClosed $root
            $installationTouched=$true
            Undo-DDInstall $root
            Invoke-DDInstall $root $PreviousRuntime $loader $oldHash
        }finally{$lock.Dispose()}
        $stable=Read-DDJournal $root
        if($stable.PluginSHA256 -cne $oldHash -or (Get-DDHash $plugin) -cne $oldHash -or
           (Get-DDLoaderState $root) -ne 'Pinned' -or [bool]$stable.OwnsLoader -ne [bool]$originalOwnsLoader -or
           (Get-DDHash $cfg) -cne $cfgHash){throw 'live-normalize-postcheck'}
        $normalized=$true
        $receipt.NormalizedToStable=$true
    }

    $probeSource=Compile-Probe
    $probeHash=Get-DDHash $probeSource
    if($probeHash -cnotmatch '^[A-F0-9]{64}$'){throw 'live-probe-hash'}
    $receipt.ProbeSHA256=$probeHash

    $receipt.Stage='upgrade'
    $installationTouched=$true
    & (Join-Path $installerScripts 'Update-UserPreset.ps1') -GameRoot $root -BepInExZip $BepInExZip -BuildDirectory $RuntimeDirectory -Choice Apply
    $upgraded=$true;$receipt.RuntimeUpdated=$true
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or (Get-DDHash $cfg) -cne $cfgHash){throw 'live-upgrade-postcheck'}
    $receipt.ConfigUnchanged=$true

    $receipt.Stage='probe-install'
    # Probe filename intentionally reuses DDScenario.dll because Test-DDOtherExtensions
    # only permits the exact approved scenario slot/hash; the assembly identity remains DDStatusLiveProbe.
    $probe=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-DDEditorClosed $root
        if((Test-DDOtherExtensions $root) -or (Test-Path -LiteralPath $probe)){throw 'live-probe-conflict'}
        $staged=Join-Path $work 'DDStatusLiveProbe-staged.dll'
        [IO.File]::Copy($probeSource,$staged,$false)
        if((Get-DDHash $staged) -cne $probeHash){throw 'live-probe-stage'}
        [IO.File]::Move($staged,$probe)
        $probeInstalled=$true;$receipt.ProbeInstalled=$true
    }finally{$lock.Dispose()}
    if((Get-DDHash $probe) -cne $probeHash -or (Test-DDOtherExtensions $root $probeHash)){throw 'live-probe-install'}

    $session=(Get-Process -Id $PID).SessionId
    $clients=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)
    try{
        if($clients.Count -ne 1 -or -not $clients[0].Path){throw 'live-steam-unavailable'}
        $steam=$clients[0].Path
    }finally{foreach($client in $clients){$client.Dispose()}}
    $idle=Wait-DDSteamIdle $root
    if($idle.Status -ne 'ready'){throw 'live-steam-busy'}

    $receipt.Stage='launch'
    $token=[guid]::NewGuid().ToString('N')
    $arm=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-status-live-'+$token)
    Assert-DDDirectoryTree (Split-Path -Parent $arm)
    if(Test-Path -LiteralPath $arm){throw 'live-scratch-conflict'}
    [void][IO.Directory]::CreateDirectory($arm)
    [IO.File]::WriteAllText((Join-Path $arm 'permit'),'status-live-021')
    $launchDir=New-DDWorkDirectory
    $observation=New-DDLaunchObservation $launchDir $root $steam
    Assert-NoRecovery 'launch'
    Assert-DDEditorClosed $root
    $launch=[datetime]::UtcNow
    $receipt.Requested=$true
    $launcher=Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-status-live',$token,'-logFile',('"'+(Join-Path $launchDir 'unity.log')+'"')) -PassThru
    try{}finally{$launcher.Dispose()}

    $receipt.Stage='observe'
    $deadline=$launch.AddSeconds(240)
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
        if($observation.ForeignObserved -or $observation.IdentityUnknown){throw 'live-owned-process'}
        if($observation.Handle -and -not $ownedCommand){
            $ownedCommand=Test-OwnedCommand
            if($ownedCommand){$ownedPid=$observation.Handle.Id;$receipt.OwnedProcess=$true}
        }
        if(Read-Marker 'error'){break}
        if((Read-Marker 'done') -ceq 'pass'){break}
        if($observation.Exited){break}
        Start-Sleep -Milliseconds 500
    }
    if(-not $ownedCommand){throw 'live-owned-process'}
    $errorMarker=Read-Marker 'error'
    if($errorMarker){$receipt.ProbeError=$errorMarker;throw 'live-probe-error'}
    if((Read-Marker 'done') -cne 'pass'){throw 'live-probe-incomplete'}
    if($observation.Handle -and -not $observation.Handle.HasExited){[void]$observation.Handle.WaitForExit(30000)}
    Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
    if(-not $observation.Exited){throw 'live-editor-did-not-exit'}
    $receipt.Exited=$true;$receipt.ExitCode=$observation.ExitCode
    if($observation.ExitCode -ne 0){throw 'live-editor-exit'}

    $features=Read-Marker 'features';$menuBefore=Read-Marker 'menu-before';$editor=Read-Marker 'editor';$player=Read-Marker 'player-output';$menuReturn=Read-Marker 'menu-return'
    if($features -cne '1 1 1 1 1'){throw 'live-five-marker'}
    Assert-Phase 'menu-before' $menuBefore $true $false
    Assert-Phase 'editor' $editor $false $false
    Assert-Phase 'player-output' $player $false $true
    Assert-Phase 'menu-return' $menuReturn $true $false
    $receipt.Features=$features;$receipt.MenuBefore=$menuBefore;$receipt.Editor=$editor;$receipt.PlayerOutput=$player;$receipt.MenuReturn=$menuReturn
    Assert-NoRecovery 'after'

    $receipt.Stage='cleanup'
    Remove-Probe
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or
       (Get-DDHash $cfg) -cne $cfgHash -or (Test-DDOtherExtensions $root)){throw 'live-postcheck'}
    $receipt.Status='pass';$receipt.Stage='complete';$receipt.Rollback='not-required-0.2.1-retained'
}catch{
    if(-not $receipt.Reason){$receipt.Reason=if($_.Exception.Message -cmatch '^live-[A-Za-z0-9.-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}}
}finally{
    if($observation -and $observation.Handle){
        try{
            if(-not $observation.Handle.HasExited -and $ownedCommand -and $arm){
                $quit=Join-Path $arm 'quit'
                if(-not(Test-Path -LiteralPath $quit)){[IO.File]::Open($quit,[IO.FileMode]::CreateNew).Dispose()}
                [void]$observation.Handle.WaitForExit(20000)
            }
            if($token){Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session}
        }catch{}
        try{$observation.Handle.Dispose()}catch{}
    }
    $editorActive=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -gt 0
    if(-not $editorActive){
        try{Remove-Probe}catch{if(-not $receipt.CleanupReason){$receipt.CleanupReason=$_.Exception.Message}}
        if($receipt.Status -cne 'pass'){Restore-Original}
    }else{
        if($receipt.Status -cne 'pass' -and $installationTouched){$receipt.Rollback='blocked-editor-active'}
    }
    if($arm -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $arm
            Remove-Item -LiteralPath $arm -Recurse -Force -ErrorAction Stop
        }catch{$receipt.ScratchCleanup='deferred'}
    }
    if($launchDir -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $launchDir
            Remove-Item -LiteralPath $launchDir -Recurse -Force -ErrorAction Stop
        }catch{$receipt.LogCleanup='deferred'}
    }
    if($work){try{Assert-DDDirectoryTree $work;Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop}catch{}}
    Save-Receipt
}
if($receipt.Status -cne 'pass'){throw 'live-acceptance-failed'}
){$_.Exception.Message}else{$_.Exception.GetType().Name}
    }
}
function Assert-Phase([string]$Name,[string]$Value,[bool]$Menu,[bool]$Player) {
    if([string]::IsNullOrWhiteSpace($Value)){throw ('live-marker-'+$Name)}
    if($Menu){
        if($Value -notmatch '^true=(\d+) false=(\d+) eligible=(\d+) rendered=(\d+) active=1$'){throw ('live-marker-'+$Name)}
        if([int]$Matches[1] -lt 1 -or [int]$Matches[3] -lt 2 -or [int]$Matches[4] -lt 2){throw ('live-marker-'+$Name)}
    }else{
        $suffix=if($Player){' shown=1 displays=(\d+)'}else{''}
        if($Value -notmatch ('^true=0 false=(\d+) eligible=0 rendered=0 active=0'+$suffix+'$')){throw ('live-marker-'+$Name)}
        if([int]$Matches[1] -lt 1){throw ('live-marker-'+$Name)}
    }
}

try{
    if($env:DD_STATUS_LIVE_AUTH -cne '1' -or $env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or
       $env:GITHUB_REF -cne 'refs/heads/release/ddoptimizer-0.2.1-status' -or $env:GITHUB_RUN_ATTEMPT -cne '1'){throw 'live-authorization'}
    $receipt.Authorized=$true
    Assert-DDWindows
    if(-not [Environment]::UserInteractive){throw 'live-interactive'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'live-elevated'}
    if((Get-FileHash -LiteralPath (Join-Path $RuntimeDirectory 'DDOptimizer.dll') -Algorithm SHA256).Hash -cne $newHash){throw 'live-runtime-artifact'}
    $build=Get-Content -LiteralPath (Join-Path $RuntimeDirectory 'build.json') -Raw|ConvertFrom-Json
    if($build.PluginSHA256 -cne $newHash -or $build.Version -cne '0.2.1'){throw 'live-runtime-metadata'}
    if((Get-FileHash -LiteralPath $BepInExZip -Algorithm SHA256).Hash -cne $bepHash){throw 'live-bepinex-artifact'}

    $installation=Find-DDInstallation ''
    $root=$installation.Root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'live-editor-active'}
    Assert-DDEditorClosed $root
    $plugin=Get-DDSafePath $root $script:DDPlugin
    $journal=Get-DDSafePath $root $script:DDJournal
    $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $record=Read-DDJournal $root
    $installedHash=Get-DDHash $plugin
    $loaderState=Get-DDLoaderState $root
    $otherExtensions=Test-DDOtherExtensions $root
    $scenarioProbe=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $statusProbe=Get-DDSafePath $root 'BepInEx/plugins/DDStatusLiveProbe.dll'
    $receipt.Baseline=[ordered]@{
        JournalPluginSHA256=$record.PluginSHA256
        InstalledPluginSHA256=$installedHash
        LoaderState=$loaderState
        OtherExtensions=$otherExtensions
        DDScenarioSHA256=if(Test-Path -LiteralPath $scenarioProbe -PathType Leaf){Get-DDHash $scenarioProbe}else{'absent'}
        DDStatusLiveProbeSHA256=if(Test-Path -LiteralPath $statusProbe -PathType Leaf){Get-DDHash $statusProbe}else{'absent'}
    }
    if($record.PluginSHA256 -cne $oldHash -or $installedHash -cne $oldHash -or $loaderState -ne 'Pinned' -or $otherExtensions){throw 'live-stable-baseline'}
    $stage=Get-DDSafePath $root $record.Stage
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($record.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1 -or (Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock'))){throw 'live-install-recovery'}
    Assert-Preset $cfg
    $cfgHash=Get-DDHash $cfg

    $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($metadata.Length -lt 2 -or @($metadata[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'live-profile-identity'}
    $local=[Environment]::GetFolderPath('LocalApplicationData')
    if(-not [IO.Path]::IsPathRooted($local)){throw 'live-profile-root'}
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-NoRecovery 'before'

    $work=New-DDWorkDirectory
    $oldBackup=Join-Path $work 'DDOptimizer-0.2.0.dll'
    [IO.File]::Copy($plugin,$oldBackup,$false)
    if((Get-DDHash $oldBackup) -cne $oldHash){throw 'live-stable-backup'}
    $loader=Expand-DDLoader $work $BepInExZip
    $probeSource=Compile-Probe
    $probeHash=Get-DDHash $probeSource
    if($probeHash -cnotmatch '^[A-F0-9]{64}$'){throw 'live-probe-hash'}
    $receipt.ProbeSHA256=$probeHash

    $receipt.Stage='upgrade'
    & (Join-Path $PSScriptRoot '../scripts/Update-UserPreset.ps1') -GameRoot $root -BepInExZip $BepInExZip -BuildDirectory $RuntimeDirectory -Choice Apply
    $upgraded=$true;$receipt.RuntimeUpdated=$true
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or (Get-DDHash $cfg) -cne $cfgHash){throw 'live-upgrade-postcheck'}
    $receipt.ConfigUnchanged=$true

    $receipt.Stage='probe-install'
    # Probe filename intentionally reuses DDScenario.dll because Test-DDOtherExtensions
    # only permits the exact approved scenario slot/hash; the assembly identity remains DDStatusLiveProbe.
    $probe=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-DDEditorClosed $root
        if((Test-DDOtherExtensions $root) -or (Test-Path -LiteralPath $probe)){throw 'live-probe-conflict'}
        $staged=Join-Path $work 'DDStatusLiveProbe-staged.dll'
        [IO.File]::Copy($probeSource,$staged,$false)
        if((Get-DDHash $staged) -cne $probeHash){throw 'live-probe-stage'}
        [IO.File]::Move($staged,$probe)
        $probeInstalled=$true;$receipt.ProbeInstalled=$true
    }finally{$lock.Dispose()}
    if((Get-DDHash $probe) -cne $probeHash -or (Test-DDOtherExtensions $root $probeHash)){throw 'live-probe-install'}

    $session=(Get-Process -Id $PID).SessionId
    $clients=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)
    try{
        if($clients.Count -ne 1 -or -not $clients[0].Path){throw 'live-steam-unavailable'}
        $steam=$clients[0].Path
    }finally{foreach($client in $clients){$client.Dispose()}}
    $idle=Wait-DDSteamIdle $root
    if($idle.Status -ne 'ready'){throw 'live-steam-busy'}

    $receipt.Stage='launch'
    $token=[guid]::NewGuid().ToString('N')
    $arm=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-status-live-'+$token)
    Assert-DDDirectoryTree (Split-Path -Parent $arm)
    if(Test-Path -LiteralPath $arm){throw 'live-scratch-conflict'}
    [void][IO.Directory]::CreateDirectory($arm)
    [IO.File]::WriteAllText((Join-Path $arm 'permit'),'status-live-021')
    $launchDir=New-DDWorkDirectory
    $observation=New-DDLaunchObservation $launchDir $root $steam
    Assert-NoRecovery 'launch'
    Assert-DDEditorClosed $root
    $launch=[datetime]::UtcNow
    $receipt.Requested=$true
    $launcher=Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-status-live',$token,'-logFile',('"'+(Join-Path $launchDir 'unity.log')+'"')) -PassThru
    try{}finally{$launcher.Dispose()}

    $receipt.Stage='observe'
    $deadline=$launch.AddSeconds(240)
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
        if($observation.ForeignObserved -or $observation.IdentityUnknown){throw 'live-owned-process'}
        if($observation.Handle -and -not $ownedCommand){
            $ownedCommand=Test-OwnedCommand
            if($ownedCommand){$ownedPid=$observation.Handle.Id;$receipt.OwnedProcess=$true}
        }
        if(Read-Marker 'error'){break}
        if((Read-Marker 'done') -ceq 'pass'){break}
        if($observation.Exited){break}
        Start-Sleep -Milliseconds 500
    }
    if(-not $ownedCommand){throw 'live-owned-process'}
    $errorMarker=Read-Marker 'error'
    if($errorMarker){$receipt.ProbeError=$errorMarker;throw 'live-probe-error'}
    if((Read-Marker 'done') -cne 'pass'){throw 'live-probe-incomplete'}
    if($observation.Handle -and -not $observation.Handle.HasExited){[void]$observation.Handle.WaitForExit(30000)}
    Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
    if(-not $observation.Exited){throw 'live-editor-did-not-exit'}
    $receipt.Exited=$true;$receipt.ExitCode=$observation.ExitCode
    if($observation.ExitCode -ne 0){throw 'live-editor-exit'}

    $features=Read-Marker 'features';$menuBefore=Read-Marker 'menu-before';$editor=Read-Marker 'editor';$player=Read-Marker 'player-output';$menuReturn=Read-Marker 'menu-return'
    if($features -cne '1 1 1 1 1'){throw 'live-five-marker'}
    Assert-Phase 'menu-before' $menuBefore $true $false
    Assert-Phase 'editor' $editor $false $false
    Assert-Phase 'player-output' $player $false $true
    Assert-Phase 'menu-return' $menuReturn $true $false
    $receipt.Features=$features;$receipt.MenuBefore=$menuBefore;$receipt.Editor=$editor;$receipt.PlayerOutput=$player;$receipt.MenuReturn=$menuReturn
    Assert-NoRecovery 'after'

    $receipt.Stage='cleanup'
    Remove-Probe
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or
       (Get-DDHash $cfg) -cne $cfgHash -or (Test-DDOtherExtensions $root)){throw 'live-postcheck'}
    $receipt.Status='pass';$receipt.Stage='complete';$receipt.Rollback='not-required-0.2.1-retained'
}catch{
    if(-not $receipt.Reason){$receipt.Reason=if($_.Exception.Message -cmatch '^live-[A-Za-z0-9.-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}}
}finally{
    if($observation -and $observation.Handle){
        try{
            if(-not $observation.Handle.HasExited -and $ownedCommand -and $arm){
                $quit=Join-Path $arm 'quit'
                if(-not(Test-Path -LiteralPath $quit)){[IO.File]::Open($quit,[IO.FileMode]::CreateNew).Dispose()}
                [void]$observation.Handle.WaitForExit(20000)
            }
            if($token){Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session}
        }catch{}
        try{$observation.Handle.Dispose()}catch{}
    }
    $editorActive=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -gt 0
    if(-not $editorActive){
        try{Remove-Probe}catch{if(-not $receipt.CleanupReason){$receipt.CleanupReason=$_.Exception.Message}}
        if($receipt.Status -cne 'pass'){Restore-Stable}
    }else{
        if($receipt.Status -cne 'pass' -and $upgraded){$receipt.Rollback='blocked-editor-active'}
    }
    if($arm -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $arm
            Remove-Item -LiteralPath $arm -Recurse -Force -ErrorAction Stop
        }catch{$receipt.ScratchCleanup='deferred'}
    }
    if($launchDir -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $launchDir
            Remove-Item -LiteralPath $launchDir -Recurse -Force -ErrorAction Stop
        }catch{$receipt.LogCleanup='deferred'}
    }
    if($work){try{Assert-DDDirectoryTree $work;Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop}catch{}}
    Save-Receipt
}
if($receipt.Status -cne 'pass'){throw 'live-acceptance-failed'}
 -or
       $loaderState -ne 'Pinned' -or $otherExtensions){throw 'live-pretest-baseline'}
    $originalHash=$installedHash
    $originalOwnsLoader=[bool]$record.OwnsLoader
    $receipt.PreTestSHA256=$originalHash
    $receipt.PreTestOwnsLoader=$originalOwnsLoader
    $stage=Get-DDSafePath $root $record.Stage
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($record.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1 -or (Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock'))){throw 'live-install-recovery'}
    Assert-Preset $cfg
    $cfgHash=Get-DDHash $cfg

    $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($metadata.Length -lt 2 -or @($metadata[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'live-profile-identity'}
    $local=[Environment]::GetFolderPath('LocalApplicationData')
    if(-not [IO.Path]::IsPathRooted($local)){throw 'live-profile-root'}
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-NoRecovery 'before'

    $work=New-DDWorkDirectory
    $oldBackup=Join-Path $work 'DDOptimizer-0.2.0.dll'
    [IO.File]::Copy($plugin,$oldBackup,$false)
    if((Get-DDHash $oldBackup) -cne $oldHash){throw 'live-stable-backup'}
    $loader=Expand-DDLoader $work $BepInExZip
    $probeSource=Compile-Probe
    $probeHash=Get-DDHash $probeSource
    if($probeHash -cnotmatch '^[A-F0-9]{64}$'){throw 'live-probe-hash'}
    $receipt.ProbeSHA256=$probeHash

    $receipt.Stage='upgrade'
    & (Join-Path $PSScriptRoot '../scripts/Update-UserPreset.ps1') -GameRoot $root -BepInExZip $BepInExZip -BuildDirectory $RuntimeDirectory -Choice Apply
    $upgraded=$true;$receipt.RuntimeUpdated=$true
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or (Get-DDHash $cfg) -cne $cfgHash){throw 'live-upgrade-postcheck'}
    $receipt.ConfigUnchanged=$true

    $receipt.Stage='probe-install'
    # Probe filename intentionally reuses DDScenario.dll because Test-DDOtherExtensions
    # only permits the exact approved scenario slot/hash; the assembly identity remains DDStatusLiveProbe.
    $probe=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-DDEditorClosed $root
        if((Test-DDOtherExtensions $root) -or (Test-Path -LiteralPath $probe)){throw 'live-probe-conflict'}
        $staged=Join-Path $work 'DDStatusLiveProbe-staged.dll'
        [IO.File]::Copy($probeSource,$staged,$false)
        if((Get-DDHash $staged) -cne $probeHash){throw 'live-probe-stage'}
        [IO.File]::Move($staged,$probe)
        $probeInstalled=$true;$receipt.ProbeInstalled=$true
    }finally{$lock.Dispose()}
    if((Get-DDHash $probe) -cne $probeHash -or (Test-DDOtherExtensions $root $probeHash)){throw 'live-probe-install'}

    $session=(Get-Process -Id $PID).SessionId
    $clients=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)
    try{
        if($clients.Count -ne 1 -or -not $clients[0].Path){throw 'live-steam-unavailable'}
        $steam=$clients[0].Path
    }finally{foreach($client in $clients){$client.Dispose()}}
    $idle=Wait-DDSteamIdle $root
    if($idle.Status -ne 'ready'){throw 'live-steam-busy'}

    $receipt.Stage='launch'
    $token=[guid]::NewGuid().ToString('N')
    $arm=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-status-live-'+$token)
    Assert-DDDirectoryTree (Split-Path -Parent $arm)
    if(Test-Path -LiteralPath $arm){throw 'live-scratch-conflict'}
    [void][IO.Directory]::CreateDirectory($arm)
    [IO.File]::WriteAllText((Join-Path $arm 'permit'),'status-live-021')
    $launchDir=New-DDWorkDirectory
    $observation=New-DDLaunchObservation $launchDir $root $steam
    Assert-NoRecovery 'launch'
    Assert-DDEditorClosed $root
    $launch=[datetime]::UtcNow
    $receipt.Requested=$true
    $launcher=Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-status-live',$token,'-logFile',('"'+(Join-Path $launchDir 'unity.log')+'"')) -PassThru
    try{}finally{$launcher.Dispose()}

    $receipt.Stage='observe'
    $deadline=$launch.AddSeconds(240)
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
        if($observation.ForeignObserved -or $observation.IdentityUnknown){throw 'live-owned-process'}
        if($observation.Handle -and -not $ownedCommand){
            $ownedCommand=Test-OwnedCommand
            if($ownedCommand){$ownedPid=$observation.Handle.Id;$receipt.OwnedProcess=$true}
        }
        if(Read-Marker 'error'){break}
        if((Read-Marker 'done') -ceq 'pass'){break}
        if($observation.Exited){break}
        Start-Sleep -Milliseconds 500
    }
    if(-not $ownedCommand){throw 'live-owned-process'}
    $errorMarker=Read-Marker 'error'
    if($errorMarker){$receipt.ProbeError=$errorMarker;throw 'live-probe-error'}
    if((Read-Marker 'done') -cne 'pass'){throw 'live-probe-incomplete'}
    if($observation.Handle -and -not $observation.Handle.HasExited){[void]$observation.Handle.WaitForExit(30000)}
    Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
    if(-not $observation.Exited){throw 'live-editor-did-not-exit'}
    $receipt.Exited=$true;$receipt.ExitCode=$observation.ExitCode
    if($observation.ExitCode -ne 0){throw 'live-editor-exit'}

    $features=Read-Marker 'features';$menuBefore=Read-Marker 'menu-before';$editor=Read-Marker 'editor';$player=Read-Marker 'player-output';$menuReturn=Read-Marker 'menu-return'
    if($features -cne '1 1 1 1 1'){throw 'live-five-marker'}
    Assert-Phase 'menu-before' $menuBefore $true $false
    Assert-Phase 'editor' $editor $false $false
    Assert-Phase 'player-output' $player $false $true
    Assert-Phase 'menu-return' $menuReturn $true $false
    $receipt.Features=$features;$receipt.MenuBefore=$menuBefore;$receipt.Editor=$editor;$receipt.PlayerOutput=$player;$receipt.MenuReturn=$menuReturn
    Assert-NoRecovery 'after'

    $receipt.Stage='cleanup'
    Remove-Probe
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or
       (Get-DDHash $cfg) -cne $cfgHash -or (Test-DDOtherExtensions $root)){throw 'live-postcheck'}
    $receipt.Status='pass';$receipt.Stage='complete';$receipt.Rollback='not-required-0.2.1-retained'
}catch{
    if(-not $receipt.Reason){$receipt.Reason=if($_.Exception.Message -cmatch '^live-[A-Za-z0-9.-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}}
}finally{
    if($observation -and $observation.Handle){
        try{
            if(-not $observation.Handle.HasExited -and $ownedCommand -and $arm){
                $quit=Join-Path $arm 'quit'
                if(-not(Test-Path -LiteralPath $quit)){[IO.File]::Open($quit,[IO.FileMode]::CreateNew).Dispose()}
                [void]$observation.Handle.WaitForExit(20000)
            }
            if($token){Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session}
        }catch{}
        try{$observation.Handle.Dispose()}catch{}
    }
    $editorActive=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -gt 0
    if(-not $editorActive){
        try{Remove-Probe}catch{if(-not $receipt.CleanupReason){$receipt.CleanupReason=$_.Exception.Message}}
        if($receipt.Status -cne 'pass'){Restore-Stable}
    }else{
        if($receipt.Status -cne 'pass' -and $upgraded){$receipt.Rollback='blocked-editor-active'}
    }
    if($arm -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $arm
            Remove-Item -LiteralPath $arm -Recurse -Force -ErrorAction Stop
        }catch{$receipt.ScratchCleanup='deferred'}
    }
    if($launchDir -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $launchDir
            Remove-Item -LiteralPath $launchDir -Recurse -Force -ErrorAction Stop
        }catch{$receipt.LogCleanup='deferred'}
    }
    if($work){try{Assert-DDDirectoryTree $work;Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop}catch{}}
    Save-Receipt
}
if($receipt.Status -cne 'pass'){throw 'live-acceptance-failed'}
){$_.Exception.Message}else{$_.Exception.GetType().Name}
    }
}
function Assert-Phase([string]$Name,[string]$Value,[bool]$Menu,[bool]$Player) {
    if([string]::IsNullOrWhiteSpace($Value)){throw ('live-marker-'+$Name)}
    if($Menu){
        if($Value -notmatch '^true=(\d+) false=(\d+) eligible=(\d+) rendered=(\d+) active=1$'){throw ('live-marker-'+$Name)}
        if([int]$Matches[1] -lt 1 -or [int]$Matches[3] -lt 2 -or [int]$Matches[4] -lt 2){throw ('live-marker-'+$Name)}
    }else{
        $suffix=if($Player){' shown=1 displays=(\d+)'}else{''}
        if($Value -notmatch ('^true=0 false=(\d+) eligible=0 rendered=0 active=0'+$suffix+'$')){throw ('live-marker-'+$Name)}
        if([int]$Matches[1] -lt 1){throw ('live-marker-'+$Name)}
    }
}

try{
    if($env:DD_STATUS_LIVE_AUTH -cne '1' -or $env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or
       $env:GITHUB_REF -cne 'refs/heads/release/ddoptimizer-0.2.1-status' -or $env:GITHUB_RUN_ATTEMPT -cne '1'){throw 'live-authorization'}
    $receipt.Authorized=$true
    Assert-DDWindows
    if(-not [Environment]::UserInteractive){throw 'live-interactive'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'live-elevated'}
    if((Get-FileHash -LiteralPath (Join-Path $RuntimeDirectory 'DDOptimizer.dll') -Algorithm SHA256).Hash -cne $newHash){throw 'live-runtime-artifact'}
    $build=Get-Content -LiteralPath (Join-Path $RuntimeDirectory 'build.json') -Raw|ConvertFrom-Json
    if($build.PluginSHA256 -cne $newHash -or $build.Version -cne '0.2.1'){throw 'live-runtime-metadata'}
    if((Get-FileHash -LiteralPath $BepInExZip -Algorithm SHA256).Hash -cne $bepHash){throw 'live-bepinex-artifact'}

    $installation=Find-DDInstallation ''
    $root=$installation.Root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'live-editor-active'}
    Assert-DDEditorClosed $root
    $plugin=Get-DDSafePath $root $script:DDPlugin
    $journal=Get-DDSafePath $root $script:DDJournal
    $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $record=Read-DDJournal $root
    $installedHash=Get-DDHash $plugin
    $loaderState=Get-DDLoaderState $root
    $otherExtensions=Test-DDOtherExtensions $root
    $scenarioProbe=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $statusProbe=Get-DDSafePath $root 'BepInEx/plugins/DDStatusLiveProbe.dll'
    $receipt.Baseline=[ordered]@{
        JournalPluginSHA256=$record.PluginSHA256
        InstalledPluginSHA256=$installedHash
        LoaderState=$loaderState
        OtherExtensions=$otherExtensions
        DDScenarioSHA256=if(Test-Path -LiteralPath $scenarioProbe -PathType Leaf){Get-DDHash $scenarioProbe}else{'absent'}
        DDStatusLiveProbeSHA256=if(Test-Path -LiteralPath $statusProbe -PathType Leaf){Get-DDHash $statusProbe}else{'absent'}
    }
    if($record.PluginSHA256 -cne $oldHash -or $installedHash -cne $oldHash -or $loaderState -ne 'Pinned' -or $otherExtensions){throw 'live-stable-baseline'}
    $stage=Get-DDSafePath $root $record.Stage
    if(-not(Test-Path -LiteralPath (Get-DDSafePath $root ($record.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1 -or (Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock'))){throw 'live-install-recovery'}
    Assert-Preset $cfg
    $cfgHash=Get-DDHash $cfg

    $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($metadata.Length -lt 2 -or @($metadata[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'live-profile-identity'}
    $local=[Environment]::GetFolderPath('LocalApplicationData')
    if(-not [IO.Path]::IsPathRooted($local)){throw 'live-profile-root'}
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-NoRecovery 'before'

    $work=New-DDWorkDirectory
    $oldBackup=Join-Path $work 'DDOptimizer-0.2.0.dll'
    [IO.File]::Copy($plugin,$oldBackup,$false)
    if((Get-DDHash $oldBackup) -cne $oldHash){throw 'live-stable-backup'}
    $loader=Expand-DDLoader $work $BepInExZip
    $probeSource=Compile-Probe
    $probeHash=Get-DDHash $probeSource
    if($probeHash -cnotmatch '^[A-F0-9]{64}$'){throw 'live-probe-hash'}
    $receipt.ProbeSHA256=$probeHash

    $receipt.Stage='upgrade'
    & (Join-Path $PSScriptRoot '../scripts/Update-UserPreset.ps1') -GameRoot $root -BepInExZip $BepInExZip -BuildDirectory $RuntimeDirectory -Choice Apply
    $upgraded=$true;$receipt.RuntimeUpdated=$true
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or (Get-DDHash $cfg) -cne $cfgHash){throw 'live-upgrade-postcheck'}
    $receipt.ConfigUnchanged=$true

    $receipt.Stage='probe-install'
    # Probe filename intentionally reuses DDScenario.dll because Test-DDOtherExtensions
    # only permits the exact approved scenario slot/hash; the assembly identity remains DDStatusLiveProbe.
    $probe=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $lock=Enter-DDDeploymentLock $root
    try{
        Assert-DDEditorClosed $root
        if((Test-DDOtherExtensions $root) -or (Test-Path -LiteralPath $probe)){throw 'live-probe-conflict'}
        $staged=Join-Path $work 'DDStatusLiveProbe-staged.dll'
        [IO.File]::Copy($probeSource,$staged,$false)
        if((Get-DDHash $staged) -cne $probeHash){throw 'live-probe-stage'}
        [IO.File]::Move($staged,$probe)
        $probeInstalled=$true;$receipt.ProbeInstalled=$true
    }finally{$lock.Dispose()}
    if((Get-DDHash $probe) -cne $probeHash -or (Test-DDOtherExtensions $root $probeHash)){throw 'live-probe-install'}

    $session=(Get-Process -Id $PID).SessionId
    $clients=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)
    try{
        if($clients.Count -ne 1 -or -not $clients[0].Path){throw 'live-steam-unavailable'}
        $steam=$clients[0].Path
    }finally{foreach($client in $clients){$client.Dispose()}}
    $idle=Wait-DDSteamIdle $root
    if($idle.Status -ne 'ready'){throw 'live-steam-busy'}

    $receipt.Stage='launch'
    $token=[guid]::NewGuid().ToString('N')
    $arm=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-status-live-'+$token)
    Assert-DDDirectoryTree (Split-Path -Parent $arm)
    if(Test-Path -LiteralPath $arm){throw 'live-scratch-conflict'}
    [void][IO.Directory]::CreateDirectory($arm)
    [IO.File]::WriteAllText((Join-Path $arm 'permit'),'status-live-021')
    $launchDir=New-DDWorkDirectory
    $observation=New-DDLaunchObservation $launchDir $root $steam
    Assert-NoRecovery 'launch'
    Assert-DDEditorClosed $root
    $launch=[datetime]::UtcNow
    $receipt.Requested=$true
    $launcher=Start-Process -FilePath $steam -ArgumentList @('-applaunch','1694430','-ddoptimizer-status-live',$token,'-logFile',('"'+(Join-Path $launchDir 'unity.log')+'"')) -PassThru
    try{}finally{$launcher.Dispose()}

    $receipt.Stage='observe'
    $deadline=$launch.AddSeconds(240)
    while([datetime]::UtcNow -lt $deadline){
        Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
        if($observation.ForeignObserved -or $observation.IdentityUnknown){throw 'live-owned-process'}
        if($observation.Handle -and -not $ownedCommand){
            $ownedCommand=Test-OwnedCommand
            if($ownedCommand){$ownedPid=$observation.Handle.Id;$receipt.OwnedProcess=$true}
        }
        if(Read-Marker 'error'){break}
        if((Read-Marker 'done') -ceq 'pass'){break}
        if($observation.Exited){break}
        Start-Sleep -Milliseconds 500
    }
    if(-not $ownedCommand){throw 'live-owned-process'}
    $errorMarker=Read-Marker 'error'
    if($errorMarker){$receipt.ProbeError=$errorMarker;throw 'live-probe-error'}
    if((Read-Marker 'done') -cne 'pass'){throw 'live-probe-incomplete'}
    if($observation.Handle -and -not $observation.Handle.HasExited){[void]$observation.Handle.WaitForExit(30000)}
    Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session
    if(-not $observation.Exited){throw 'live-editor-did-not-exit'}
    $receipt.Exited=$true;$receipt.ExitCode=$observation.ExitCode
    if($observation.ExitCode -ne 0){throw 'live-editor-exit'}

    $features=Read-Marker 'features';$menuBefore=Read-Marker 'menu-before';$editor=Read-Marker 'editor';$player=Read-Marker 'player-output';$menuReturn=Read-Marker 'menu-return'
    if($features -cne '1 1 1 1 1'){throw 'live-five-marker'}
    Assert-Phase 'menu-before' $menuBefore $true $false
    Assert-Phase 'editor' $editor $false $false
    Assert-Phase 'player-output' $player $false $true
    Assert-Phase 'menu-return' $menuReturn $true $false
    $receipt.Features=$features;$receipt.MenuBefore=$menuBefore;$receipt.Editor=$editor;$receipt.PlayerOutput=$player;$receipt.MenuReturn=$menuReturn
    Assert-NoRecovery 'after'

    $receipt.Stage='cleanup'
    Remove-Probe
    if((Read-DDJournal $root).PluginSHA256 -cne $newHash -or (Get-DDHash $plugin) -cne $newHash -or (Get-DDLoaderState $root) -ne 'Pinned' -or
       (Get-DDHash $cfg) -cne $cfgHash -or (Test-DDOtherExtensions $root)){throw 'live-postcheck'}
    $receipt.Status='pass';$receipt.Stage='complete';$receipt.Rollback='not-required-0.2.1-retained'
}catch{
    if(-not $receipt.Reason){$receipt.Reason=if($_.Exception.Message -cmatch '^live-[A-Za-z0-9.-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}}
}finally{
    if($observation -and $observation.Handle){
        try{
            if(-not $observation.Handle.HasExited -and $ownedCommand -and $arm){
                $quit=Join-Path $arm 'quit'
                if(-not(Test-Path -LiteralPath $quit)){[IO.File]::Open($quit,[IO.FileMode]::CreateNew).Dispose()}
                [void]$observation.Handle.WaitForExit(20000)
            }
            if($token){Update-DDLaunchObservation $observation $launchDir $token $launch $installation $session}
        }catch{}
        try{$observation.Handle.Dispose()}catch{}
    }
    $editorActive=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -gt 0
    if(-not $editorActive){
        try{Remove-Probe}catch{if(-not $receipt.CleanupReason){$receipt.CleanupReason=$_.Exception.Message}}
        if($receipt.Status -cne 'pass'){Restore-Stable}
    }else{
        if($receipt.Status -cne 'pass' -and $upgraded){$receipt.Rollback='blocked-editor-active'}
    }
    if($arm -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $arm
            Remove-Item -LiteralPath $arm -Recurse -Force -ErrorAction Stop
        }catch{$receipt.ScratchCleanup='deferred'}
    }
    if($launchDir -and -not $editorActive){
        try{
            Assert-DDDirectoryTree $launchDir
            Remove-Item -LiteralPath $launchDir -Recurse -Force -ErrorAction Stop
        }catch{$receipt.LogCleanup='deferred'}
    }
    if($work){try{Assert-DDDirectoryTree $work;Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop}catch{}}
    Save-Receipt
}
if($receipt.Status -cne 'pass'){throw 'live-acceptance-failed'}
