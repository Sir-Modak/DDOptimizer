[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
# P7 only: no game discovery, builds, process launch, installation or profile writes.
try {
if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or
   $env:GITHUB_REF -cne 'refs/heads/codex/ddoptimizer-0.2.0' -or -not $env:DD_P5_TOKEN){throw 'p7-package-scope'}
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$ProgressPreference='SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$outer=Join-Path $RunDirectory 'source-artifact.zip'
$runtime='00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'
$sourceHash='23A82D34797F1875D4B9096B9D1C2340EB743BFD517329B623E70CFC7E991A3C'
$headers=@{Authorization='Bearer '+$env:DD_P5_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
try{
    Invoke-WebRequest -UseBasicParsing -Uri 'https://api.github.com/repos/Sir-Modak/DDOptimizer/actions/artifacts/16103792381/zip' -Headers $headers -OutFile $outer -TimeoutSec 60
}finally{$env:DD_P5_TOKEN=$null;$headers=$null}
function Hash([string]$p){(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash}
if((Hash $outer) -cne '6A6F9032A58384D590917624E0AF856D6EB11CDF014FC2EC04A392BBDCF79F3E'){throw 'p7-source-artifact-hash'}
$inner=Join-Path $RunDirectory 'source.zip'
$z=[IO.Compression.ZipFile]::OpenRead($outer)
try{
    $entries=@($z.Entries|Where-Object FullName -ceq 'DDOptimizer-0.2.0-P6-memory-candidate.zip')
    if($entries.Count -ne 1){throw 'p7-source-entry'}
    [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0],$inner,$false)
}finally{$z.Dispose()}
if((Hash $inner) -cne $sourceHash){throw 'p7-source-package-hash'}
$expected=@('Collect-DDOptimizer-Logs.cmd','Disable-DDOptimizer.cmd','Install-DDOptimizer.cmd','preset.json','README.txt','Restore-Previous-Config.cmd','Uninstall-DDOptimizer.cmd','Update-DDOptimizer.cmd','build/build.json','build/DDOptimizer.dll','scripts/Collect-Logs.ps1','scripts/Common.ps1','scripts/Dependencies.psd1','scripts/Deployment.ps1','scripts/Install-UserPreset.ps1','scripts/LoaderFiles.json','scripts/MonitorPackage.psd1','scripts/Restore-UserPreset.ps1','scripts/Test-PresetParser.ps1','scripts/Uninstall.ps1','scripts/Update-UserPreset.ps1','scripts/UserPreset.ps1')
$payload=Join-Path $RunDirectory 'payload'
[void][IO.Directory]::CreateDirectory($payload)
$sourceFiles=[ordered]@{}
$z=[IO.Compression.ZipFile]::OpenRead($inner)
try{
    if($z.Entries.Count -ne $expected.Count){throw 'p7-source-count'}
    foreach($e in $z.Entries){
        $n=$e.FullName.Replace('\','/')
        if($n -cnotin $expected -or $sourceFiles.Contains($n) -or $e.Length -gt 1048576){throw 'p7-source-path'}
        $p=Join-Path $payload $n
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $p))
        [IO.Compression.ZipFileExtensions]::ExtractToFile($e,$p,$false)
        $sourceFiles[$n]=Hash $p
    }
}finally{$z.Dispose()}
if($sourceFiles.Count -ne $expected.Count -or $sourceFiles['build/DDOptimizer.dll'] -cne $runtime){throw 'p7-runtime-identity'}
$b=Get-Content -LiteralPath (Join-Path $payload 'build/build.json') -Raw|ConvertFrom-Json
$preset=Get-Content -LiteralPath (Join-Path $payload 'preset.json') -Raw|ConvertFrom-Json
$dep=Import-PowerShellDataFile -LiteralPath (Join-Path $payload 'scripts/Dependencies.psd1')
$pin=Import-PowerShellDataFile -LiteralPath (Join-Path $payload 'scripts/MonitorPackage.psd1')
$loader=Get-Content -LiteralPath (Join-Path $payload 'scripts/LoaderFiles.json') -Raw|ConvertFrom-Json
if($b.Version -cne '0.2.0' -or $b.SteamBuildId -ne '26266074' -or $b.GameSHA256 -cne $dep.GameHash -or
   $dep.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or $dep.BuildId -ne $b.SteamBuildId -or
   $b.PluginSHA256 -cne $runtime -or $pin.PluginSHA256 -cne $runtime -or $preset.RuntimeSHA256 -cne $runtime -or
   $preset.MonitorEnabled -ne $true -or $preset.Diagnostics -ne $false -or $preset.MaxFPS -ne 0 -or $preset.OverrideVSync -ne $false -or
   $dep.BepInExHash -cne $b.BepInExSHA256 -or $dep.BepInExHash -cne 'F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7' -or
   $dep.BepInExName -cne 'BepInEx_win_x64_5.4.23.4.zip' -or
   $dep.BepInExUrl -cne 'https://github.com/BepInEx/BepInEx/releases/download/v5.4.23.4/BepInEx_win_x64_5.4.23.4.zip' -or
   @($loader.PSObject.Properties).Count -ne 15 -or @($loader.PSObject.Properties|Where-Object {$_.Value -cnotmatch '^[A-F0-9]{64}$'}).Count){throw 'p7-manifest-pins'}
# README is the only changed member. UTF-8 BOM/CRLF for Windows Notepad.
$doc=Join-Path (Split-Path -Parent $PSScriptRoot) 'docs/P7_USER_README_RU.txt'
$readme=[IO.File]::ReadAllText($doc).Replace("`r`n","`n").Replace("`n","`r`n")
[IO.File]::WriteAllText((Join-Path $payload 'README.txt'),$readme,[Text.UTF8Encoding]::new($true))
$zip=Join-Path $RunDirectory 'DDOptimizer-0.2.0.zip'
# Standard ZIP forward slash entry names. Preserve every executable byte.
$z=[IO.Compression.ZipFile]::Open($zip,[IO.Compression.ZipArchiveMode]::Create)
try{
    foreach($name in $expected|Sort-Object){
        $entry=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z,(Join-Path $payload $name),$name,[IO.Compression.CompressionLevel]::Optimal)
        # CreateEntryFromFile has already written the entry; do not mutate its timestamp.
    }
}finally{$z.Dispose()}
$z=[IO.Compression.ZipFile]::OpenRead($zip)
try{
    if($z.Entries.Count -ne $expected.Count){throw 'p7-final-count'}
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($e in $z.Entries){
        $name=$e.FullName
        if($name -cnotin $expected -or -not $seen.Add($name)){throw 'p7-final-path'}
        $stream=$e.Open();$sha=[Security.Cryptography.SHA256]::Create()
        try{$actual=[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','')}finally{$stream.Dispose();$sha.Dispose()}
        $wanted=if($name -ceq 'README.txt'){Hash (Join-Path $payload $name)}else{$sourceFiles[$name]}
        if($actual -cne $wanted){throw 'p7-final-content-hash'}
    }
}finally{$z.Dispose()}
$receipt=[ordered]@{Status='package-verified';Revision=$env:GITHUB_SHA;SourceArtifact=16103792381;SourceZIP=$sourceHash;ZIP=Hash $zip;Runtime=$runtime;Files=$expected.Count;Unchanged=$expected.Count-1;Changed='README.txt';RuntimeRebuilt=$false;EditorLaunched=$false;InstallationModified=$false}
$receipt|ConvertTo-Json -Compress|Write-Host
[IO.File]::Copy($zip,(Join-Path $PackageDirectory 'DDOptimizer-0.2.0.zip'),$false)

} catch {
    $reason=$_.Exception.Message
    if($reason -cnotmatch '^p7-[a-z-]+$'){$reason=$_.Exception.GetType().Name}
    [void][IO.Directory]::CreateDirectory($PackageDirectory)
    @{Status='package-failed';Reason=$reason;Revision=$env:GITHUB_SHA}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $PackageDirectory 'P7-failure.json') -Encoding UTF8
    throw 'p7-package-failed'
}
