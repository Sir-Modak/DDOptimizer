[CmdletBinding()]
param([string]$GameRoot,[string]$DestinationDirectory,[string]$SessionDirectory,[switch]$SessionOnly)
$ErrorActionPreference='Stop'
$here=$PSScriptRoot
if(-not $here){$here=Split-Path -Parent $MyInvocation.MyCommand.Path}
. (Join-Path $here 'Common.ps1')
Assert-DDWindows
Add-Type -AssemblyName System.IO.Compression.FileSystem
if(-not $DestinationDirectory){$DestinationDirectory=[Environment]::GetFolderPath('DesktopDirectory')}
if(-not $SessionDirectory){$SessionDirectory=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DDOptimizer/SessionMonitor'}
if(-not [IO.Path]::IsPathRooted($DestinationDirectory) -or -not [IO.Path]::IsPathRooted($SessionDirectory)){throw 'collector-root-unavailable'}
Assert-DDDirectoryTree $DestinationDirectory
Assert-DDDirectoryTree $SessionDirectory
if(-not (Test-Path -LiteralPath $DestinationDirectory -PathType Container)){throw 'collector-destination-unavailable'}
$work=New-DDWorkDirectory
$archivePath=$null
$rows=[Collections.Generic.List[object]]::new()
function Copy-Snapshot([string]$Source,[string]$Name,[long]$Limit) {
    $record=[ordered]@{Name=$Name;State='absent';Bytes=0;Truncated=$false}
    try {
        $item=Get-Item -LiteralPath $Source -Force -ErrorAction Stop
        if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'collector-link'}
        Assert-DDDirectoryTree (Split-Path -Parent $item.FullName)
        $stream=[IO.File]::Open($item.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        try{
            $length=$stream.Length
            $count=[Math]::Min($length,$Limit)
            if($length -gt $count){$record.Truncated=$true;[void]$stream.Seek($length-$count,[IO.SeekOrigin]::Begin)}
            $target=Join-Path $work $Name
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            $out=[IO.File]::Open($target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            try{
                $buffer=[byte[]]::new(65536)
                $remaining=$count
                while($remaining -gt 0){
                    $n=$stream.Read($buffer,0,[int][Math]::Min($remaining,$buffer.Length))
                    if($n -le 0){break};$out.Write($buffer,0,$n);$remaining-=$n
                }
                $record.Bytes=$count-$remaining
                $record.State=if($remaining -eq 0){'copied'}else{'short-read'}
            }finally{$out.Dispose()}
        }finally{$stream.Dispose()}
    }catch [System.Management.Automation.ItemNotFoundException]{}catch{$record.State='unavailable'}
    $rows.Add([pscustomobject]$record)
    return $record.State -eq 'copied'
}
try{
    if(Test-Path -LiteralPath $SessionDirectory -PathType Container){
        foreach($file in @(Get-ChildItem -LiteralPath $SessionDirectory -File -Filter 'session-*.jsonl'|Where-Object {$_.Name -cmatch '^session-\d{8}T\d{9}Z-\d+-[a-f0-9]{12}\.jsonl$'})){
            if($file.Length -gt 4194304 -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)){continue}
            $name='sessions/'+$file.Name
            if(Copy-Snapshot $file.FullName $name 4194304){
                $copy=Join-Path $work $name
                $record=$rows[$rows.Count-1]
                try{
                    $raw=[IO.File]::ReadAllText($copy)
                    $firstEnd=$raw.IndexOf([char]10)
                    if($firstEnd -lt 0){throw 'partial-header'}
                    $header=$raw.Substring(0,$firstEnd)|ConvertFrom-Json
                    if($header.owner -cne 'DDOptimizer.SessionMonitor' -or $header.schema -ne 1 -or $header.kind -cne 'start' -or $header.session -cne $file.BaseName){throw 'foreign-header'}
                    $lastEnd=$raw.LastIndexOf([char]10)
                    $partial=$lastEnd -ne $raw.Length-1
                    $complete=$raw.Substring(0,$lastEnd)
                    $end=$complete.Substring($complete.LastIndexOf([char]10)+1)|ConvertFrom-Json
                    $record|Add-Member -NotePropertyName PartialTail -NotePropertyValue $partial
                    $record|Add-Member -NotePropertyName Termination -NotePropertyValue $(if($end.kind -ceq 'end' -and $end.session -ceq $header.session){$end.termination}else{'unknown'})
                }catch{
                    # Never package a foreign file masquerading under our name.
                    Remove-Item -LiteralPath $copy -Force
                    $record.State='unrecognized-or-incomplete-header'
                }
            }
        }
    }
    $version=[ordered]@{CollectedUtc=[DateTime]::UtcNow.ToString('O');SessionSchema=1;GameSHA256=$null;PluginSHA256=$null;SteamBuild=$null;Config=[ordered]@{};RawLegacyLogs=(-not $SessionOnly)}
    if(-not $SessionOnly){
        try{
            $game=Find-DDInstallation $GameRoot -AllowUnsupported
            $version.GameSHA256=$game.GameHash;$version.SteamBuild=$game.BuildId
            $plugin=Get-DDSafePath $game.Root $script:DDPlugin
            if(Test-Path -LiteralPath $plugin -PathType Leaf){$version.PluginSHA256=Get-DDHash $plugin}
            $cfg=Get-DDSafePath $game.Root 'BepInEx/config/org.ddoptimizer.core.cfg'
            if(Test-Path -LiteralPath $cfg -PathType Leaf){
                $section=''
                $allowed=@{General=@('Enabled');Thumbnails=@('ExperimentalReleaseCpuCopy','ExperimentalReleasePooledDecoder','ExperimentalDirectAllocation','MinimumEdgeToReleaseCpuCopy');Catalog=@('ExperimentalDeferredLayout','ExperimentalLazyVideoThumbnails');Performance=@('MaxFPS','OverrideVSync');Diagnostics=@('Enabled');SessionMonitor=@('Enabled')}
                foreach($line in [IO.File]::ReadLines($cfg)){
                    if($line -cmatch '^\s*\[([A-Za-z]+)\]\s*$'){$section=$Matches[1];continue}
                    if($allowed.ContainsKey($section) -and $line -cmatch '^\s*([A-Za-z]+)\s*=\s*(true|false|-?\d{1,8})\s*$' -and $Matches[1] -cin $allowed[$section]){
                        $version.Config[$section+'/'+$Matches[1]]=$Matches[2]
                    }
                }
            }
            [void](Copy-Snapshot (Get-DDSafePath $game.Root 'BepInEx/LogOutput.log') 'legacy/BepInEx.log' 67108864)
            [void](Copy-Snapshot (Get-DDSafePath $game.Root 'BepInEx/LogOutput.log.1') 'legacy/BepInEx-previous.log' 67108864)
            $metadata=[IO.File]::ReadAllLines((Get-DDSafePath $game.Root 'Dynamic Dungeons Editor_Data/app.info'))
            if($metadata.Length -ge 2 -and @($metadata[0..1]|Where-Object {$_ -cnotmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$'}).Count -eq 0){
                $local= [Environment]::GetFolderPath('LocalApplicationData')
                $data=Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
                Assert-DDDirectoryTree $data
                [void](Copy-Snapshot (Join-Path $data 'Player.log') 'legacy/Player.log' 67108864)
                [void](Copy-Snapshot (Join-Path $data 'Player-prev.log') 'legacy/Player-prev.log' 67108864)
            }
        }catch{$version.LegacyState='partially-unavailable'}
    }
    $version.Files=$rows.ToArray()
    $version|ConvertTo-Json -Depth 7|Set-Content -LiteralPath (Join-Path $work 'collection.json') -Encoding UTF8
    [IO.File]::WriteAllText((Join-Path $work 'README.txt'),'Local archive; no automatic upload. Legacy editor/loader logs may contain personal paths. Missing footer means unknown termination, not a confirmed crash. Partial last line is preserved and marked in collection.json. Legacy logs are limited to the last 64 MiB per file.')
    $archivePath=Join-Path $DestinationDirectory ('DDOptimizer-logs-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,8)+'.zip')
    $temp=Join-Path $DestinationDirectory ('.ddoptimizer-collect-'+[guid]::NewGuid().ToString('N')+'.zip')
    try{
        [IO.Compression.ZipFile]::CreateFromDirectory($work,$temp)
        [IO.File]::Move($temp,$archivePath)
    }finally{if(Test-Path -LiteralPath $temp -PathType Leaf){Remove-Item -LiteralPath $temp -Force}}
    Write-Host ('Local archive created: '+$archivePath)
}finally{Remove-Item -LiteralPath $work -Recurse -Force}
