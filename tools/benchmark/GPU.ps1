function Get-DDGpuSample([int]$EditorPid) {
    $pattern = '^pid_' + $EditorPid + '_luid_[0-9a-fx_]+_phys_\d+$'
    $reason = 'instance-missing'
    try {
        $instances = @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -OperationTimeoutSec 2 -ErrorAction Stop |
            Where-Object { $_.Name -match $pattern })
        if ($instances.Count -and @($instances | Group-Object Name | Where-Object Count -ne 1).Count -eq 0 -and
            @($instances | Where-Object { $null -eq $_.DedicatedUsage -or $null -eq $_.SharedUsage -or
                $_.DedicatedUsage -lt 0 -or $_.SharedUsage -lt 0 }).Count -eq 0) {
            return [pscustomobject]@{
                Source = 'CIM'; Valid = $true; Reason = $null; Instances = @($instances | ForEach-Object Name)
                Dedicated = [math]::Round((($instances | Measure-Object DedicatedUsage -Sum).Sum / 1MB), 2)
                Shared = [math]::Round((($instances | Measure-Object SharedUsage -Sum).Sum / 1MB), 2)
            }
        }
        if ($instances.Count) { $reason = 'invalid-cim-values' }
    } catch { $reason = 'cim-error' }

    try {
        if (-not ('DDOptimizer.PdhGpu' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace DDOptimizer {
public static class PdhGpu {
    [StructLayout(LayoutKind.Sequential)] struct Sample {
        public IntPtr Name;
        public uint Status;
        public long Bytes;
    }
    [DllImport("pdh.dll", CharSet=CharSet.Unicode)] static extern uint PdhOpenQuery(string source, IntPtr user, out IntPtr query);
    [DllImport("pdh.dll")] static extern uint PdhCloseQuery(IntPtr query);
    [DllImport("pdh.dll", CharSet=CharSet.Unicode)] static extern uint PdhAddEnglishCounter(IntPtr query, string path, IntPtr user, out IntPtr counter);
    [DllImport("pdh.dll")] static extern uint PdhCollectQueryData(IntPtr query);
    [DllImport("pdh.dll", CharSet=CharSet.Unicode)] static extern uint PdhGetFormattedCounterArray(IntPtr counter, uint format, ref uint bytes, out uint items, IntPtr output);

    public static Dictionary<string, long>[] Read() {
        IntPtr query, dedicated, shared;
        if (PdhOpenQuery(null, IntPtr.Zero, out query) != 0) return null;
        try {
            if (PdhAddEnglishCounter(query, @"\GPU Process Memory(*)\Dedicated Usage", IntPtr.Zero, out dedicated) != 0 ||
                PdhAddEnglishCounter(query, @"\GPU Process Memory(*)\Shared Usage", IntPtr.Zero, out shared) != 0 ||
                PdhCollectQueryData(query) != 0) return null;
            return new[] { Values(dedicated), Values(shared) };
        } finally { PdhCloseQuery(query); }
    }

    static Dictionary<string, long> Values(IntPtr counter) {
        uint bytes=0, items;
        const uint large = 0x400;
        if (PdhGetFormattedCounterArray(counter, large, ref bytes, out items, IntPtr.Zero) != 0x800007d2 ||
            bytes == 0 || bytes > 4194304) return null;
        IntPtr buffer = Marshal.AllocHGlobal((int)bytes);
        try {
            if (PdhGetFormattedCounterArray(counter, large, ref bytes, out items, buffer) != 0) return null;
            var result = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            int size = Marshal.SizeOf(typeof(Sample));
            for (int i=0; i<items; i++) {
                var s = (Sample)Marshal.PtrToStructure(IntPtr.Add(buffer, i*size), typeof(Sample));
                string name = Marshal.PtrToStringUni(s.Name);
                if (name == null || s.Status > 1 || s.Bytes < 0) continue;
                if (result.ContainsKey(name)) result[name] = -1;
                else result.Add(name, s.Bytes);
            }
            return result;
        } finally { Marshal.FreeHGlobal(buffer); }
    }
}}
'@
        }
        $counters = [DDOptimizer.PdhGpu]::Read()
        if ($counters -and $null -ne $counters[0] -and $null -ne $counters[1]) {
            $keys = @($counters[0].Keys | Where-Object { $_ -match $pattern })
            $sharedKeys = @($counters[1].Keys | Where-Object { $_ -match $pattern })
            if ($keys.Count -and $keys.Count -eq $sharedKeys.Count -and @($keys | Where-Object {
                -not $counters[1].ContainsKey($_) -or $counters[0][$_] -lt 0 -or $counters[1][$_] -lt 0
            }).Count -eq 0) {
                return [pscustomobject]@{
                    Source = 'PDH'; Valid = $true; Reason = $reason; Instances = $keys
                    Dedicated = [math]::Round((($keys | ForEach-Object { $counters[0][$_] } | Measure-Object -Sum).Sum / 1MB), 2)
                    Shared = [math]::Round((($keys | ForEach-Object { $counters[1][$_] } | Measure-Object -Sum).Sum / 1MB), 2)
                }
            }
        }
    } catch { }
    [pscustomobject]@{ Source = 'unavailable'; Valid = $false; Reason = "$reason/pdh-unavailable"; Instances = @()
        Dedicated = 'unavailable'; Shared = 'unavailable' }
}
