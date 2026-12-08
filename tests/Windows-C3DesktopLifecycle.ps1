[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$token=$env:DD_P5_TOKEN;$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$r=[ordered]@{Schema=1;Status='failed';Revision=$env:GITHUB_SHA;EditorLaunched=$false;InstallationModified=$false;RuntimeRebuilt=$false;Stage='identity';CandidateSHA256='6D49B7711657ED6DD71160088A3B7F740F6F4B56F67C7099B8FF1D09E9BEBEA7'}
try{
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0' -or -not $token){throw 'c3-scope'}
    $i=Find-DDInstallation
    $installed=Get-DDSafePath $i.Root $script:DDPlugin;$journal=Get-DDSafePath $i.Root $script:DDJournal;$cfg=Get-DDSafePath $i.Root 'BepInEx/config/org.ddoptimizer.core.cfg'
    if((Get-DDHash $installed) -cne '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36' -or (Get-DDLoaderState $i.Root) -ne 'Pinned'){throw 'c3-baseline-identity'}
    $r.Before=@{Runtime=Get-DDHash $installed;Journal=Get-DDHash $journal;Config=Get-DDHash $cfg;Game=Get-DDHash $i.Assembly}
    $r.Stage='pinned-candidate'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $zip=Join-Path $RunDirectory 'prior.zip'
    $headers=@{Authorization='Bearer '+$token;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    try{Invoke-WebRequest -UseBasicParsing -Uri 'https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/16149567768/zip' -Headers $headers -OutFile $zip -TimeoutSec 60}finally{$headers=$null;$token=$null}
    if((Get-DDHash $zip) -cne 'A96F7263AB3685A382F0BD0385C75B8D17156BC72610C3A83C50D291389A4333'){throw 'c3-artifact-hash'}
    $z=[IO.Compression.ZipFile]::OpenRead($zip)
    $candidate=Join-Path $RunDirectory 'DDOptimizer.dll'
    try{
        $e=@($z.Entries|Where-Object FullName -ceq 'DDOptimizer.dll')
        if($e.Count -ne 1 -or $e[0].Length -gt 1048576){throw 'c3-artifact-entry'}
        [IO.Compression.ZipFileExtensions]::ExtractToFile($e[0],$candidate,$false)
    }finally{$z.Dispose()}
    if((Get-DDHash $candidate) -cne $r.CandidateSHA256){throw 'c3-candidate-hash'}
    $managed=Split-Path -Parent $i.Assembly;$core=Get-DDSafePath $i.Root 'BepInEx/core'
    $native=Join-Path (Split-Path -Parent $managed) 'Plugins/x86_64/AVProVideo.dll'
    if((Get-DDHash $native) -cne '9F030822D810FB2C771FE5935A5494F310C32789ECA8C55DB80B51B611CF5464' -or (Get-DDHash (Join-Path $managed 'AVProVideo.Runtime.dll')) -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23'){throw 'c3-native-identity'}
    $r.Stage='desktop-fixture'
    foreach($n in @('UnityEngine.CoreModule.dll','UnityEngine.dll')){[void][Reflection.Assembly]::LoadFrom((Join-Path $managed $n))}
    [void][Reflection.Assembly]::LoadFrom((Join-Path $core '0Harmony.dll'))
    [void][Reflection.Assembly]::LoadFrom((Join-Path $core 'BepInEx.dll'))
    Add-Type -Path (Join-Path $PSScriptRoot 'C3DesktopFixture.cs') -ReferencedAssemblies @((Join-Path $core '0Harmony.dll'),'System.dll','System.Core.dll')
    $writer=[IO.StringWriter]::new();$previous=[Console]::Out
    try{[Console]::SetOut($writer);$r.ExitCode=[C3DesktopFixture]::Run($candidate,$managed,$native)}finally{[Console]::SetOut($previous)}
    $r.Checks=@($writer.ToString().Split([char]10)|ForEach-Object {$_.Trim()}|Where-Object {$_ -cmatch '^(PASS|FAIL|CHECK|FRAME) [A-Za-z0-9_.+<> -]{1,250}$'})
    $r.After=@{Runtime=Get-DDHash $installed;Journal=Get-DDHash $journal;Config=Get-DDHash $cfg;Game=Get-DDHash $i.Assembly}
    if(@($r.Before.Keys|Where-Object {$r.Before[$_] -cne $r.After[$_]}).Count){throw 'c3-baseline-changed'}
    if($r.ExitCode -ne 0 -or $r.Checks -cnotcontains 'PASS desktop-lifecycle-complete'){throw 'c3-lifecycle-incomplete'}
    $r.Status='desktop-lifecycle-passed'
}catch{$r.Reason=$_.Exception.GetType().Name;throw 'c3-desktop-incomplete'}
finally{$token=$null;$r|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C3-desktop-lifecycle.json') -Encoding UTF8}
