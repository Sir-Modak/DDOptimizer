[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunDirectory,[Parameter(Mandatory)][string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../scripts/UserPreset.ps1')
Assert-DDWindows
$repo=Split-Path -Parent $PSScriptRoot
$measured='5c7a43f83cd0333e4062da8c25cb8f9c078a7020'
$outer='2AE31C5AFB1BFE6E4BE36B9C984B61B4A0FDE98109B347688C742AF2A9C3BAE1'
$inner='D8939131F706BD6253C5AE0B32B590BCEC3F421376DCE94D2DFBF1458AFE7178'
$adapterHash='7466C72C5AA4DCAD2DB9C598EBFECE81CA40E68A8B05E326BA9CC1F01E9C314E'
$tag='p4-measured-2026-12-05'
$archiveBranch='archive/p4-measured-5c7a43f'
$token=$env:DD_P5_TOKEN
if ([string]::IsNullOrWhiteSpace($token) -or $env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer') {throw 'p5-authorization'}
if ((Test-Path -LiteralPath $RunDirectory) -or (Test-Path -LiteralPath $PackageDirectory)) {throw 'p5-output-exists'}
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$report=[ordered]@{Schema=1;Stage='baseline';Status='failed';BaselineCommit=$measured;ArchiveSHA256=$outer;ResultSHA256=$inner;PluginSHA256=$script:DDPresetPlugin;AdapterSHA256=$adapterHash;BaselineArchived=$false;Offline='not-run';Ordinary='not-run';UserCandidate='not-built';RuntimeRebuilt=$false;AdapterRebuilt=$false}
$headers=@{Authorization='Bearer '+$token;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
$api='https://api.github.com/repos/Sir-Modak/DDOptimizer'
$ProgressPreference='SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
function Get-P5Api([string]$Path) {Invoke-RestMethod -Uri ($api+$Path) -Headers $headers -Method Get -TimeoutSec 30}
function Get-P5Ref([string]$Path) {
    try {Get-P5Api $Path} catch {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) {return $null}
        throw
    }
}
try {
    if ((Get-P5Api '').private -ne $true) {throw 'p5-private-repository-required'}
    $zip=Join-Path $RunDirectory 'measured-p4.zip'
    # Reuse the completed immutable archive, never repeat the archival operation.
    $archiveCommit='757c3dd2d3348d3df8f29401c7bca66258a4c835'
    $sourceRef=Get-P5Ref ('/git/ref/tags/'+$tag)
    if (-not $sourceRef -or $sourceRef.object.sha -cne $measured -or $sourceRef.object.type -cne 'commit') {throw 'p5-baseline-tag-conflict'}
    $stored=Get-P5Api ('/contents/baseline/P4-measured.zip?ref='+$archiveCommit)
    if ($stored.encoding -ne 'base64') {throw 'p5-baseline-archive-blob'}
    [IO.File]::WriteAllBytes($zip,[Convert]::FromBase64String($stored.content))
    if ((Get-DDHash $zip) -cne $outer) {throw 'p5-baseline-outer-hash'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $baseline=Join-Path $RunDirectory 'baseline'
    # Exact artifact checksum already verified, only the previously audited package.
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$baseline)
    if ((Get-DDHash (Join-Path $baseline 'build/DDOptimizer.dll')) -cne $script:DDPresetPlugin -or
        (Get-DDHash (Join-Path $baseline 'tools/benchmark/DDScenario.dll')) -cne $adapterHash -or
        (Get-DDHash (Join-Path $baseline 'windows-trial-results.zip')) -cne $inner) {throw 'p5-baseline-payload-hash'}
    $proof=Get-Content -LiteralPath (Join-Path $baseline 'build/build.json') -Raw|ConvertFrom-Json
    $scenario=Get-Content -LiteralPath (Join-Path $baseline 'tools/benchmark/scenario.json') -Raw|ConvertFrom-Json
    if ($proof.PluginSHA256 -cne $script:DDPresetPlugin -or $scenario.ScenarioSHA256 -cne $adapterHash -or $proof.GameSHA256 -cne $script:DDDependencies.GameHash -or $proof.SteamBuildId -ne $script:DDDependencies.BuildId) {throw 'p5-baseline-receipt'}
    $nested=[IO.Compression.ZipFile]::OpenRead((Join-Path $baseline 'windows-trial-results.zip'))
    try {
        $reader=[IO.StreamReader]::new($nested.GetEntry('comparison.json').Open())
        try {$comparison=$reader.ReadToEnd()|ConvertFrom-Json}finally{$reader.Dispose()}
        if ($comparison.ValidWindows -ne 2 -or $comparison.RollbackAndSourceVerified -ne $true -or $comparison.ComparabilityStatus -ne 'partially-matched') {throw 'p5-baseline-comparison-receipt'}
    }finally{$nested.Dispose()}
    $report.BaselineArchived=$true
    $report.Tag=$tag
    $report.ArchiveCommit=$archiveCommit
    Write-Output ('PASS reused P4 archive: '+$archiveCommit)
    $residual=$env:DD_P5_RESIDUAL -eq 'true'
    $retry = $residual -or $env:DD_P5_ORDINARY_RETRY -eq 'true'
    if ($retry) {
        $previousZip=Join-Path $RunDirectory 'p5-prior.zip'
        $priorId=if($residual){15944957087}else{15944507681}
        $priorHash=if($residual){'D43BA3DD7F9B7E1D065F57E4950D0A0F96B5BA2D43A684B15CF8F370C510D73E'}else{'11FFFE091BA6191175091FFBBE1FA2CC5F74062BE5A19D3178DB76A68425904F'}
        Invoke-WebRequest -UseBasicParsing -Uri ($api+'/actions/artifacts/'+$priorId+'/zip') -Headers $headers -OutFile $previousZip -TimeoutSec 60
        if ((Get-DDHash $previousZip) -cne $priorHash) { throw 'p5-retry-artifact-hash' }
        $previous=Join-Path $RunDirectory 'previous'
        [IO.Compression.ZipFile]::ExtractToDirectory($previousZip,$previous)
        $prior=Get-Content -LiteralPath (Join-Path $previous 'p5-receipt.json') -Raw|ConvertFrom-Json
        $priorUser=Join-Path $previous 'DDOptimizer-0.2.0-P5.0-user.zip'
        if (($prior.Offline -notin @('passed','passed-reused')) -or ($residual -and ($prior.Status -ne 'candidate-verified' -or $prior.Ordinary -ne 'user-preset-passed')) -or $prior.PluginSHA256 -cne $script:DDPresetPlugin -or $prior.UserZipSHA256 -cne '65A3A2F30A80F5B06E0F010BE3B39729CC2AAE1830C457ED453F422A19975FFC' -or (Get-DDHash $priorUser) -cne $prior.UserZipSHA256) { throw 'p5-retry-offline-receipt' }
    }
    # Token no longer needed; never pass it to the editor or candidate installer.
    $env:DD_P5_TOKEN=$null;$token=$null;$headers=$null
    $report.Stage='offline'
    $installation=Find-DDInstallation
    $loaderArea=Join-Path $RunDirectory 'loader-area'
    [void][IO.Directory]::CreateDirectory($loaderArea)
    $loader=Expand-DDLoader $loaderArea
    $core=Join-Path $loader 'BepInEx/core'
    $managed=Join-Path $installation.Root $script:DDManaged
    if ($retry) {
        $report.Offline='passed-reused'
        $report.UserPresetSHA256=$prior.UserPresetSHA256
        $report.UserZipSHA256=$prior.UserZipSHA256
        if(-not $residual){[IO.File]::Copy($priorUser,(Join-Path $PackageDirectory 'DDOptimizer-0.2.0-P5.0-user.zip'),$false)}
        $report.UserCandidate=if($residual){'accepted-unchanged'}else{'built'}
    } else {
    & (Join-Path $PSScriptRoot 'Test-UserPreset.ps1') -Work $RunDirectory -Core $core -Managed $managed -Baseline $baseline
    $report.Offline='passed'
    $report.Stage='package'
    $user=Join-Path $RunDirectory 'user'
    [void][IO.Directory]::CreateDirectory($user)
    $userFiles=@('Uninstall-DDOptimizer.cmd','Restore-Previous-Config.cmd','scripts/Common.ps1','scripts/Deployment.ps1','scripts/Dependencies.psd1','scripts/LoaderFiles.json','scripts/Uninstall.ps1','scripts/UserPreset.ps1','scripts/Test-PresetParser.ps1','scripts/Install-UserPreset.ps1','scripts/Restore-UserPreset.ps1')
    foreach($rel in $userFiles){
        $dest=Join-Path $user $rel
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $dest))
        [IO.File]::Copy((Join-Path $repo $rel),$dest,$false)
    }
    [IO.File]::Copy((Join-Path $repo 'Install-UserPreset-DDOptimizer.cmd'),(Join-Path $user 'Install-DDOptimizer.cmd'),$false)
    [void][IO.Directory]::CreateDirectory((Join-Path $user 'build'))
    foreach($name in @('build.json','DDOptimizer.dll')){[IO.File]::Copy((Join-Path $baseline ('build/'+$name)),(Join-Path $user ('build/'+$name)),$false)}
    [IO.File]::Copy((Join-Path $repo 'docs/USER_PRESET_RU.md'),(Join-Path $user 'README.txt'),$false)
    $userPreset=Convert-DDPresetBytes ([byte[]]@()) $false
    $report.UserPresetSHA256=Get-DDPresetHash $userPreset
    $receipt=[ordered]@{Status='experimental-user-candidate';MeasuredBaseline=$measured;RuntimeSHA256=$script:DDPresetPlugin;PresetSHA256=$report.UserPresetSHA256;MinimumEdge=512;MeasuredEdge='unverified';Diagnostics=$false;MaxFPS=0;OverrideVSync=$false;ExternalImport='not-tested';FullAcceptance=$false}
    $receipt|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $user 'preset.json') -Encoding UTF8
    $userZip=Join-Path $PackageDirectory 'DDOptimizer-0.2.0-P5.0-user.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($user,$userZip)
    $report.UserZipSHA256=Get-DDHash $userZip
    $report.UserCandidate='built'
    }
    # Existing QA package with measured runtime; retry rebuilds only the test adapter.
    $qa=Join-Path $RunDirectory 'qa'
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$qa)
    foreach($rel in @('scripts/Measure.ps1','scripts/UserPreset.ps1','scripts/Test-PresetParser.ps1')){
        [IO.File]::Copy((Join-Path $repo $rel),(Join-Path $qa $rel),$true)
    }
    if($residual){
        [IO.File]::Copy((Join-Path $repo 'tools/benchmark/ResidualProtocol.ps1'),(Join-Path $qa 'tools/benchmark/ResidualProtocol.ps1'),$false)
        & (Join-Path $repo 'tests/Test-ResidualProtocol.ps1')
        & (Join-Path $repo 'tests/Get-ResidualBindings.ps1') -Installation $installation -Core $core -Output (Join-Path $PackageDirectory 'residual-bindings.json')
        $report.ResidualOffline='passed'
    }
    if ($retry) {
        $report.Stage='adapter-only'
        $candidate=Join-Path $RunDirectory 'DDScenario.dll'
        & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $installation.Root -BepInExZip (Join-Path $loaderArea $script:DDDependencies.BepInExName) -ScenarioOutput $candidate -ScenarioOnly
        $report.MeasuredAdapterSHA256=$adapterHash
        $report.AdapterSHA256=Get-DDHash $candidate
        $report.AdapterRebuilt=$true
        [IO.File]::Copy($candidate,(Join-Path $qa 'tools/benchmark/DDScenario.dll'),$true)
        $scenario.ScenarioSHA256=$report.AdapterSHA256
        $scenario|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $qa 'tools/benchmark/scenario.json') -Encoding UTF8
        if ((Get-DDHash (Join-Path $qa 'build/DDOptimizer.dll')) -cne $script:DDPresetPlugin) { throw 'p5-retry-runtime-hash' }
    }
    $report.Stage='ordinary'
    $results=Join-Path $RunDirectory 'trial'
    $ordinaryFailed=$false
    try { & (Join-Path $qa 'scripts/Measure.ps1') -ResultsDirectory $results -BepInExZip (Join-Path $loaderArea $script:DDDependencies.BepInExName) -UserPresetSmoke -Residual:$residual *> $null }
    catch {$ordinaryFailed=$true}
    $artifacts=@(Get-ChildItem -LiteralPath $results -File -Filter 'results-*.zip' -ErrorAction SilentlyContinue)
    if ($artifacts.Count -ne 1) {throw 'p5-ordinary-evidence-missing'}
    $dest=Join-Path $PackageDirectory 'ordinary-mode-results.zip'
    [IO.File]::Copy($artifacts[0].FullName,$dest,$false)
    $report.OrdinaryZipSHA256=Get-DDHash $dest
    $res=[IO.Compression.ZipFile]::OpenRead($dest)
    try{
        $reader=[IO.StreamReader]::new($res.GetEntry('comparison.json').Open())
        try{$c=$reader.ReadToEnd()|ConvertFrom-Json}finally{$reader.Dispose()}
        $reader=[IO.StreamReader]::new($res.GetEntry('execution.json').Open())
        try{$e=$reader.ReadToEnd()|ConvertFrom-Json}finally{$reader.Dispose()}
    }finally{$res.Dispose()}
    $report.Ordinary=$e.Status
    $report.FailureStage=$e.FailureStage
    $report.PresetRollbackVerified=$c.PresetRollbackVerified
    $report.InstallationRollbackVerified=$c.InstallationRollbackVerified
    $report.SourceVerified=$c.SourceVerified
    $report.OrdinaryIssues=$c.Issues
    if ($ordinaryFailed -or $c.Status -ne 'user-preset-passed' -or -not $c.OrdinaryArgumentsVerified -or -not $c.PresetRollbackVerified -or -not $c.InstallationRollbackVerified -or -not $c.SourceVerified) {throw 'p5-ordinary-not-passed'}
    $report.Status=if($residual){'residual-observed'}else{'candidate-verified'}
    if($residual){$report.Residual=$c.Residual}
    $report.Stage='complete'
    Write-Output $(if($residual){'PASS P5.1 residual observations and rollback.'}else{'PASS P5.0 ordinary config activation and rollback; performance not remeasured.'})
} catch {
    $report.Reason=if($_.Exception.Message -cmatch '^[-A-Za-z0-9]{3,150}$'){$_.Exception.Message}else{$_.Exception.GetType().Name}
    if ($report.UserCandidate -eq 'built') {
        # A failed practical test is evidence, not a distributable verified candidate.
        $report.UserCandidate='built-not-accepted'
    }
    Write-Output ('P5 failure stage: '+$report.Stage+'; '+$report.Reason)
    throw 'p5-validation-failed'
} finally {
    $env:DD_P5_TOKEN=$null
    $report|ConvertTo-Json -Depth 7|Set-Content -LiteralPath (Join-Path $PackageDirectory 'p5-receipt.json') -Encoding UTF8
}
