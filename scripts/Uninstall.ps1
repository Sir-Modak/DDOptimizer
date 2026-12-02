[CmdletBinding()]
param([string]$GameRoot)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$installation = Find-DDInstallation $GameRoot -AllowUnsupported
Assert-DDEditorClosed $installation.Root
$lock = Enter-DDDeploymentLock $installation.Root
try {
    if (Test-Path -LiteralPath (Get-DDSafePath $installation.Root $script:DDJournal) -PathType Leaf) {
        Undo-DDInstall $installation.Root
        Write-Host 'DDOptimizer uninstall finished. Generated configuration and logs were preserved.'
    } else { Write-Host 'No DDOptimizer 0.2.0 installation journal found.' }
} finally { $lock.Dispose() }
