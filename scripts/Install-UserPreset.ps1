[CmdletBinding()]
param([string]$GameRoot,[string]$BepInExZip,[string]$BuildDirectory,[ValidateSet('Ask','Apply','Keep','Cancel')][string]$Choice='Ask')
$ErrorActionPreference='Stop'
# Resolve the default after parameter binding (Windows PowerShell -File).
$scriptDirectory = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($scriptDirectory)) { $scriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($scriptDirectory)) { throw 'preset-script-directory-unavailable' }
if ([string]::IsNullOrWhiteSpace($BuildDirectory)) { $BuildDirectory = Join-Path $scriptDirectory '../build' }
. (Join-Path $scriptDirectory 'Deployment.ps1')
. (Join-Path $scriptDirectory 'UserPreset.ps1')
$installation=Find-DDInstallation $GameRoot
Assert-DDPresetClosed $installation.Root
$build=Get-Content -LiteralPath (Join-Path $BuildDirectory 'build.json') -Raw|ConvertFrom-Json
$plugin=Join-Path $BuildDirectory 'DDOptimizer.dll'
if ($build.PluginSHA256 -cne $script:DDPresetPlugin -or (Get-DDHash $plugin) -cne $script:DDPresetPlugin -or $build.GameSHA256 -cne $installation.GameHash -or ($installation.BuildId -and $build.SteamBuildId -ne $installation.BuildId) -or $build.BepInExSHA256 -cne $script:DDDependencies.BepInExHash) { throw 'preset-build-identity' }
$path=Get-DDSafePath $installation.Root $script:DDPresetRelative
$observed=Read-DDPresetBytes $path
if ($Choice -eq 'Ask') {
    Write-Host 'Experimental user preset: five measured optimizations; FPS cap disabled.'
    if ($script:DDPresetMonitor) { Write-Host 'Local session monitor enabled by default; no network uploads.' }
    Write-Host 'External import and pixel-level quality are not accepted yet. Restart required.'
    if($observed.Exists) {
        Write-Host 'Existing DDOptimizer config found. A = apply preset with byte-exact backup; K = keep existing config; C = cancel.'
        $response=Read-Host 'A/K/C'
        $Choice=switch($response.ToUpperInvariant()){'A'{'Apply'}'K'{'Keep'}default{'Cancel'}}
    } else {
        $Choice=if((Read-Host 'Apply this test preset? Y/N') -ieq 'Y'){'Apply'}else{'Cancel'}
    }
}
if($Choice -eq 'Cancel'){Write-Host 'Cancelled; no changes.';return}
$work=New-DDWorkDirectory
try {
    $loader=Expand-DDLoader $work $BepInExZip
    $lock=Enter-DDDeploymentLock $installation.Root
    try {
        Assert-DDPresetClosed $installation.Root
        if ((Get-DDHash $installation.Assembly) -cne $installation.GameHash -or (Read-DDPresetBytes $path).Hash -cne $observed.Hash) { throw 'preset-install-concurrent-change' }
        $journal=Get-DDSafePath $installation.Root $script:DDJournal
        $existing=Test-Path -LiteralPath $journal
        if ($existing) {
            $record=Read-DDJournal $installation.Root
            $installed=Get-DDSafePath $installation.Root $script:DDPlugin
            if ($record.PluginSHA256 -cne $script:DDPresetPlugin -or -not (Test-Path -LiteralPath $installed -PathType Leaf) -or (Get-DDHash $installed) -cne $script:DDPresetPlugin -or (Get-DDLoaderState $installation.Root) -ne 'Pinned' -or (Test-DDOtherExtensions $installation.Root)) { throw 'preset-install-existing-conflict' }
        }
        if ($Choice -eq 'Apply') {
            $existingPreset=Get-DDPresetRecord $installation.Root
            if ($existingPreset -and ($existingPreset.Record.Diagnostic -or $observed.Hash -notin @($existingPreset.Record.BeforeHash,$existingPreset.Record.AfterHash,$existingPreset.Record.NativeHash))) { throw 'preset-existing-config-changed' }
            $bytes=Convert-DDPresetBytes $observed.Bytes $false
            [void](Get-DDPresetNativeBytes $bytes (Join-Path $loader 'BepInEx/core') (Join-Path $installation.Root $script:DDManaged) $false)
        }
        try {
            if (-not $existing) { Invoke-DDInstall $installation.Root $plugin $loader $script:DDPresetPlugin }
            if ($Choice -eq 'Apply') {
                $txn=Invoke-DDPresetApply $installation.Root (Join-Path $loader 'BepInEx/core') (Join-Path $installation.Root $script:DDManaged) $false
                Write-Host 'User preset applied. Previous config backup retained. Run editor normally from Steam.'
            } else { Write-Host 'Installed with original configuration unchanged; five optimizations are not guaranteed active.' }
        } catch {
            if (-not $existing) {
                try { if ($Choice -eq 'Apply' -and -not $existingPreset) { [void](Restore-DDPreset $installation.Root) } }
                finally {
                    $journalPath=Get-DDSafePath $installation.Root $script:DDJournal
                    if (Test-Path -LiteralPath $journalPath -PathType Leaf) {
                        $own=Read-DDJournal $installation.Root
                        if ($own.PluginSHA256 -ceq $script:DDPresetPlugin) { Undo-DDInstall $installation.Root }
                    }
                }
            }
            throw
        }
    } finally { $lock.Dispose() }
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
