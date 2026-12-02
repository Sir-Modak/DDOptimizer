function Find-DDRoot {
    function Test-DDRoot([string]$Path) {
        if (-not $Path) { return $false }
        return (Test-Path -LiteralPath (Join-Path $Path 'Dynamic Dungeons Editor_Data\Managed\Assembly-CSharp.dll') -PathType Leaf)
    }
    function Get-VdfValue([string]$Content, [string]$Key) {
        $m = [regex]::Match($Content, '(?m)^\s*"' + [regex]::Escape($Key) + '"\s*"([^"\r\n]*)"')
        if ($m.Success) { return $m.Groups[1].Value.Replace('\\','\') }
        return $null
    }
    $root = $null
    $build = $null
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like '*Dynamic Dungeons*' })
    foreach ($p in $procs) {
        try { $candidate = Split-Path -Parent $p.Path; if (Test-DDRoot $candidate) { $root = $candidate; break } } catch {}
    }
    $steamRoots = @()
    foreach ($reg in @('HKCU:\Software\Valve\Steam','HKLM:\SOFTWARE\WOW6432Node\Valve\Steam','HKLM:\SOFTWARE\Valve\Steam')) {
        $item = Get-ItemProperty -LiteralPath $reg -ErrorAction SilentlyContinue
        if ($item) { $steamRoots += @($item.SteamPath, $item.InstallPath) }
    }
    if (${env:ProgramFiles(x86)}) { $steamRoots += (Join-Path ${env:ProgramFiles(x86)} 'Steam') }
    if ($env:ProgramFiles) { $steamRoots += (Join-Path $env:ProgramFiles 'Steam') }
    $libraries = @()
    foreach ($steam in @($steamRoots | Where-Object { $_ } | Select-Object -Unique)) {
        $libraries += $steam
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            $content = Get-Content -LiteralPath $vdf -Raw
            foreach ($m in [regex]::Matches($content, '(?m)^\s*"path"\s*"([^"\r\n]+)"')) { $libraries += $m.Groups[1].Value.Replace('\\','\') }
            foreach ($m in [regex]::Matches($content, '(?m)^\s*"\d+"\s*"([^"\r\n]+)"')) {
                $candidate = $m.Groups[1].Value.Replace('\\','\')
                if ([IO.Path]::IsPathRooted($candidate)) { $libraries += $candidate }
            }
        }
    }
    foreach ($lib in @($libraries | Where-Object { $_ } | Select-Object -Unique)) {
        $manifest = Join-Path $lib 'steamapps\appmanifest_1694430.acf'
        if (-not (Test-Path -LiteralPath $manifest)) { continue }
        $acf = Get-Content -LiteralPath $manifest -Raw
        $install = Get-VdfValue $acf 'installdir'
        if (-not $install) { continue }
        $candidate = Join-Path (Join-Path $lib 'steamapps\common') $install
        if ((Test-DDRoot $candidate) -and ((-not $root) -or ([IO.Path]::GetFullPath($candidate).TrimEnd('\') -eq [IO.Path]::GetFullPath($root).TrimEnd('\')))) {
            $root = $candidate; $build = Get-VdfValue $acf 'buildid'; break
        }
    }
    if (-not $root) {
        Add-Type -AssemblyName System.Windows.Forms
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = 'Select the Dynamic Dungeons Editor installation folder (not the asset folder).'
        $dialog.ShowNewFolderButton = $false
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $root = $dialog.SelectedPath }
        $dialog.Dispose()
    }
    if (-not (Test-DDRoot $root)) { throw 'Installation not found. In Steam use Manage > Browse local files, then select that folder.' }
    return (Get-Item -LiteralPath $root).FullName

}
