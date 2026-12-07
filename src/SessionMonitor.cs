using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

// No Unity/BepInEx dependencies in this file. The worker never touches Unity.
// One latest-snapshot slot, one background worker, no task queue or network.
internal sealed class SessionMonitor
{
    internal const int IntervalMs = 10000;
    internal const int Schema = 1;
    internal sealed class Frame
    {
        internal double At, MainMs;
        internal int Count;
        internal string Fields;
    }
    private readonly string root, headerFields;
    private readonly Func<Frame> capture;
    private readonly int period;
    private readonly Func<GpuSample> testGpu;
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private readonly ManualResetEvent stop = new ManualResetEvent(false);
    private Thread worker;
    private Frame latest;
    private int requested, quit, finished;
    private string stopReason;
    internal string StopReason { get { return Volatile.Read(ref stopReason); } }
    internal string Status { get { return Volatile.Read(ref finished) == 0 ? "running" : "stopped"; } }
    internal static string Num(double? value)
    {
        return !value.HasValue || double.IsNaN(value.Value) || double.IsInfinity(value.Value) ? "null" :
            value.Value.ToString("0.####", CultureInfo.InvariantCulture);
    }
    internal static string Text(string value)
    {
        // Only bounded, explicitly selected identifiers. Never serialize exception messages or paths.
        return value != null && Regex.IsMatch(value, @"^[A-Za-z0-9_.:+-]{1,128}$") ? "\"" + value + "\"" : "\"unavailable\"";
    }
    internal static string Bool(bool b) { return b ? "true" : "false"; }
    internal static bool ShouldStart(bool enabled,bool trial,bool control,bool monitor) { return enabled && !trial && !control && monitor; }
    internal static double? Rate(double delta, double seconds, int logical)
    {
        if (delta < 0 || seconds <= 0 || logical < 1) return null;
        double v = 100 * delta / seconds / logical;
        return v >= 0 && v <= 100.5 ? Math.Min(100, v) : (double?)null;
    }
    internal SessionMonitor(string root, string fields, Func<Frame> capture, int period = IntervalMs, Func<GpuSample> testGpu = null)
    {
        this.root = root; headerFields = fields; this.capture = capture; this.period = period; this.testGpu = testGpu;
    }
    internal void Start()
    {
        Interlocked.Exchange(ref requested, 1);
        Poll();
        worker = new Thread(Run) { IsBackground = true, Name = "DDOptimizer session monitor" };
        worker.Start();
    }
    internal void Poll()
    {
        if (Volatile.Read(ref finished) != 0 || Volatile.Read(ref requested) == 0 ||
            Interlocked.Exchange(ref requested, 0) == 0) return;
        try {
            long t = Stopwatch.GetTimestamp();
            Frame f = capture();
            f.At = clock.Elapsed.TotalSeconds;
            f.MainMs = (Stopwatch.GetTimestamp() - t) * 1000.0 / Stopwatch.Frequency;
            Volatile.Write(ref latest, f);
        } catch { Volatile.Write(ref latest, null); }
    }
    internal void Stop(bool quitting)
    {
        if (quitting) Interlocked.Exchange(ref quit, 1);
        stop.Set();
        // Only shutdown, never Update: no unbounded wait for PDH or storage.
        try { if (worker != null && worker.IsAlive) worker.Join(250); } catch { }
    }
    private void Run()
    {
        string end = "stopped";
        MonitorLog log = null;
        GpuWorker gpu = null;
        try {
            using (Process proc = Process.GetCurrentProcess()) {
                int logical = Math.Max(1, Environment.ProcessorCount);
                log = MonitorLog.Open(root, proc.Id, headerFields + ",\"logicalProcessors\":" + logical +
                    ",\"systemCpuScope\":\"Windows-processor-group\",\"periodSeconds\":" + Num(period / 1000.0) + ",\"gpuSource\":\"PDH-WDDM-process-memory\",\"gpuEngineUsage\":null,\"gpuEngineReason\":\"not-collected\",\"frameSemantics\":\"Unity-frameCount-delta-not-camera-FPS\"");
                if (log == null) { end = "storage-quota-or-conflict"; return; }
                gpu = new GpuWorker(proc.Id, testGpu);
                long lastTicks = Stopwatch.GetTimestamp();
                double lastCpu = proc.TotalProcessorTime.TotalSeconds;
                double lastThread = 0;
                NativeCounters.SystemSample previousSystem = NativeCounters.ReadSystem();
                Frame previousFrame = Volatile.Read(ref latest);
                int sequence = 0;
                double due = clock.Elapsed.TotalMilliseconds + period;
                while (!stop.WaitOne(Math.Max(0, (int)Math.Min(int.MaxValue, Math.Ceiling(due - clock.Elapsed.TotalMilliseconds))))) {
                    long start = Stopwatch.GetTimestamp();
                    double elapsed = clock.Elapsed.TotalSeconds;
                    double interval = (start - lastTicks) / (double)Stopwatch.Frequency;
                    lastTicks = start;
                    proc.Refresh();
                    double cpu = proc.TotalProcessorTime.TotalSeconds;
                    double? cpuRate = Rate(cpu - lastCpu, interval, logical);
                    lastCpu = cpu;
                    NativeCounters.ProcessMemorySample memory = NativeCounters.ReadProcessMemory();
                    NativeCounters.SystemSample system = NativeCounters.ReadSystem();
                    double? sysCpu = NativeCounters.SystemRate(previousSystem, system);
                    previousSystem = system;
                    Interlocked.Exchange(ref requested, 1);
                    // Wait off the render thread; no expectation that Unity is rendering.
                    if (stop.WaitOne(100)) break;
                    Frame f = Volatile.Read(ref latest);
                    bool fresh = f != null && f != previousFrame && clock.Elapsed.TotalSeconds - f.At <= 2;
                    double? frameInterval = fresh && previousFrame != null ? f.At - previousFrame.At : (double?)null;
                    double? fps = frameInterval.HasValue && frameInterval.Value > 0 && f.Count >= previousFrame.Count ?
                        (f.Count - previousFrame.Count) / frameInterval.Value : (double?)null;
                    if (fresh) previousFrame = f;
                    GpuSample g;
                    try { g = gpu.Read(stop); }
                    catch { g = GpuSample.Unknown("counter-exception"); }
                    if (stop.WaitOne(0)) break;
                    if (g == null) g = GpuSample.Unknown("counter-null");
                    double thread = NativeCounters.ThreadSeconds();
                    double? samplerCpu = lastThread >= 0 && thread >= lastThread && g.WorkerCpu.HasValue ?
                        Rate(thread - lastThread + g.WorkerCpu.Value + (fresh ? f.MainMs / 1000 : 0), interval, logical) : (double?)null;
                    lastThread = thread;
                    double workMs = (Stopwatch.GetTimestamp() - start) * 1000.0 / Stopwatch.Frequency;
                    string payload = ",\"seq\":" + (++sequence) + ",\"elapsedSeconds\":" + Num(elapsed) +
                        ",\"intervalSeconds\":" + Num(interval) + memory.Fields() + ",\"cpuPercent\":" + Num(cpuRate) +
                        ",\"cpuReason\":" + Text(cpuRate.HasValue ? "ok" : "invalid-delta") +
                        ",\"systemAvailableMiB\":" + Num(system.Available) + ",\"systemCpuPercent\":" + Num(sysCpu) +
                        ",\"systemReason\":" + Text(system.Available.HasValue && sysCpu.HasValue ? "ok" : "counter-unavailable") +
                        ",\"dedicatedMiB\":" + Num(g.Dedicated) + ",\"sharedMiB\":" + Num(g.Shared) +
                        ",\"gpuValid\":" + Bool(g.Valid) + ",\"gpuSource\":" + Text(g.Valid ? "PDH" : "unavailable") +
                        ",\"gpuReason\":" + Text(g.Reason) + ",\"gpuInstances\":" + g.Instances + ",\"gpuWorkerCpuSeconds\":" + Num(g.WorkerCpu) +
                        ",\"unityFresh\":" + Bool(fresh) + ",\"unityAgeSeconds\":" + Num(f == null ? (double?)null : clock.Elapsed.TotalSeconds - f.At) +
                        ",\"unityFps\":" + Num(fps) + ",\"unityFrameIntervalSeconds\":" + Num(frameInterval) +
                        ",\"unityReason\":" + Text(!fresh ? "no-fresh-main-thread-snapshot" : fps.HasValue ? "ok" : "first-frame-delta") +
                        ",\"mainCaptureMs\":" + Num(fresh ? f.MainMs : (double?)null) +
                        ",\"samplerCpuPercent\":" + Num(samplerCpu) + ",\"samplerReason\":" + Text(samplerCpu.HasValue ? "ok" : "thread-cpu-unavailable") +
                        ",\"samplerMsBeforeWrite\":" + Num(workMs) + ",\"previousWriteMs\":" + Num(log.LastWriteMs) +
                        ",\"unity\":" + (fresh ? "{" + f.Fields + "}" : "null");
                    if (!log.Write("sample", payload)) { end = "quota"; break; }
                    // No catch-up burst, even when a native counter is slow. Actual interval is logged.
                    due = Math.Max(due + period, clock.Elapsed.TotalMilliseconds + 1);
                    if (workMs >= period) due = clock.Elapsed.TotalMilliseconds + period;
                }
                if (Volatile.Read(ref quit) != 0) end = "quit-notified";
                else if (stop.WaitOne(0)) end = "component-stopped";
            }
        } catch { end = "io-or-sampler-error"; }
        finally {
            if (gpu != null) try { gpu.Dispose(); } catch { }
            if (log != null) try { log.Close(end, clock.Elapsed.TotalSeconds); } catch { }
            Volatile.Write(ref stopReason, end);
            Interlocked.Exchange(ref finished, 1);
        }
    }

    internal sealed class MonitorLog
    {
        internal const long MaxFile = 4L * 1024 * 1024, MaxTotal = 20L * 1024 * 1024;
        internal const int MaxSessions = 10;
        private const string Prefix = "{\"schema\":1,\"kind\":\"start\",\"owner\":\"DDOptimizer.SessionMonitor\",\"session\":";
        private static readonly Regex Names = new Regex(@"^session-\d{8}T\d{9}Z-\d+-[a-f0-9]{12}\.jsonl$", RegexOptions.CultureInvariant);
        private readonly FileStream stream, gate;
        private readonly string id;
        private readonly int pid;
        internal double? LastWriteMs { get; private set; }
        private MonitorLog(FileStream stream, FileStream gate, string id, int pid) { this.stream = stream; this.gate = gate; this.id = id; this.pid = pid; }
        private static void SafeTree(string path)
        {
            for (var d = new DirectoryInfo(Path.GetFullPath(path)); d != null; d = d.Parent)
                if (d.Exists && (d.Attributes & FileAttributes.ReparsePoint) != 0) throw new IOException("linked-directory");
        }
        private static bool Owned(FileInfo f)
        {
            if ((f.Attributes & FileAttributes.ReparsePoint) != 0 || f.Length > MaxFile || f.Length == 0) return false;
            try {
                using (var s = new FileStream(f.FullName, FileMode.Open, FileAccess.Read, FileShare.None))
                using (var rd = new StreamReader(s, Encoding.UTF8, false, 4096)) {
                    // Read a bounded header, not arbitrary foreign text.
                    char[] buf = new char[2048]; int n = rd.ReadBlock(buf, 0, buf.Length);
                    return new string(buf, 0, n).StartsWith(Prefix + Text(Path.GetFileNameWithoutExtension(f.Name)) + ",", StringComparison.Ordinal);
                }
            } catch { return false; }
        }
        internal static MonitorLog Open(string root, int pid, string fields)
        {
            SafeTree(root); Directory.CreateDirectory(root); SafeTree(root);
            string lockPath = Path.Combine(root, ".writer.lock");
            if (File.Exists(lockPath) && (File.GetAttributes(lockPath) & FileAttributes.ReparsePoint) != 0) return null;
            FileStream gate = null, stream = null;
            try {
                gate = new FileStream(lockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
                var files = new DirectoryInfo(root).GetFiles("session-*.jsonl").Where(f => Names.IsMatch(f.Name)).OrderBy(f => f.Name, StringComparer.Ordinal).ToList();
                long bytes = files.Sum(f => f.Length);
                int count = files.Count;
                foreach (FileInfo f in files) {
                    if (count < MaxSessions && bytes <= MaxTotal - MaxFile) break;
                    if (!Owned(f)) continue;
                    long length = f.Length;
                    // The single-writer directory gate is held throughout the session.
                    // Unknown/linked/locked files never removed.
                    try { f.Delete(); bytes -= length; count--; } catch { }
                }
                if (count >= MaxSessions || bytes > MaxTotal - MaxFile) return null;
                string id = "session-" + DateTime.UtcNow.ToString("yyyyMMdd'T'HHmmssfff'Z'", CultureInfo.InvariantCulture) + "-" +
                    pid + "-" + Guid.NewGuid().ToString("N").Substring(0,12);
                stream = new FileStream(Path.Combine(root,id+".jsonl"), FileMode.CreateNew, FileAccess.Write, FileShare.Read, 4096);
                var log = new MonitorLog(stream,gate,id,pid);
                if (!log.Write("start", fields)) return null;
                stream = null; gate = null; return log;
            } finally { if (stream != null) stream.Dispose(); if (gate != null) gate.Dispose(); }
        }
        internal bool Write(string kind, string fields)
        {
            long t = Stopwatch.GetTimestamp();
            string line = "{\"schema\":1,\"kind\":" + Text(kind) + ",\"owner\":\"DDOptimizer.SessionMonitor\",\"session\":" + Text(id) +
                ",\"pid\":" + pid + ",\"utc\":" + Text(DateTime.UtcNow.ToString("O",CultureInfo.InvariantCulture)) + fields + "}\n";
            byte[] data = Encoding.UTF8.GetBytes(line);
            if (data.Length > 8192 || stream.Position + data.Length > MaxFile - (kind == "end" ? 0 : 1024)) return false;
            stream.Write(data,0,data.Length); stream.Flush(true);
            LastWriteMs = (Stopwatch.GetTimestamp() - t) * 1000.0 / Stopwatch.Frequency;
            return true;
        }
        internal void Close(string reason, double elapsed)
        {
            try { Write("end",",\"termination\":" + Text(reason) + ",\"elapsedSeconds\":" + Num(elapsed)); }
            finally { try { stream.Dispose(); } finally { gate.Dispose(); } }
        }
    }

    internal sealed class GpuSample
    {
        internal double? Dedicated, Shared, WorkerCpu;
        internal bool Valid;
        internal int Instances;
        internal string Reason;
        internal static GpuSample Unknown(string why) { return new GpuSample { Reason = why }; }
    }
    // PDH has no safe cancellation API for a blocked provider. Keep exactly
    // one outstanding request on a dormant second background thread. After
    // 1.5 s the writer reports null and continues; never queue or overlap.
    internal sealed class GpuWorker : IDisposable
    {
        private readonly AutoResetEvent request = new AutoResetEvent(false), ready = new AutoResetEvent(false);
        private readonly ManualResetEvent stopping = new ManualResetEvent(false);
        private readonly int pid;
        private readonly Func<GpuSample> test;
        private readonly Thread thread;
        private GpuSample result;
        private bool outstanding, timedOut;
        internal GpuWorker(int pid, Func<GpuSample> test)
        {
            this.pid=pid;this.test=test;
            thread=new Thread(Run){IsBackground=true,Name="DDOptimizer PDH sampler"};
            thread.Start();
        }
        private void Run()
        {
            GpuReader reader=null;
            double prior=0;
            try {
                while(WaitHandle.WaitAny(new WaitHandle[]{stopping,request})==1) {
                    GpuSample g;
                    try {
                        if(test==null && reader==null)reader=new GpuReader(pid);
                        g=test!=null?test():reader.Read();
                    }catch{g=GpuSample.Unknown("counter-exception");}
                    if(g==null)g=GpuSample.Unknown("counter-null");
                    double now=NativeCounters.ThreadSeconds();
                    g.WorkerCpu=now>=prior && prior>=0?now-prior:(double?)null;
                    prior=now;result=g;ready.Set();
                }
            }finally{if(reader!=null)reader.Dispose();}
        }
        internal GpuSample Read(WaitHandle cancel)
        {
            if(outstanding) {
                if(!ready.WaitOne(0))return GpuSample.Unknown("pdh-still-pending");
                // Discard the late result; it is not contemporaneous. Its CPU
                // cost cannot be assigned to this interval.
                outstanding=false; timedOut=true;
            }
            request.Set();outstanding=true;
            int signal=WaitHandle.WaitAny(new WaitHandle[]{cancel,ready},1500);
            if(signal!=1){timedOut=true;return GpuSample.Unknown(signal==0?"session-stopping":"pdh-timeout");}
            outstanding=false;
            GpuSample g=result;
            if(timedOut){g.WorkerCpu=null;timedOut=false;}
            return g;
        }
        public void Dispose()
        {
            stopping.Set();
            // The editor never waits on this thread. Release handles only if
            // the provider returned; otherwise process exit reclaims them.
            if(thread.Join(50)){request.Dispose();ready.Dispose();stopping.Dispose();}
        }
    }

    internal sealed class GpuReader : IDisposable
    {
        [StructLayout(LayoutKind.Sequential)] private struct Item { public IntPtr Name; public uint Status; public long Value; }
        [DllImport("pdh.dll", EntryPoint="PdhOpenQueryW", CharSet=CharSet.Unicode, ExactSpelling=true)] private static extern uint Open(string source, IntPtr user, out IntPtr query);
        [DllImport("pdh.dll", EntryPoint="PdhAddEnglishCounterW", CharSet=CharSet.Unicode, ExactSpelling=true)] private static extern uint Add(IntPtr query,string path,IntPtr user,out IntPtr counter);
        [DllImport("pdh.dll", EntryPoint="PdhCollectQueryData")] private static extern uint Collect(IntPtr query);
        [DllImport("pdh.dll", EntryPoint="PdhCloseQuery")] private static extern uint Close(IntPtr query);
        [DllImport("pdh.dll", EntryPoint="PdhGetFormattedCounterArrayW", ExactSpelling=true)] private static extern uint ArrayValues(IntPtr counter,uint format,ref uint bytes,out uint items,IntPtr output);
        private readonly Regex pattern;
        private IntPtr query, dedicated, shared;
        private string reason = "query-unavailable";
        internal GpuReader(int pid)
        {
            pattern = new Regex("^pid_"+pid+@"_luid_[0-9a-fx_]+_phys_\d+$",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant);
            try {
                if (Open(null,IntPtr.Zero,out query)!=0) { query=IntPtr.Zero;return; }
                if (Add(query,@"\GPU Process Memory(*)\Dedicated Usage",IntPtr.Zero,out dedicated)!=0 ||
                    Add(query,@"\GPU Process Memory(*)\Shared Usage",IntPtr.Zero,out shared)!=0) { reason="counter-missing";Dispose(); }
            } catch { reason="pdh-unavailable";Dispose(); }
        }
        private Dictionary<string,long> ReadArray(IntPtr counter)
        {
            uint bytes=0, items;
            if (ArrayValues(counter,0x400,ref bytes,out items,IntPtr.Zero)!=0x800007d2 || bytes==0 || bytes>4194304) return null;
            IntPtr buffer=Marshal.AllocHGlobal((int)bytes);
            try {
                uint capacity=bytes;
                if(ArrayValues(counter,0x400,ref bytes,out items,buffer)!=0 || bytes>capacity) return null;
                int size=Marshal.SizeOf(typeof(Item));
                if(items > bytes/(uint)size) return null;
                var result=new Dictionary<string,long>(StringComparer.OrdinalIgnoreCase);
                for(int i=0;i<items;i++) {
                    var item=(Item)Marshal.PtrToStructure(IntPtr.Add(buffer,i*size),typeof(Item));
                    string name=Marshal.PtrToStringUni(item.Name);
                    if(name==null || !pattern.IsMatch(name))continue;
                    if(result.ContainsKey(name))result[name]=-1;
                    else result.Add(name,item.Status<=1 && item.Value>=0 ? item.Value : -1);
                }
                return result;
            } finally { Marshal.FreeHGlobal(buffer); }
        }
        internal static GpuSample Sum(Dictionary<string,long> a,Dictionary<string,long> b)
        {
            if(a==null||b==null)return GpuSample.Unknown("counter-read-failed");
            if(a.Count==0)return GpuSample.Unknown("instance-missing");
            if(a.Count!=b.Count||a.Any(x=>x.Value<0||!b.ContainsKey(x.Key)||b[x.Key]<0))return GpuSample.Unknown("instance-mismatch-or-invalid");
            try { return new GpuSample{Valid=true,Reason="ok",Instances=a.Count,Dedicated=a.Values.Sum()/1048576.0,Shared=b.Values.Sum()/1048576.0}; }
            catch { return GpuSample.Unknown("counter-overflow"); }
        }
        internal GpuSample Read()
        {
            if(query==IntPtr.Zero)return GpuSample.Unknown(reason);
            if(Collect(query)!=0)return GpuSample.Unknown("collect-failed");
            return Sum(ReadArray(dedicated),ReadArray(shared));
        }
        public void Dispose(){if(query!=IntPtr.Zero){try{Close(query);}catch{}query=IntPtr.Zero;}}
    }
    internal static class NativeCounters
    {
        [StructLayout(LayoutKind.Sequential)] private struct FT { public uint Low,High; internal ulong Value {get{return ((ulong)High<<32)|Low;}} }
        [StructLayout(LayoutKind.Sequential)] private struct MEM { public uint Length,Load;public ulong Total,Available,TotalPage,AvailablePage,TotalVirtual,AvailableVirtual,Extended; }
        [DllImport("kernel32.dll")] private static extern bool GetSystemTimes(out FT idle,out FT kernel,out FT user);
        [DllImport("kernel32.dll")] private static extern bool GlobalMemoryStatusEx(ref MEM mem);
        [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentThread();
        [DllImport("kernel32.dll")] private static extern bool GetThreadTimes(IntPtr thread,out FT creation,out FT exit,out FT kernel,out FT user);
        // PROCESS_MEMORY_COUNTERS_EX: two DWORDs followed by nine SIZE_Ts.
        // PrivateUsage is private committed bytes, not resident RAM.
        [StructLayout(LayoutKind.Sequential)] internal struct ProcessMemoryCountersEx {
            public uint Size, PageFaultCount;
            public UIntPtr PeakWorkingSet, WorkingSet, QuotaPeakPagedPool, QuotaPagedPool,
                QuotaPeakNonPagedPool, QuotaNonPagedPool, PagefileUsage, PeakPagefileUsage, PrivateUsage;
        }
        [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentProcess();
        [DllImport("psapi.dll", SetLastError=true, ExactSpelling=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetProcessMemoryInfo(IntPtr process, ref ProcessMemoryCountersEx counters, uint size);
        internal sealed class ProcessMemorySample {
            internal double? PrivateMiB, WorkingSetMiB;
            internal string Reason;
            internal string Fields() {
                return ",\"privateMiB\":" + Num(PrivateMiB) + ",\"workingSetMiB\":" + Num(WorkingSetMiB) +
                    ",\"memoryReason\":" + Text(Reason) + ",\"memorySource\":\"PSAPI\"";
            }
        }
        internal static ProcessMemorySample ReadProcessMemory() {
            try { return ReadProcessMemory(GetCurrentProcess()); }
            catch { return new ProcessMemorySample { Reason="counter-unavailable" }; }
        }
        internal static ProcessMemorySample ReadProcessMemory(IntPtr process) {
            var result = new ProcessMemorySample { Reason="counter-unavailable" };
            try {
                uint size=(uint)Marshal.SizeOf(typeof(ProcessMemoryCountersEx));
                var counters=new ProcessMemoryCountersEx { Size=size };
                if (!GetProcessMemoryInfo(process,ref counters,size)) return result;
                ulong priv=counters.PrivateUsage.ToUInt64(), working=counters.WorkingSet.ToUInt64();
                if (priv==0 || working==0) { result.Reason="invalid-zero"; return result; }
                result.PrivateMiB=priv/1048576.0; result.WorkingSetMiB=working/1048576.0;
                result.Reason="ok";
            } catch { }
            return result;
        }
        internal sealed class SystemSample {internal double? Available;internal ulong Idle,Total;internal bool Valid;}
        internal static double ThreadSeconds()
        {
            try {FT c,e,k,u;return GetThreadTimes(GetCurrentThread(),out c,out e,out k,out u)?(k.Value+u.Value)/10000000.0:-1;}
            catch{return -1;}
        }
        internal static SystemSample ReadSystem()
        {
            var s=new SystemSample();
            try {
                FT i,k,u;s.Valid=GetSystemTimes(out i,out k,out u);s.Idle=i.Value;s.Total=k.Value+u.Value;
                var mem=new MEM{Length=(uint)Marshal.SizeOf(typeof(MEM))};
                if(GlobalMemoryStatusEx(ref mem))s.Available=mem.Available/1048576.0;
            }catch{}
            return s;
        }
        internal static double? SystemRate(SystemSample a,SystemSample b)
        {
            if(!a.Valid||!b.Valid||b.Total<=a.Total||b.Idle<a.Idle||b.Idle-a.Idle>b.Total-a.Total)return null;
            return 100*(1-(b.Idle-a.Idle)/(double)(b.Total-a.Total));
        }
    }
}
