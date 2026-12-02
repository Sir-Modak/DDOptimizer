$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'FindRoot.ps1')
$root = Find-DDRoot
$expectedExe = Join-Path $root 'Dynamic Dungeons Editor.exe'
$processes = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { try { $_.Path -eq $expectedExe } catch { $false } })
if ($processes.Count -ne 1) { throw 'Start exactly one instance of the editor, load the scene and wait until asset loading is complete.' }
$p = $processes[0]
$pidOfEditor = $p.Id
$start = $p.StartTime.ToUniversalTime()
$dll = Join-Path $root 'Dynamic Dungeons Editor_Data\Managed\Assembly-CSharp.dll'
$plugin = Join-Path $root 'BepInEx\plugins\DDOptimizer.dll'
$log = Join-Path $root 'BepInEx\LogOutput.log'
$installed = Test-Path -LiteralPath $plugin -PathType Leaf
$pluginHash = if ($installed) { (Get-FileHash -LiteralPath $plugin).Hash } else { $null }
$gameHash = (Get-FileHash -LiteralPath $dll).Hash
$desktop = [Environment]::GetFolderPath('Desktop')
$label = if ($installed) { 'mod' } else { 'baseline' }
$dst = Join-Path $desktop ('DDOptimizer-Benchmark-'+$label+'-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.zip')
$work = Join-Path ([IO.Path]::GetTempPath()) ('DDOptimizerBenchmark-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    Write-Host 'Keep the same scene, library and editor window state. Do not interact during sampling.'
    $gpuError = $null
    $samples = @()
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $p.Refresh(); $lastCpu = $p.TotalProcessorTime.TotalSeconds; $prev = $watch.Elapsed.TotalSeconds
    $benchmarkStart = [DateTime]::UtcNow
    for ($i=0; $i -lt 12; $i++) {
        $delay = 5*($i+1)-$watch.Elapsed.TotalSeconds
        if ($delay -gt 0) { Start-Sleep -Milliseconds ([int]($delay*1000)) }
        $dedicated = $null; $shared = $null
        try {
            $gpu = @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -ErrorAction Stop | Where-Object { $_.Name -match ('^pid_'+$pidOfEditor+'_') })
            if ($gpu.Count -gt 0) {
                $dedicated = [math]::Round((($gpu | Measure-Object DedicatedUsage -Sum).Sum / 1MB),1)
                $shared = [math]::Round((($gpu | Measure-Object SharedUsage -Sum).Sum / 1MB),1)
            }
        } catch { $gpuError = $_.Exception.Message }
        $p.Refresh()
        if ($p.HasExited) { throw 'Editor exited during the benchmark.' }
        $cpu = $p.TotalProcessorTime.TotalSeconds; $now = $watch.Elapsed.TotalSeconds
        $samples += [pscustomobject]@{
            Seconds=[math]::Round($now,3); IntervalSeconds=[math]::Round($now-$prev,3)
            CPUPercent=[math]::Round(100*($cpu-$lastCpu)/[math]::Max(.001,$now-$prev)/[Environment]::ProcessorCount,2)
            RAMPrivateMiB=[math]::Round($p.PrivateMemorySize64/1MB,1); WorkingSetMiB=[math]::Round($p.WorkingSet64/1MB,1)
            GPUDedicatedMiB=$dedicated; GPUSharedMiB=$shared
        }
        $lastCpu=$cpu; $prev=$now
        Write-Host ('Sample '+($i+1)+'/12')
    }
    $logCurrent = $false
    if ($installed -and (Test-Path -LiteralPath $log -PathType Leaf)) {
        $file = Get-Item -LiteralPath $log
        # Log may be a preserved log from an earlier installation. Flag the timestamp check explicitly.
        $logCurrent = $file.LastWriteTimeUtc -ge $start
        if ($logCurrent) {
            Get-Content -LiteralPath $log | Where-Object { $_ -match 'DD Optimizer|DDOptimizer|BepInEx|Harmony' } | Set-Content -LiteralPath (Join-Path $work 'Plugin.log') -Encoding UTF8
        }
    }
    # Do not copy entire Player.log, personal paths or assets.
    @{CollectorVersion='0.2.0'; GameSHA256=$gameHash; PluginInstalled=$installed; PluginSHA256=$pluginHash; PluginLogModifiedDuringProcessLifetime=$logCurrent; EditorProcessStartUtc=$start.ToString('o'); BenchmarkStartUtc=$benchmarkStart.ToString('o'); BenchmarkEndUtc=[DateTime]::UtcNow.ToString('o'); LogicalProcessors=[Environment]::ProcessorCount; GPUCounterError=$gpuError; Samples=$samples} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $work 'Metrics.json') -Encoding UTF8
    Compress-Archive -Path (Join-Path $work '*') -DestinationPath $dst
    Write-Host ('Saved: '+$dst)
} finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
