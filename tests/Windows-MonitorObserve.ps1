[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
Assert-DDWindows
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$env:DD_P5_TOKEN=$null
$report=[ordered]@{Schema=1;Utc=[datetime]::UtcNow.ToString('O');Status='no-new-evidence';Installation='unavailable';SessionRoot='unknown';Sessions=@();Rejected=0;Unchanged=0;Legacy=@();Checkpoint=@();LegacyCheckpoint=@();ReadOnly=$true}
function Read-Bounded([string]$Path,[int]$Limit,[bool]$Tail=$false) {
    $item=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'unsafe-file'}
    Assert-DDDirectoryTree (Split-Path -Parent $Path)
    $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try{
        $len=$stream.Length
        if($len -gt $Limit -and -not $Tail){throw 'file-limit'}
        $count=[int][Math]::Min($len,$Limit)
        if($len -gt $count){[void]$stream.Seek($len-$count,[IO.SeekOrigin]::Begin)}
        $bytes=[byte[]]::new($count);$n=0
        while($n -lt $count){$k=$stream.Read($bytes,$n,$count-$n);if($k -le 0){break};$n+=$k}
        if($n -ne $count){throw 'short-read'}
        $sha=[Security.Cryptography.SHA256]::Create()
        try{$hash=[BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','')}finally{$sha.Dispose()}
        [pscustomobject]@{Text=[Text.UTF8Encoding]::new($false,(-not $Tail)).GetString($bytes);Hash=$hash;Length=$len;Truncated=$len -gt $count}
    }finally{$stream.Dispose()}
}
# Steam metadata only at fixed roots, no registry or process enumeration.
function Get-ObservedInstall {
    $roots=@(foreach($base in @([Environment]::GetEnvironmentVariable('ProgramFiles(x86)'),$env:ProgramFiles)){if($base){Join-Path $base 'Steam'}})
    if($env:DDOPTIMIZER_GAME_ROOT){$roots+=@(Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $env:DDOPTIMIZER_GAME_ROOT)))}
    $libs=@($roots)
    foreach($root in $roots){
        try{
            $vdf=Join-Path $root 'steamapps/libraryfolders.vdf'
            if(Test-Path -LiteralPath $vdf -PathType Leaf){
                foreach($m in [regex]::Matches((Read-Bounded $vdf 1048576).Text,'(?m)^\s*"path"\s*"([^"\r\n]+)"')){
                    $lib=$m.Groups[1].Value.Replace('\\','\')
                    if([IO.Path]::IsPathRooted($lib)){$libs+=@($lib)}
                }
            }
        }catch{}
    }
    $found=@(foreach($lib in @($libs|Select-Object -Unique)){
        try{
            $acf=Get-DDSafePath $lib 'steamapps/appmanifest_1694430.acf'
            if(-not(Test-Path -LiteralPath $acf -PathType Leaf)){continue}
            $raw=(Read-Bounded $acf 1048576).Text
            $folder=[regex]::Match($raw,'(?m)^\s*"installdir"\s*"([^"\r\n]+)"').Groups[1].Value
            $build=[regex]::Match($raw,'(?m)^\s*"buildid"\s*"(\d+)"').Groups[1].Value
            if($folder -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_. -]{0,80}$' -or $folder -match '[ .]$' -or $raw -notmatch '(?m)^\s*"appid"\s*"1694430"'){continue}
            $game=Get-DDSafePath $lib ('steamapps/common/'+$folder)
            $asm=Get-DDSafePath $game ($script:DDManaged+'/Assembly-CSharp.dll')
            if(Test-Path -LiteralPath $asm -PathType Leaf){[pscustomobject]@{Root=$game;Build=$build;Assembly=$asm}}
        }catch{}
    })
    if($found.Count -eq 1){return $found[0]}
}
function Test-Num($v,[double]$Max=1e12){return ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) -and $v -ge 0 -and $v -le $Max}
function Stats($Rows,[string]$Key){
    $arr=@($Rows|ForEach-Object{$_.$Key}|Where-Object {Test-Num $_}|Sort-Object)
    if(-not $arr.Count){return @{Valid=0;Median=$null;P95=$null;Max=$null}}
    $n=$arr.Count;$mid=[int][Math]::Floor($n/2)
    $median=if($n%2){$arr[$mid]}else{($arr[$mid-1]+$arr[$mid])/2.0}
    @{Valid=$n;Median=$median;P95=$arr[[Math]::Max(0,[int][Math]::Ceiling($n*.95)-1)];Max=$arr[-1]}
}
function Is-Utc($v){$dt=[datetimeoffset]::MinValue;return $v -is [string] -and $v -cmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,7})?(?:Z|\+00:00)$' -and [datetimeoffset]::TryParse($v,[ref]$dt)}
$checkpointPath=Join-Path $PSScriptRoot 'monitor-observed-checkpoint.json'
$previous=@{}
$legacyPrevious=@{}
if(Test-Path -LiteralPath $checkpointPath -PathType Leaf){
    foreach($c in @(Get-Content -LiteralPath $checkpointPath -Raw|ConvertFrom-Json)){
        if($c.Id -cmatch '^session-\d{8}T\d{9}Z-\d+-[a-f0-9]{12}$' -and $c.Hash -cmatch '^[A-F0-9]{64}$'){$previous[$c.Id]=$c}
    }
}
$legacyPath=Join-Path $PSScriptRoot 'monitor-legacy-checkpoint.json'
if(Test-Path -LiteralPath $legacyPath -PathType Leaf){foreach($c in @(Get-Content -LiteralPath $legacyPath -Raw|ConvertFrom-Json)){if($c.Source -cin @('BepInEx/LogOutput.log','BepInEx/LogOutput.log.1') -and $c.SHA256 -cmatch '^[A-F0-9]{64}$'){$legacyPrevious[$c.Source]=$c}}}
$game=Get-ObservedInstall
if($game){
    try{
        $report.GameSHA256=Get-DDHash $game.Assembly;$report.SteamBuild=$game.Build
        $plugin=Get-DDSafePath $game.Root $script:DDPlugin
        $report.PluginSHA256=if(Test-Path -LiteralPath $plugin -PathType Leaf){Get-DDHash $plugin}else{'absent'}
        if(Test-Path -LiteralPath $plugin -PathType Leaf){$pi=Get-Item -LiteralPath $plugin;$report.PluginCreationUtc=$pi.CreationTimeUtc.ToString('O');$report.PluginWriteUtc=$pi.LastWriteTimeUtc.ToString('O')}
        $jp=Get-DDSafePath $game.Root $script:DDJournal
        if(Test-Path -LiteralPath $jp -PathType Leaf){$ji=Get-Item -LiteralPath $jp;$report.InstallJournalWriteUtc=$ji.LastWriteTimeUtc.ToString('O');try{$jr=(Read-Bounded $jp 65536).Text|ConvertFrom-Json;if($jr.PluginSHA256 -cmatch '^[A-F0-9]{64}$'){$report.JournalPluginSHA256=$jr.PluginSHA256}}catch{}}
        $report.Installation=switch($report.PluginSHA256){'00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'{'P6-memory-fix'};'66B51AC54E8ABB3C0D5BFDEC905731071C16149A472327FDD85871D03BB4D1B3'{'P5.M'};'C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206'{'P5.0'};'absent'{'absent'};default{'unknown'}}
        $cfg=Get-DDSafePath $game.Root 'BepInEx/config/org.ddoptimizer.core.cfg'
        $report.Config=[ordered]@{}
        if(Test-Path -LiteralPath $cfg -PathType Leaf){
            $section='';$allowed=@{General=@('Enabled');Thumbnails=@('ExperimentalReleaseCpuCopy','ExperimentalReleasePooledDecoder','ExperimentalDirectAllocation','MinimumEdgeToReleaseCpuCopy');Catalog=@('ExperimentalDeferredLayout','ExperimentalLazyVideoThumbnails');Performance=@('MaxFPS','OverrideVSync');Diagnostics=@('Enabled');SessionMonitor=@('Enabled')}
            foreach($line in ((Read-Bounded $cfg 1048576).Text -split '\r?\n')){
                if($line -cmatch '^\s*\[([A-Za-z]+)\]\s*$'){$section=$Matches[1];continue}
                if($allowed.ContainsKey($section) -and $line -cmatch '^\s*([A-Za-z]+)\s*=\s*(true|false|-?\d{1,8})\s*$' -and $Matches[1] -cin $allowed[$section]){$report.Config[$section+'/'+$Matches[1]]=$Matches[2]}
            }
        }
        foreach($relative in @('BepInEx/LogOutput.log','BepInEx/LogOutput.log.1')){
            try{
                $path=Get-DDSafePath $game.Root $relative
                if(-not(Test-Path -LiteralPath $path -PathType Leaf)){continue}
                $item=Get-Item -LiteralPath $path
                $stamp=$item.LastWriteTimeUtc.ToString('O');$bytes=$item.Length
                $prev=$legacyPrevious[$relative]
                if($prev -and $prev.LastWriteUtc -ceq $stamp -and $prev.Bytes -eq $bytes){$report.LegacyCheckpoint+=@($prev);$report.Legacy+=@(@{Source=$relative;Status='unchanged';LastWriteUtc=$stamp;SHA256=$prev.SHA256});continue}
                $log=Read-Bounded $path 1048576 $true
                $report.LegacyCheckpoint+=@(@{Source=$relative;SHA256=$log.Hash;LastWriteUtc=$stamp;Bytes=$bytes})
                if($prev -and $prev.SHA256 -ceq $log.Hash){$report.Legacy+=@(@{Source=$relative;Status='unchanged';LastWriteUtc=$stamp;SHA256=$log.Hash});continue}
                $counts=[ordered]@{}
                $patterns=@{'monitor-stopped'='Local session monitor stopped';'monitor-unavailable'='Session monitor unavailable';'preview-active'='Video preview patch: active';'preview-rejected'='Video preview patch rejected';'layout-failed'='Catalog layout installation failed';'lazy-failed'='Catalog lazy installation failed';'cursor-inaccessible'='Failed to set the cursor because the specified texture.*was not CPU accessible';'init-failed'='DDOptimizer initialization failed'}
                foreach($pattern in $patterns.GetEnumerator()){$counts[$pattern.Key]=[regex]::Matches($log.Text,$pattern.Value).Count}
                $report.Legacy+=@(@{Source=$relative;Status='changed';LastWriteUtc=$stamp;SHA256=$log.Hash;TailOnly=$log.Truncated;Counts=$counts})
            }catch{}
        }
    }catch{$report.Installation='unavailable'}
}
try{
    $root=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DDOptimizer/SessionMonitor'
    Assert-DDDirectoryTree $root
    if(-not(Test-Path -LiteralPath $root -PathType Container)){$report.SessionRoot='absent';return}
    $report.SessionRoot='present'
    $files=@(Get-ChildItem -LiteralPath $root -File -Filter 'session-*.jsonl'|Where-Object Name -cmatch '^session-\d{8}T\d{9}Z-\d+-[a-f0-9]{12}\.jsonl$'|Sort-Object Name|Select-Object -Last 10)
    foreach($file in $files){
        try{
            $id=$file.BaseName
            $stamp=$file.LastWriteTimeUtc.ToString('O');$bytes=$file.Length
            if($previous.ContainsKey($id) -and $previous[$id].FileBytes -eq $bytes -and $previous[$id].LastWriteUtc -ceq $stamp){$report.Unchanged++;$report.Checkpoint+=@($previous[$id]);continue}
            $snap=Read-Bounded $file.FullName 4194304
            if($previous.ContainsKey($id) -and $previous[$id].Hash -ceq $snap.Hash){$report.Unchanged++;$report.Checkpoint+=@($previous[$id]);continue}
            $last=$snap.Text.LastIndexOf([char]10)
            if($last -lt 0){throw 'incomplete-header'}
            $lines=$snap.Text.Substring(0,$last).Split([char]10)
            if($lines.Count -gt 5000){throw 'row-limit'}
            $h=$lines[0]|ConvertFrom-Json
            if($h.schema -ne 1 -or $h.kind -cne 'start' -or $h.owner -cne 'DDOptimizer.SessionMonitor' -or $h.session -cne $id -or $h.pluginSHA256 -cnotmatch '^[A-F0-9]{64}$' -or $h.gameSHA256 -cnotmatch '^[A-F0-9]{64}$' -or -not(Is-Utc $h.utc) -or $h.periodSeconds -ne 10 -or -not(Test-Num $h.pid 2147483647) -or -not(Test-Num $h.logicalProcessors 1024)){throw 'header'}
            $rows=[Collections.Generic.List[object]]::new()
            $seq=0;$elapsed=0.0;$gaps=0;$missed=0;$footer='unknown';$invalid=0
            $fields=@('privateMiB','workingSetMiB','cpuPercent','dedicatedMiB','sharedMiB','unityFps','samplerCpuPercent','mainCaptureMs','samplerMsBeforeWrite','previousWriteMs','systemAvailableMiB','systemCpuPercent','intervalSeconds','elapsedSeconds')
            $states=@('active','disabled','fallback','rejected','unsupported')
            $config=[ordered]@{}
            foreach($key in @('enabled','monitor','diagnostics','cpuCopy','decoder','direct','lazy','layout','overrideVSync')){if($h.config.$key -is [bool]){$config[$key]=$h.config.$key}}
            foreach($key in @('edge','maxFPS')){if($h.config.$key -is [int]){$config[$key]=$h.config.$key}}
            for($i=1;$i -lt $lines.Count;$i++){
                $v=$lines[$i]|ConvertFrom-Json
                if($v.schema -ne 1 -or $v.owner -cne $h.owner -or $v.session -cne $id -or $v.pid -ne $h.pid -or -not(Is-Utc $v.utc)){throw 'identity'}
                if($v.kind -ceq 'end'){
                    if($i -ne $lines.Count-1){throw 'footer-order'}
                    if($v.termination -cin @('quit-notified','component-stopped','quota','stopped','io-or-sampler-error','storage-quota-or-conflict')){$footer=$v.termination}
                    continue
                }
                if($v.kind -cne 'sample' -or -not(Test-Num $v.seq 10000000) -or $v.seq -le $seq -or -not(Test-Num $v.elapsedSeconds) -or $v.elapsedSeconds -le $elapsed -or -not(Test-Num $v.intervalSeconds) -or $v.intervalSeconds -le 0){throw 'sequence'}
                $gaps+=$v.seq-$seq-1;$seq=$v.seq;$elapsed=$v.elapsedSeconds
                $missed+=[Math]::Max(0,[Math]::Round($v.intervalSeconds/10)-1)
                $row=[ordered]@{Seq=$seq;Utc=$v.utc;GPUValid=$v.gpuValid -eq $true;UnityFresh=$v.unityFresh -eq $true}
                foreach($key in $fields){
                    $val=$v.$key
                    if($null -eq $val){$row[$key]=$null;continue}
                    $max=if($key -match 'Percent$'){100}else{1e12}
                    if(-not(Test-Num $val $max) -or ($key -in @('privateMiB','workingSetMiB') -and $val -le 0)){$invalid++;$row[$key]=$null}else{$row[$key]=$val}
                }
                $row.MemoryReason=if($null -ne $row.privateMiB -and $null -ne $row.workingSetMiB){'ok'}elseif($v.memoryReason -cin @('counter-unavailable','invalid-zero')){$v.memoryReason}elseif($v.privateMiB -eq 0 -or $v.workingSetMiB -eq 0){'invalid-zero'}else{'unavailable'}
                $row.MemorySource=if($v.memorySource -ceq 'PSAPI'){'PSAPI'}else{'legacy'}
                if(-not $row.GPUValid){$row.dedicatedMiB=$null;$row.sharedMiB=$null}
                elseif($null -eq $row.dedicatedMiB -or $null -eq $row.sharedMiB -or $v.gpuInstances -lt 1 -or $v.gpuSource -cne 'PDH'){$row.GPUValid=$false;$row.dedicatedMiB=$null;$row.sharedMiB=$null;$invalid++}
                if(-not $row.UnityFresh){$row.unityFps=$null;$row.mainCaptureMs=$null}
                $u=[ordered]@{}
                if($row.UnityFresh){
                    foreach($key in @('cpuCopy','decoder','direct','lazy','layout')){if($v.unity.$key -cin $states){$u[$key]=$v.unity.$key}}
                    foreach($key in @('released','decoderReleased','directAllocations','deferred','started','completed','cancelled','failed','pending','waiting','evicted','refreshFailures','layoutCalls','layoutQueued','frameCount','vSync')){if(Test-Num $v.unity.$key){$u[$key]=$v.unity.$key}}
                    foreach($key in @('capApplied','focused')){if($v.unity.$key -is [bool]){$u[$key]=$v.unity.$key}}
                    if($v.unity.targetFPS -is [int]){$u.targetFPS=$v.unity.targetFPS}
                }
                $row.Unity=$u
                $row.GPUReason=if($v.gpuReason -cin @('ok','counter-exception','counter-null','pdh-still-pending','pdh-timeout','session-stopping','query-unavailable','counter-missing','pdh-unavailable','counter-read-failed','instance-missing','instance-mismatch-or-invalid','counter-overflow','collect-failed')){$v.gpuReason}else{'unavailable'}
                $row.UnityReason=if($v.unityReason -cin @('ok','no-fresh-main-thread-snapshot','first-frame-delta')){$v.unityReason}else{'unavailable'}
                $rows.Add([pscustomobject]$row)
            }
            $all=$rows.ToArray();$stats=[ordered]@{}
            foreach($key in $fields|Where-Object {$_ -notin @('elapsedSeconds','intervalSeconds')}){$stats[$key]=Stats $all $key}
            $weighted=@($all|Where-Object {$null -ne $_.samplerCpuPercent})
            $avg=if($weighted.Count){($weighted|ForEach-Object {$_.samplerCpuPercent*$_.intervalSeconds}|Measure-Object -Sum).Sum/($weighted|Measure-Object intervalSeconds -Sum).Sum}else{$null}
            $new=@($all|Where-Object {!$previous.ContainsKey($id) -or $_.Seq -gt $previous[$id].LastSeq})
            $report.Sessions+=@([ordered]@{Id=$id;Hash=$snap.Hash;PluginSHA256=$h.pluginSHA256;GameSHA256=$h.gameSHA256;StartUtc=$h.utc;Config=$config;LogicalProcessors=$h.logicalProcessors;PeriodSeconds=10;GPUsource='PDH-WDDM';FPSSemantics='Unity-frameCount';DurationSeconds=$elapsed;Samples=$all.Count;NewSamples=$new.Count;SequenceGaps=$gaps;ApproxMissedIntervals=$missed;InvalidFields=$invalid;PartialTail=$last -ne $snap.Text.Length-1;Footer=$footer;WeightedSamplerCPU=$avg;Statistics=$stats;NewRecords=$new})
            $report.Checkpoint+=@(@{Id=$id;Hash=$snap.Hash;LastSeq=$seq;FileBytes=$snap.Length;LastWriteUtc=$stamp})
        }catch{$report.Rejected++}
    }
    if($report.Sessions.Count){$report.Status='observed'}elseif($report.Rejected){$report.Status='unavailable-or-invalid'}
}finally{
    $report|ConvertTo-Json -Depth 12 -Compress|Set-Content -LiteralPath (Join-Path $PackageDirectory 'operational-evidence.json') -Encoding UTF8
}

# P6: collect new evidence only, with existing checkpoint.

# P6 final collection: unchanged sessions and legacy logs are skipped.
