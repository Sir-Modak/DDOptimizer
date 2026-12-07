[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
if($env:GITHUB_RUN_ATTEMPT -ne '1' -or $env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or -not $env:DD_P5_TOKEN){throw 'binding-compare-authorization'}
# Owner authorized targeted cause discrimination and current safe P6 test scope.
# Compare only the preserved archive, not the accepted drag, new save, or workload.
$token=$env:DD_P5_TOKEN;$env:DD_P5_TOKEN=$null
$installation=Find-DDInstallation
Assert-DDEditorClosed $installation.Root
if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'binding-compare-active-editor'}
$adapter=Join-Path $RunDirectory 'DDScenario.dll'
& (Join-Path $PSScriptRoot '../scripts/Build.ps1') -GameRoot $installation.Root -ScenarioOnly -ScenarioOutput $adapter
$hash=Get-DDHash $adapter
$r=[ordered]@{Schema=1;Status='incomplete';AdapterSHA256=$hash;Arms=@();ArchiveSHA256='8E0FA21C9DF35007811AA9458FA994202D83409E6101F19C7EBFAD06C5020A97';RuntimeRebuilt=$false}
try{
    foreach($control in @($true,$false)){
        $name=if($control){'control'}else{'optimized'}
        if((Get-DDHash $adapter) -cne $hash){throw 'binding-compare-adapter-changed'}
        $env:DD_P5_TOKEN=$token
        try{
            & (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory (Join-Path $RunDirectory $name) -PackageDirectory $PackageDirectory -BindingProbe -Control:$control -PreparedAdapter $adapter
        }catch{}
        $env:DD_P5_TOKEN=$null
        $file=Join-Path $PackageDirectory ('binding-'+$name+'.json')
        if(-not(Test-Path -LiteralPath $file -PathType Leaf)){throw 'binding-compare-receipt-missing'}
        $arm=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        $r.Arms+=@(@{Name=$name;Status=$arm.Status;ModeVerified=$arm.ModeVerified;BindingCold=$arm.BindingCold;BindingWarm=$arm.BindingWarm;RenderCold=$arm.RenderCold;RenderWarm=$arm.RenderWarm;Grid=$arm.Grid;Exit=$arm.ExitCode;AdapterRemoved=$arm.AdapterRemoved;SourceUnchanged=$arm.PreservedSourceUnchanged})
        if(-not $arm.Requested -or -not $arm.Exited -or $arm.ExitCode -ne 0 -or -not $arm.AdapterRemoved -or $arm.CleanupDeferred -or -not $arm.ConfigUnchanged -or -not $arm.RuntimeUnchanged -or -not $arm.PreservedSourceUnchanged){throw 'binding-compare-unsafe-continuation'}
        # Preserve the exact separate launch receipt without copying raw logs.
        $launch=Join-Path $PackageDirectory 'launch.json'
        if(Test-Path -LiteralPath $launch -PathType Leaf){[IO.File]::Move($launch,(Join-Path $PackageDirectory ('launch-'+$name+'.json')))}
    }
    $r.Status='comparison-executed'
}finally{
    $env:DD_P5_TOKEN=$null;$token=$null
    $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'binding-comparison.json') -Encoding UTF8
}
# CI alone is not product acceptance. Fail if either arm did not bind/render.
if(@($r.Arms|Where-Object {$_.Status -ne 'edit-workload-passed'}).Count){throw 'binding-comparison-incomplete'}
