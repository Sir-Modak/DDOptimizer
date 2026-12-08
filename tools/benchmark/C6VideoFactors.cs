using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Security.Cryptography;
using System.Threading;
using HarmonyLib;

// C3 experimental QA-only boundary. No codec guessing, per-frame hooks,
// mutation of AVPro options/fields or native binary changes.
internal static class C6VideoFactors
{
    internal const string Owner = "org.ddoptimizer.scenario.c6-video-factors";
    internal const string Section = "Video";
    internal const string Key = "ExperimentalC6VideoFactors";
    internal const bool Default = false;
    internal const string Description = "Experimental AVPro standard latency; verified QA scope only, restart to change.";
    private const BindingFlags Instance = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
    private const BindingFlags Static = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;
    private static Assembly game;
    private static Action<string> log;
    private static bool configured;
    private static bool configuredHap;
    internal static void ConfigureQaHap(bool enabled) { configuredHap=enabled; }
    private static int thread;
    private static Harmony harmony;
    private static Binding binding;
    private static Func<object,string,int> gate;
    private static Func<bool> moduleReady;
    private static volatile bool armed;
    [ThreadStatic] private static Scope current;

    internal sealed class Binding
    {
        internal MethodInfo Scene, SceneOpen, BackendOpen, Begin;
        internal FieldInfo ScenePlayer, PlayerBackend, VideoApi, Hardware, LowLatency;
        internal MethodInfo SceneBridge, NativeBridge, HapSetter;
        internal string NativePath;
    }
    private sealed class Scope
    {
        internal object Player;
        internal string Path;
        internal int Asset;
        internal bool Consumed, NativeOpenSucceeded;
    }
    internal static void Configure(Assembly originalGame, bool enabled, Action<string> receipt)
    {
        // No patches and no AVPro load on an ordinary install, even if the
        // experimental setting is true. A verified adapter must arm it.
        game=originalGame;configured=enabled;log=receipt;
        thread=Thread.CurrentThread.ManagedThreadId;
    }

    private static string Hash(byte[] bytes)
    {
        using(var sha=SHA256.Create())return BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-","");
    }
    private static string HashFile(string path)
    {
        using(var f=File.OpenRead(path))using(var sha=SHA256.Create())return BitConverter.ToString(sha.ComputeHash(f)).Replace("-","");
    }
    private static void Need(bool condition)
    {
        if(!condition)throw new InvalidDataException("avpro-standard-latency-binding");
    }
    private static FieldInfo Field(Type t,string n,Type ft)
    {
        var f=t.GetField(n,Instance);
        Need(f!=null&&f.FieldType==ft&&!f.IsStatic);return f;
    }
    private static MethodInfo Method(Type t,string n,Type result,params Type[] args)
    {
        var m=t.GetMethod(n,Instance|Static,null,args,null);
        Need(m!=null&&m.DeclaringType==t&&m.ReturnType==result);return m;
    }
    private static byte[] Body(MethodInfo m,string expected,int size)
    {
        var b=m.GetMethodBody();
        Need(b!=null&&b.ExceptionHandlingClauses.Count==0);
        var bytes=b.GetILAsByteArray();
        Need(bytes.Length==size&&Hash(bytes)==expected);
        return bytes;
    }
    // Exact assembly identity plus complete IL hashes from original PE, and
    // stack/operand checks at both verified callsites. No fuzzy matching.
    internal static Binding Bind(Assembly originalGame,Assembly av,string nativePath)
    {
        Need(originalGame!=null&&av!=null&&HashFile(originalGame.Location)==AvProLatencyPins.GameSHA256&&HashFile(av.Location)==AvProLatencyPins.AVProSHA256);
        Need(Path.IsPathRooted(nativePath)&&File.Exists(nativePath)&&HashFile(nativePath)==AvProLatencyPins.NativeSHA256);
        var scene=originalGame.GetType("DynamicDungeons.Props.PropVideo",true);
        var player=av.GetType("RenderHeads.Media.AVProVideo.MediaPlayer",true);
        var backend=av.GetType("RenderHeads.Media.AVProVideo.WindowsMediaPlayer",true);
        var api=av.GetType("RenderHeads.Media.AVProVideo.Windows+VideoApi",true);
        var audio=av.GetType("RenderHeads.Media.AVProVideo.Windows+AudioOutput",true);
        var pathType=av.GetType("RenderHeads.Media.AVProVideo.MediaPathType",true);
        var hints=av.GetType("RenderHeads.Media.AVProVideo.MediaHints",true);
        var backendInterface=av.GetType("RenderHeads.Media.AVProVideo.IMediaPlayer",true);
        var native=backend.GetNestedType("Native",BindingFlags.Public|BindingFlags.NonPublic);
        Need(native!=null&&api.IsEnum&&audio.IsEnum&&pathType.IsEnum&&
            Enum.GetUnderlyingType(api)==typeof(int)&&Enum.GetUnderlyingType(audio)==typeof(int)&&Enum.GetUnderlyingType(pathType)==typeof(int)&&
            Enum.IsDefined(api,"MediaFoundation"));
        var b=new Binding{
            Scene=Method(scene,"BeginOpenMedia",typeof(void)),
            SceneOpen=Method(player,"OpenMedia",typeof(bool),pathType,typeof(string),typeof(bool)),
            BackendOpen=Method(backend,"OpenMedia",typeof(bool),typeof(string),typeof(long),typeof(string),hints,typeof(int),typeof(bool)),
            Begin=Method(native,"BeginOpenSource",typeof(IntPtr),typeof(IntPtr),api,audio,
                typeof(bool),typeof(bool),typeof(bool),typeof(bool),typeof(bool),typeof(bool),typeof(string),typeof(int),
                typeof(IntPtr[]),typeof(uint),typeof(int),typeof(string),typeof(bool)),
            ScenePlayer=Field(scene,"videoPlayer",player),PlayerBackend=Field(player,"_playerInterface",backendInterface),
            VideoApi=Field(backend,"_videoApi",api),Hardware=Field(backend,"_useHardwareDecoding",typeof(bool)),
            LowLatency=Field(backend,"_useLowLatency",typeof(bool)),NativePath=nativePath
        };
        Need(!b.Scene.IsStatic&&!b.SceneOpen.IsStatic&&!b.SceneOpen.IsVirtual&&!b.BackendOpen.IsStatic&&b.Begin.IsStatic&&
            (b.Begin.Attributes&MethodAttributes.PinvokeImpl)!=0);
        var import=(System.Runtime.InteropServices.DllImportAttribute)Attribute.GetCustomAttribute(b.Begin,typeof(System.Runtime.InteropServices.DllImportAttribute));
        Need(import!=null&&import.Value==AvProLatencyPins.NativeImport&&import.EntryPoint==AvProLatencyPins.NativeEntry);
        byte[] s=Body(b.Scene,AvProLatencyPins.SceneBodySHA256,AvProLatencyPins.SceneBodySize);
        byte[] w=Body(b.BackendOpen,AvProLatencyPins.BackendBodySHA256,AvProLatencyPins.BackendBodySize);
        Need(s[0x7f]==0x6f&&b.Scene.Module.ResolveMethod(BitConverter.ToInt32(s,0x80))==b.SceneOpen&&
            w[0x89]==0x7b&&b.BackendOpen.Module.ResolveField(BitConverter.ToInt32(w,0x8a))==b.LowLatency&&
            w[0xb6]==0x28&&b.BackendOpen.Module.ResolveMethod(BitConverter.ToInt32(w,0xb7))==b.Begin);
        // Reuse frozen C3 method pins; independently validate the exact H setter.
        Need(w[0xfe]==0x28&&w[0xf9]==0x7b);
        var hapField=Field(backend,"_useHapNotchLC",typeof(bool));
        Need(Equals(b.BackendOpen.Module.ResolveField(BitConverter.ToInt32(w,0xfa)),hapField));
        b.HapSetter=b.BackendOpen.Module.ResolveMethod(BitConverter.ToInt32(w,0xff)) as MethodInfo;
        Need(b.HapSetter!=null&&b.HapSetter.DeclaringType==native&&b.HapSetter.Name=="SetHapNotchLCEnabled"&&b.HapSetter.IsStatic&&
            (b.HapSetter.Attributes&MethodAttributes.PinvokeImpl)!=0&&b.HapSetter.GetParameters().Select(x=>x.ParameterType).SequenceEqual(new[]{typeof(IntPtr),typeof(bool)}));
        b.SceneBridge=typeof(C6VideoFactors).GetMethod(nameof(OpenScoped),Static).MakeGenericMethod(player,pathType);
        b.NativeBridge=typeof(C6VideoFactors).GetMethod(nameof(ForwardNative),Static).MakeGenericMethod(api,audio);
        // Bind closed strongly typed delegates without invoking either method.
        // This rejects any incompatible signature rather than reflection-invoking
        // native media and changing exception/marshalling semantics.
        typeof(C6VideoFactors).GetMethod(nameof(BindSceneDelegate),Static).MakeGenericMethod(player,pathType).Invoke(null,new object[]{b.SceneOpen});
        typeof(C6VideoFactors).GetMethod(nameof(BindNativeDelegate),Static).MakeGenericMethod(api,audio).Invoke(null,new object[]{b.Begin});
        return b;
    }
    private static class SceneCall<TPlayer,TPath>
    {
        internal static Func<TPlayer,TPath,string,bool,bool> Original;
    }
    private static void BindSceneDelegate<TPlayer,TPath>(MethodInfo m)
    {
        SceneCall<TPlayer,TPath>.Original=(Func<TPlayer,TPath,string,bool,bool>)Delegate.CreateDelegate(typeof(Func<TPlayer,TPath,string,bool,bool>),m);
    }
    internal delegate IntPtr NativeCall<TApi,TAudio>(IntPtr instance,TApi api,TAudio audio,bool hw,bool sync,bool mips,bool alpha,bool low,bool ten,string device,int rate,IntPtr[] filters,uint count,int audio360,string headers,bool option);
    private static class NativeTarget<TApi,TAudio>
    {
        internal static NativeCall<TApi,TAudio> Original;
    }
    private static void BindNativeDelegate<TApi,TAudio>(MethodInfo m)
    {
        NativeTarget<TApi,TAudio>.Original=(NativeCall<TApi,TAudio>)Delegate.CreateDelegate(typeof(NativeCall<TApi,TAudio>),m);
    }
    private static bool LocalPath(string p)
    {
        return !string.IsNullOrEmpty(p)&&p.Length>=4&&char.IsLetter(p[0])&&p[1]==':'&&(p[2]=='\\'||p[2]=='/')&&
            string.Equals(Path.GetFullPath(p),p,StringComparison.OrdinalIgnoreCase);
    }
    private static bool SamePath(string a,string b)=>LocalPath(a)&&LocalPath(b)&&string.Equals(a,b,StringComparison.OrdinalIgnoreCase);
    private static bool IsNativeModule(string expected)
    {
        try{
            string name=Path.GetFileName(expected);
            using(var p=Process.GetCurrentProcess()){
                var matches=p.Modules.Cast<ProcessModule>().Where(m=>string.Equals(m.ModuleName,name,StringComparison.OrdinalIgnoreCase)).ToArray();
                return matches.Length==1&&SamePath(Path.GetFullPath(matches[0].FileName),expected);
            }
        }catch{return false;}
    }
    // The delegate belongs to the existing owned-test adapter. It returns 1/2
    // only for the two verified manifest assets while the owned copy is open.
    // No production path/hash allowlist or general codec inference is shipped.
    // Off mode may be armed ONLY by the QA adapter to observe native arguments.
    internal static bool ArmQaScope(Func<object,string,int> eligible)
    {
        if(game==null||eligible==null||armed||Thread.CurrentThread.ManagedThreadId!=thread)return false;
        try{
            var av=AppDomain.CurrentDomain.GetAssemblies().SingleOrDefault(a=>a.GetName().Name=="AVProVideo.Runtime")??Assembly.Load("AVProVideo.Runtime");
            string data=Path.GetDirectoryName(Path.GetDirectoryName(game.Location));
            string native=Path.GetFullPath(Path.Combine(data,AvProLatencyPins.NativeRelativePath.Replace('/',Path.DirectorySeparatorChar)));
            binding=Bind(game,av,native);
            foreach(var m in new[]{binding.Scene,binding.BackendOpen})
                Need(Harmony.GetPatchInfo(m)==null||!Harmony.GetPatchInfo(m).Owners.Any());
            gate=eligible;moduleReady=()=>IsNativeModule(native);
            harmony=new Harmony(Owner);
            harmony.Patch(binding.Scene,transpiler:new HarmonyMethod(typeof(C6VideoFactors).GetMethod(nameof(RewriteScene),Static)));
            harmony.Patch(binding.BackendOpen,transpiler:new HarmonyMethod(typeof(C6VideoFactors).GetMethod(nameof(RewriteNative),Static)));
            Need(new[]{binding.Scene,binding.BackendOpen}.All(m=>Harmony.GetPatchInfo(m).Owners.SequenceEqual(new[]{Owner})));
            armed=true;
            Report("DDOPTAVPRO armed configured="+(configured?1:0));
            return true;
        }catch{
            Disarm();
            Report("DDOPTAVPRO rejected");
            return false;
        }
    }
    internal static void Disarm()
    {
        // Disable first. In-flight bridges always preserve native fallback;
        // delegates remain valid even if Harmony cannot remove a detour.
        armed=false;gate=null;moduleReady=null;
        if(harmony!=null){try{harmony.UnpatchSelf();}catch{Report("DDOPTAVPRO teardown-fallback");}harmony=null;}
        current=null;
    }
    internal static void Disable()
    {
        Disarm();game=null;configured=false;log=null;
    }
    private static void Report(string message)
    {
        try{log?.Invoke(message);}catch{}
    }

    // Only the exact native DD call is wrapped. No context exists during other
    // work in BeginOpenMedia. Nested calls restore the prior scope on every exit.
    private static bool OpenScoped<TPlayer,TPath>(TPlayer player,TPath type,string path,bool autoplay,object prop)
    {
        var previous=current;current=null;
        try{
            try{
                if(armed&&Thread.CurrentThread.ManagedThreadId==thread&&binding!=null&&gate!=null&&
                    prop!=null&&prop.GetType()==binding.Scene.DeclaringType&&ReferenceEquals(binding.ScenePlayer.GetValue(prop),player)&&
                    Convert.ToInt32(type)==0&&LocalPath(path)){
                    int id=gate(prop,path);
                    if(id==1||id==2)current=new Scope{Player=player,Path=path,Asset=id};
                }
            }catch{current=null;}
            // callvirt's null receiver must still throw, not become a native open.
            if(ReferenceEquals(player,null))throw new NullReferenceException();
            return SceneCall<TPlayer,TPath>.Original(player,type,path,autoplay);
        }finally{current=previous;}
    }
    // Replace the one BeginOpenSource call with a typed bridge. The entire
    // original argument list is passed unchanged except the single bool.
    // Original P/Invoke handles native marshaling and error behavior.
    private static IntPtr ForwardNative<TApi,TAudio>(IntPtr instance,TApi api,TAudio audio,bool hw,bool sync,bool mips,bool alpha,bool low,bool ten,string device,int rate,IntPtr[] filters,uint count,int audio360,string headers,bool option,object backend,string path)
    {
        int asset=0;
        bool forwarded=low;
        try{
            var s=current;
            if(armed&&Thread.CurrentThread.ManagedThreadId==thread&&s!=null&&!s.Consumed&&binding!=null&&
                backend!=null&&backend.GetType()==binding.BackendOpen.DeclaringType&&ReferenceEquals(binding.PlayerBackend.GetValue(s.Player),backend)&&
                SamePath(s.Path,path)&&string.Equals(api.ToString(),"MediaFoundation",StringComparison.Ordinal)&&hw&&
                (bool)binding.Hardware.GetValue(backend)&&Equals(binding.VideoApi.GetValue(backend),api)&&moduleReady!=null&&moduleReady()){
                s.Consumed=true;asset=s.Asset;
                if(configured)forwarded=false;
            }
        }catch{asset=0;forwarded=low;}
        // Receipt at actual delegate invocation boundary, not a desired field
        // value. No path, pointer, file name, user content or per-frame logging.
        try{
            IntPtr result=NativeTarget<TApi,TAudio>.Original(instance,api,audio,hw,sync,mips,alpha,forwarded,ten,device,rate,filters,count,audio360,headers,option);
            if(asset!=0&&current!=null)current.NativeOpenSucceeded=result!=IntPtr.Zero;
            if(asset!=0)Report("DDOPTAVPRO open asset="+asset+" original="+(low?1:0)+" forwarded="+(forwarded?1:0)+" begin="+(result==IntPtr.Zero?"zero":"nonzero"));
            return result;
        }catch{
            if(asset!=0)Report("DDOPTAVPRO open asset="+asset+" original="+(low?1:0)+" forwarded="+(forwarded?1:0)+" begin=exception");
            throw;
        }
    }

    private static IEnumerable<CodeInstruction> ReplaceCall(IEnumerable<CodeInstruction> instructions,MethodInfo target,MethodInfo replacement,bool scene)
    {
        var code=instructions.ToList();
        var matches=code.Select((x,i)=>new{x,i}).Where(x=>x.x.opcode==(scene?OpCodes.Callvirt:OpCodes.Call)&&Equals(x.x.operand,target)).ToArray();
        Need(matches.Length==1);
        int index=matches[0].i;
        // Exact audited sites have no incoming branch or EH boundary. Reject
        // any transformed shape rather than move labels or exception blocks.
        Need(code[index].labels.Count==0&&code[index].blocks.Count==0&&index>0);
        if(scene){
            Need(code[index-1].opcode==OpCodes.Ldc_I4_0);
            code.Insert(index++,new CodeInstruction(OpCodes.Ldarg_0));
        }else{
            // ldarg.s 5 is the final original bool; full raw method hash and
            // low-latency load check were verified before this transformation.
            Need(code[index-1].opcode==OpCodes.Ldarg_S||code[index-1].opcode==OpCodes.Ldarg);
            code.Insert(index++,new CodeInstruction(OpCodes.Ldarg_0));
            code.Insert(index++,new CodeInstruction(OpCodes.Ldarg_1));
        }
        code[index]=new CodeInstruction(OpCodes.Call,replacement);
        return code;
    }
    private static IEnumerable<CodeInstruction> RewriteScene(IEnumerable<CodeInstruction> instructions)=>ReplaceCall(instructions,binding.SceneOpen,binding.SceneBridge,true);
    private static bool ForwardHap(bool original,object backend)
    {
        bool forwarded=original; int asset=0;
        try{
            var s=current;
            if(armed&&Thread.CurrentThread.ManagedThreadId==thread&&s!=null&&s.Consumed&&s.NativeOpenSucceeded&&
                backend!=null&&backend.GetType()==binding.BackendOpen.DeclaringType&&
                ReferenceEquals(binding.PlayerBackend.GetValue(s.Player),backend)&&moduleReady!=null&&moduleReady()){
                asset=s.Asset;
                if(configuredHap)forwarded=false;
            }
        }catch{asset=0;forwarded=original;}
        if(asset!=0)Report("DDOPTAVPRO hap asset="+asset+" original="+(original?1:0)+" forwarded="+(forwarded?1:0));
        return forwarded;
    }
    private static IEnumerable<CodeInstruction> RewriteNative(IEnumerable<CodeInstruction> instructions)
    {
        var code=ReplaceCall(instructions,binding.Begin,binding.NativeBridge,false).ToList();
        var sites=code.Select((x,i)=>new{x,i}).Where(x=>x.x.opcode==OpCodes.Call&&Equals(x.x.operand,binding.HapSetter)).ToArray();
        Need(sites.Length==1);
        int index=sites[0].i;
        Need(index>0&&code[index].labels.Count==0&&code[index].blocks.Count==0&&
            code[index-1].opcode==OpCodes.Ldfld&&Equals(code[index-1].operand,binding.BackendOpen.DeclaringType.GetField("_useHapNotchLC",Instance)));
        code.Insert(index++,new CodeInstruction(OpCodes.Ldarg_0));
        code.Insert(index,new CodeInstruction(OpCodes.Call,typeof(C6VideoFactors).GetMethod(nameof(ForwardHap),Static)));
        return code;
    }
}
