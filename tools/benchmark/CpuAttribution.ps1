# C1 only; this is a bounded addition to the existing 5s sampler, not a monitor.
function Initialize-DDCpuAttribution {
    if('DDCpuAttribution' -as [type]){return}
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
public static class DDCpuAttribution {
    [DllImport("kernel32.dll")] static extern IntPtr OpenThread(uint access,bool inherit,uint tid);
    [DllImport("kernel32.dll")] static extern uint GetProcessIdOfThread(IntPtr thread);
    [DllImport("kernel32.dll")] [return:MarshalAs(UnmanagedType.Bool)]
    static extern bool GetThreadTimes(IntPtr thread,out long created,out long exited,out long kernel,out long user);
    [DllImport("kernel32.dll")] static extern int GetThreadDescription(IntPtr thread,out IntPtr text);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);
    [DllImport("kernel32.dll")] [return:MarshalAs(UnmanagedType.Bool)]
    static extern bool CloseHandle(IntPtr h);
    public sealed class ThreadRow {
        public int Tid {get;set;} public long Created {get;set;} public long CpuTicks {get;set;}
        public string Name {get;set;}
    }
    public sealed class Snapshot {
        public DateTime BeforeUtc {get;set;} public DateTime AfterUtc {get;set;}
        public long BeforeTicks {get;set;} public long AfterTicks {get;set;}
        public long SamplerTicks {get;set;} public double ElapsedMs {get;set;}
        public int Failed {get;set;} public ThreadRow[] Threads {get;set;}
    }
    static string Name(IntPtr h) {
        IntPtr p=IntPtr.Zero;
        try {
            if(GetThreadDescription(h,out p)!=0 || p==IntPtr.Zero)return "unavailable";
            string s=Marshal.PtrToStringUni(p);
            // Export only recognizable engine/backend thread labels. Never arbitrary
            // names from external plugins, paths, command lines or user content.
            if(s!=null && s.Length<=80 && Regex.IsMatch(s,
                @"^(?:UnityMain|UnityGfxDeviceWorker|GfxDeviceWorker|Job.Worker|Worker Thread|Background Job|Video|AVPro|MediaFoundation|MFPlat|D3D11|RenderThread|FMOD|Audio|GC Finalizer|Finalizer|Threadpool worker|Thread Pool Worker|Loading.PreloadManager|PreloadManager|AssetGarbageCollector|Profiler)[A-Za-z0-9 ._#():+-]*$",RegexOptions.IgnoreCase))
                return s;
            return "unclassified";
        }catch{return "unavailable";}
        finally{if(p!=IntPtr.Zero)LocalFree(p);}
    }
    public static Snapshot Read(Process p) {
        var clock=Stopwatch.StartNew();
        using(var sampler=Process.GetCurrentProcess()) {
            long cost=sampler.TotalProcessorTime.Ticks;
            var s=new Snapshot();
            p.Refresh();s.BeforeUtc=DateTime.UtcNow;s.BeforeTicks=p.TotalProcessorTime.Ticks;
            var rows=new List<ThreadRow>();
            foreach(ProcessThread t in p.Threads) {
                try {
                    IntPtr h=OpenThread(0x0800,false,(uint)t.Id);
                    if(h==IntPtr.Zero){s.Failed++;continue;}
                    try {
                        long c,e,k,u;
                        if(GetProcessIdOfThread(h)!=(uint)p.Id || !GetThreadTimes(h,out c,out e,out k,out u) || c<=0 || k<0 || u<0){s.Failed++;continue;}
                        rows.Add(new ThreadRow{Tid=t.Id,Created=c,CpuTicks=k+u,Name=Name(h)});
                    }finally{CloseHandle(h);}
                }catch{s.Failed++;}
                finally{t.Dispose();}
            }
            p.Refresh();s.AfterTicks=p.TotalProcessorTime.Ticks;s.AfterUtc=DateTime.UtcNow;
            s.Threads=rows.ToArray();
            sampler.Refresh();s.SamplerTicks=Math.Max(0,sampler.TotalProcessorTime.Ticks-cost);
            s.ElapsedMs=clock.Elapsed.TotalMilliseconds;
            return s;
        }
    }
}
'@ -ErrorAction Stop
}
function Get-DDCpuEngineSample([int]$EditorPid){
    try{
        $rows=@(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -Filter ("Name LIKE 'pid_"+$EditorPid+"_%'") -OperationTimeoutSec 2 -ErrorAction Stop)
        $result=@(foreach($row in $rows){
            if($row.Name -cmatch ('^pid_'+$EditorPid+'_luid_([0-9a-fx_]+)_phys_(\d+)_eng_(\d+)_engtype_([A-Za-z0-9_]+)$') -and
               $null -ne $row.UtilizationPercentage -and $row.UtilizationPercentage -ge 0 -and $row.UtilizationPercentage -le 100){
                [ordered]@{Luid=$Matches[1];Physical=[int]$Matches[2];Engine=[int]$Matches[3];Type=$Matches[4];Percent=[double]$row.UtilizationPercentage}
            }
        })
        [ordered]@{Status=if($result.Count){'available'}else{'no-matching-instance'};Engines=$result}
    }catch{[ordered]@{Status='unavailable';Engines=@()}}
}
function Get-DDCpuDelta($Before,$After){
    $prior=@{}
    foreach($t in $Before.Threads){$prior[([string]$t.Tid+':'+$t.Created)]=$t}
    $seconds=(($After.BeforeUtc-$Before.BeforeUtc).TotalSeconds+($After.AfterUtc-$Before.AfterUtc).TotalSeconds)/2
    $ticks=($After.BeforeTicks+$After.AfterTicks-$Before.BeforeTicks-$Before.AfterTicks)/2
    $rows=@();$seen=@{};$accounted=0.0;$new=0;$ambiguous=0
    foreach($t in $After.Threads){
        $key=[string]$t.Tid+':'+$t.Created
        $seen[$key]=$true;$delta=$null;$origin='continuing'
        if($prior.ContainsKey($key)){
            $d=$t.CpuTicks-$prior[$key].CpuTicks
            if($d -ge 0){$delta=$d}else{$ambiguous++}
        }elseif($t.Created -gt $Before.AfterUtc.ToFileTimeUtc() -and $t.Created -le $After.BeforeUtc.ToFileTimeUtc()){
            $delta=$t.CpuTicks;$origin='born-in-window';$new++
        }else{$ambiguous++}
        if($null -ne $delta){
            $accounted+=$delta
            $rows+=@([ordered]@{Tid=$t.Tid;Created=$t.Created;Name=$t.Name;Origin=$origin;CpuTicks=$delta})
        }
    }
    $gone=@($prior.Keys|Where-Object {-not $seen.ContainsKey($_)}).Count
    [ordered]@{
        Status=if($seconds -gt 0 -and $ticks -ge 0){'available'}else{'invalid'};
        BeforeUtc=$Before.BeforeUtc.ToString('O');AfterUtc=$After.AfterUtc.ToString('O');Seconds=$seconds
        ProcessTicks=$ticks;AccountedTicks=$accounted;ResidualTicks=$ticks-$accounted
        # CPU brackets bound process sampling skew, not every per-thread read;
        # signed residual is preserved, not clipped to a fabricated percentage.
        BoundaryCpuSpreadTicks=($Before.AfterTicks-$Before.BeforeTicks)+($After.AfterTicks-$After.BeforeTicks)
        BeforeFailed=$Before.Failed;AfterFailed=$After.Failed;New=$new;Gone=$gone;Ambiguous=$ambiguous
        SnapshotMs=$After.ElapsedMs;SnapshotSamplerTicks=$After.SamplerTicks;Threads=$rows
    }
}
