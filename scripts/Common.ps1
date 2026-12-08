$ErrorActionPreference = 'Stop'
$script:DDDependencies = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'Dependencies.psd1')
$script:DDEditor = 'Dynamic Dungeons Editor'
$script:DDManaged = 'Dynamic Dungeons Editor_Data/Managed'
$script:DDPlugin = 'BepInEx/plugins/DDOptimizer.dll'
$script:DDJournal = 'DDOptimizer-0.2-install.json'

function Get-DDHash([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Assert-DDWindows {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or -not [Environment]::Is64BitProcess -or
        $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Use an x64 PowerShell process on Windows x64.' }
}

function Get-DDSafePath([string]$Root, [string]$Relative) {
    $parts = $Relative.Split('/')
    $current = $Root
    $rootItem = Get-Item -LiteralPath $Root -Force -ErrorAction SilentlyContinue
    if ($rootItem -and ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Reparse points are not supported in installation paths.'
    }
    foreach ($part in $parts) {
        if (-not $part) { throw 'Empty installation path component.' }
        if ($part -notmatch '^[A-Za-z0-9_. -]+$' -or $part -in @('.', '..') -or $part -match '[ .]$') {
            throw 'Invalid installation path component.'
        }
        $current = Join-Path $current $part
        $item = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Reparse points are not supported in installation paths.'
        }
    }
    $current
}

function Assert-DDDirectoryTree([string]$Path) {
    $directory = [IO.DirectoryInfo]::new([IO.Path]::GetFullPath($Path))
    while ($directory) {
        if ($directory.Exists -and ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Reparse points are not supported in the installation hierarchy.'
        }
        $directory = $directory.Parent
    }
}

function Find-DDInstallation([string]$GameRoot, [switch]$AllowUnsupported) {
    Assert-DDWindows
    $steam = foreach ($key in @('HKCU:/Software/Valve/Steam', 'HKLM:/SOFTWARE/WOW6432Node/Valve/Steam', 'HKLM:/SOFTWARE/Valve/Steam')) {
        $entry = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if ($entry) {
            foreach ($name in @('SteamPath','InstallPath')) {
                $property = $entry.PSObject.Properties[$name]
                if ($property -and $property.Value) { $property.Value }
            }
        }
    }
    $libraries = @(foreach ($path in @($steam | Where-Object { $_ } | Select-Object -Unique)) {
        $path
        $vdf = Join-Path $path 'steamapps/libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf -PathType Leaf) {
            foreach ($match in [regex]::Matches([IO.File]::ReadAllText($vdf), '(?m)^\s*"(?:path|\d+)"\s*"([^"\r\n]+)"')) {
                $library = $match.Groups[1].Value.Replace('\\', '\')
                if ([IO.Path]::IsPathRooted($library)) { $library }
            }
        }
    })
    $requested = if ($GameRoot) { [IO.Path]::GetFullPath($GameRoot).TrimEnd('\', '/') }
    if ($requested) {
        $steamApps = Split-Path -Parent (Split-Path -Parent $requested)
        $libraries += Split-Path -Parent $steamApps
    }
    $matches = @($(foreach ($library in @($libraries | Where-Object { $_ } | Select-Object -Unique)) {
        $acf = Join-Path $library 'steamapps/appmanifest_1694430.acf'
        if (-not (Test-Path -LiteralPath $acf -PathType Leaf)) { continue }
        $manifest = [IO.File]::ReadAllText($acf)
        $folder = [regex]::Match($manifest, '(?m)^\s*"installdir"\s*"([^"\r\n]+)"').Groups[1].Value
        $build = [regex]::Match($manifest, '(?m)^\s*"buildid"\s*"(\d+)"').Groups[1].Value
        $appId = [regex]::Match($manifest, '(?m)^\s*"appid"\s*"(\d+)"').Groups[1].Value
        if ($appId -ne '1694430' -or $folder -notmatch '^[A-Za-z0-9_][A-Za-z0-9_. -]*$' -or $folder -match '[ .]$') { continue }
        $candidate = [IO.Path]::GetFullPath((Join-Path $library ('steamapps/common/' + $folder)))
        if ($requested -and $candidate -ne $requested) { continue }
        Assert-DDDirectoryTree $candidate
        $assembly = Get-DDSafePath $candidate "$script:DDManaged/Assembly-CSharp.dll"
        $exe = Get-DDSafePath $candidate "$script:DDEditor.exe"
        if ((Test-Path -LiteralPath $assembly -PathType Leaf) -and (Test-Path -LiteralPath $exe -PathType Leaf)) {
            [pscustomobject]@{ Root = $candidate; BuildId = $build; Assembly = $assembly; Exe = $exe }
        }
    }) | Sort-Object -Property Root -Unique)
    if ($matches.Count -ne 1) { throw 'Expected one Steam installation of app 1694430. Specify -GameRoot if several exist.' }
    $installation = $matches[0]
    $installation | Add-Member -NotePropertyName GameHash -NotePropertyValue (Get-DDHash $installation.Assembly)
    if (-not $AllowUnsupported -and ($installation.BuildId -ne $script:DDDependencies.BuildId -or
        $installation.GameHash -ne $script:DDDependencies.GameHash)) { throw 'Unsupported Steam build or Assembly-CSharp hash.' }
    $installation
}

function Assert-DDEditorClosed([string]$Root) {
    $expected = Join-Path $Root "$script:DDEditor.exe"
    foreach ($process in @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)) {
        try {
            $path = $process.Path
            if (-not $path -or $path -eq $expected) {
                throw 'Close Dynamic Dungeons Editor at the selected installation before changing it.'
            }
        } finally { $process.Dispose() }
    }
}

function New-DDWorkDirectory {
    $path = Join-Path ([IO.Path]::GetTempPath()) ('DDOptimizer-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($path).FullName
}

function Get-DDArchive([string]$Path, [string]$Url, [string]$Hash, [string]$Algorithm, [int]$TimeoutSec = 300) {
    if ($TimeoutSec -lt 5 -or $TimeoutSec -gt 300) { throw 'Dependency timeout is outside the permitted range.' }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Path -TimeoutSec $TimeoutSec -ErrorAction Stop
    }
    if ((Get-FileHash -LiteralPath $Path -Algorithm $Algorithm).Hash -ne $Hash) {
        throw "Dependency checksum mismatch ($Algorithm)."
    }
}

function Expand-DDLoader([string]$Work, [string]$BepInExZip) {
    if ($BepInExZip -and -not (Test-Path -LiteralPath $BepInExZip -PathType Leaf)) { throw 'Supplied BepInEx archive is missing.' }
    $archive = Join-Path $Work $script:DDDependencies.BepInExName
    if ($BepInExZip) { Copy-Item -LiteralPath $BepInExZip -Destination $archive }
    Get-DDArchive $archive $script:DDDependencies.BepInExUrl $script:DDDependencies.BepInExHash SHA256
    $loader = Join-Path $Work 'loader'
    Expand-Archive -LiteralPath $archive -DestinationPath $loader
    $loader
}
