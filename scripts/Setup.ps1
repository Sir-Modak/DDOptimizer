[CmdletBinding()]
param([string]$GameRoot, [string]$BepInExZip, [string]$SdkZip,
    [string]$BuildDirectory = (Join-Path $PSScriptRoot '../build'))
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$installation = Find-DDInstallation $GameRoot
Assert-DDEditorClosed $installation.Root
if (Test-Path -LiteralPath (Join-Path $BuildDirectory 'build.json') -PathType Leaf) {
    & (Join-Path $PSScriptRoot 'Install.ps1') -GameRoot $installation.Root -BepInExZip $BepInExZip -BuildDirectory $BuildDirectory
    return
}
if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Build.ps1') -PathType Leaf)) {
    throw 'The packaged build is missing or incomplete. Extract the complete ZIP again.'
}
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
