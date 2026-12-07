[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
$repo=Split-Path -Parent $PSScriptRoot
Assert-DDWindows
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$receipt=[ordered]@{Schema=1;Status='failed';Stage='parse';EditorLaunched=$false;OwnerInstallationModified=$false;RuntimeRebuilt=$false}
$env:DD_P5_TOKEN=$null
try{
    $tokens=$null;$errors=$null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Windows-P6Startup.ps1'),[ref]$tokens,[ref]$errors)
    if($errors.Count){$receipt.ParseErrors=@($errors|ForEach-Object ErrorId);throw 'close-startup-parser'}
    $receipt.StartupParser='passed'
    $receipt.Stage='compile-existing-adapter'
    $installation=Find-DDInstallation
    $receipt.GameSHA256=$installation.GameHash
    $adapter=Join-Path $PackageDirectory 'DDScenario.dll'
    & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $installation.Root -ScenarioOutput $adapter -ScenarioOnly
    $receipt.ScenarioSHA256=Get-DDHash $adapter
    $receipt.Mode='p6-idle';$receipt.Status='adapter-compiled-not-installed';$receipt.Stage='complete'
}catch{
    $msg=$_.Exception.Message
    $receipt.Reason=if($msg -cmatch '^close-[a-z-]+$'){$msg}elseif($msg -match '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name}
    throw 'p6-close-prepare-failed'
}finally{
    $receipt|ConvertTo-Json -Depth 7|Set-Content -LiteralPath (Join-Path $PackageDirectory 'close-prepare-receipt.json') -Encoding UTF8
}
