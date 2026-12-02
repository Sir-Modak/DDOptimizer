$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'FindRoot.ps1')
$root = Find-DDRoot
$desktop = [Environment]::GetFolderPath('Desktop')
$dst = Join-Path $desktop ('DDOptimizer-Test-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.zip')
$work = Join-Path ([IO.Path]::GetTempPath()) ('DDOptimizerTest-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $log = Join-Path $root 'BepInEx\LogOutput.log'
    if (Test-Path -LiteralPath $log) { 
        # Only plugin/loader messages; avoid unrelated application logs and asset paths.
        Get-Content -LiteralPath $log | Where-Object { $_ -match 'DD Optimizer|DDOptimizer|BepInEx|Harmony' } | Set-Content -LiteralPath (Join-Path $work 'Plugin.log') -Encoding UTF8
    }
    $setup = Join-Path $desktop 'DDOptimizer-Setup.log'
    if (Test-Path -LiteralPath $setup) { Copy-Item -LiteralPath $setup -Destination $work }
    $p = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like '*Dynamic Dungeons*' } | Select-Object -First 1
    $samples = @()
    if ($p) {
        Write-Host 'Measuring active editor for 15 seconds. Leave the scene unchanged.'
        $last = $p.TotalProcessorTime.TotalSeconds; $watch = [Diagnostics.Stopwatch]::StartNew(); $prev = $watch.Elapsed.TotalSeconds
        for ($i=0;$i -lt 5;$i++) {
            Start-Sleep -Seconds 3; $p.Refresh(); $now = $watch.Elapsed.TotalSeconds; $cpu = $p.TotalProcessorTime.TotalSeconds
            $dedicated = $null; $shared = $null
            try {
                $mem = @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -ErrorAction Stop | Where-Object { $_.Name -match ('^pid_'+$p.Id+'_') })
                if ($mem.Count) { $dedicated = [math]::Round((($mem | Measure-Object DedicatedUsage -Sum).Sum / 1MB),1); $shared = [math]::Round((($mem | Measure-Object SharedUsage -Sum).Sum / 1MB),1) }
            } catch {}
            $samples += [pscustomobject]@{Seconds=[math]::Round($now,2);CPUPercent=[math]::Round(100*($cpu-$last)/[math]::Max(.001,$now-$prev)/[Environment]::ProcessorCount,2);RAMPrivateMiB=[math]::Round($p.PrivateMemorySize64/1MB,1);WorkingSetMiB=[math]::Round($p.WorkingSet64/1MB,1);GPUDedicatedMiB=$dedicated;GPUSharedMiB=$shared}
            $last=$cpu; $prev=$now
        }
    }
    @{GameSHA256=(Get-FileHash (Join-Path $root 'Dynamic Dungeons Editor_Data\Managed\Assembly-CSharp.dll')).Hash;Samples=$samples;PluginInstalled=(Test-Path (Join-Path $root 'BepInEx\plugins\DDOptimizer.dll'))} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $work 'Metrics.json') -Encoding UTF8
    Compress-Archive -Path (Join-Path $work '*') -DestinationPath $dst
    Write-Host ('Saved: '+$dst)
} finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
