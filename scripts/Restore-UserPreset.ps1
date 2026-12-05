[CmdletBinding()]
param([string]$GameRoot)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
. (Join-Path $PSScriptRoot 'UserPreset.ps1')
$installation=Find-DDInstallation $GameRoot -AllowUnsupported
Assert-DDPresetClosed $installation.Root
$lock=Enter-DDDeploymentLock $installation.Root
try {
    if (Restore-DDPreset $installation.Root) { Write-Host 'Previous DDOptimizer config restored. Restart the editor.' }
    else { Write-Host 'No active preset transaction. No configuration changed.' }
} finally { $lock.Dispose() }
