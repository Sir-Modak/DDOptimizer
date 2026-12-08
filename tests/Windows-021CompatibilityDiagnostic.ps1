[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$OutputPath)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\scripts\Deployment.ps1')

$installation=Find-DDInstallation ''
$root=[IO.Path]::GetFullPath($installation.Root).TrimEnd('\')
$managed=Split-Path -Parent $installation.Assembly
$paths=[ordered]@{
    AssemblyCSharp=$installation.Assembly
    UnityCore=(Join-Path $managed 'UnityEngine.CoreModule.dll')
    UnityVideo=(Join-Path $managed 'UnityEngine.VideoModule.dll')
    UnityUI=(Join-Path $installation.Root 'Dynamic Dungeons Editor_Data\Managed\UnityEngine.UI.dll')
    UnityUIModule=(Join-Path $managed 'UnityEngine.UIModule.dll')
    BepInEx=(Join-Path $installation.Root 'BepInEx\core\BepInEx.dll')
    Harmony=(Join-Path $installation.Root 'BepInEx\core\0Harmony.dll')
}
function Get-Relative([string]$Path) {
    $full=[IO.Path]::GetFullPath($Path)
    if(-not $full.StartsWith($root,[StringComparison]::OrdinalIgnoreCase)){return '<outside-game-root>'}
    return '%DD_ROOT%'+$full.Substring($root.Length)
}
$rows=@()
foreach($name in $paths.Keys){
    $path=$paths[$name]
    if(-not(Test-Path -LiteralPath $path -PathType Leaf)){throw ('compat-diagnostic-missing-'+$name)}
    $loaded=[Reflection.Assembly]::ReflectionOnlyLoadFrom($path)
    $location=$loaded.Location
    $disk=[IO.Path]::GetFullPath($path)
    $rows += [pscustomobject]@{
        Name=$name
        AssemblyName=$loaded.GetName().Name
        Version=[string]$loaded.GetName().Version
        DiskPath=(Get-Relative $disk)
        AssemblyLocation=(Get-Relative $location)
        LocationEqualsDiskPath=[string]::Equals($disk,$location,[StringComparison]::OrdinalIgnoreCase)
        SHA256=(Get-FileHash -LiteralPath $disk -Algorithm SHA256).Hash
    }
}
$gate=Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\src\CompatibilityGate.cs') -Raw
$m=[regex]::Match($gate,'CoreModuleSHA256\s*=\s*"([A-F0-9]{64})"')
if(-not $m.Success){throw 'compat-diagnostic-core-pin-missing'}
$core=@($rows|Where-Object Name -eq 'UnityCore')
if($core.Count -ne 1){throw 'compat-diagnostic-core-row'}
$result=[ordered]@{
    Schema=1
    Revision=$env:GITHUB_SHA
    ReadOnly=$true
    GameBuildId=[string]$installation.BuildId
    GameRootMarker='%DD_ROOT%'
    CoreExpectedSHA256=$m.Groups[1].Value
    CoreActualSHA256=$core[0].SHA256
    CoreMismatch=($core[0].SHA256 -cne $m.Groups[1].Value)
    Assemblies=$rows
}
$result|ConvertTo-Json -Depth 6|Set-Content -LiteralPath $OutputPath -Encoding UTF8
