function Read-DDSession([string]$Path) {
    $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
    try{
        if($stream.Length -gt 4194304){throw 'monitor-size'}
        $bytes=[byte[]]::new([int]$stream.Length)
        $n=0;while($n -lt $bytes.Length){$k=$stream.Read($bytes,$n,$bytes.Length-$n);if($k -le 0){break};$n+=$k}
        $raw=[Text.UTF8Encoding]::new($false,$true).GetString($bytes,0,$n)
    }finally{$stream.Dispose()}
    $last=$raw.LastIndexOf([char]10)
    if($last -lt 0){throw 'monitor-header-incomplete'}
    $tail=$last -ne $raw.Length-1
    $rows=@($raw.Substring(0,$last).Split([char]10)|ForEach-Object{$_|ConvertFrom-Json})
    $header=$rows[0];$samples=@($rows|Where-Object kind -eq 'sample')
    if($header.kind -cne 'start' -or $header.schema -ne 1 -or $header.owner -cne 'DDOptimizer.SessionMonitor' -or
       $header.session -cne [IO.Path]::GetFileNameWithoutExtension($Path) -or $header.pid -lt 1 -or
       @($rows|Where-Object {$_.schema -ne 1 -or $_.session -cne $header.session -or $_.pid -ne $header.pid -or $_.owner -cne $header.owner}).Count){throw 'monitor-identity'}
    $prev=0.0;$seq=0
    foreach($row in $samples){
        if($row.seq -ne (++$seq) -or $row.elapsedSeconds -le $prev -or $row.intervalSeconds -le 0 -or
            ($row.gpuValid -eq $true -and ($null -eq $row.dedicatedMiB -or $null -eq $row.sharedMiB -or $row.gpuInstances -lt 1)) -or
            ($row.gpuValid -ne $true -and ($null -ne $row.dedicatedMiB -or $null -ne $row.sharedMiB))){throw 'monitor-sample-invalid'}
        $prev=$row.elapsedSeconds
    }
    [pscustomobject]@{Header=$header;Samples=$samples;Footer=if($rows[-1].kind -eq 'end'){$rows[-1]}else{$null};PartialTail=$tail}
}
function Get-DDOwnedMonitor([int]$EditorPid,[datetime]$After,[string]$PluginSHA) {
    $dir=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DDOptimizer/SessionMonitor'
    Assert-DDDirectoryTree $dir
    if(-not (Test-Path -LiteralPath $dir -PathType Container)){return $null}
    $files=@(Get-ChildItem -LiteralPath $dir -File -Filter ('session-*-'+$EditorPid+'-*.jsonl')|Where-Object {
        $_.Name -cmatch '^session-\d{8}T\d{9}Z-\d+-[a-f0-9]{12}\.jsonl$' -and $_.CreationTimeUtc -ge $After -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
    })
    if($files.Count -gt 1){throw 'monitor-multiple-sessions'}
    if(-not $files.Count){return $null}
    try{$log=Read-DDSession $files[0].FullName}catch{return $null}
    if($log.Header.pid -ne $EditorPid -or $log.Header.pluginSHA256 -cne $PluginSHA -or $log.Header.gameSHA256 -cne $script:DDDependencies.GameHash -or $log.Header.config.diagnostics -ne $false -or $log.Header.config.monitor -ne $true){throw 'monitor-header-mismatch'}
    [pscustomobject]@{Path=$files[0].FullName;Log=$log}
}
function Test-DDMonitorObservation($Evidence,[bool]$RequireFooter) {
    $issues=@()
    if(-not $Evidence){return [pscustomobject]@{Status='invalid';Issues=@('session-missing')}}
    $log=$Evidence.Log;$samples=@($log.Samples)
    $active=@($samples|Where-Object {$_.unityFresh -eq $true -and $_.unityFps -gt 0 -and
       $_.unity.cpuCopy -eq 'active' -and $_.unity.decoder -eq 'active' -and $_.unity.direct -eq 'active' -and $_.unity.lazy -eq 'active' -and $_.unity.layout -eq 'active' -and $_.unity.capApplied -eq $false})
    if($samples.Count -lt 3 -or $active.Count -lt 3){$issues+='samples-or-active-states-incomplete'}
    if(@($samples|Where-Object {$_.intervalSeconds -lt 8 -or $_.intervalSeconds -gt 16 -or $_.privateMiB -le 0 -or $_.workingSetMiB -le 0 -or $null -eq $_.cpuPercent}).Count){$issues+='sample-metrics-or-interval'}
    if(@($samples|Where-Object gpuValid -eq $true).Count -lt 1){$issues+='gpu-unavailable'}
    $overhead=@($samples|Where-Object {$null -ne $_.samplerCpuPercent})
    $avg=if($overhead.Count -eq $samples.Count -and $samples.Count){($overhead|ForEach-Object {$_.samplerCpuPercent*$_.intervalSeconds}|Measure-Object -Sum).Sum/($overhead|Measure-Object intervalSeconds -Sum).Sum}else{$null}
    if($null -eq $avg -or $avg -gt .5){$issues+='monitor-cpu-budget-unverified'}
    if(@($active|Where-Object {$_.mainCaptureMs -gt 10 -or $_.unity.importsStarted -ne $null}).Count){$issues+='main-thread-or-observer-regression'}
    if($RequireFooter -and ($log.PartialTail -or -not $log.Footer -or $log.Footer.termination -cne 'quit-notified')){$issues+='clean-footer-unverified'}
    [pscustomobject]@{Status=if($issues.Count){'invalid'}else{'valid'};Issues=$issues;Samples=$samples.Count;FreshActive=$active.Count;GPUValid=@($samples|Where-Object gpuValid -eq $true).Count;AverageSamplerCPU=$avg;MaxMainMs=($active|Measure-Object mainCaptureMs -Maximum).Maximum;MaxSamplerMs=($samples|Measure-Object samplerMsBeforeWrite -Maximum).Maximum;MaxPreviousWriteMs=($samples|Where-Object {$null -ne $_.previousWriteMs}|Measure-Object previousWriteMs -Maximum).Maximum;Footer=if($log.Footer){$log.Footer.termination}else{'unknown'};PartialTail=$log.PartialTail}
}
