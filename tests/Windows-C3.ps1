[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$token=$env:DD_P5_TOKEN;$env:DD_P5_TOKEN=$null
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
    # Reuse the already twice-deterministic compiled candidate and QA adapter
    # after the fixture harness failed, never rebuild for a compiler invocation
    # correction. Exact upstream artifact and every payload hash are pinned.
    if(-not $token){throw 'c3-resume-token'}
    $r.Stage='reuse-verified-compiled-artifact'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $zip=Join-Path $RunDirectory 'compiled.zip'
    $headers=@{Authorization='Bearer '+$token;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    try{Invoke-WebRequest -UseBasicParsing -Uri 'https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/16149604237/zip' -Headers $headers -OutFile $zip -TimeoutSec 60}finally{$headers=$null;$token=$null}
    if((Get-DDHash $zip) -cne 'DEA0212C1A4808A2927A727F1EC29A034C4AF977CBB68E771BCDB961EA93E1F7'){throw 'c3-resume-artifact-hash'}
    [void][IO.Directory]::CreateDirectory($build)
    $z=[IO.Compression.ZipFile]::OpenRead($zip)
    try{
        foreach($n in @('DDOptimizer.dll','build.json','AvProLatencyPins.cs','DDScenario.dll')){
            $entry=@($z.Entries|Where-Object FullName -ceq $n)
            if($entry.Count -ne 1 -or $entry[0].Length -gt 1048576){throw 'c3-resume-entry'}
            $dest=if($n -eq 'DDScenario.dll'){$adapter}else{Join-Path $build $n}
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry[0],$dest,$false)
        }
    }finally{$z.Dispose()}
    if((Get-DDHash (Join-Path $build 'DDOptimizer.dll')) -cne '6D49B7711657ED6DD71160088A3B7F740F6F4B56F67C7099B8FF1D09E9BEBEA7' -or
       (Get-DDHash $adapter) -cne '8FD3EB222671E8C28D5DF21D974A2FAC409D3DBDD847B988AB299241701AF102'){throw 'c3-resume-binary-hash'}
    $r.RuntimeRebuilt=$false;$r.CompiledArtifact=16149604237;$r.CompiledRevision='008260197561918904a087b771abd7d9e58dc4b7'
    $r.Stage='fixture-sdk'
    $sdkZip=Join-Path $RunDirectory 'sdk.zip'
    Get-DDArchive $sdkZip $script:DDDependencies.SdkUrl $script:DDDependencies.SdkHash SHA512
    [IO.Compression.ZipFile]::ExtractToDirectory($sdkZip,$sdk)
    [IO.File]::Delete($sdkZip)
    $manifest=Get-Content -LiteralPath (Join-Path $build 'build.json') -Raw|ConvertFrom-Json
    $candidate=Join-Path $build 'DDOptimizer.dll'
    if($manifest.MatchingBuilds -ne 2 -or $manifest.PluginSHA256 -cne (Get-DDHash $candidate) -or $manifest.PluginSHA256 -ceq $r.BaselineRuntimeSHA256){throw 'c3-candidate-identity'}
    $r.CandidateSHA256=$manifest.PluginSHA256;$r.AdapterSHA256=Get-DDHash $adapter
    $r.NativePins=$manifest.AVProStandardLatency
    # Retain exact compiled payload independently of fixture result.
    # No acceptance unless the final C3 receipt says c3-offline-candidate.
    [IO.File]::Copy($candidate,(Join-Path $PackageDirectory 'DDOptimizer.dll'),$false)
    [IO.File]::Copy((Join-Path $build 'build.json'),(Join-Path $PackageDirectory 'build.json'),$false)
    [IO.File]::Copy((Join-Path $build 'AvProLatencyPins.cs'),(Join-Path $PackageDirectory 'AvProLatencyPins.cs'),$false)
    [IO.File]::Copy($adapter,(Join-Path $PackageDirectory 'DDScenario.dll'),$false)
    $r.Stage='fixture-compile'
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
    # Windows CreateProcess limit: full .NET reference-pack paths can exceed
    # 32767 characters. Roslyn response file keeps the actual command short.
    $response=Join-Path $RunDirectory 'fixture.rsp'
    $compilerArgs=@($options|Where-Object {$_ -ne '/noconfig'})+@($refs)+@(
        ('/out:'+$exe),
        (Join-Path $PSScriptRoot 'C3Fixture.cs')
    )
    if($compilerArgs[-1] -cnotlike '*C3Fixture.cs' -or -not(Test-Path -LiteralPath $compilerArgs[-1] -PathType Leaf)){throw 'c3-fixture-source-argument'}
    [IO.File]::WriteAllLines($response,[string[]]@($compilerArgs|ForEach-Object {'"'+$_+'"'}),[Text.UTF8Encoding]::new($false))
    $oldEA=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$diagnostics=@(& $dotnet $compiler '/noconfig' ('@'+$response) 2>&1);$compileCode=$LASTEXITCODE}finally{$ErrorActionPreference=$oldEA}
    if($compileCode -ne 0 -or -not(Test-Path -LiteralPath $exe -PathType Leaf)){
        $r.CompilerCodes=@([regex]::Matches(($diagnostics -join " "),'CS\d{4}')|ForEach-Object Value|Select-Object -Unique)
        throw 'c3-fixture-compile'
    }
    [IO.File]::WriteAllText((Join-Path $RunDirectory 'C3Fixture.runtimeconfig.json'),'{"runtimeOptions":{"tfm":"net8.0","framework":{"name":"Microsoft.NETCore.App","version":"8.0.0"}}}')
    # Dependencies are copied only into owned scratch, never the artifact.
    foreach($dll in Get-ChildItem -LiteralPath $core -File -Filter '*.dll'){[IO.File]::Copy($dll.FullName,(Join-Path $RunDirectory $dll.Name),$false)}
    $r.Stage='fixture-run'
    $oldEA=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$result=@(& $dotnet $exe $i.Assembly (Join-Path $managed 'AVProVideo.Runtime.dll') $candidate $core $native 2>&1);$code=$LASTEXITCODE}finally{$ErrorActionPreference=$oldEA}
    $r.Fixture=@($result|ForEach-Object {[string]$_}|Where-Object {$_ -cmatch '^(PASS|FAIL) [A-Za-z0-9 -]{1,160}$'})
    $r.FixtureExitCode=$code
    if($code -ne 0 -or $r.Fixture -cnotcontains 'PASS targeted-fixture-complete'){throw 'c3-fixture-failed'}
    $r.Stage='config-fixture'
    # Actual BepInEx config parsing in a fresh owned scratch process, no user
    # config copy or mutation. All previous keys remain untouched by the build.
    $ps=Join-Path $PSHOME 'powershell.exe'
    $oldEA=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$configOutput=@(& $ps -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-C3Config.ps1') -Core $core -Managed $managed -Scratch (Join-Path $RunDirectory 'config-fixture') 2>&1);$configCode=$LASTEXITCODE}finally{$ErrorActionPreference=$oldEA}
    if($configCode -ne 0){$r.ConfigFailure=@([regex]::Matches(($configOutput -join ' '),'[A-Za-z]+Exception|c3-config-[a-z-]+')|ForEach-Object Value|Select-Object -Unique);throw 'c3-config-fixture-failed'}
    $r.ConfigFixture='passed-default-off-explicit-on-off'
    $r.Stage='verify-unchanged'
    $after=@{Runtime=Get-DDHash $installed;Journal=Get-DDHash $journal;Config=Get-DDHash $cfg;Game=Get-DDHash $i.Assembly}
    $r.BaselineAfter=$after
    if(@($before.Keys|Where-Object {$before[$_] -cne $after[$_]}).Count -or (Get-DDHash $native) -cne $r.NativePins.NativeSHA256 -or (Get-DDHash (Join-Path $managed 'AVProVideo.Runtime.dll')) -cne $r.NativePins.AVProSHA256){throw 'c3-baseline-changed'}
    $r.Status='c3-offline-candidate';$r.Stage='complete'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^c3-[a-z-]+$'){$msg}elseif($msg -cmatch '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name}
    $r.ErrorTypes=@();$ex=$_.Exception
    for($n=0;$ex -and $n -lt 6;$n++){$r.ErrorTypes+=@(@{Type=$ex.GetType().Name;HResult=$ex.HResult});$ex=$ex.InnerException}
    throw 'c3-incomplete'
}finally{
    $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C3-receipt.json') -Encoding UTF8
}
