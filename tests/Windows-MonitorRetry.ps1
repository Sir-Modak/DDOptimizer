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
# Reuse passed binary and exact prior receipt; only failing install sequence.
$receipt.PriorArtifact=16084364412
$receipt.RuntimeRebuilt=$false
$receipt.AdapterRebuilt=$false
$receipt.Offline='monitor-core-passed-reused'
$receipt.CollectorCmd='passed-reused'
$receipt.OptOutKeep='passed-reused'
$receipt.FailedInstallRollback='passed-reused'
$observations=[Collections.Generic.List[object]]::new()
$fixtureRoot=$null
function Get-DDCleanOutput([string]$Raw) {
    # Never export arbitrary output. Exact bounded whitelist of our codes,
    # PowerShell error identifiers, exception type and fixture-specific status.
    $codes=[Collections.Generic.List[string]]::new()
    foreach($line in ($Raw -split '\r?\n')){
        if($codes.Count -ge 30){break}
        if($line -cmatch '^\s*(?:\+\s*)?(preset-[a-zA-Z0-9_.-]{2,300}|monitor-[a-zA-Z0-9-]{2,130})\s*$'){$codes.Add($Matches[1]);continue}
        if($line -match '^\s*\+\s*FullyQualifiedErrorId\s*:\s*([A-Za-z0-9_.-]{1,320})(?:,|$)'){$codes.Add('ErrorId='+$Matches[1]);continue}
        if($line -match '^\s*\+\s*CategoryInfo\s*:.*\[([A-Za-z0-9_.-]{1,80})\]\s*,\s*([A-Za-z0-9_.-]{1,80})\s*$'){$codes.Add('Category='+$Matches[1]+';'+$Matches[2]);continue}
        if($line -match '^\s*(?:At|at)\s+.*[\\/](Install-UserPreset|UserPreset|Deployment|Common|Test-PresetParser|Restore-UserPreset|Uninstall)\.ps1:(\d{1,5})\s+char:\d+'){$codes.Add('Source='+$Matches[1]+':'+$Matches[2]);continue}
        if($line -match '^\s*Exception calling "([A-Za-z0-9_]{1,80})" with "\d+" argument\(s\):'){$codes.Add('ExceptionCalling='+$Matches[1]);continue}
        if($line -match 'being used by another process|sharing violation'){$codes.Add('sharing-violation');continue}
        if($line -match 'already exists'){$codes.Add('already-exists');continue}
        if($line -match 'Access to the path .* is denied|Access is denied'){$codes.Add('access-denied');continue}
        if($line -match 'Cannot find path|Could not find a part of the path|Could not find file'){$codes.Add('path-not-found');continue}
        if($line -match 'User preset applied\.'){$codes.Add('preset-applied');continue}
        if($line -match 'Operation failed\. Existing backup was preserved'){$codes.Add('wrapper-failed');continue}
        if($line -match 'Cannot bind argument|Cannot convert|not recognized|Cannot index|does not contain a method'){$codes.Add('powershell-binding-or-method-error');continue}
    }
    [pscustomobject]@{Codes=$codes.ToArray();Chars=[Math]::Min($Raw.Length,2147483647)}
}
function Invoke-DDFixtureCmd([string]$Command,[string]$Cwd,[string]$Label) {
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$env:ComSpec;$psi.Arguments='/d /s /c '+$Command;$psi.WorkingDirectory=$Cwd
    $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
    $proc=[Diagnostics.Process]::Start($psi)
    try{
        $stdout=$proc.StandardOutput.ReadToEndAsync();$stderr=$proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $observation=[ordered]@{Label=$Label;ExitCode=$proc.ExitCode;Stdout=Get-DDCleanOutput ($stdout.GetAwaiter().GetResult());Stderr=Get-DDCleanOutput ($stderr.GetAwaiter().GetResult())}
        $observations.Add([pscustomobject]$observation)
        return $proc.ExitCode
    }finally{$proc.Dispose()}
}
function Observe-DDInstall([string]$Root,[string]$Label) {
    $state=[ordered]@{Label=$Label;Loader=Get-DDLoaderState $Root;InstallJournal=(Test-Path -LiteralPath (Get-DDSafePath $Root $script:DDJournal));PresetJournal=(Test-Path -LiteralPath (Get-DDSafePath $Root $script:DDPresetJournal));PluginHash='absent';ConfigHash='absent';PresetEntries=@();ArchivedPresets=0}
    $plugin=Get-DDSafePath $Root $script:DDPlugin
    if(Test-Path -LiteralPath $plugin -PathType Leaf){$state.PluginHash=Get-DDHash $plugin}
    $cfg=Get-DDSafePath $Root $script:DDPresetRelative
    if(Test-Path -LiteralPath $cfg -PathType Leaf){$state.ConfigHash=Get-DDHash $cfg}
    $dir=Get-DDSafePath $Root $script:DDPresetJournal
    if($state.PresetJournal){$state.PresetEntries=@(Get-ChildItem -LiteralPath $dir -File | Where-Object Name -cin @('transaction.json','before.cfg','after.cfg','native.cfg','pending.cfg','displaced.cfg')|ForEach-Object{[ordered]@{Name=$_.Name;SHA256=Get-DDHash $_.FullName;Bytes=$_.Length}})}
    $state.ArchivedPresets=@(Get-ChildItem -LiteralPath $Root -Directory -Filter 'DDOptimizer-0.2-preset-restored-*').Count
    $observations.Add([pscustomobject]$state)
}
try{
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or -not $env:DD_P5_TOKEN){throw 'monitor-authorization'}
    $headers=@{Authorization='Bearer '+$env:DD_P5_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $api='https://api.github.com/repos/Sir-Modak/DDOptimizer'
    $priorZip=Join-Path $RunDirectory 'prior.zip'
    Invoke-WebRequest -UseBasicParsing -Uri ($api+'/actions/artifacts/16084364412/zip') -Headers $headers -OutFile $priorZip -TimeoutSec 60
    if((Get-DDHash $priorZip) -cne '2995971511DC3F31B04E3AB14C6D72A0066911BA799E267FE4A3216F0EDA667B'){throw 'monitor-prior-artifact-hash'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $prior=Join-Path $RunDirectory 'prior';[IO.Compression.ZipFile]::ExtractToDirectory($priorZip,$prior)
    $oldReceipt=Get-Content -LiteralPath (Join-Path $prior 'monitor-receipt.json') -Raw|ConvertFrom-Json
    $receipt.PluginSHA256='66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3'
    $receipt.AdapterSHA256=$oldReceipt.AdapterSHA256
    $receipt.PresetSHA256=$oldReceipt.PresetSHA256;$receipt.NativePresetSHA256=$oldReceipt.NativePresetSHA256
    $priorUser=Join-Path $prior 'DDOptimizer-0.2.0-P5.M-user.zip'
    if($oldReceipt.Reason -cne 'monitor-cmd-install' -or $oldReceipt.Offline -cne 'monitor-core-passed' -or $oldReceipt.CollectorCmd -cne 'passed' -or $oldReceipt.FailedInstallRollback -cne 'passed' -or $oldReceipt.OptOutKeep -cne 'passed' -or $oldReceipt.PluginSHA256 -cne $receipt.PluginSHA256 -or $oldReceipt.PatchSourcesUnchanged -ne $true -or (Get-DDHash $priorUser) -cne 'E993DDC688FCA352721CCE92F84B2F3A48407C82C09CC7ADEF523DE4993217B4'){throw 'monitor-prior-receipt'}
    $receipt.PatchSourcesUnchanged=$true
    $user=Join-Path $RunDirectory ('candidate '+(-join [char[]]@(1058,1077,1089,1090)))
    [IO.Compression.ZipFile]::ExtractToDirectory($priorUser,$user)
    $buildDir=Join-Path $user 'build'
    if((Get-DDHash (Join-Path $buildDir 'DDOptimizer.dll')) -cne $receipt.PluginSHA256){throw 'monitor-prior-runtime-hash'}
    # Overlay only installer changes after diagnosis, not previously tested files.
    foreach($rel in @('scripts/Install-UserPreset.ps1','scripts/UserPreset.ps1','scripts/Test-PresetParser.ps1')){
        [IO.File]::Copy((Join-Path $repo $rel),(Join-Path $user $rel),$true)
    }
    . (Join-Path $user 'scripts/UserPreset.ps1')
    $installation=Find-DDInstallation
    $loaderArea=Join-Path $RunDirectory 'loader-area';[void][IO.Directory]::CreateDirectory($loaderArea)
    $loader=Expand-DDLoader $loaderArea
    $loaderZip=Join-Path $loaderArea $script:DDDependencies.BepInExName
    $env:DD_P5_TOKEN=$null
    $receipt.Stage='installer-fixture'
    # Do not touch the user's existing game installation. Real wrapper calls use
    # a unique fake Steam library and exact original assemblies as local fixtures.
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){
        $receipt.InstallerFixture='blocked-editor-active'
    }else{
        # CLR LoadFrom returned FileNotFound after successful Get-FileHash of
        # the same DLL in the long runner fixture, even with 197 dependencies.
        # Keep the actual CMD package path unchanged; shorten only fixture root.
        $fixtureRoot=New-DDWorkDirectory
        $steam=Join-Path $fixtureRoot 'fixture-steam'
        $apps=Join-Path $steam 'steamapps';$game=Join-Path $apps 'common/DDOptimizer Monitor Fixture'
        $managed=Join-Path $game $script:DDManaged;[void][IO.Directory]::CreateDirectory($managed)
        [IO.File]::WriteAllText((Join-Path $apps 'appmanifest_1694430.acf'),('"AppState"'+[Environment]::NewLine+'{'+[Environment]::NewLine+'"appid" "1694430"'+[Environment]::NewLine+'"installdir" "DDOptimizer Monitor Fixture"'+[Environment]::NewLine+'"buildid" "26266074"'+[Environment]::NewLine+'}'))
        [IO.File]::WriteAllText((Join-Path $game "$script:DDEditor.exe"),'Not executable')
        # The real-managed parser passed the exact same config while the
        # three-DLL fixture failed before installation. Preserve the actual
        # managed dependency environment, only DLLs, only in disposable scratch.
        # Nothing from this directory is included in user ZIP or evidence.
        $originalManaged=Split-Path -Parent $installation.Assembly
        $managedDlls=@(Get-ChildItem -LiteralPath $originalManaged -File -Filter '*.dll')
        if(-not $managedDlls.Count -or $managedDlls.Count -gt 1000){throw 'monitor-fixture-managed-count'}
        foreach($dll in $managedDlls){
            if($dll.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'monitor-fixture-managed-link'}
            [IO.File]::Copy($dll.FullName,(Join-Path $managed $dll.Name),$false)
        }
        $receipt.ManagedFixtureDllCount=$managedDlls.Count
        $receipt.FixtureAssemblyPathLength=(Join-Path $managed 'UnityEngine.CoreModule.dll').Length
        $receipt.PreviousFixtureAssemblyPathLength=(Join-Path $RunDirectory 'fixture-steam/steamapps/common/DDOptimizer Monitor Fixture/Dynamic Dungeons Editor_Data/Managed/UnityEngine.CoreModule.dll').Length
        $cfg=Get-DDSafePath $game $script:DDPresetRelative
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cfg))
        $old=[Text.UTF8Encoding]::new($false).GetBytes(('[General]','Enabled = false','[SessionMonitor]','Enabled = false','# prior setting')-join [Environment]::NewLine)
        [IO.File]::WriteAllBytes($cfg,$old);$oldHash=Get-DDHash $cfg
        $probe=[ordered]@{Label='fixture-managed-parser-probe';Status='unknown'}
        try{[void](Get-DDPresetNativeBytes (Convert-DDPresetBytes $old $false) (Join-Path $loader 'BepInEx/core') $managed $false);$probe.Status='passed'}catch{$probe.Status='failed';$probe.Error=Get-DDCleanOutput $_.Exception.Message}
        $observations.Add([pscustomobject]$probe)
        if($probe.Status -ne 'passed'){throw 'monitor-short-fixture-parser-failed'}
        Push-Location $RunDirectory
        try{
            $prefix='""'+(Join-Path $user 'Install-DDOptimizer.cmd')+'" -GameRoot "'+$game+'" -BepInExZip "'+$loaderZip+'" -Choice '
            $disable='""'+(Join-Path $user 'Disable-DDOptimizer.cmd')+'" -GameRoot "'+$game+'" < nul"'
            Observe-DDInstall $game 'before-locked-apply'
            $held=[IO.File]::Open($cfg,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
            try{$failedCode=Invoke-DDFixtureCmd ($prefix+'Apply < nul"') $RunDirectory 'locked-apply'}finally{$held.Dispose()}
            if($failedCode -eq 0 -or (Get-DDHash $cfg) -cne $oldHash -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDPlugin)) -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDJournal))){throw 'monitor-failed-install-rollback'}
            Observe-DDInstall $game 'after-locked-apply'
            $lockedResult=@($observations|Where-Object Label -eq 'locked-apply')[0]
            $lockedState=@($observations|Where-Object Label -eq 'after-locked-apply')[0]
            if($lockedState.ArchivedPresets -ne 1 -or $lockedState.PresetJournal -or $lockedState.Loader -ne 'Absent' -or 'ExceptionCalling=Replace' -notin @($lockedResult.Stderr.Codes)){throw 'monitor-locked-replace-not-observed'}
            $receipt.FailedInstallRollback='passed-reproduced'
            $code=Invoke-DDFixtureCmd ($prefix+'Apply < nul"') $RunDirectory 'retry-apply'
            Observe-DDInstall $game 'after-retry-apply'
            if($code -ne 0){throw 'monitor-cmd-install-exit'}
            $installed=Get-DDSafePath $game $script:DDPlugin
            if(-not (Test-Path -LiteralPath $installed -PathType Leaf) -or (Get-DDHash $installed) -cne $receipt.PluginSHA256){throw 'monitor-cmd-install-hash'}
            $txn=Get-DDPresetRecord $game
            if(-not $txn -or $txn.Record.BeforeHash -cne $oldHash -or -not ([IO.File]::ReadAllText($cfg).Contains('Enabled = true'))){throw 'monitor-preset-backup'}
            # Native BepInEx normalization is the only alternate accepted cfg hash.
            [IO.File]::WriteAllBytes($cfg,$txn.Native.Bytes)
            $code=Invoke-DDFixtureCmd $disable $RunDirectory 'disable'
            if($code -ne 0 -or (Test-Path -LiteralPath (Get-DDSafePath $game $script:DDPlugin)) -or (Get-DDHash $cfg) -cne $txn.Record.NativeHash){throw 'monitor-disable'}
            $code=Invoke-DDFixtureCmd ('""'+(Join-Path $user 'Restore-Previous-Config.cmd')+'" -GameRoot "'+$game+'" < nul"') $RunDirectory 'restore'
            if($code -ne 0 -or (Get-DDHash $cfg) -cne $oldHash){throw 'monitor-restore'}
        }finally{Pop-Location}
        Observe-DDInstall $game 'after-restore'
        $receipt.InstallerFixture='passed'
    }
    if($receipt.InstallerFixture -ne 'passed'){$receipt.Status='blocked';return}
    $receipt.Offline='passed'
    $receipt.Stage='user-zip'
    $zip=Join-Path $PackageDirectory 'DDOptimizer-0.2.0-P5.M-user.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($user,$zip)
    $receipt.UserZipSHA256=Get-DDHash $zip;$receipt.UserCandidate='built'
    $receipt.Stage='ordinary-preflight'
    # Current user's installed candidate and active session must never be replaced.
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){$receipt.Ordinary='blocked-editor-active';$receipt.Status='offline-candidate';return}
    if((Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDPlugin)) -or (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDJournal))){$receipt.Ordinary='blocked-existing-installation';$receipt.Status='offline-candidate';return}
    $receipt.Stage='qa-adapter'
    $stored=Invoke-RestMethod -Uri ($api+'/contents/baseline/P4-measured.zip?ref=757c3dd2d3348d3df8f29401c7bca66258a4c835') -Headers $headers -TimeoutSec 30
    $archive=Join-Path $RunDirectory 'baseline.zip'
    [IO.File]::WriteAllBytes($archive,[Convert]::FromBase64String($stored.content))
    $env:DD_P5_TOKEN=$null;$headers=$null
    if((Get-DDHash $archive) -cne '2AE31C5AFB1BFE6E4BE36B9C984B61B4A0FDE98109B347688C742AF2A9C3BAE1'){throw 'monitor-baseline-hash'}
    $qa=Join-Path $RunDirectory 'qa';[IO.Compression.ZipFile]::ExtractToDirectory($archive,$qa)
    $adapter=Join-Path $RunDirectory 'DDScenario.dll'
    # Prior artifact did not contain the QA adapter. Compile that only.
    & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $installation.Root -BepInExZip $loaderZip -ScenarioOutput $adapter -ScenarioOnly
    $receipt.AdapterRebuilt=$true
    $receipt.PriorAdapterSHA256=$receipt.AdapterSHA256
    $receipt.AdapterSHA256=Get-DDHash $adapter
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
    if($fixtureRoot){Assert-DDDirectoryTree $fixtureRoot;Remove-Item -LiteralPath $fixtureRoot -Recurse -Force}
    ConvertTo-Json -InputObject $observations.ToArray() -Depth 8|Set-Content -LiteralPath (Join-Path $PackageDirectory 'installer-observations.json') -Encoding UTF8
    $receipt|ConvertTo-Json -Depth 9|Set-Content -LiteralPath (Join-Path $PackageDirectory 'monitor-receipt.json') -Encoding UTF8
}
