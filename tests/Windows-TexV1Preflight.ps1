[CmdletBinding()]
param([switch]$GateOnly)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
$report=[ordered]@{Schema=1;Status='incomplete';Stage='guards';EditorLaunched=$false;InstallationModified=$false;ProfileModified=$false;Revision=$env:GITHUB_SHA}
$blockers=[Collections.Generic.List[string]]::new()
try {
    Assert-DDWindows
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not [Environment]::UserInteractive){throw 'tex-authorization'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'tex-elevated'}
    $report.Stage='installation'
    $i=Find-DDInstallation
    $root=$i.Root
    $report.GameSHA256=$i.GameHash
    $report.BuildId=$i.BuildId
    $report.UnityHashes=[ordered]@{}
    foreach($name in @('UnityEngine.CoreModule.dll','UnityEngine.VideoModule.dll','UnityEngine.UI.dll','UnityEngine.UIModule.dll')){
        $report.UnityHashes[$name]=Get-DDHash (Get-DDSafePath $root ($script:DDManaged+'/'+$name))
    }
    $report.Loader=Get-DDLoaderState $root
    $runtime=Get-DDSafePath $root $script:DDPlugin
    $journal=Get-DDSafePath $root $script:DDJournal
    $cfg=Get-DDSafePath $root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $adapter=Get-DDSafePath $root 'BepInEx/plugins/DDScenario.dll'
    $report.EditorCount=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count
    $report.SteamCount=@(Get-Process -Name steam -ErrorAction SilentlyContinue|Where-Object SessionId -eq (Get-Process -Id $PID).SessionId).Count
    if($report.EditorCount){$blockers.Add('editor-active')}
    if($report.SteamCount -ne 1){$blockers.Add('steam-not-unique')}
    if($report.Loader -ne 'Pinned'){$blockers.Add('loader-not-pinned')}
    $report.RuntimeSHA256=if(Test-Path -LiteralPath $runtime -PathType Leaf){Get-DDHash $runtime}else{'absent'}
    $report.JournalSHA256=if(Test-Path -LiteralPath $journal -PathType Leaf){Get-DDHash $journal}else{'absent'}
    $report.CfgSHA256=if(Test-Path -LiteralPath $cfg -PathType Leaf){Get-DDHash $cfg}else{'absent'}
    $report.AdapterPresent=Test-Path -LiteralPath $adapter
    $report.OtherExtensions=Test-DDOtherExtensions $root
    $report.LockPresent=Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-0.2.lock')
    if($report.RuntimeSHA256 -cne '015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22'){$blockers.Add('runtime-not-public-025')}
    if($report.AdapterPresent -or $report.OtherExtensions){$blockers.Add('extension-slot-conflict')}
    if($report.LockPresent){$blockers.Add('deployment-lock')}
    if(Test-Path -LiteralPath (Get-DDSafePath $root 'DDOptimizer-install.json')){$blockers.Add('alpha-journal')}
    try {
        $j=Read-DDJournal $root
        $report.JournalRuntime=$j.PluginSHA256
        $stage=Get-DDSafePath $root $j.Stage
        $entries=@(Get-ChildItem -LiteralPath $root -Filter '.ddoptimizer-stage-*' -Force)
        if($j.PluginSHA256 -cne $report.RuntimeSHA256 -or $entries.Count -ne 1 -or $entries[0].Name -cne $j.Stage -or -not(Test-Path -LiteralPath (Get-DDSafePath $root ($j.Stage+'/ready')) -PathType Leaf) -or @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 1){$blockers.Add('journal-or-stage-conflict')}
    }catch{$blockers.Add('journal-invalid')}
    $required=[ordered]@{'General/Enabled'='true';'Thumbnails/ExperimentalReleaseCpuCopy'='true';'Thumbnails/ExperimentalReleasePooledDecoder'='true';'Thumbnails/ExperimentalDirectAllocation'='true';'Catalog/ExperimentalDeferredLayout'='true';'Catalog/ExperimentalLazyVideoThumbnails'='true';'Diagnostics/Enabled'='false';'SessionMonitor/Enabled'='false';'Performance/MaxFPS'='0';'Performance/OverrideVSync'='false'}
    $values=@{};$section=''
    if(Test-Path -LiteralPath $cfg -PathType Leaf){
        foreach($line in [IO.File]::ReadLines($cfg)){
            if($line -cmatch '^\s*\[([A-Za-z]+)\]\s*$'){$section=$Matches[1];continue}
            if($line -cmatch '^\s*([A-Za-z]+)\s*=\s*(true|false|-?\d{1,8})\s*$'){
                $key=$section+'/'+$Matches[1]
                if($required.Contains($key)){if($values.ContainsKey($key)){$blockers.Add('duplicate-preset-key')};$values[$key]=$Matches[2]}
            }
        }
    }
    $report.PresetMatches=@($required.Keys|Where-Object {$values[$_] -ceq $required[$_]}).Count
    if($report.PresetMatches -ne $required.Count){$blockers.Add('preset-mismatch')}
    $report.Stage='recovery-reference'
    $info=[IO.File]::ReadAllLines((Get-DDSafePath $root 'Dynamic Dungeons Editor_Data/app.info'))
    if($info.Length -lt 2 -or @($info[0..1]|Where-Object {$_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count){throw 'tex-profile-identity'}
    $dataRoot=Join-Path (Join-Path (Join-Path (Split-Path -Parent ([Environment]::GetFolderPath('LocalApplicationData'))) 'LocalLow') $info[0]) $info[1]
    Assert-DDDirectoryTree $dataRoot
    $report.RecoveryCount=if(Test-Path -LiteralPath $dataRoot -PathType Container){@(Get-ChildItem -LiteralPath $dataRoot -Directory -Filter 'SaveFile_*' -Force).Count}else{0}
    if($report.RecoveryCount){$blockers.Add('native-recovery-present')}
    try {
        $repo=Split-Path -Parent $PSScriptRoot
        $reference=Read-DDReferencePlan $repo $i
        $story=Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.ddstory'
        $proof=Get-Content -LiteralPath (Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.json') -Raw -Encoding UTF8|ConvertFrom-Json
        $report.ReferenceSHA256=Get-DDHash $story
        $report.WorkloadSHA256=$reference.ManifestSHA256
        $report.FixedAssets=@($reference.Lines).Count
        if($report.ReferenceSHA256 -cne '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702' -or $report.WorkloadSHA256 -cne 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63' -or $report.FixedAssets -ne 13 -or $proof.GameSHA256 -cne $i.GameHash -or $proof.StorySHA256 -cne $report.ReferenceSHA256 -or $proof.WorkloadSHA256 -cne $report.WorkloadSHA256){$blockers.Add('reference-identity')}
    }catch{$blockers.Add('reference-unverified')}
    $report.Status='gate-observed';$report.Stage='complete'
}catch{
    $report.Reason=if($_.Exception.Message -cmatch '^tex-[a-z0-9-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}
}finally{
    $report.LiveBlockers=$blockers.ToArray()
    Write-Output ('TEX_RECEIPT '+($report|ConvertTo-Json -Depth 8 -Compress))
}
if($report.Status -cne 'gate-observed'){throw 'tex-preparation-incomplete'}
