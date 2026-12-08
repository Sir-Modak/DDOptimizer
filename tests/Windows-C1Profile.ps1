[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
# Explicit owner approval is required BEFORE a commit with the authorized marker.
# No automatic launch from a preparation push, or Actions rerun.
if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or
   $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0' -or
   $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $env:DD_P5_TOKEN){throw 'c1-launch-scope'}
# This guard is deliberately not armed until the owner approves this exact
# prepared scenario. Merely adding the marker does not bypass this guard.
throw 'c1-specific-owner-authorization-required'
# The next, separately authorized commit removes only the preceding throw
# and records the owner's concrete consent. The following code is already pinned.
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$adapterHash='3809E348BE1CADDE6C45084DF79DA22588E873B3AFD4C0521D1448AAD924C66A'
$outerHash='F3AE3109F09F3337423B5E73F78DA0E9B3B676369FB1C9111F9BBC35891E2A60'
$r=[ordered]@{Schema=1;Status='blocked';Stage='pinned-prepared-adapter';PreparationRevision='5cf48724fd1c0b5aee691beb174c445498b5d13b';PreparationArtifact=16120477346;AdapterSHA256=$adapterHash;Requested=$false}
try{
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $ProgressPreference='SilentlyContinue'
    $headers=@{Authorization='Bearer '+$env:DD_P5_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    $zip=Join-Path $RunDirectory 'prepared-adapter.zip'
    try{Invoke-WebRequest -UseBasicParsing -Uri 'https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/16120477346/zip' -Headers $headers -OutFile $zip -TimeoutSec 60}finally{$headers=$null}
    if((Get-DDHash $zip) -cne $outerHash){throw 'c1-artifact-hash'}
    $adapter=Join-Path $RunDirectory 'DDScenario.dll'
    $archive=[IO.Compression.ZipFile]::OpenRead($zip)
    try{
        $entries=@($archive.Entries|Where-Object FullName -ceq 'DDScenario.dll')
        if($entries.Count -ne 1 -or $entries[0].Length -gt 1048576){throw 'c1-artifact-entry'}
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0],$adapter,$false)
    }finally{$archive.Dispose()}
    if((Get-DDHash $adapter) -cne $adapterHash){throw 'c1-adapter-hash'}
    $r.Status='pinned-adapter-verified';$r.Stage='handoff-existing-reference-scenario'
    $r|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C1-adapter-receipt.json') -Encoding UTF8
    & (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory (Join-Path $RunDirectory 'reference') -PackageDirectory $PackageDirectory -PreparedAdapter $adapter -PreparedAdapterSHA256 $adapterHash -CpuProfile
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^c1-[a-z-]+$'){$msg}else{$_.Exception.GetType().Name}
    $r|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C1-adapter-receipt.json') -Encoding UTF8
    throw 'c1-reference-incomplete'
}finally{$env:DD_P5_TOKEN=$null}
