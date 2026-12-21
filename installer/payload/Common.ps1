$ErrorActionPreference = 'Stop'
Import-Module Microsoft.PowerShell.Utility -Global -ErrorAction Stop
$dependencyPath = Join-Path $PSScriptRoot 'Dependencies.psd1'
$dependencyText = [IO.File]::ReadAllText($dependencyPath)
$dependencyRows = @([regex]::Matches($dependencyText, "(?m)^\s*([A-Za-z][A-Za-z0-9_]*)\s*=\s*'([^']*)'\s*$"))
$dependencyRemainder = [regex]::Replace($dependencyText, "(?m)^\s*([A-Za-z][A-Za-z0-9_]*)\s*=\s*'([^']*)'\s*$", '')
$dependencyRemainder = [regex]::Replace($dependencyRemainder, "[\s@{}]", '')
if ($dependencyRemainder.Length -ne 0 -or $dependencyRows.Count -ne 5) { throw 'Invalid installer dependency manifest.' }
$dependencies = @{}
foreach ($row in $dependencyRows) {
    if ($dependencies.ContainsKey($row.Groups[1].Value)) { throw 'Duplicate installer dependency.' }
    $dependencies[$row.Groups[1].Value] = $row.Groups[2].Value
}
if (@($dependencies.Keys | Where-Object { $_ -notin @('GameHash','BuildId','BepInExName','BepInExUrl','BepInExHash') }).Count -ne 0) {
    throw 'Unexpected installer dependency.'
}
$script:DDDependencies = [pscustomobject]$dependencies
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

function Get-DDStructuralInstallation([string]$Root, [string]$BuildId) {
    $root=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
    Assert-DDDirectoryTree $root
    $exe=Get-DDSafePath $root "$script:DDEditor.exe"
    if(-not(Test-Path -LiteralPath $exe -PathType Leaf)){throw 'Selected folder does not contain Dynamic Dungeons Editor.exe.'}
    $required=[ordered]@{
        'Assembly-CSharp.dll'='Assembly-CSharp'
        'UnityEngine.dll'='UnityEngine'
        'UnityEngine.CoreModule.dll'='UnityEngine.CoreModule'
        'UnityEngine.VideoModule.dll'='UnityEngine.VideoModule'
        'UnityEngine.UI.dll'='UnityEngine.UI'
        'UnityEngine.UIModule.dll'='UnityEngine.UIModule'
    }
    foreach($name in $required.Keys){
        $path=Get-DDSafePath $root "$script:DDManaged/$name"
        if(-not(Test-Path -LiteralPath $path -PathType Leaf)){throw ('Dynamic Dungeons Editor is incomplete: '+$name+' is missing.')}
        try{$identity=[Reflection.AssemblyName]::GetAssemblyName($path)}catch{throw ('Dynamic Dungeons Editor assembly is unreadable: '+$name+'.')}
        if($identity.Name -cne $required[$name]){throw ('Dynamic Dungeons Editor assembly identity mismatch: '+$name+'.')}
    }
    $assembly=Get-DDSafePath $root "$script:DDManaged/Assembly-CSharp.dll"
    $hash=Get-DDHash $assembly
    [pscustomobject]@{
        Root=$root;BuildId=$BuildId;Assembly=$assembly;Exe=$exe;GameHash=$hash
        VerifiedBaseline=($hash -ceq $script:DDDependencies.GameHash -and
            (-not $BuildId -or $BuildId -ceq $script:DDDependencies.BuildId))
    }
}

function Get-DDSteamBuildForRoot([string]$Root) {
    try {
        $root=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
        $common=Split-Path -Parent $root
        $steamApps=Split-Path -Parent $common
        if((Split-Path -Leaf $common) -ine 'common' -or (Split-Path -Leaf $steamApps) -ine 'steamapps'){return $null}
        $acf=Join-Path $steamApps 'appmanifest_1694430.acf'
        if(-not(Test-Path -LiteralPath $acf -PathType Leaf)){return $null}
        $manifest=[IO.File]::ReadAllText($acf)
        $folder=[regex]::Match($manifest,'(?m)^\s*"installdir"\s*"([^"\r\n]+)"').Groups[1].Value
        $appId=[regex]::Match($manifest,'(?m)^\s*"appid"\s*"(\d+)"').Groups[1].Value
        $build=[regex]::Match($manifest,'(?m)^\s*"buildid"\s*"(\d+)"').Groups[1].Value
        if($appId -ne '1694430' -or -not $folder){return $null}
        $candidate=[IO.Path]::GetFullPath((Join-Path $common $folder)).TrimEnd('\','/')
        if($candidate -ine $root){return $null}
        $build
    } catch { $null }
}

function Find-DDInstallation([string]$GameRoot, [switch]$AllowUnsupported) {
    Assert-DDWindows
    if($GameRoot){
        $requested=[IO.Path]::GetFullPath($GameRoot).TrimEnd('\','/')
        return Get-DDStructuralInstallation $requested (Get-DDSteamBuildForRoot $requested)
    }

    $steam=foreach($key in @('HKCU:/Software/Valve/Steam','HKLM:/SOFTWARE/WOW6432Node/Valve/Steam','HKLM:/SOFTWARE/Valve/Steam')){
        $entry=Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if($entry){
            foreach($name in @('SteamPath','InstallPath')){
                $property=$entry.PSObject.Properties[$name]
                if($property -and $property.Value){$property.Value}
            }
        }
    }
    $libraries=@(foreach($path in @($steam|Where-Object{$_}|Select-Object -Unique)){
        $path
        $vdf=Join-Path $path 'steamapps/libraryfolders.vdf'
        if(Test-Path -LiteralPath $vdf -PathType Leaf){
            foreach($match in [regex]::Matches([IO.File]::ReadAllText($vdf),'(?m)^\s*"(?:path|\d+)"\s*"([^"\r\n]+)"')){
                $library=$match.Groups[1].Value.Replace('\\','\')
                if([IO.Path]::IsPathRooted($library)){$library}
            }
        }
    })
    $matches=@(foreach($library in @($libraries|Where-Object{$_}|Select-Object -Unique)){
        $acf=Join-Path $library 'steamapps/appmanifest_1694430.acf'
        if(-not(Test-Path -LiteralPath $acf -PathType Leaf)){continue}
        try{
            $manifest=[IO.File]::ReadAllText($acf)
            $folder=[regex]::Match($manifest,'(?m)^\s*"installdir"\s*"([^"\r\n]+)"').Groups[1].Value
            $build=[regex]::Match($manifest,'(?m)^\s*"buildid"\s*"(\d+)"').Groups[1].Value
            $appId=[regex]::Match($manifest,'(?m)^\s*"appid"\s*"(\d+)"').Groups[1].Value
            if($appId -ne '1694430' -or $folder -notmatch '^[A-Za-z0-9_][A-Za-z0-9_. -]*$' -or $folder -match '[ .]$'){continue}
            $candidate=[IO.Path]::GetFullPath((Join-Path $library ('steamapps/common/'+$folder)))
            try{Get-DDStructuralInstallation $candidate $build}catch{continue}
        }catch{continue}
    })
    $matches=@($matches|Sort-Object -Property Root -Unique)
    if($matches.Count -ne 1){throw 'Expected one structurally valid Steam installation of Dynamic Dungeons Editor. Specify -GameRoot if several exist.'}
    $matches[0]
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

function Get-DDArchive([string]$Path, [string]$Url, [string]$Hash, [string]$Algorithm) {
    # GUI release payload is intentionally offline-only. Dependencies must be bundled.
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'Bundled dependency is missing. Offline installer cannot download files.'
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
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $loader)
    $loader
}
