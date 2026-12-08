[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$r=[ordered]@{Schema=1;Status='incomplete';Revision=$env:GITHUB_SHA;EditorLaunched=$false;InstallationModified=$false;RuntimeRebuilt=$false}
try{
    $i=Find-DDInstallation
    if((Get-DDLoaderState $i.Root) -ne 'Pinned'){throw 'c3-loader-identity'}
    $core=Get-DDSafePath $i.Root 'BepInEx/core'
    $r.HarmonySHA256=Get-DDHash (Join-Path $core '0Harmony.dll')
    $r.DetourSHA256=Get-DDHash (Join-Path $core 'MonoMod.RuntimeDetour.dll')
    $r.UtilsSHA256=Get-DDHash (Join-Path $core 'MonoMod.Utils.dll')
    $source=Join-Path $PSScriptRoot 'C3HarmonyProbe.cs'
    # Same exact .NET SDK, runtime and pinned loader as the failed test.
    $zip=Join-Path $RunDirectory 'sdk.zip'
    Get-DDArchive $zip $script:DDDependencies.SdkUrl $script:DDDependencies.SdkHash SHA512
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $sdk=Join-Path $RunDirectory 'sdk'
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$sdk)
    [IO.File]::Delete($zip)
    $refPacks=@(Get-ChildItem -LiteralPath (Join-Path $sdk 'packs/Microsoft.NETCore.App.Ref') -Directory|Where-Object Name -like '8.0.*')
    if($refPacks.Count -ne 1){throw 'c3-sdk-reference-pack'}
    $refs=@(Get-ChildItem -LiteralPath (Join-Path $refPacks[0].FullName 'ref/net8.0') -File -Filter '*.dll'|Sort-Object Name|ForEach-Object {'/reference:'+$_.FullName})
    $exe=Join-Path $RunDirectory 'C3HarmonyProbe.dll'
    $argsList=@('/nologo','/nostdlib+','/target:exe','/platform:anycpu','/optimize+','/deterministic+')+@($refs)+@(
        ('/reference:'+(Join-Path $core '0Harmony.dll')),
        ('/out:'+$exe),
        $source
    )
    $rsp=Join-Path $RunDirectory 'probe.rsp'
    [IO.File]::WriteAllLines($rsp,[string[]]@($argsList|ForEach-Object {'"'+$_+'"'}),[Text.UTF8Encoding]::new($false))
    $dotnet=Join-Path $sdk 'dotnet.exe'
    $compiler=Join-Path $sdk ('sdk/'+$script:DDDependencies.SdkVersion+'/Roslyn/bincore/csc.dll')
    $oldEA=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$result=@(& $dotnet $compiler '/noconfig' ('@'+$rsp) 2>&1);$code=$LASTEXITCODE}finally{$ErrorActionPreference=$oldEA}
    if($code -ne 0){$r.CompilerCodes=@([regex]::Matches(($result -join ' '),'CS\d{4}')|ForEach-Object Value|Select-Object -Unique);throw 'c3-probe-compile'}
    [IO.File]::WriteAllText((Join-Path $RunDirectory 'C3HarmonyProbe.runtimeconfig.json'),'{"runtimeOptions":{"tfm":"net8.0","framework":{"name":"Microsoft.NETCore.App","version":"8.0.0"}}}')
    foreach($dll in Get-ChildItem -LiteralPath $core -File -Filter '*.dll'){[IO.File]::Copy($dll.FullName,(Join-Path $RunDirectory $dll.Name),$false)}
    $oldEA=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$result=@(& $dotnet $exe 2>&1);$code=$LASTEXITCODE}finally{$ErrorActionPreference=$oldEA}
    $r.Net8ExitCode=$code
    $r.Net8=@($result|ForEach-Object {[string]$_}|Where-Object {$_ -cmatch '^(CLR|HARMONY|PASS|ERROR|TYPE|FRAME) [A-Za-z0-9_.+<> -]{1,250}$'})
    # Independent desktop CLR run of the same harmless two-method probe.
    [void][Reflection.Assembly]::LoadFrom((Join-Path $core '0Harmony.dll'))
    Add-Type -Path $source -ReferencedAssemblies @((Join-Path $core '0Harmony.dll'),'System.dll','System.Core.dll')
    $writer=[IO.StringWriter]::new()
    $prior=[Console]::Out
    try{[Console]::SetOut($writer);$r.DesktopExitCode=[C3HarmonyProbe]::Main()}finally{[Console]::SetOut($prior)}
    $r.Desktop=@($writer.ToString().Split([char]10)|ForEach-Object {$_.Trim()}|Where-Object {$_ -cmatch '^(CLR|HARMONY|PASS|ERROR|TYPE|FRAME) [A-Za-z0-9_.+<> -]{1,250}$'})
    $r.Status='diagnostic-complete'
}catch{
    $r.Reason=$_.Exception.GetType().Name
    throw 'c3-harmony-probe-incomplete'
}finally{
    $r|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C3-harmony-cause.json') -Encoding UTF8
}
