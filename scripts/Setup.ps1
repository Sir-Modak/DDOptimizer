[CmdletBinding()]
param([string]$GameRoot, [string]$BepInExZip, [string]$SdkZip)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$installation = Find-DDInstallation $GameRoot
Assert-DDEditorClosed $installation.Root
$work = New-DDWorkDirectory
try {
    $loaderArchive = Join-Path $work $script:DDDependencies.BepInExName
    if ($BepInExZip) { Copy-Item -LiteralPath $BepInExZip -Destination $loaderArchive }
    Get-DDArchive $loaderArchive $script:DDDependencies.BepInExUrl $script:DDDependencies.BepInExHash SHA256
    $build = Join-Path $work 'build'
    & (Join-Path $PSScriptRoot 'Build.ps1') -GameRoot $installation.Root -BepInExZip $loaderArchive -SdkZip $SdkZip -OutputDirectory $build
    & (Join-Path $PSScriptRoot 'Install.ps1') -GameRoot $installation.Root -BepInExZip $loaderArchive -BuildDirectory $build
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
