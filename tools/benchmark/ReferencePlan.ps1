# Reuse the fixed, verified workload; never enumerate or choose source assets.
function Get-DDReferenceFile([string]$Root,[string]$Relative) {
    if ([IO.Path]::IsPathRooted($Relative) -or $Relative -match '[:\x00-\x1f]' -or
        @($Relative -split '[\\/]' | Where-Object { $_ -in @('', '.', '..') }).Count) { throw 'reference-path-invalid' }
    $full = [IO.Path]::GetFullPath((Join-Path $Root $Relative))
    $prefix = [IO.Path]::GetFullPath($Root).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'reference-path-escape' }
    Assert-DDDirectoryTree (Split-Path -Parent $full)
    $info = Get-Item -LiteralPath $full -Force
    if ($info.PSIsContainer -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'reference-file-invalid' }
    $full
}
function Read-DDReferencePlan([string]$Package,$Installation) {
    $root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DDOptimizer/BenchmarkAssets'
    Assert-DDDirectoryTree $root
    $manifestPath = Get-DDReferenceFile $root 'workload.json'
    $specPath = Get-DDReferenceFile $root 'fixed-workload.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $spec = Get-Content -LiteralPath (Join-Path $Package 'tools/benchmark/fixed-workload.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $localSpec = Get-Content -LiteralPath $specPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.SpecSHA256 -cne (Get-DDHash $specPath) -or
        (ConvertTo-Json -InputObject $spec -Depth 20 -Compress) -cne (ConvertTo-Json -InputObject $localSpec -Depth 20 -Compress) -or
        (ConvertTo-Json -InputObject $manifest.Phases -Depth 20 -Compress) -cne (ConvertTo-Json -InputObject $spec.Phases -Depth 20 -Compress) -or
        @($manifest.Assets).Count -ne 13 -or @($spec.Assets).Count -ne 13) { throw 'reference-manifest-mismatch' }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $lines = @(foreach ($asset in $spec.Assets) {
        $entry = @($manifest.Assets | Where-Object Id -CEQ $asset.Id)
        if ($entry.Count -ne 1) { throw ('reference-missing-' + $asset.Id) }
        $entry = $entry[0]
        foreach ($prop in $asset.PSObject.Properties) {
            if ((ConvertTo-Json -InputObject $prop.Value -Depth 20 -Compress) -cne (ConvertTo-Json -InputObject $entry.($prop.Name) -Depth 20 -Compress)) {
                throw ('reference-spec-' + $asset.Id)
            }
        }
        $relative = 'media\' + $asset.Id + '\' + [IO.Path]::GetFileName($asset.RelativePath)
        if ($entry.ServiceRelativePath -cne $relative -or $entry.SHA256 -cnotmatch '^[A-F0-9]{64}$') { throw ('reference-path-' + $asset.Id) }
        $file = Get-DDReferenceFile $root $relative
        if ((Get-Item -LiteralPath $file).Length -ne [long]$asset.ExpectedBytes -or (Get-DDHash $file) -cne $entry.SHA256) { throw ('reference-copy-' + $asset.Id) }
        # Prefer the exact already registered DLC source; copies are verified identical.
        if ($asset.Source -ceq 'DLC') {
            $file = Get-DDReferenceFile (Join-Path $Installation.Root 'dlc') $asset.RelativePath
            if ((Get-Item -LiteralPath $file).Length -ne [long]$asset.ExpectedBytes -or (Get-DDHash $file) -cne $entry.SHA256) { throw ('reference-dlc-' + $asset.Id) }
        }
        $x = 0.5; $y = 0.5; $fraction = 0.0
        if ($asset.PositionNormalized) { $x = [double]$asset.PositionNormalized[0]; $y = [double]$asset.PositionNormalized[1]; $fraction = [double]$asset.WidthFractionOfMap }
        @($asset.Id,$asset.Role,$asset.Source,[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($file)),[string]$asset.Width,[string]$asset.Height,
            $x.ToString($culture),$y.ToString($culture),$fraction.ToString($culture),[string]$asset.ExpectedBytes,[string]$entry.SHA256) -join [char]9
    })
    [pscustomobject]@{ Root = $root; ManifestPath = $manifestPath; ManifestSHA256 = Get-DDHash $manifestPath; Lines = $lines }
}
