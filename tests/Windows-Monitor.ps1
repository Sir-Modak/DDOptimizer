[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$repo=Split-Path -Parent $PSScriptRoot
Assert-DDWindows
if((Test-Path -LiteralPath $RunDirectory) -or (Test-Path -LiteralPath $PackageDirectory)){throw 'monitor-output-exists'}
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$receipt=[ordered]@{Schema=1;Status='failed';Stage='baseline';BaselinePluginSHA256='C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206';BaselineUserSHA256='65A3A2F30A80F5B06E0F010BE3B39729CC2AAE1830C457ED453F422A19975FFC';Offline='not-run';Ordinary='not-run';UserCandidate='not-built';PerformanceMeasured=$false}
function Invoke-DDFixtureCmd([string]$Command,[string]$Cwd) {
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$env:ComSpec;$psi.Arguments='/d /s /c '+$Command;$psi.WorkingDirectory=$Cwd
    $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
    $proc=[Diagnostics.Process]::Start($psi)
    try{$stdout=$proc.StandardOutput.ReadToEndAsync();$stderr=$proc.StandardError.ReadToEndAsync();$proc.WaitForExit();$stdout.GetAwaiter().GetResult()|Out-Null;$stderr.GetAwaiter().GetResult()|Out-Null;return $proc.ExitCode}finally{$proc.Dispose()}
}
try{
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or -not $env:DD_P5_TOKEN){throw 'monitor-authorization'}
    $headers=@{Authorization='Bearer '+$env:DD_P5_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $api='https://api.github.com/repos/Sir-Modak/DDOptimizer'
    $stored=Invoke-RestMethod -Uri ($api+'/contents/baseline/P4-measured.zip?ref=757c3dd2d3348d3df8f29401c7bca66258a4c835') -Headers $headers -TimeoutSec 30
    $archive=Join-Path $RunDirectory 'baseline.zip'
    [IO.File]::WriteAllBytes($archive,[Convert]::FromBase64String($stored.content))
    $env:DD_P5_TOKEN=$null;$headers=$null
    if((Get-DDHash $archive) -cne '2AE31C5AFB1BFE6E4BE36B9C984B61B4A0FDE98109B347688C742AF2A9C3BAE1'){throw 'monitor-baseline-hash'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $qa=Join-Path $RunDirectory 'qa'
    [IO.Compression.ZipFile]::ExtractToDirectory($archive,$qa)
    $baseBuild=Get-Content -LiteralPath (Join-Path $qa 'build/build.json') -Raw|ConvertFrom-Json
    if((Get-DDHash (Join-Path $qa 'build/DDOptimizer.dll')) -cne $receipt.BaselinePluginSHA256){throw 'monitor-baseline-runtime'}
    foreach($name in @('ThumbnailPatch.cs','CatalogTexturePatch.cs','CatalogLayoutPatch.cs')){
        if((Get-DDHash (Join-Path $repo ('src/'+$name))) -cne $baseBuild.Sources.$name){throw 'monitor-five-hooks-source-changed'}
    }
    $receipt.PatchSourcesUnchanged=$true
    $receipt.Stage='cursor'
    $installation=Find-DDInstallation
    $loaderArea=Join-Path $RunDirectory 'loader-area';[void][IO.Directory]::CreateDirectory($loaderArea)
    $loader=Expand-DDLoader $loaderArea
    $loaderZip=Join-Path $loaderArea $script:DDDependencies.BepInExName
    $core=Join-Path $loader 'BepInEx/core'
    & (Join-Path $PSScriptRoot 'Get-CursorEvidence.ps1') -Installation $installation -Core $core -Output (Join-Path $PackageDirectory 'cursor-evidence.json')
    $receipt.Stage='compile'
    $buildDir=Join-Path $RunDirectory 'build'
    $adapter=Join-Path $RunDirectory 'DDScenario.dll'
    & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $installation.Root -BepInExZip $loaderZip -OutputDirectory $buildDir -ScenarioOutput $adapter
    $build=Get-Content -LiteralPath (Join-Path $buildDir 'build.json') -Raw|ConvertFrom-Json
    $receipt.PluginSHA256=$build.PluginSHA256
    $receipt.AdapterSHA256=Get-DDHash $adapter
    if($receipt.PluginSHA256 -ceq $receipt.BaselinePluginSHA256){throw 'monitor-runtime-not-new'}
    $receipt.Stage='offline'
    Add-Type -Path @((Join-Path $repo 'src/SessionMonitor.cs'),(Join-Path $PSScriptRoot 'SessionMonitorTests.cs')) -ErrorAction Stop
    $fixture=Join-Path $RunDirectory 'monitor-fixture'
    [SessionMonitorTests]::Run($fixture)
    . (Join-Path $repo 'tools/benchmark/MonitorProtocol.ps1')
    $session=@(Get-ChildItem -LiteralPath (Join-Path $fixture 'live') -Filter 'session-*.jsonl')[0]
    $log=Read-DDSession $session.FullName
    if($log.PartialTail -or $log.Footer.termination -cne 'quit-notified'){throw 'monitor-fixture-footer'}
    $crash=Join-Path $fixture 'crash';[void][IO.Directory]::CreateDirectory($crash)
    $crashFile=Join-Path $crash $session.Name
    $content=[IO.File]::ReadAllText($session.FullName)
    $last=$content.LastIndexOf([char]10,$content.Length-2)
    [IO.File]::WriteAllText($crashFile,$content.Substring(0,$last+1)+'{"kind":"sam',[Text.UTF8Encoding]::new($false))
    $partial=Read-DDSession $crashFile
    if(-not $partial.PartialTail -or $partial.Footer -or $partial.Samples.Count -lt 2){throw 'monitor-crash-tail'}
    $receipt.Offline='monitor-core-passed'
    $receipt.Stage='package'
    $user=Join-Path $RunDirectory ('candidate '+(-join [char[]]@(1058,1077,1089,1090)))
    [void][IO.Directory]::CreateDirectory($user)
    $files=@('Uninstall-DDOptimizer.cmd','Disable-DDOptimizer.cmd','Collect-DDOptimizer-Logs.cmd','Restore-Previous-Config.cmd','scripts/Common.ps1','scripts/Deployment.ps1','scripts/Dependencies.psd1','scripts/LoaderFiles.json','scripts/Uninstall.ps1','scripts/UserPreset.ps1','scripts/Test-PresetParser.ps1','scripts/Install-UserPreset.ps1','scripts/Restore-UserPreset.ps1','scripts/Collect-Logs.ps1')
    foreach($rel in $files){$dest=Join-Path $user $rel;[void][IO.Directory]::CreateDirectory((Split-Path -Parent $dest));[IO.File]::Copy((Join-Path $repo $rel),$dest,$false)}
    [IO.File]::Copy((Join-Path $repo 'Install-UserPreset-DDOptimizer.cmd'),(Join-Path $user 'Install-DDOptimizer.cmd'),$false)
    [IO.Directory]::CreateDirectory((Join-Path $user 'build'))|Out-Null
    foreach($name in @('DDOptimizer.dll','build.json')){[IO.File]::Copy((Join-Path $buildDir $name),(Join-Path $user ('build/'+$name)),$false)}
    [IO.File]::WriteAllText((Join-Path $user 'scripts/MonitorPackage.psd1'),("@{Schema=1;PluginSHA256='"+$receipt.PluginSHA256+"'}"))
    [IO.File]::Copy((Join-Path $repo 'docs/USER_PRESET_RU.md'),(Join-Path $user 'README.txt'),$false)
    . (Join-Path $user 'scripts/UserPreset.ps1')
    $preset=Convert-DDPresetBytes ([byte[]]@()) $false
    $native=Get-DDPresetNativeBytes $preset $core (Join-Path $installation.Root $script:DDManaged) $false
    $receipt.PresetSHA256=Get-DDPresetHash $preset
    $receipt.NativePresetSHA256=Get-DDPresetHash $native
    [ordered]@{Status='experimental-monitor-candidate';RuntimeSHA256=$receipt.PluginSHA256;MeasuredRuntimeSHA256=$receipt.BaselinePluginSHA256;PresetSHA256=$receipt.PresetSHA256;MonitorEnabled=$true;PeriodSeconds=10;Diagnostics=$false;MaxFPS=0;OverrideVSync=$false;ExternalImport='not-tested';FullAcceptance=$false}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $user 'preset.json') -Encoding UTF8
    $receipt.Stage='user-zip'
    $zip=Join-Path $PackageDirectory 'DDOptimizer-0.2.0-P5.M-user.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($user,$zip)
    $receipt.UserZipSHA256=Get-DDHash $zip;$receipt.UserCandidate='built'
    # Test the actual CMD -> Windows PowerShell -File path with Cyrillic/spaces and unrelated cwd.
    $receipt.Stage='collector-cmd'
    $collectDest=Join-Path $RunDirectory 'collector';[void][IO.Directory]::CreateDirectory($collectDest)
    $before=Get-DDHash $crashFile
    Push-Location $RunDirectory
    try{
        $cmd='""'+(Join-Path $user 'Collect-DDOptimizer-Logs.cmd')+'" -SessionOnly -SessionDirectory "'+$crash+'" -DestinationDirectory "'+$collectDest+'" < nul"'
        $code=Invoke-DDFixtureCmd $cmd $RunDirectory
        if($code -ne 0){throw 'monitor-collector-cmd'}
    }finally{Pop-Location}
    $collected=@(Get-ChildItem -LiteralPath $collectDest -Filter '*.zip')
    if($collected.Count -ne 1 -or (Get-DDHash $crashFile) -cne $before){throw 'monitor-collector-readonly'}
    $col=Join-Path $RunDirectory 'collected';[IO.Compression.ZipFile]::ExtractToDirectory($collected[0].FullName,$col)
    $index=Get-Content -LiteralPath (Join-Path $col 'collection.json') -Raw|ConvertFrom-Json
    if(@($index.Files|Where-Object {$_.PartialTail -eq $true -and $_.Termination -eq 'unknown'}).Count -ne 1 -or (Get-DDHash (Join-Path $col ('sessions/'+$session.Name))) -cne $before){throw 'monitor-collector-tail'}
    $receipt.CollectorCmd='passed'
    $receipt.Stage='installer-fixture'
    # Do not touch the user's existing game installation. Real wrapper calls use
    # a unique fake Steam library and exact original assemblies as local fixtures.
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){
        $receipt.InstallerFixture='blocked-editor-active'
    }else{
        $steam=Join-Path $RunDirectory 'fixture-steam'
        $apps=Join-Path $steam 'steamapps';$game=Join-Path $apps 'common/DDOptimizer Monitor Fixture'
        $managed=Join-Path $game $script:DDManaged;[void][IO.Directory]::CreateDirectory($managed)
        [IO.File]::WriteAllText((Join-Path $apps 'appmanifest_1694430.acf'),('"AppState"'+[Environment]::NewLine+'{'+[Environment]::NewLine+'"appid" "1694430"'+[Environment]::NewLine+'"installdir" "DDOptimizer Monitor Fixture"'+[Environment]::NewLine+'"buildid" "26266074"'+[Environment]::NewLine+'}'))
        [IO.File]::WriteAllText((Join-Path $game "$script:DDEditor.exe"),'Not executable')
        foreach($name in @('Assembly-CSharp.dll','UnityEngine.dll','UnityEngine.CoreModule.dll')){[IO.File]::Copy((Join-Path (Split-Path -Parent $installation.Assembly) $name),(Join-Path $managed $name),$false)}
        $cfg=Get-DDSafePath $game $script:DDPresetRelative
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cfg))
        $old=[Text.UTF8Encoding]::new($false).GetBytes(('[General]','Enabled = false','[SessionMonitor]','Enabled = false','# prior setting')-join [Environment]::NewLine)
        [IO.File]::WriteAllBytes($cfg,$old);$oldHash=Get-DDHash $cfg
        Push-Location $RunDirectory
        try{
            $prefix='""'+(Join-Path $user 'Install-DDOptimizer.cmd')+'" -GameRoot "'+$game+'" -BepInExZip "'+$loaderZip+'" -Choice '
            $code=Invoke-DDFixtureCmd ($prefix+'Cancel < nul"') $RunDirectory
            if($code -ne 0 -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDPlugin))){throw 'monitor-cmd-cancel'}
            # Verify explicit Keep respects an existing opt-out, and a locked cfg
            # causes a failed installation to roll back rather than replacing it.
            $code=Invoke-DDFixtureCmd ($prefix+'Keep < nul"') $RunDirectory
            if($code -ne 0 -or (Get-DDHash $cfg) -cne $oldHash){throw 'monitor-keep-optout'}
            $disable='""'+(Join-Path $user 'Disable-DDOptimizer.cmd')+'" -GameRoot "'+$game+'" < nul"'
            if((Invoke-DDFixtureCmd $disable $RunDirectory) -ne 0){throw 'monitor-keep-disable'}
            $held=[IO.File]::Open($cfg,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
            try{$failedCode=Invoke-DDFixtureCmd ($prefix+'Apply < nul"') $RunDirectory}finally{$held.Dispose()}
            if($failedCode -eq 0 -or (Get-DDHash $cfg) -cne $oldHash -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDPlugin)) -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDJournal))){throw 'monitor-failed-install-rollback'}
            $receipt.FailedInstallRollback='passed';$receipt.OptOutKeep='passed'
            $code=Invoke-DDFixtureCmd ($prefix+'Apply < nul"') $RunDirectory
            if($code -ne 0 -or (Get-DDHash (Get-DDSafePath $game $script:DDPlugin)) -cne $receipt.PluginSHA256){throw 'monitor-cmd-install'}
            $txn=Get-DDPresetRecord $game
            if(-not $txn -or $txn.Record.BeforeHash -cne $oldHash -or -not ([IO.File]::ReadAllText($cfg).Contains('Enabled = true'))){throw 'monitor-preset-backup'}
            # Native BepInEx normalization is the only alternate accepted cfg hash.
            [IO.File]::WriteAllBytes($cfg,$txn.Native.Bytes)
            $code=Invoke-DDFixtureCmd $disable $RunDirectory
            if($code -ne 0 -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDPlugin)) -or (Get-DDHash $cfg) -cne $txn.Record.NativeHash){throw 'monitor-disable'}
            $code=Invoke-DDFixtureCmd ('""'+(Join-Path $user 'Restore-Previous-Config.cmd')+'" -GameRoot "'+$game+'" < nul"') $RunDirectory
            if($code -ne 0 -or (Get-DDHash $cfg) -cne $oldHash){throw 'monitor-restore'}
        }finally{Pop-Location}
        $receipt.InstallerFixture='passed'
    }
    $receipt.Offline=if($receipt.InstallerFixture -eq 'passed'){'passed'}else{'partial'}
    $receipt.Stage='ordinary-preflight'
    # Current user's installed candidate and active session must never be replaced.
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){$receipt.Ordinary='blocked-editor-active';$receipt.Status='offline-candidate';return}
    if((Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDPlugin)) -or (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDJournal))){$receipt.Ordinary='blocked-existing-installation';$receipt.Status='offline-candidate';return}
    foreach($rel in @('scripts/Measure.ps1','scripts/UserPreset.ps1','scripts/Test-PresetParser.ps1','tools/benchmark/MonitorProtocol.ps1')){
        [IO.File]::Copy((Join-Path $repo $rel),(Join-Path $qa $rel),$true)
    }
    [IO.File]::Copy((Join-Path $user 'scripts/MonitorPackage.psd1'),(Join-Path $qa 'scripts/MonitorPackage.psd1'),$false)
    foreach($name in @('DDOptimizer.dll','build.json')){[IO.File]::Copy((Join-Path $buildDir $name),(Join-Path $qa ('build/'+$name)),$true)}
    [IO.File]::Copy($adapter,(Join-Path $qa 'tools/benchmark/DDScenario.dll'),$true)
    $scenario=Get-Content -LiteralPath (Join-Path $qa 'tools/benchmark/scenario.json') -Raw|ConvertFrom-Json
    $scenario.ScenarioSHA256=$receipt.AdapterSHA256
    $scenario|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $qa 'tools/benchmark/scenario.json') -Encoding UTF8
    $receipt.Stage='ordinary'
    $results=Join-Path $RunDirectory 'trial'
    $failed=$false
    try{& (Join-Path $qa 'scripts/Measure.ps1') -ResultsDirectory $results -BepInExZip $loaderZip -MonitorSmoke *> $null}catch{$failed=$true}
    $artifacts=@(Get-ChildItem -LiteralPath $results -File -Filter 'results-*.zip' -ErrorAction SilentlyContinue)
    if($artifacts.Count -ne 1){throw 'monitor-ordinary-evidence-missing'}
    $dest=Join-Path $PackageDirectory 'ordinary-monitor-results.zip'
    [IO.File]::Copy($artifacts[0].FullName,$dest,$false)
    $receipt.OrdinaryZipSHA256=Get-DDHash $dest
    $extract=Join-Path $RunDirectory 'trial-evidence';[IO.Compression.ZipFile]::ExtractToDirectory($dest,$extract)
    $e=Get-Content -LiteralPath (Join-Path $extract 'execution.json') -Raw|ConvertFrom-Json
    $c=Get-Content -LiteralPath (Join-Path $extract 'comparison.json') -Raw|ConvertFrom-Json
    $receipt.Ordinary=$e.Status;$receipt.FailureStage=$e.FailureStage;$receipt.Monitor=$c.Monitor
    $receipt.PresetRollbackVerified=$c.PresetRollbackVerified;$receipt.InstallationRollbackVerified=$c.InstallationRollbackVerified;$receipt.SourceVerified=$c.SourceVerified
    if($failed -or $c.Status -ne 'monitor-passed' -or -not $c.PresetRollbackVerified -or -not $c.InstallationRollbackVerified -or -not $c.SourceVerified){$receipt.Status='offline-candidate';return}
    $receipt.Status='monitor-candidate-verified';$receipt.Stage='complete'
} catch{
    $msg=$_.Exception.Message
    $receipt.Reason=if($msg -cmatch '^[A-Za-z0-9-]{2,150}$'){$msg}else{$_.Exception.GetType().Name}
    Write-Output ('Monitor failure: '+$receipt.Stage+'; '+$receipt.Reason)
    throw 'monitor-validation-failed'
}finally{
    $env:DD_P5_TOKEN=$null
    $receipt|ConvertTo-Json -Depth 9|Set-Content -LiteralPath (Join-Path $PackageDirectory 'monitor-receipt.json') -Encoding UTF8
}
