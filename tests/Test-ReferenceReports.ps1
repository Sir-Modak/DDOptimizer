[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem
$token = $env:DD_REPLAY_TOKEN
if ([string]::IsNullOrWhiteSpace($token) -or $env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer') { throw 'replay-authorization' }
$work = New-DDWorkDirectory
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$results = @()
$compare = Join-Path $PSScriptRoot '../tools/benchmark/Compare.ps1'
function Extract-ReplayEntry($Archive,[string]$Name,[string]$Destination) {
    $entry = $Archive.GetEntry($Name)
    if (-not $entry -or $entry.Length -gt 4194304) { throw 'replay-entry-invalid' }
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Destination))
    $source = $entry.Open()
    try {
        $target = [IO.File]::Open($Destination,[IO.FileMode]::CreateNew)
        try { $source.CopyTo($target) } finally { $target.Dispose() }
    } finally { $source.Dispose() }
}
try {
    foreach ($spec in @(
        @{ Id = 15749849712; Hash = 'E61A52B45B5460F2326458774E5F3E5F0A6B380E6AF7756B7CD9EB176A9D7751'; Name = '1768a7a8'; Reason = 'reference-window-focus-mismatch'; Both = $true },
        @{ Id = 15751325409; Hash = '3A48201227BBFF9E0EF69A2B05CE94C7D5E455D4289FC4F809D95BA31E25CBDD'; Name = 'c7a07008'; Reason = 'reference-window-focus-unknown'; Both = $true },
        @{ Id = 15752591168; Hash = '2A76AA6033B6F4533589D1238A6C00C53C769910D7AFDF330847D6A51C9E64C3'; Name = 'c1beb250'; Reason = 'pair-incomplete'; Both = $false }
    )) {
        $dir = Join-Path $work $spec.Name
        [void][IO.Directory]::CreateDirectory($dir)
        $zip = Join-Path $dir 'artifact.zip'
        $uri = 'https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/' + $spec.Id + '/zip'
        $ProgressPreference = 'SilentlyContinue'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri $uri -Headers @{ Authorization = 'Bearer ' + $token; Accept = 'application/vnd.github+json' } -OutFile $zip -TimeoutSec 30
        if ((Get-DDHash $zip) -cne $spec.Hash) { throw 'replay-artifact-hash' }
        $nested = Join-Path $dir 'reports.zip'
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            Extract-ReplayEntry $archive 'windows-trial-results.zip' $nested
            if ($spec.Name -eq '1768a7a8') {
                Extract-ReplayEntry $archive 'tools/benchmark/Compare.ps1' (Join-Path $dir 'original/Compare.ps1')
                Extract-ReplayEntry $archive 'tools/benchmark/Protocol.ps1' (Join-Path $dir 'original/Protocol.ps1')
            }
        } finally { $archive.Dispose() }
        $reports = @()
        $archive = [IO.Compression.ZipFile]::OpenRead($nested)
        try {
            $phases = if ($spec.Both) { @('A1','B') } else { @('A1') }
            foreach ($phase in $phases) {
                $name = 'reference-ab-Thumbnail-1-' + $phase + '.json'
                $file = Join-Path $dir $name
                Extract-ReplayEntry $archive $name $file
                $reports += $file
            }
        } finally { $archive.Dispose() }
        $oldReason = $null
        if ($spec.Name -eq '1768a7a8') {
            try {
                & (Join-Path $dir 'original/Compare.ps1') -Pair -Report $reports -Output (Join-Path $dir 'old.json')
                throw 'replay-old-comparison-unexpected-success'
            } catch {
                if ($_.Exception.Message -cne 'Workload properties differed between reports.') { throw 'replay-old-cause-not-reproduced' }
                $oldReason = 'Workload properties differed between reports.'
                Write-Host ('PASS original RuntimeException reproduced: ' + $oldReason)
            }
        }
        $out = Join-Path $dir 'new.json'
        & $compare -Pair -Report $reports -Output $out
        $result = Get-Content -LiteralPath $out -Raw | ConvertFrom-Json
        if ($result.Status -ne 'invalid' -or $result.Reason -ne $spec.Reason -or
            $result.FailureKind -ne 'validation-rejection' -or $result.Observations.Count -ne $reports.Count -or $result.Summary) {
            throw ('replay-result-mismatch-' + $spec.Name)
        }
        if ($spec.Both -and ($result.ExecutionStatus -ne 'complete' -or $result.FunctionalStatus -ne 'invalid' -or
            $result.Observations[0].Windows.static.Metrics.RAMPrivateMiB.Median -isnot [ValueType])) {
            throw ('replay-observations-lost-' + $spec.Name)
        }
        if (-not $spec.Both -and $result.ExecutionStatus -ne 'incomplete') { throw 'replay-incomplete-not-detected' }
        $results += [ordered]@{ Commit = $spec.Name; ArtifactId = $spec.Id; ArtifactSHA256 = $spec.Hash
            OriginalReason = $oldReason; Status = $result.Status; Reason = $result.Reason
            ExecutionStatus = $result.ExecutionStatus; FunctionalStatus = $result.FunctionalStatus
            FocusWindows = $result.FocusWindows; Observations = $result.Observations }
        Write-Host ('PASS archived reference comparison ' + $spec.Name + ': ' + $result.Reason)
    }
    [ordered]@{ Status = 'passed'; Reports = $results } | ConvertTo-Json -Depth 16 |
        Set-Content -LiteralPath (Join-Path $OutputDirectory 'offline-comparison.json') -Encoding UTF8
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
