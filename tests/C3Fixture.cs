using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.Loader;
using System.Runtime.CompilerServices;
using HarmonyLib;
using Mono.Cecil;
using CIL=Mono.Cecil.Cil;
using OpCode=System.Reflection.Emit.OpCode;
using OpCodes=System.Reflection.Emit.OpCodes;

internal static class C3Fixture
{
    static Type helper;
    static BindingFlags Static=BindingFlags.Static|BindingFlags.NonPublic|BindingFlags.Public;
    static BindingFlags Instance=BindingFlags.Instance|BindingFlags.NonPublic|BindingFlags.Public;
    static object binding;
    static readonly List<string> passed=new List<string>();
    static readonly List<string> receipts=new List<string>();
    static void Check(bool v,string name){if(!v)throw new InvalidDataException(name);passed.Add(name);}
    static MethodInfo M(string n)=>helper.GetMethod(n,Static);
    static void Set(string n,object v)=>helper.GetField(n,Static).SetValue(null,v);
    static object Get(string n)=>helper.GetField(n,Static).GetValue(null);
    static void B(string n,object v)=>binding.GetType().GetField(n,Instance).SetValue(binding,v);
    static object BG(string n)=>binding.GetType().GetField(n,Instance).GetValue(binding);
    static object Call(string n,params object[] args)=>M(n).Invoke(null,args);
    static bool Reject(Action a){try{a();return false;}catch(TargetInvocationException ex){return ex.GetBaseException() is InvalidDataException;}}
    static int Main(string[] args)
    {
        try{
            Run(args);
            foreach(string name in passed)Console.WriteLine("PASS "+name);
            Console.WriteLine("PASS targeted-fixture-complete");
            return 0;
        }catch(Exception ex){
            foreach(string name in passed)Console.WriteLine("PASS "+name);
            var e=ex.GetBaseException();
            Console.WriteLine("FAIL "+e.GetType().Name+(e is InvalidDataException?" "+e.Message:""));
            return 1;
        }
    }
    static List<CodeInstruction> Original(MethodDefinition m,Module runtime)
    {
        var labels=new Dictionary<CIL.Instruction,Label>();
        var labelSource=new DynamicMethod("Labels",typeof(void),Type.EmptyTypes).GetILGenerator();
        foreach(var i in m.Body.Instructions){
            if(i.Operand is CIL.Instruction target&&!labels.ContainsKey(target))labels.Add(target,labelSource.DefineLabel());
            if(i.Operand is CIL.Instruction[] many)foreach(var x in many)if(!labels.ContainsKey(x))labels.Add(x,labelSource.DefineLabel());
        }
        var ops=typeof(OpCodes).GetFields().Where(x=>x.FieldType==typeof(OpCode)).Select(x=>(OpCode)x.GetValue(null)).ToDictionary(x=>x.Name);
        var list=new List<CodeInstruction>();
        foreach(var i in m.Body.Instructions){
            // Only callsite identity is used by the product transpiler. Resolve
            // method references when possible; preserve all other operands.
            object operand=i.Operand;
            if(operand is MethodReference mr){try{operand=runtime.ResolveMethod(mr.MetadataToken.ToInt32());}catch{}}
            else if(operand is CIL.Instruction target)operand=labels[target];
            else if(operand is CIL.Instruction[] many)operand=many.Select(x=>labels[x]).ToArray();
            string name=i.OpCode.Name;
            if(i.OpCode.OperandType==CIL.OperandType.ShortInlineBrTarget)name=name.Substring(0,name.Length-2);
            var ci=new CodeInstruction(ops[name],operand);
            if(labels.ContainsKey(i))ci.labels.Add(labels[i]);
            list.Add(ci);
        }
        return list;
    }
    static void VerifyRewrite(MethodDefinition m,Module module,bool scene)
    {
        string name=scene?"Scene":"Native";
        var before=Original(m,module);
        var original=scene?(MethodInfo)BG("SceneOpen"):(MethodInfo)BG("Begin");
        var replacement=scene?(MethodInfo)BG("SceneBridge"):(MethodInfo)BG("NativeBridge");
        int at=before.FindIndex(x=>Equals(x.operand,original)&&x.opcode==(scene?OpCodes.Callvirt:OpCodes.Call));
        Check(at>=0&&before.Count(x=>Equals(x.operand,original)&&x.opcode==(scene?OpCodes.Callvirt:OpCodes.Call))==1,"native-one-call-"+name);
        var after=((IEnumerable<CodeInstruction>)Call("Rewrite"+name,before)).ToList();
        int extra=scene?1:2;
        Check(after.Count==before.Count+extra&&after[at].opcode==OpCodes.Ldarg_0&&
            (scene||after[at+1].opcode==OpCodes.Ldarg_1)&&after[at+extra].opcode==OpCodes.Call&&Equals(after[at+extra].operand,replacement),"exact-rewrite-"+name);
        Check(before.Take(at).SequenceEqual(after.Take(at))&&before.Skip(at+1).SequenceEqual(after.Skip(at+extra+1)),"all-other-instructions-identical-"+name);
        var a=original.GetParameters().Select(x=>x.ParameterType).ToList();
        if(scene)a.Insert(0,original.DeclaringType);
        a.Add(typeof(object));if(!scene)a.Add(typeof(string));
        Check(a.SequenceEqual(replacement.GetParameters().Select(x=>x.ParameterType))&&replacement.ReturnType==original.ReturnType,"typed-stack-"+name);
        var duplicate=new List<CodeInstruction>(before);duplicate.Add(new CodeInstruction(scene?OpCodes.Callvirt:OpCodes.Call,original));
        Check(Reject(()=>Call("Rewrite"+name,duplicate)),"duplicate-rejected-"+name);
        var missing=before.Where((x,i)=>i!=at).ToList();
        Check(Reject(()=>Call("Rewrite"+name,missing)),"missing-rejected-"+name);
        var branch=new List<CodeInstruction>(before);branch[at]=new CodeInstruction(before[at]);
        branch[at].labels.Add(new DynamicMethod("Label",typeof(void),Type.EmptyTypes).GetILGenerator().DefineLabel());
        Check(Reject(()=>Call("Rewrite"+name,branch)),"branch-target-rejected-"+name);
    }
    static void Run(string[] args)
    {
        string managed=Path.GetDirectoryName(Path.GetFullPath(args[0])),core=args[3];
        AssemblyLoadContext.Default.Resolving+=(ctx,n)=>{
            foreach(string dir in new[]{managed,core}){string p=Path.Combine(dir,n.Name+".dll");if(File.Exists(p))return ctx.LoadFromAssemblyPath(p);}
            return null;
        };
        var game=Assembly.LoadFrom(Path.GetFullPath(args[0]));var av=Assembly.LoadFrom(Path.GetFullPath(args[1]));
        var optimizer=Assembly.LoadFrom(Path.GetFullPath(args[2]));
        helper=optimizer.GetType("AvProStandardLatency",true);
        Check((bool)helper.GetField("Default",Static).GetRawConstantValue()==false,"default-off");
        binding=Call("Bind",game,av,args[4]);Set("binding",binding);
        Check(binding!=null,"actual-pinned-bindings-and-delegates");
        using(var gd=AssemblyDefinition.ReadAssembly(args[0]))
        using(var ad=AssemblyDefinition.ReadAssembly(args[1])){
            var scene=gd.MainModule.GetType("DynamicDungeons.Props.PropVideo").Methods.Single(x=>x.Name=="BeginOpenMedia");
            var native=ad.MainModule.GetType("RenderHeads.Media.AVProVideo.WindowsMediaPlayer").Methods.Single(x=>x.Name=="OpenMedia"&&x.Parameters.Count==6);
            Check(scene.Body.ExceptionHandlers.Count==0&&native.Body.ExceptionHandlers.Count==0,"actual-no-eh-boundaries");
            VerifyRewrite(scene,game.ManifestModule,true);VerifyRewrite(native,av.ManifestModule,false);
        }
        // Actual compiled plugin, not reimplemented policy. Use fake managed
        // players and native stub only in this separate test process.
        binding=Activator.CreateInstance(binding.GetType(),true);
        B("Scene",typeof(Scene).GetMethod(nameof(Scene.BeginOpenMedia)));
        B("SceneOpen",typeof(Player).GetMethod(nameof(Player.OpenMedia)));
        B("BackendOpen",typeof(Backend).GetMethod(nameof(Backend.OpenMedia)));
        B("Begin",typeof(NativeStub).GetMethod(nameof(NativeStub.Begin)));
        B("ScenePlayer",typeof(Scene).GetField(nameof(Scene.player)));
        B("PlayerBackend",typeof(Player).GetField(nameof(Player.backend)));
        B("VideoApi",typeof(Backend).GetField(nameof(Backend.api)));
        B("Hardware",typeof(Backend).GetField(nameof(Backend.hw)));
        B("LowLatency",typeof(Backend).GetField(nameof(Backend.low)));
        B("SceneBridge",M("OpenScoped").MakeGenericMethod(typeof(Player),typeof(PathKind)));
        B("NativeBridge",M("ForwardNative").MakeGenericMethod(typeof(Api),typeof(Audio)));
        M("BindSceneDelegate").MakeGenericMethod(typeof(Player),typeof(PathKind)).Invoke(null,new object[]{BG("SceneOpen")});
        M("BindNativeDelegate").MakeGenericMethod(typeof(Api),typeof(Audio)).Invoke(null,new object[]{BG("Begin")});
        Set("binding",binding);Set("thread",System.Threading.Thread.CurrentThread.ManagedThreadId);
        Set("log",(Action<string>)(x=>receipts.Add(x)));
        Set("moduleReady",(Func<bool>)(()=>true));
        var b=new Backend();var player=new Player{backend=b};var owner=new Scene{player=player};
        var other=new Scene{player=new Player{backend=new Backend()}};
        Set("gate",(Func<object,string,int>)((o,path)=>ReferenceEquals(o,owner)&&path==Good?1:0));
        Set("armed",true);
        var scoped=(SceneBridge)((MethodInfo)BG("SceneBridge")).CreateDelegate(typeof(SceneBridge));
        bridge=(NativeBridge)((MethodInfo)BG("NativeBridge")).CreateDelegate(typeof(NativeBridge));

        void Test(bool enabled,bool original,bool expected,string label){
            Set("configured",enabled);b.low=original;NativeStub.Reset();
            bool result=scoped(player,PathKind.Absolute,Good,false,owner);
            Check(result&&NativeStub.Calls==1&&NativeStub.LastLow==expected&&NativeStub.SameArgs(b),"actual-forward-"+label);
            Check(b.low==original&&b.api==Api.MediaFoundation&&b.hw,"fields-unchanged-"+label);
            Check(Get("current")==null,"scope-clean-"+label);
        }
        Test(false,true,true,"off");Test(true,true,false,"on");Test(true,false,false,"original-false");
        Check(receipts.Any(x=>x=="DDOPTAVPRO open asset=1 original=1 forwarded=1 begin=nonzero")&&
            receipts.Any(x=>x=="DDOPTAVPRO open asset=1 original=1 forwarded=0 begin=nonzero"),"actual-native-argument-receipts");
        Set("configured",true);b.low=true;
        NativeStub.Reset();scoped(other.player,PathKind.Absolute,Good,false,other);
        Check(NativeStub.LastLow&&NativeStub.Calls==1,"unrelated-player");
        NativeStub.Reset();scoped(player,PathKind.Absolute,Bad,false,owner);
        Check(NativeStub.LastLow&&NativeStub.Calls==1,"unknown-media");
        NativeStub.Reset();scoped(player,PathKind.Relative,Good,false,owner);
        Check(NativeStub.LastLow,"unknown-path-kind");
        NativeStub.Reset();scoped(player,PathKind.Absolute,@"\\server\file.mp4",false,owner);
        Check(NativeStub.LastLow,"network-path");
        NativeStub.Reset();b.api=Api.DirectShow;scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow,"directshow-unchanged");
        NativeStub.Reset();b.api=Api.WinRT;scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow,"winrt-unchanged");
        b.api=Api.MediaFoundation;b.hw=false;NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow,"software-unchanged");b.hw=true;
        Set("moduleReady",(Func<bool>)(()=>false));NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow,"native-module-unrecognized");
        Set("moduleReady",(Func<bool>)(()=>throw new InvalidOperationException()));NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow,"native-module-exception-fallback");
        Set("moduleReady",(Func<bool>)(()=>true));
        Set("gate",(Func<object,string,int>)((o,path)=>throw new InvalidOperationException()));NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow&&Get("current")==null,"eligibility-exception-fallback");
        Set("gate",(Func<object,string,int>)((o,path)=>ReferenceEquals(o,owner)&&path==Good?1:0));
        player.alternate=other.player.backend;NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow,"backend-owner-mismatch");player.alternate=null;
        player.twice=true;NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.Lows.SequenceEqual(new[]{false,true}),"one-forward-per-open");player.twice=false;
        player.nested=()=>scoped(other.player,PathKind.Absolute,Good,false,other);
        NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.Lows.SequenceEqual(new[]{true,false})&&Get("current")==null,"nested-ineligible-open-isolated");player.nested=null;
        NativeStub.Reset();NativeStub.Fail=true;Check(!scoped(player,PathKind.Absolute,Good,false,owner)&&NativeStub.Calls==1&&!NativeStub.LastLow&&Get("current")==null,"native-failed-open-preserved");
        NativeStub.Reset();NativeStub.Throw=true;bool threw=false;try{scoped(player,PathKind.Absolute,Good,false,owner);}catch(InvalidOperationException){threw=true;}
        Check(threw&&Get("current")==null&&NativeStub.Calls==1,"native-exception-preserved");
        Test(true,true,false,"reopen-after-failure");
        Call("Disarm");NativeStub.Reset();scoped(player,PathKind.Absolute,Good,false,owner);
        Check(NativeStub.LastLow&&!(bool)Get("armed")&&Get("gate")==null&&Get("current")==null,"disarm-fallback");
        // Exercise real Harmony patch/unpatch on synthetic methods only. This
        // is not a claim that Unity Mono has executed the product patch.
        var harm=new Harmony("org.ddoptimizer.fixture.c3");
        try{
            Set("harmony",harm);
            var t=typeof(Lifecycle).GetMethod(nameof(Lifecycle.Value));
            harm.Patch(t,postfix:new HarmonyMethod(typeof(Lifecycle).GetMethod(nameof(Lifecycle.Postfix))));
            Check(Harmony.GetPatchInfo(t).Owners.Contains(harm.Id),"harmony-owner-installed");
            Check(Lifecycle.Value()==2,"harmony-fixture-detour");
            Call("Disarm");
            Check(Harmony.GetPatchInfo(t)==null||!Harmony.GetPatchInfo(t).Owners.Contains(harm.Id),"harmony-owner-unpatched");
            Check(Lifecycle.Value()==1,"harmony-native-restored");
        }finally{harm.UnpatchSelf();}
        // Binding rejection on deliberately absent native path, no media invoked.
        Check(Reject(()=>Call("Bind",game,av,args[4]+".absent")),"incompatible-native-rejected");
        Call("Configure",game,true,(Action<string>)(x=>receipts.Add(x)));
        Check(!(bool)Get("armed")&&Get("harmony")==null,"configure-alone-no-patches");
        Call("Disable");
        Check(Get("game")==null&&!(bool)Get("armed"),"disable-clears-state");
    }
    const string Good=@"C:\DDOptimizerFixture\background.mp4",Bad=@"C:\DDOptimizerFixture\unknown.mp4";
    public enum PathKind{Absolute=0,Relative=1}
    public enum Api{MediaFoundation=0,DirectShow=1,WinRT=2}
    public enum Audio{System=0,Unity=1}
    public delegate bool SceneBridge(Player p,PathKind kind,string path,bool autoplay,object owner);
    public delegate IntPtr NativeBridge(IntPtr instance,Api api,Audio audio,bool hw,bool sync,bool mips,bool alpha,bool low,bool ten,string device,int rate,IntPtr[] filters,uint count,int audio360,string headers,bool option,object backend,string path);
    static NativeBridge bridge;
    public sealed class Scene{
        public Player player;
        [MethodImpl(MethodImplOptions.NoInlining)]public void BeginOpenMedia(){player.OpenMedia(PathKind.Absolute,Good,false);}
    }
    public sealed class Player{
        public Backend backend,alternate;public bool twice;public Action nested;
        public bool OpenMedia(PathKind kind,string path,bool autoplay){
            nested?.Invoke();
            var target=alternate??backend;
            bool r=target.OpenMedia(path,0,"headers",0,0,false);
            if(twice)target.OpenMedia(path,0,"headers",0,0,false);
            return r;
        }
    }
    public sealed class Backend{
        public Api api=Api.MediaFoundation;public bool hw=true,low=true;
        public readonly IntPtr[] filters={new IntPtr(71),new IntPtr(92)};
        public bool OpenMedia(string path,long offset,string headers,int hints,int flag,bool option){
            return bridge(new IntPtr(47),api,Audio.Unity,hw,false,true,false,low,true,"device",48000,filters,2,13,headers,option,this,path)!=IntPtr.Zero;
        }
    }
    public static class NativeStub{
        public static int Calls;public static bool LastLow,Fail,Throw;
        public static List<bool> Lows=new List<bool>();static object[] last;
        public static void Reset(){Calls=0;LastLow=false;Fail=Throw=false;Lows.Clear();last=null;}
        public static IntPtr Begin(IntPtr instance,Api api,Audio audio,bool hw,bool sync,bool mips,bool alpha,bool low,bool ten,string device,int rate,IntPtr[] filters,uint count,int audio360,string headers,bool option){
            Calls++;LastLow=low;Lows.Add(low);last=new object[]{instance,api,audio,hw,sync,mips,alpha,ten,device,rate,filters,count,audio360,headers,option};
            if(Throw)throw new InvalidOperationException("fixture-native-exception");
            return Fail?IntPtr.Zero:new IntPtr(123);
        }
        public static bool SameArgs(Backend b)=>last.SequenceEqual(new object[]{new IntPtr(47),b.api,Audio.Unity,b.hw,false,true,false,true,"device",48000,b.filters,(uint)2,13,"headers",false});
    }
    public static class Lifecycle{
        [MethodImpl(MethodImplOptions.NoInlining)]public static int Value()=>1;
        public static void Postfix(ref int __result){__result++;}
    }
}
