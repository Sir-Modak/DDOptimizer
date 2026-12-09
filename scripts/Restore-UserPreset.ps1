[CmdletBinding()]
param(
    [string]$GameRoot,
    [ValidateSet('Restore','PreserveOnConflict')]
    [string]$Choice='Restore'
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
. (Join-Path $PSScriptRoot 'UserPreset.ps1')
$installation=Find-DDInstallation $GameRoot -AllowUnsupported
Assert-DDPresetClosed $installation.Root
$lock=Enter-DDDeploymentLock $installation.Root
try {
    try {
        if (Restore-DDPreset $installation.Root) {
            Write-Host 'Previous DDOptimizer config restored. Restart the editor.'
        } else {
            Write-Host 'No active preset transaction. No configuration changed.'
        }
    } catch {
        if ($Choice -ne 'PreserveOnConflict' -or
            [string]$_.Exception.Message -cne 'preset-restore-conflict-backup-preserved') {
            throw
        }
        if (Preserve-DDPresetCurrent $installation.Root) {
            Write-Warning 'Current DDOptimizer config differs from the installer snapshot. Current cfg was preserved; installer backup was retired without overwriting it.'
            Write-Host 'DDOPTIMIZER_CONFIG_PRESERVED_ON_CONFLICT'
        } else {
            Write-Host 'No active preset transaction. No configuration changed.'
        }
    }
} finally { $lock.Dispose() }
