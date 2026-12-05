# P5.1 diagnostic transport. Fixed names, ASCII schemas, bounded size.
$script:DDResidualNames=@('catalog-before','catalog-after','static-initial','animated-1','static-return-1','animated-2','static-return-2','static-terminal')
function Test-DDResidualText([string]$Text,[string]$Name) {
    $lines=@($Text -split '\r?\n' | Where-Object {$_ -ne ''})
    if($lines.Count -lt 3 -or $lines.Count -gt 100000){throw 'residual-line-count'}
    $counts=@{M=0;T=0;S=0;A=0;P=0;V=0;E=0;Z=0}
    $columns=@{M=37;T=15;S=4;A=15;P=10;V=10;E=8;Z=7}
    $ids=@{T=[Collections.Generic.HashSet[string]]::new();S=[Collections.Generic.HashSet[string]]::new();P=[Collections.Generic.HashSet[string]]::new();V=[Collections.Generic.HashSet[string]]::new()}
    foreach($line in $lines){
        if($line.Length -gt 1500){throw 'residual-line-length'}
        if($line -cnotmatch '^[A-Za-z0-9_.:+|\t-]+
        $p=$line.Split([char]9);$kind=$p[0]
        if(-not $counts.ContainsKey($kind) -or $p.Count -ne $columns[$kind]){throw 'residual-columns'}
        $counts[$kind]++
        if($ids.ContainsKey($kind) -and (-not $ids[$kind].Add($p[1]) -or $p[1] -cnotmatch '^-?\d+$')){throw 'residual-duplicate-id'}
        if($kind -eq 'M' -and ($p[1] -cne $Name -or $p[3] -cnotmatch '^[01]$' -or $p[15] -cnotmatch '^[A-F0-9]{64}\|\d+\|\d+\|\d+$')){throw 'residual-metadata'}
    }
    if($counts.M -ne 1 -or $counts.Z -ne 1 -or -not $lines[0].StartsWith('M'+[char]9) -or -not $lines[-1].StartsWith('Z'+[char]9)){throw 'residual-boundaries'}
    $end=$lines[-1].Split([char]9)
    $kinds=@('T','S','A','P','V')
    for($i=0;$i -lt $kinds.Count;$i++){if([int]$end[$i+2] -ne $counts[$kinds[$i]]){throw 'residual-count-mismatch'}}
    $meta=$lines[0].Split([char]9)
    [pscustomobject]@{Name=$Name;Settled=$meta[3] -eq '1';TextureCount=$counts.T;SpriteCount=$counts.S;VideoCount=$counts.V;SnapshotMs=[double]::Parse($end[1],[Globalization.CultureInfo]::InvariantCulture);Frames=[int]$meta[19];Props=[int]$meta[13];SceneVideos=[int]$meta[14]}
}
function Receive-DDResidual([string]$Directory,[string]$Destination,$Observation,[datetime]$After,$Installation,[int]$Session) {
    # Never sample a foreign process. Existing launch observation pins exact
    # installation, session, start time and scenario token.
    if(-not $Observation.Handle -or $Observation.Exited -or $Observation.ForeignObserved -or $Observation.IdentityUnknown){return}
    $p=$Observation.Handle
    if($p.Path -ne $Installation.Exe -or $p.SessionId -ne $Session -or $p.StartTime.ToUniversalTime() -lt $After){throw 'residual-process-identity'}
    foreach($name in $script:DDResidualNames){
        foreach($when in @('pre','post')){
            $prefix='residual-'+$name+'-'+$when
            $signal=Join-Path $Directory $prefix
            $ack=Join-Path $Directory ($prefix+'-ack')
            if(-not (Test-Path -LiteralPath $signal -PathType Leaf) -or (Test-Path -LiteralPath $ack)){continue}
            $request=[IO.File]::ReadAllText($signal)
            $stamp=[datetime]::ParseExact($request,'O',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            if($stamp -lt $After -or $stamp -gt [datetime]::UtcNow.AddSeconds(1)){throw 'residual-time-identity'}
            $before=[datetime]::UtcNow
            $p.Refresh()
            $private=$p.PrivateMemorySize64;$ws=$p.WorkingSet64;$cpu=$p.TotalProcessorTime.TotalSeconds
            $gpu=Get-DDGpuSample $p.Id
            $sample=[ordered]@{Name=$name;When=$when;RequestUtc=$request;SampleStartUtc=$before.ToString('O');SampleEndUtc=[datetime]::UtcNow.ToString('O');PrivateMiB=$private/1MB;WorkingSetMiB=$ws/1MB;ProcessCpuSeconds=$cpu;LogicalProcessors=[Environment]::ProcessorCount;GPUDedicatedMiB=$gpu.Dedicated;GPUSharedMiB=$gpu.Shared;GPUSource=$gpu.Source;GPUValid=$gpu.Valid;SystemCPU='unavailable';SystemAvailableMiB='unavailable'}
            if($when -eq 'post'){
                $source=Join-Path $Directory ('residual-'+$name+'.tsv')
                if(-not (Test-Path -LiteralPath $source -PathType Leaf) -or (Get-Item -LiteralPath $source).Length -gt 12000000){throw 'residual-file-bound'}
                $raw=[IO.File]::ReadAllText($source)
                $summary=Test-DDResidualText $raw $name
                [IO.File]::Copy($source,(Join-Path $Destination ('residual-'+$name+'.tsv')),$false)
                $sample.Inventory=$summary
                $sample.InventorySHA256=Get-DDHash $source
            }
            $sample|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $Destination ($prefix+'.json')) -Encoding UTF8
            [IO.File]::WriteAllText($ack,'ack')
        }
    }
}
function Get-DDResidualCompletion([string]$Directory) {
    $issues=@()
    foreach($name in $script:DDResidualNames){
        $pre=Join-Path $Directory ('residual-'+$name+'-pre.json')
        $post=Join-Path $Directory ('residual-'+$name+'-post.json')
        if(-not (Test-Path -LiteralPath $pre) -or -not (Test-Path -LiteralPath $post)){$issues+=('missing-'+$name);continue}
        $r=Get-Content -LiteralPath $post -Raw|ConvertFrom-Json
        if(-not $r.Inventory.Settled){$issues+=('unsettled-'+$name)}
        if($r.Inventory.Frames -le 0){$issues+=('no-render-'+$name)}
        $expected=if($name.StartsWith('animated')){11}else{3}
        $videos=if($name.StartsWith('animated')){8}else{0}
        if($r.Inventory.Props -ne $expected -or $r.Inventory.SceneVideos -ne $videos){$issues+=('wrong-scene-'+$name)}
    }
    [pscustomobject]@{Status=if($issues.Count){'partial'}else{'observed'};Issues=$issues;BoundaryCount=$script:DDResidualNames.Count}
}
){
            $invalid=[regex]::Match($line,'[^A-Za-z0-9_.:+|\t-]')
            $kind=if($line[0] -cmatch '^[MTSAPVEZ]
        $p=$line.Split([char]9);$kind=$p[0]
        if(-not $counts.ContainsKey($kind) -or $p.Count -ne $columns[$kind]){throw 'residual-columns'}
        $counts[$kind]++
        if($ids.ContainsKey($kind) -and (-not $ids[$kind].Add($p[1]) -or $p[1] -cnotmatch '^-?\d+$')){throw 'residual-duplicate-id'}
        if($kind -eq 'M' -and ($p[1] -cne $Name -or $p[3] -cnotmatch '^[01]$' -or $p[15] -cnotmatch '^[A-F0-9]{64}\|\d+\|\d+\|\d+$')){throw 'residual-metadata'}
    }
    if($counts.M -ne 1 -or $counts.Z -ne 1 -or -not $lines[0].StartsWith('M'+[char]9) -or -not $lines[-1].StartsWith('Z'+[char]9)){throw 'residual-boundaries'}
    $end=$lines[-1].Split([char]9)
    $kinds=@('T','S','A','P','V')
    for($i=0;$i -lt $kinds.Count;$i++){if([int]$end[$i+2] -ne $counts[$kinds[$i]]){throw 'residual-count-mismatch'}}
    $meta=$lines[0].Split([char]9)
    [pscustomobject]@{Name=$Name;Settled=$meta[3] -eq '1';TextureCount=$counts.T;SpriteCount=$counts.S;VideoCount=$counts.V;SnapshotMs=[double]::Parse($end[1],[Globalization.CultureInfo]::InvariantCulture);Frames=[int]$meta[19];Props=[int]$meta[13];SceneVideos=[int]$meta[14]}
}
function Receive-DDResidual([string]$Directory,[string]$Destination,$Observation,[datetime]$After,$Installation,[int]$Session) {
    # Never sample a foreign process. Existing launch observation pins exact
    # installation, session, start time and scenario token.
    if(-not $Observation.Handle -or $Observation.Exited -or $Observation.ForeignObserved -or $Observation.IdentityUnknown){return}
    $p=$Observation.Handle
    if($p.Path -ne $Installation.Exe -or $p.SessionId -ne $Session -or $p.StartTime.ToUniversalTime() -lt $After){throw 'residual-process-identity'}
    foreach($name in $script:DDResidualNames){
        foreach($when in @('pre','post')){
            $prefix='residual-'+$name+'-'+$when
            $signal=Join-Path $Directory $prefix
            $ack=Join-Path $Directory ($prefix+'-ack')
            if(-not (Test-Path -LiteralPath $signal -PathType Leaf) -or (Test-Path -LiteralPath $ack)){continue}
            $request=[IO.File]::ReadAllText($signal)
            $stamp=[datetime]::ParseExact($request,'O',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            if($stamp -lt $After -or $stamp -gt [datetime]::UtcNow.AddSeconds(1)){throw 'residual-time-identity'}
            $before=[datetime]::UtcNow
            $p.Refresh()
            $private=$p.PrivateMemorySize64;$ws=$p.WorkingSet64;$cpu=$p.TotalProcessorTime.TotalSeconds
            $gpu=Get-DDGpuSample $p.Id
            $sample=[ordered]@{Name=$name;When=$when;RequestUtc=$request;SampleStartUtc=$before.ToString('O');SampleEndUtc=[datetime]::UtcNow.ToString('O');PrivateMiB=$private/1MB;WorkingSetMiB=$ws/1MB;ProcessCpuSeconds=$cpu;LogicalProcessors=[Environment]::ProcessorCount;GPUDedicatedMiB=$gpu.Dedicated;GPUSharedMiB=$gpu.Shared;GPUSource=$gpu.Source;GPUValid=$gpu.Valid;SystemCPU='unavailable';SystemAvailableMiB='unavailable'}
            if($when -eq 'post'){
                $source=Join-Path $Directory ('residual-'+$name+'.tsv')
                if(-not (Test-Path -LiteralPath $source -PathType Leaf) -or (Get-Item -LiteralPath $source).Length -gt 12000000){throw 'residual-file-bound'}
                $raw=[IO.File]::ReadAllText($source)
                $summary=Test-DDResidualText $raw $name
                [IO.File]::Copy($source,(Join-Path $Destination ('residual-'+$name+'.tsv')),$false)
                $sample.Inventory=$summary
                $sample.InventorySHA256=Get-DDHash $source
            }
            $sample|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $Destination ($prefix+'.json')) -Encoding UTF8
            [IO.File]::WriteAllText($ack,'ack')
        }
    }
}
function Get-DDResidualCompletion([string]$Directory) {
    $issues=@()
    foreach($name in $script:DDResidualNames){
        $pre=Join-Path $Directory ('residual-'+$name+'-pre.json')
        $post=Join-Path $Directory ('residual-'+$name+'-post.json')
        if(-not (Test-Path -LiteralPath $pre) -or -not (Test-Path -LiteralPath $post)){$issues+=('missing-'+$name);continue}
        $r=Get-Content -LiteralPath $post -Raw|ConvertFrom-Json
        if(-not $r.Inventory.Settled){$issues+=('unsettled-'+$name)}
        if($r.Inventory.Frames -le 0){$issues+=('no-render-'+$name)}
        $expected=if($name.StartsWith('animated')){11}else{3}
        $videos=if($name.StartsWith('animated')){8}else{0}
        if($r.Inventory.Props -ne $expected -or $r.Inventory.SceneVideos -ne $videos){$issues+=('wrong-scene-'+$name)}
    }
    [pscustomobject]@{Status=if($issues.Count){'partial'}else{'observed'};Issues=$issues;BoundaryCount=$script:DDResidualNames.Count}
}
){[string]$line[0]}else{'unknown'}
            throw ('residual-unsafe-line-'+$kind+'-code-'+[int][char]$invalid.Value[0]+'-at-'+$invalid.Index)
        }
        $p=$line.Split([char]9);$kind=$p[0]
        if(-not $counts.ContainsKey($kind) -or $p.Count -ne $columns[$kind]){throw 'residual-columns'}
        $counts[$kind]++
        if($ids.ContainsKey($kind) -and (-not $ids[$kind].Add($p[1]) -or $p[1] -cnotmatch '^-?\d+$')){throw 'residual-duplicate-id'}
        if($kind -eq 'M' -and ($p[1] -cne $Name -or $p[3] -cnotmatch '^[01]$' -or $p[15] -cnotmatch '^[A-F0-9]{64}\|\d+\|\d+\|\d+$')){throw 'residual-metadata'}
    }
    if($counts.M -ne 1 -or $counts.Z -ne 1 -or -not $lines[0].StartsWith('M'+[char]9) -or -not $lines[-1].StartsWith('Z'+[char]9)){throw 'residual-boundaries'}
    $end=$lines[-1].Split([char]9)
    $kinds=@('T','S','A','P','V')
    for($i=0;$i -lt $kinds.Count;$i++){if([int]$end[$i+2] -ne $counts[$kinds[$i]]){throw 'residual-count-mismatch'}}
    $meta=$lines[0].Split([char]9)
    [pscustomobject]@{Name=$Name;Settled=$meta[3] -eq '1';TextureCount=$counts.T;SpriteCount=$counts.S;VideoCount=$counts.V;SnapshotMs=[double]::Parse($end[1],[Globalization.CultureInfo]::InvariantCulture);Frames=[int]$meta[19];Props=[int]$meta[13];SceneVideos=[int]$meta[14]}
}
function Receive-DDResidual([string]$Directory,[string]$Destination,$Observation,[datetime]$After,$Installation,[int]$Session) {
    # Never sample a foreign process. Existing launch observation pins exact
    # installation, session, start time and scenario token.
    if(-not $Observation.Handle -or $Observation.Exited -or $Observation.ForeignObserved -or $Observation.IdentityUnknown){return}
    $p=$Observation.Handle
    if($p.Path -ne $Installation.Exe -or $p.SessionId -ne $Session -or $p.StartTime.ToUniversalTime() -lt $After){throw 'residual-process-identity'}
    foreach($name in $script:DDResidualNames){
        foreach($when in @('pre','post')){
            $prefix='residual-'+$name+'-'+$when
            $signal=Join-Path $Directory $prefix
            $ack=Join-Path $Directory ($prefix+'-ack')
            if(-not (Test-Path -LiteralPath $signal -PathType Leaf) -or (Test-Path -LiteralPath $ack)){continue}
            $request=[IO.File]::ReadAllText($signal)
            $stamp=[datetime]::ParseExact($request,'O',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            if($stamp -lt $After -or $stamp -gt [datetime]::UtcNow.AddSeconds(1)){throw 'residual-time-identity'}
            $before=[datetime]::UtcNow
            $p.Refresh()
            $private=$p.PrivateMemorySize64;$ws=$p.WorkingSet64;$cpu=$p.TotalProcessorTime.TotalSeconds
            $gpu=Get-DDGpuSample $p.Id
            $sample=[ordered]@{Name=$name;When=$when;RequestUtc=$request;SampleStartUtc=$before.ToString('O');SampleEndUtc=[datetime]::UtcNow.ToString('O');PrivateMiB=$private/1MB;WorkingSetMiB=$ws/1MB;ProcessCpuSeconds=$cpu;LogicalProcessors=[Environment]::ProcessorCount;GPUDedicatedMiB=$gpu.Dedicated;GPUSharedMiB=$gpu.Shared;GPUSource=$gpu.Source;GPUValid=$gpu.Valid;SystemCPU='unavailable';SystemAvailableMiB='unavailable'}
            if($when -eq 'post'){
                $source=Join-Path $Directory ('residual-'+$name+'.tsv')
                if(-not (Test-Path -LiteralPath $source -PathType Leaf) -or (Get-Item -LiteralPath $source).Length -gt 12000000){throw 'residual-file-bound'}
                $raw=[IO.File]::ReadAllText($source)
                $summary=Test-DDResidualText $raw $name
                [IO.File]::Copy($source,(Join-Path $Destination ('residual-'+$name+'.tsv')),$false)
                $sample.Inventory=$summary
                $sample.InventorySHA256=Get-DDHash $source
            }
            $sample|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $Destination ($prefix+'.json')) -Encoding UTF8
            [IO.File]::WriteAllText($ack,'ack')
        }
    }
}
function Get-DDResidualCompletion([string]$Directory) {
    $issues=@()
    foreach($name in $script:DDResidualNames){
        $pre=Join-Path $Directory ('residual-'+$name+'-pre.json')
        $post=Join-Path $Directory ('residual-'+$name+'-post.json')
        if(-not (Test-Path -LiteralPath $pre) -or -not (Test-Path -LiteralPath $post)){$issues+=('missing-'+$name);continue}
        $r=Get-Content -LiteralPath $post -Raw|ConvertFrom-Json
        if(-not $r.Inventory.Settled){$issues+=('unsettled-'+$name)}
        if($r.Inventory.Frames -le 0){$issues+=('no-render-'+$name)}
        $expected=if($name.StartsWith('animated')){11}else{3}
        $videos=if($name.StartsWith('animated')){8}else{0}
        if($r.Inventory.Props -ne $expected -or $r.Inventory.SceneVideos -ne $videos){$issues+=('wrong-scene-'+$name)}
    }
    [pscustomobject]@{Status=if($issues.Count){'partial'}else{'observed'};Issues=$issues;BoundaryCount=$script:DDResidualNames.Count}
}
