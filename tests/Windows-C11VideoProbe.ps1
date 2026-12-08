[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $env:DD_P5_TOKEN){throw 'c11-run-scope'}
# Owner's repeated explicit standing permission for safe diagnostic runs,
# current C1.1 assignment. Only silent owned videos may be paused temporarily.
$token=$env:DD_P5_TOKEN;$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$r=[ordered]@{Schema=1;Status='failed';RuntimeRebuilt=$false;EditorLaunched=$false;Stage='compile-adapter-only'}
try{
    $i=Find-DDInstallation
    Assert-DDEditorClosed $i.Root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'c11-active-editor'}
    if($i.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or (Get-DDHash (Join-Path (Split-Path -Parent $i.Assembly) 'AVProVideo.Runtime.dll')) -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23'){throw 'c11-native-identity'}
    $adapter=Join-Path $RunDirectory 'DDScenario.dll'
    & (Join-Path $PSScriptRoot '../scripts/Build.ps1') -GameRoot $i.Root -ScenarioOnly -ScenarioOutput $adapter
    $hash=Get-DDHash $adapter
    $r.AdapterSHA256=$hash;$r.Status='compiled';$r.Stage='handoff'
    $r|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $PackageDirectory 'c11-preparation.json') -Encoding UTF8
    $env:DD_P5_TOKEN=$token
    & (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory (Join-Path $RunDirectory 'reference') -PackageDirectory $PackageDirectory -PreparedAdapter $adapter -PreparedAdapterSHA256 $hash -VideoProbe
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^c11-[a-z-]+$'){$msg}elseif($msg -cmatch '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name}
    throw 'c11-incomplete'
}finally{
    $env:DD_P5_TOKEN=$null;$token=$null
    $r|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $PackageDirectory 'c11-preparation.json') -Encoding UTF8
}
