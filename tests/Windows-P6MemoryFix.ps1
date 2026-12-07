[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/MonitorProtocol.ps1')
$repo=Split-Path -Parent $PSScriptRoot
Assert-DDWindows
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$oldHash='66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3'
$r=[ordered]@{Schema=1;Status='failed';Stage='read-only';OwnerInstallationModified=$false;EditorLaunched=$false;OldSHA256=$oldHash}
$fixture=$null
function Read-OSMemory([int]$ProcessId){
    $p=@(Get-CimInstance -ClassName Win32_PerfRawData_PerfProc_Process -Filter ('IDProcess='+$ProcessId) -ErrorAction Stop)
    if($p.Count -ne 1 -or $p[0].PrivateBytes -le 0 -or $p[0].WorkingSet -le 0){throw 'memory-os-unavailable'}
    [ordered]@{PrivateMiB=$p[0].PrivateBytes/1048576.0;WorkingSetMiB=$p[0].WorkingSet/1048576.0;Utc=[datetime]::UtcNow.ToString('O')}
}
try {
    $installation=Find-DDInstallation
    $r.GameSHA256=$installation.GameHash
    $r.InstalledSHA256=Get-DDHash (Get-DDSafePath $installation.Root $script:DDPlugin)
    $knownStart=[datetime]::Parse('2026-12-07T20:29:15.9867050Z').ToUniversalTime()
    $knownEnd=[datetime]::Parse('2026-12-07T20:29:19.6878236Z').ToUniversalTime()
    $prior=Get-Process -Id 20396 -ErrorAction SilentlyContinue
    $r.PriorIdentity='absent'
    if($prior){try{
        $t=$prior.StartTime.ToUniversalTime()
        $r.PriorIdentity=if($prior.Path -eq $installation.Exe -and $t -ge $knownStart -and $t -le $knownEnd){'same-process-live'}else{'different-process'}
    }catch{$r.PriorIdentity='unverified'}finally{$prior.Dispose()}}
    $editors=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    $r.EditorCount=$editors.Count
    try{
        if($editors.Count -eq 1 -and $r.InstalledSHA256 -ceq $oldHash -and $editors[0].Path -eq $installation.Exe){
            $p=$editors[0];$ev=Get-DDOwnedMonitor $p.Id $p.StartTime.ToUniversalTime() $oldHash
            if($ev -and $ev.Log.Samples.Count -gt 0){
                $last=$ev.Log.Samples[-1]
                $os=Read-OSMemory $p.Id
                if([math]::Abs(([datetime]::UtcNow-([datetime]$last.utc).ToUniversalTime()).TotalSeconds) -le 15){
                    $r.LiveOldComparison=@{SamePID=$true;PrivateMiB=$last.privateMiB;WorkingSetMiB=$last.workingSetMiB;OS=$os;SampleUtc=$last.utc}
                }
            }
        }
    }catch{$r.LiveOldComparison='unavailable'}finally{foreach($p in $editors){$p.Dispose()}}
    $r.Stage='targeted-native-test'
    Add-Type -Path @((Join-Path $repo 'src/SessionMonitor.cs'),(Join-Path $PSScriptRoot 'SessionMonitorTests.cs')) -ErrorAction Stop
    $memDir=Join-Path $RunDirectory 'memory-fixture'
    $a=Read-OSMemory $PID
    [SessionMonitorTests]::RunMemory($memDir)
    $b=Read-OSMemory $PID
    $file=@(Get-ChildItem -LiteralPath $memDir -File -Filter 'session-*.jsonl')[0]
    $log=Read-DDSession $file.FullName
    $r.Memory=@{ABI='x64-80';FailurePath='passed';Process='live-Windows-PowerShell';OSSource='Win32_PerfRawData_PerfProc_Process';Before=$a;After=$b;Samples=@();Footer=$log.Footer.termination}
    foreach($row in $log.Samples){
        if($row.pid -ne $PID -or $row.memoryReason -cne 'ok' -or $row.memorySource -cne 'PSAPI' -or $row.privateMiB -le 0 -or $row.workingSetMiB -le 0){throw 'memory-sample-invalid'}
        foreach($key in @('PrivateMiB','WorkingSetMiB')){
            $lo=[math]::Min($a[$key],$b[$key]);$hi=[math]::Max($a[$key],$b[$key]);$tol=[math]::Max(32,$hi*.10)
            if($row.$key -lt ($lo-$tol) -or $row.$key -gt ($hi+$tol)){throw 'memory-os-mismatch'}
        }
        $r.Memory.Samples+=@(@{PrivateMiB=$row.privateMiB;WorkingSetMiB=$row.workingSetMiB;Utc=$row.utc})
    }
    if($r.Memory.Samples.Count -lt 3 -or $log.PartialTail -or $log.Footer.termination -cne 'quit-notified'){throw 'memory-fixture-incomplete'}
    $r.Memory.Status='passed'
    $r.Stage='accepted-package'
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or -not $env:DD_P5_TOKEN){throw 'memory-artifact-auth'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $headers=@{Authorization='Bearer '+$env:DD_P5_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $outer=Join-Path $RunDirectory 'accepted.zip'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/16089851836/zip' -Headers $headers -OutFile $outer -TimeoutSec 60
    $env:DD_P5_TOKEN=$null;$headers=$null
    if((Get-DDHash $outer) -cne '3CD1F1A164262D54B74CA9979C555FD584BF3200CAFCBA6A83E81CEC696F75F4'){throw 'memory-accepted-artifact-hash'}
    $priorDir=Join-Path $RunDirectory 'accepted'
    [IO.Compression.ZipFile]::ExtractToDirectory($outer,$priorDir)
    $oldZip=Join-Path $priorDir 'DDOptimizer-0.2.0-P5.M-upgrade.zip'
    if((Get-DDHash $oldZip) -cne '0646F42BE5A8AC335EDBDDD8C7EB1B08B93F6A34D5D106308D7F98DA6FEAF433'){throw 'memory-accepted-package-hash'}
    $user=Join-Path $RunDirectory 'candidate'
    $oldUser=Join-Path $RunDirectory 'old-user'
    [IO.Compression.ZipFile]::ExtractToDirectory($oldZip,$oldUser)
    [IO.Compression.ZipFile]::ExtractToDirectory($oldZip,$user)
    $oldPlugin=Join-Path $oldUser 'build/DDOptimizer.dll'
    if((Get-DDHash $oldPlugin) -cne $oldHash){throw 'memory-accepted-runtime-hash'}
    $oldBuild=Get-Content -LiteralPath (Join-Path $oldUser 'build/build.json') -Raw|ConvertFrom-Json
    $r.Stage='compile'
    $loaderArea=Join-Path $RunDirectory 'loader-area';[void][IO.Directory]::CreateDirectory($loaderArea)
    $loader=Expand-DDLoader $loaderArea
    $loaderZip=Join-Path $loaderArea $script:DDDependencies.BepInExName
    $buildDir=Join-Path $RunDirectory 'build'
    & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $installation.Root -BepInExZip $loaderZip -OutputDirectory $buildDir
    $build=Get-Content -LiteralPath (Join-Path $buildDir 'build.json') -Raw|ConvertFrom-Json
    $r.NewSHA256=$build.PluginSHA256
    if($r.NewSHA256 -ceq $oldHash){throw 'memory-build-unchanged'}
    foreach($name in @('DDOptimizer.cs','ThumbnailPatch.cs','CatalogTexturePatch.cs','CatalogLayoutPatch.cs')){
        if($build.Sources.$name -cne $oldBuild.Sources.$name){throw 'memory-unrelated-source-changed'}
    }
    $r.OptimizationSourcesUnchanged=$true
    $r.Stage='native-close-analysis'
    # Bounded read-only inspection of native quit hooks, no game code execution.
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $loader 'BepInEx/core/Mono.Cecil.dll')))
    $assembly=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($installation.Assembly)
    try{
        $quit=@(foreach($type in $assembly.MainModule.GetTypes()){
            foreach($m in $type.Methods){
                if(-not $m.HasBody){continue}
                $calls=@($m.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MethodReference]}|ForEach-Object {$_.Operand.FullName})
                if(@($calls|Where-Object {$_ -match 'UnityEngine.Application::(?:Quit|add_wantsToQuit|remove_wantsToQuit)'}).Count -or $m.Name -match '^(?:OnApplicationQuit|WantsToQuit|QuitApplication|QuitGame|OnQuit|OnQuitButton|ExitApplication)$'){
                    @{Method=$m.FullName;Calls=@($calls|Where-Object {$_ -match 'Quit|Exit|Popup|Confirm|Save|Close|UnityAction'}|Select-Object -Unique -First 30)}
                }
            }
        })
        $r.NativeClose=@($quit|Select-Object -First 40)
    }finally{$assembly.Dispose()}
    $r.Stage='package'
    foreach($name in @('DDOptimizer.dll','build.json')){[IO.File]::Copy((Join-Path $buildDir $name),(Join-Path $user ('build/'+$name)),$true)}
    foreach($name in @('UserPreset.ps1','Update-UserPreset.ps1')){[IO.File]::Copy((Join-Path $repo ('scripts/'+$name)),(Join-Path $user ('scripts/'+$name)),$true)}
    [IO.File]::WriteAllText((Join-Path $user 'scripts/MonitorPackage.psd1'),("@{Schema=1;PluginSHA256='"+$r.NewSHA256+"';PreviousPluginSHA256='"+$oldHash+"'}"))
    $preset=Get-Content -LiteralPath (Join-Path $user 'preset.json') -Raw|ConvertFrom-Json
    $preset.RuntimeSHA256=$r.NewSHA256;$preset.Status='experimental-monitor-memory-fix'
    $preset|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $user 'preset.json') -Encoding UTF8
    $zip=Join-Path $PackageDirectory 'DDOptimizer-0.2.0-P6-memory-candidate.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($user,$zip)
    $r.PackageSHA256=Get-DDHash $zip
    $r.Stage='upgrade-fixture'
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){$r.Status='candidate-fixture-blocked-editor-active';return}
    $fixture=New-DDWorkDirectory
    $apps=Join-Path $fixture 'steamapps';$game=Join-Path $apps 'common/DDOptimizer Fixture'
    $managed=Join-Path $game $script:DDManaged;[void][IO.Directory]::CreateDirectory($managed)
    [IO.File]::WriteAllLines((Join-Path $apps 'appmanifest_1694430.acf'),@('"AppState"','{','"appid" "1694430"','"installdir" "DDOptimizer Fixture"','"buildid" "26266074"','}'))
    [IO.File]::WriteAllText((Join-Path $game "$script:DDEditor.exe"),'Not executable')
    $dlls=@(Get-ChildItem -LiteralPath (Split-Path -Parent $installation.Assembly) -File -Filter '*.dll')
    if(-not $dlls.Count -or $dlls.Count -gt 1000){throw 'memory-fixture-managed-count'}
    foreach($dll in $dlls){if($dll.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'memory-fixture-link'};[IO.File]::Copy($dll.FullName,(Join-Path $managed $dll.Name),$false)}
    . (Join-Path $oldUser 'scripts/UserPreset.ps1')
    $cfg=Get-DDSafePath $game $script:DDPresetRelative
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cfg))
    [IO.File]::WriteAllText($cfg,"[Custom]"+[Environment]::NewLine+"FixtureValue = kept"+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))
    $originalConfig=Get-DDHash $cfg
    Invoke-DDInstall $game $oldPlugin $loader $oldHash
    $txn=Invoke-DDPresetApply $game (Join-Path $loader 'BepInEx/core') $managed $false
    [IO.File]::WriteAllBytes($cfg,$txn.Native.Bytes)
    $cfgHash=Get-DDHash $cfg;$txnHash=Get-DDHash (Join-Path $txn.Dir 'transaction.json')
    $installed=Get-DDSafePath $game $script:DDPlugin
    $logPath=Get-DDSafePath $game 'BepInEx/LogOutput.log'
    [IO.File]::WriteAllText($logPath,'fixture-log-preserve');$logHash=Get-DDHash $logPath
    $update=Join-Path $user 'scripts/Update-UserPreset.ps1'
    & $update -GameRoot $game -BepInExZip $loaderZip -Choice Cancel
    if((Get-DDHash $installed) -cne $oldHash -or (Get-DDHash $cfg) -cne $cfgHash){throw 'memory-fixture-cancel'}
    $r.Cancel='passed'
    & $update -GameRoot $game -BepInExZip $loaderZip -Choice Apply
    if((Get-DDHash $installed) -cne $r.NewSHA256 -or (Read-DDJournal $game).PluginSHA256 -cne $r.NewSHA256 -or (Get-DDLoaderState $game) -ne 'Pinned' -or (Get-DDHash $cfg) -cne $cfgHash -or (Get-DDHash $logPath) -cne $logHash -or (Get-DDHash (Join-Path $txn.Dir 'transaction.json')) -cne $txnHash){throw 'memory-fixture-upgrade'}
    . (Join-Path $user 'scripts/UserPreset.ps1')
    $newTxn=Get-DDPresetRecord $game
    if(-not $newTxn -or $newTxn.Before.Hash -cne $originalConfig){throw 'memory-fixture-preset-continuity'}
    $backups=@(Get-ChildItem -LiteralPath $game -Directory -Filter 'DDOptimizer-0.2-upgrade-recovery-*')
    if($backups.Count -ne 1 -or (Get-DDHash (Join-Path $backups[0].FullName 'DDOptimizer-P5.M.dll')) -cne $oldHash){throw 'memory-fixture-backup'}
    $r.UpgradeFixture='passed'
    & (Join-Path $user 'scripts/Uninstall.ps1') -GameRoot $game
    & (Join-Path $user 'scripts/Restore-UserPreset.ps1') -GameRoot $game
    if((Test-Path -LiteralPath $installed) -or (Get-DDHash $cfg) -cne $originalConfig -or (Get-DDHash $logPath) -cne $logHash){throw 'memory-fixture-restore'}
    $r.ChangedPackageRestore='passed'
    $r.Status='candidate-verified-fixture';$r.Stage='complete'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^memory-[a-z-]+$'){$msg}elseif($msg -match '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name}
    throw 'memory-fix-validation-failed'
}finally{
    $env:DD_P5_TOKEN=$null
    if($fixture){Assert-DDDirectoryTree $fixture;Remove-Item -LiteralPath $fixture -Recurse -Force}
    $r|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $PackageDirectory 'memory-fix-receipt.json') -Encoding UTF8
    # Existing sanitized collector; never copy raw logs.
    & (Join-Path $PSScriptRoot 'Windows-MonitorObserve.ps1') -RunDirectory $RunDirectory -PackageDirectory $PackageDirectory
}
