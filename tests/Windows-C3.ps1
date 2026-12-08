[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$repo=Split-Path -Parent $PSScriptRoot
$r=[ordered]@{Schema=1;Status='failed';Revision=$env:GITHUB_SHA;Stage='identity';EditorLaunched=$false;InstallationModified=$false;RuntimeRebuilt='new-candidate-only';Fixture=@();BaselineRuntimeSHA256='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'}
try{
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0'){throw 'c3-scope'}
    $i=Find-DDInstallation
    $installed=Get-DDSafePath $i.Root $script:DDPlugin
    $journal=Get-DDSafePath $i.Root $script:DDJournal
    $cfg=Get-DDSafePath $i.Root 'BepInEx/config/org.ddoptimizer.core.cfg'
    if((Get-DDHash $installed) -cne $r.BaselineRuntimeSHA256 -or (Read-DDJournal $i.Root).PluginSHA256 -cne $r.BaselineRuntimeSHA256 -or (Get-DDLoaderState $i.Root) -ne 'Pinned'){throw 'c3-baseline-identity'}
    $before=@{Runtime=Get-DDHash $installed;Journal=Get-DDHash $journal;Config=Get-DDHash $cfg;Game=Get-DDHash $i.Assembly}
    $r.BaselineBefore=$before
    $r.Stage='compile'
    $build=Join-Path $RunDirectory 'build'
    $sdk=Join-Path $RunDirectory 'sdk'
    $adapter=Join-Path $RunDirectory 'DDScenario.dll'
    & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $i.Root -C3Candidate -VerifyReproducible -ExtractSdkTo $sdk -OutputDirectory $build -ScenarioOutput $adapter
    $manifest=Get-Content -LiteralPath (Join-Path $build 'build.json') -Raw|ConvertFrom-Json
    $candidate=Join-Path $build 'DDOptimizer.dll'
    if($manifest.MatchingBuilds -ne 2 -or $manifest.PluginSHA256 -cne (Get-DDHash $candidate) -or $manifest.PluginSHA256 -ceq $r.BaselineRuntimeSHA256){throw 'c3-candidate-identity'}
    $r.CandidateSHA256=$manifest.PluginSHA256;$r.AdapterSHA256=Get-DDHash $adapter
    $r.NativePins=$manifest.AVProStandardLatency
    $r.Stage='fixture'
    $managed=Split-Path -Parent $i.Assembly
    $core=Get-DDSafePath $i.Root 'BepInEx/core'
    $native=Join-Path (Split-Path -Parent $managed) $manifest.AVProStandardLatency.NativeRelativePath
    $refPacks=@(Get-ChildItem -LiteralPath (Join-Path $sdk 'packs/Microsoft.NETCore.App.Ref') -Directory|Where-Object Name -like '8.0.*')
    if($refPacks.Count -ne 1){throw 'c3-sdk-reference-pack'}
    $refs=@(Get-ChildItem -LiteralPath (Join-Path $refPacks[0].FullName 'ref/net8.0') -File -Filter '*.dll'|Sort-Object Name|ForEach-Object {'/reference:'+$_.FullName})
    foreach($n in @('0Harmony.dll','Mono.Cecil.dll')){$refs+=@('/reference:'+(Join-Path $core $n))}
    $exe=Join-Path $RunDirectory 'C3Fixture.dll'
    $dotnet=Join-Path $sdk 'dotnet.exe'
    $compiler=Join-Path $sdk ('sdk/'+$script:DDDependencies.SdkVersion+'/Roslyn/bincore/csc.dll')
    $options=@('/nologo','/noconfig','/nostdlib+','/target:exe','/platform:anycpu','/langversion:latest','/optimize+','/deterministic+')
    $diagnostics=@(& $dotnet $compiler @options @refs "/out:$exe" (Join-Path $PSScriptRoot 'C3Fixture.cs') 2>&1)
    if($LASTEXITCODE -ne 0){
        $r.CompilerCodes=@([regex]::Matches(($diagnostics -join " "),'CS\d{4}')|ForEach-Object Value|Select-Object -Unique)
        throw 'c3-fixture-compile'
    }
    [IO.File]::WriteAllText((Join-Path $RunDirectory 'C3Fixture.runtimeconfig.json'),'{"runtimeOptions":{"tfm":"net8.0","framework":{"name":"Microsoft.NETCore.App","version":"8.0.0"}}}')
    # Dependencies are copied only into owned scratch, never the artifact.
    foreach($dll in Get-ChildItem -LiteralPath $core -File -Filter '*.dll'){[IO.File]::Copy($dll.FullName,(Join-Path $RunDirectory $dll.Name),$false)}
    $result=@(& $dotnet $exe $i.Assembly (Join-Path $managed 'AVProVideo.Runtime.dll') $candidate $core $native 2>&1)
    $code=$LASTEXITCODE
    $r.Fixture=@($result|ForEach-Object {[string]$_}|Where-Object {$_ -cmatch '^(PASS|FAIL) [A-Za-z0-9 -]{1,160}$'})
    $r.FixtureExitCode=$code
    if($code -ne 0 -or $r.Fixture -cnotcontains 'PASS targeted-fixture-complete'){throw 'c3-fixture-failed'}
    $r.Stage='config-fixture'
    # Actual BepInEx config parsing in a fresh owned scratch process, no user
    # config copy or mutation. All previous keys remain untouched by the build.
    & (Join-Path $PSScriptRoot 'Test-C3Config.ps1') -Core $core -Managed $managed -Scratch (Join-Path $RunDirectory 'config-fixture')
    $r.ConfigFixture='passed-default-off-explicit-on-off'
    $r.Stage='verify-unchanged'
    $after=@{Runtime=Get-DDHash $installed;Journal=Get-DDHash $journal;Config=Get-DDHash $cfg;Game=Get-DDHash $i.Assembly}
    $r.BaselineAfter=$after
    if(@($before.Keys|Where-Object {$before[$_] -cne $after[$_]}).Count -or (Get-DDHash $native) -cne $r.NativePins.NativeSHA256 -or (Get-DDHash (Join-Path $managed 'AVProVideo.Runtime.dll')) -cne $r.NativePins.AVProSHA256){throw 'c3-baseline-changed'}
    $r.Stage='artifact'
    [IO.File]::Copy($candidate,(Join-Path $PackageDirectory 'DDOptimizer.dll'),$false)
    [IO.File]::Copy((Join-Path $build 'build.json'),(Join-Path $PackageDirectory 'build.json'),$false)
    [IO.File]::Copy((Join-Path $build 'AvProLatencyPins.cs'),(Join-Path $PackageDirectory 'AvProLatencyPins.cs'),$false)
    [IO.File]::Copy($adapter,(Join-Path $PackageDirectory 'DDScenario.dll'),$false)
    $r.Status='c3-offline-candidate';$r.Stage='complete'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^c3-[a-z-]+$'){$msg}elseif($msg -cmatch '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name}
    throw 'c3-incomplete'
}finally{
    $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C3-receipt.json') -Encoding UTF8
}
