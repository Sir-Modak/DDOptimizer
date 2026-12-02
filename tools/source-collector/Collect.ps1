# Read-only DD Optimizer dependency collector. Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'FindRoot.ps1')
$work = $null
$zip = $null
$completed = $false
try {
    $root = Find-DDRoot
    $data = Join-Path $root 'Dynamic Dungeons Editor_Data'
    $work = Join-Path ([IO.Path]::GetTempPath()) ('DDOptimizer-Source-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $destData = Join-Path $work 'Dynamic Dungeons Editor_Data'
    New-Item -ItemType Directory -Path $destData -Force | Out-Null
    $missing = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in @('Managed','Plugins')) {
        $source = Join-Path $data $name
        if (-not (Test-Path -LiteralPath $source -PathType Container)) { $missing.Add($name); continue }
        Write-Host ('Collecting ' + $name + ' ...')
        Copy-Item -LiteralPath $source -Destination $destData -Recurse -Force
    }
    foreach ($name in @('globalgamemanagers','boot.config','app.info')) {
        $source = Join-Path $data $name
        if (Test-Path -LiteralPath $source -PathType Leaf) { Copy-Item -LiteralPath $source -Destination $destData }
        else { $missing.Add($name) }
    }
    $unity = Join-Path $root 'UnityPlayer.dll'
    if (Test-Path -LiteralPath $unity -PathType Leaf) { Copy-Item -LiteralPath $unity -Destination $work }
    else { $missing.Add('UnityPlayer.dll') }
    if (-not (Test-Path -LiteralPath (Join-Path $destData 'Managed\Assembly-CSharp.dll') -PathType Leaf)) { throw 'Required Assembly-CSharp.dll was not collected.' }
    # Collect only Unity logs from DD-specific LocalLow directories, not game saves.
    $logs = Join-Path $work 'logs'
    New-Item -ItemType Directory -Path $logs -Force | Out-Null
    $localLow = Join-Path $env:USERPROFILE 'AppData\LocalLow'
    $logDirs = @()
    if (Test-Path -LiteralPath $localLow -PathType Container) {
        $info = Join-Path $data 'app.info'
        if (Test-Path -LiteralPath $info -PathType Leaf) {
            $lines = @(Get-Content -LiteralPath $info)
            if ($lines.Count -ge 2 -and $lines[0] -match '^[^\\/:*?"<>|]+$' -and $lines[1] -match '^[^\\/:*?"<>|]+$' -and $lines[0] -notin @('.','..') -and $lines[1] -notin @('.','..')) {
                $candidate = Join-Path (Join-Path $localLow $lines[0].Trim()) $lines[1].Trim()
                if (Test-Path -LiteralPath $candidate -PathType Container) { $logDirs += $candidate }
            }
        }
        if (-not $logDirs.Count) {
            foreach ($company in @(Get-ChildItem -LiteralPath $localLow -Directory -ErrorAction SilentlyContinue)) {
                foreach ($product in @(Get-ChildItem -LiteralPath $company.FullName -Directory -ErrorAction SilentlyContinue)) {
                    if ($product.Name -match 'Dynamic\s*Dungeons') { $logDirs += $product.FullName }
                }
            }
        }
    }
    $logCount = 0
    foreach ($dir in @($logDirs | Select-Object -Unique)) {
        foreach ($name in @('Player.log','Player-prev.log')) {
            $source = Join-Path $dir $name
            if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { continue }
            $logCount++
            $safeLines = foreach ($line in @(Get-Content -LiteralPath $source -Tail 4000 -ErrorAction Stop)) {
                $s = $line.Replace($root, '<GAME_ROOT>').Replace($env:USERPROFILE, '<USERPROFILE>')
                if ($s -match '(?i)([a-z]:[\\/]|\\\\[^\\]|https?://|file://|authorization|access[_ -]?token|password|steamid)') { '[line omitted: possible private path, URL or identifier]' }
                else { $s }
            }
            $safeLines | Set-Content -LiteralPath (Join-Path $logs ('{0:D2}-{1}' -f $logCount,$name)) -Encoding UTF8
        }
    }
    if (-not $logCount) { $missing.Add('Player.log (not found)') }
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $gpu = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Select-Object Name, DriverVersion)
    $cpu = @(Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object Name, NumberOfLogicalProcessors)
    $steamapps = Split-Path -Parent (Split-Path -Parent $root)
    $manifest = Join-Path $steamapps 'appmanifest_1694430.acf'
    $build = $null
    if (Test-Path -LiteralPath $manifest -PathType Leaf) {
        $m = [regex]::Match((Get-Content -LiteralPath $manifest -Raw), '(?m)^\s*"buildid"\s*"([^"\r\n]+)"')
        if ($m.Success) { $build = $m.Groups[1].Value }
    }
    $report = [ordered]@{
        CollectorVersion = '0.2.1'; SteamAppId = 1694430; SteamBuildId = $build
        UnityPlayerVersion = if (Test-Path -LiteralPath $unity) { (Get-Item -LiteralPath $unity).VersionInfo.FileVersion } else { $null }
        MonoDirectoryPresent = (Test-Path -LiteralPath (Join-Path $root 'MonoBleedingEdge'))
        BepInExDirectoryPresent = (Test-Path -LiteralPath (Join-Path $root 'BepInEx'))
        OS = $os.Caption; OSVersion = $os.Version; OSArchitecture = $os.OSArchitecture
        TotalRAMMiB = if ($os) { [math]::Round($os.TotalVisibleMemorySize / 1024, 1) } else { $null }
        CPU = $cpu; GPU = $gpu; LogCount = $logCount; MissingOptionalItems = @($missing.ToArray())
        LogNote = 'Last 4000 lines per log, common private paths/URLs/identifiers removed. Other user-provided text may remain.'
    }
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $work 'report.json') -Encoding UTF8
    Write-Host 'Computing SHA256 hashes ...'
    # Materialize the inventory and hashes before opening the CSV output.
    # The manifest must never include itself (even if a prior file exists).
    $hashPath = Join-Path $work 'file-hashes.csv'
    $hashFiles = @(Get-ChildItem -LiteralPath $work -Recurse -File | Where-Object { $_.FullName -ne $hashPath })
    $hashRows = @(foreach ($file in $hashFiles) {
        [pscustomobject]@{ RelativePath = $file.FullName.Substring($work.Length + 1); Bytes = $file.Length; SHA256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash }
    })
    $hashRows | Export-Csv -LiteralPath $hashPath -NoTypeInformation -Encoding UTF8
    $desktop = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desktop -or -not (Test-Path -LiteralPath $desktop)) { $desktop = [Environment]::GetFolderPath('MyDocuments') }
    $zip = Join-Path $desktop ('DDOptimizer-Source-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.zip')
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($work, $zip)
    $check = [IO.Compression.ZipFile]::OpenRead($zip)
    try {
        if (-not ($check.Entries | Where-Object { $_.FullName -replace '\\','/' -eq 'Dynamic Dungeons Editor_Data/Managed/Assembly-CSharp.dll' })) { throw 'Archive validation failed: required DLL not found.' }
        $archiveFiles = @($check.Entries | Where-Object { $_.Name -ne '' })
        if ($archiveFiles.Count -ne ($hashRows.Count + 1)) { throw 'Archive validation failed: unexpected file count.' }
        if (-not ($archiveFiles | Where-Object { $_.FullName -eq 'file-hashes.csv' })) { throw 'Archive validation failed: hash manifest missing.' }
        Write-Host ('Archive files: ' + $archiveFiles.Count)
    } finally { $check.Dispose() }
    $completed = $true
    Write-Host ('Created: ' + $zip) -ForegroundColor Green
    Write-Host ('Size: ' + [math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 1) + ' MiB')
    if ($missing.Count) { Write-Host ('Optional items absent: ' + ($missing -join ', ')) -ForegroundColor Yellow }
    Write-Host 'Send the ZIP privately. Do not commit proprietary binaries to Git.'
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
} finally {
    if (-not $completed -and $zip -and (Test-Path -LiteralPath $zip)) { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
    if ($work -and (Test-Path -LiteralPath $work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
