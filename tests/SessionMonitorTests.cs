using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using System.Reflection;
public static class SessionMonitorTests
{
    static void Check(bool v,string reason){if(!v)throw new InvalidOperationException(reason);}
    // Only the newly changed counter and serializer, not the accepted suite.
    public static void RunMemory(string root)
    {
        var t=typeof(SessionMonitor.NativeCounters.ProcessMemoryCountersEx);
        Check(IntPtr.Size==8 && System.Runtime.InteropServices.Marshal.SizeOf(t)==80 &&
            System.Runtime.InteropServices.Marshal.OffsetOf(t,"WorkingSet").ToInt32()==16 &&
            System.Runtime.InteropServices.Marshal.OffsetOf(t,"PrivateUsage").ToInt32()==72,"memory-abi-x64");
        var bad=SessionMonitor.NativeCounters.ReadProcessMemory(IntPtr.Zero);
        Check(!bad.PrivateMiB.HasValue && !bad.WorkingSetMiB.HasValue && bad.Reason=="counter-unavailable" &&
            bad.Fields().Contains("\"privateMiB\":null,\"workingSetMiB\":null"),"memory-native-failure");
        var good=SessionMonitor.NativeCounters.ReadProcessMemory();
        Check(good.Reason=="ok" && good.PrivateMiB>0 && good.WorkingSetMiB>0,"memory-native-positive");
        int frame=0;
        var monitor=new SessionMonitor(root,",\"test\":true",()=>new SessionMonitor.Frame{Count=++frame,Fields="\"test\":true"},250,()=>SessionMonitor.GpuSample.Unknown("fixture"));
        monitor.Start();
        try {
            var timer=Stopwatch.StartNew();
            while(timer.ElapsedMilliseconds<1800){monitor.Poll();Thread.Sleep(5);}
        } finally { monitor.Stop(true); }
        Check(monitor.Status=="stopped","memory-worker-stop");
        string[] lines=File.ReadAllLines(Directory.GetFiles(root,"session-*.jsonl").Single());
        Check(lines.Length>=5 && lines.Last().Contains("\"termination\":\"quit-notified\""),"memory-worker-footer");
    }
    public static void Run(string root)
    {
        Directory.CreateDirectory(root);
        Check(SessionMonitor.ShouldStart(true,false,false,true) && !SessionMonitor.ShouldStart(false,false,false,true) && !SessionMonitor.ShouldStart(true,false,false,false) && !SessionMonitor.ShouldStart(true,true,false,true) && !SessionMonitor.ShouldStart(true,false,true,true),"opt-out-gate");
        Check(SessionMonitor.Num(null)=="null"&&SessionMonitor.Num(0)=="0"&&SessionMonitor.Num(1.25)=="1.25","numeric");
        Check(SessionMonitor.Text(@"C:\private\file")=="\"unavailable\"","privacy");
        Check(SessionMonitor.Rate(2,10,8)==2.5&&SessionMonitor.Rate(0,10,8)==0&&SessionMonitor.Rate(1,0,8)==null,"cpu-units");
        var a=new Dictionary<string,long>{{"a",0},{"b",1048576}};
        var b=new Dictionary<string,long>{{"a",0},{"b",2097152}};
        var g=SessionMonitor.GpuReader.Sum(a,b);
        Check(g.Valid&&g.Dedicated==1&&g.Shared==2&&g.Instances==2,"gpu-multi");
        b["b"]=-1;Check(!SessionMonitor.GpuReader.Sum(a,b).Valid,"gpu-invalid");
        b.Remove("b");Check(!SessionMonitor.GpuReader.Sum(a,b).Valid,"gpu-mismatch");
        Check(!SessionMonitor.GpuReader.Sum(new Dictionary<string,long>(),new Dictionary<string,long>()).Valid,"gpu-missing");
        var zero=SessionMonitor.GpuReader.Sum(new Dictionary<string,long>{{"a",0}},new Dictionary<string,long>{{"a",0}});
        Check(zero.Valid&&zero.Dedicated==0&&zero.Shared==0,"gpu-zero");
        string rotate=Path.Combine(root,"rotate");Directory.CreateDirectory(rotate);
        string foreign=Path.Combine(rotate,"foreign.txt");File.WriteAllText(foreign,"keep");
        for(int i=0;i<12;i++){
            var log=SessionMonitor.MonitorLog.Open(rotate,42,",\"test\":true");
            Check(log!=null,"rotation-open");
            Check(log.Write("sample",",\"seq\":1"),"rotation-write");
            log.Close("quit-notified",1);
        }
        Check(Directory.GetFiles(rotate,"session-*.jsonl").Length==10&&File.Exists(foreign),"rotation-count");
        var active=SessionMonitor.MonitorLog.Open(rotate,42,",\"test\":true");
        bool blocked=false;
        try{var second=SessionMonitor.MonitorLog.Open(rotate,43,"");if(second!=null)second.Close("stopped",1);}
        catch(IOException){blocked=true;}
        Check(blocked,"active-writer-lock");
        var stream=(FileStream)typeof(SessionMonitor.MonitorLog).GetField("stream",BindingFlags.Instance|BindingFlags.NonPublic).GetValue(active);
        stream.SetLength(SessionMonitor.MonitorLog.MaxFile-1024);stream.Position=stream.Length;
        Check(!active.Write("sample",",\"seq\":2"),"quota");
        active.Close("quota",2);
        // Long-run budget: 1800 records * conservative 2 KiB + header/footer < 4 MiB.
        Check(1800L*2048+8192<SessionMonitor.MonitorLog.MaxFile,"five-hour-budget");
        string bad=Path.Combine(root,"not-directory");File.WriteAllText(bad,"keep");
        var unavailable=new SessionMonitor(bad,"",()=>new SessionMonitor.Frame{Count=1,Fields="\"test\":true"},100);
        unavailable.Start();Thread.Sleep(200);unavailable.Stop(true);
        Check(File.ReadAllText(bad)=="keep"&&unavailable.Status=="stopped","disk-fail-open");
        int concurrent=0,max=0,calls=0;
        using(var cancel=new ManualResetEvent(false)){
            var worker=new SessionMonitor.GpuWorker(42,()=>{
                int n=Interlocked.Increment(ref concurrent);max=Math.Max(max,n);
                try{int i=Interlocked.Increment(ref calls);if(i==1)Thread.Sleep(1900);if(i==2)throw new IOException();return SessionMonitor.GpuSample.Unknown("fixture");}
                finally{Interlocked.Decrement(ref concurrent);}
            });
            var first=worker.Read(cancel);Check(first.Reason=="pdh-timeout"&&!first.Valid,"gpu-timeout");
            var second=worker.Read(cancel);Check(second.Reason=="pdh-still-pending","gpu-no-queue");
            Thread.Sleep(500);
            var third=worker.Read(cancel);Check(third.Reason=="counter-exception","gpu-failure");
            var fourth=worker.Read(cancel);Check(fourth.Reason=="fixture"&&max==1&&calls==3,"gpu-recovery");
            worker.Dispose();
        }
        string live=Path.Combine(root,"live");
        int frame=0;
        var monitor=new SessionMonitor(live,",\"test\":true",()=>new SessionMonitor.Frame{Count=++frame,Fields="\"test\":true"},200,()=>SessionMonitor.GpuSample.Unknown("fixture"));
        monitor.Start();var timer=Stopwatch.StartNew();
        while(timer.ElapsedMilliseconds<1150){monitor.Poll();Thread.Sleep(5);}
        monitor.Stop(true);
        Check(monitor.Status=="stopped","worker-stop");
        string file=Directory.GetFiles(live,"session-*.jsonl").Single();
        string[] lines=File.ReadAllLines(file);
        Check(lines.Length>=4&&lines[0].Contains("\"kind\":\"start\"")&&lines.Last().Contains("\"termination\":\"quit-notified\""),"worker-flush-footer");
        Check(lines.Any(x=>x.Contains("\"gpuValid\":false")&&x.Contains("\"dedicatedMiB\":null")),"worker-null");
    }
}
