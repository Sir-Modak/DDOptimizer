using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using HarmonyLib;

public static class C3DesktopFixture
{
    static Type helper;
    static object binding;
    const BindingFlags S=BindingFlags.Static|BindingFlags.NonPublic|BindingFlags.Public;
    const BindingFlags I=BindingFlags.Instance|BindingFlags.NonPublic|BindingFlags.Public;
    static string good=@"C:\DDOptimizerFixture\background.mp4";
    static void Check(bool v,string n){if(!v)throw new InvalidDataException(n);Console.WriteLine("PASS "+n);}
    static MethodInfo M(string n){return helper.GetMethod(n,S);}
    static object Call(string n,params object[] args){return M(n).Invoke(null,args);}
    static void Set(string n,object v){helper.GetField(n,S).SetValue(null,v);}
    static object Get(string n){return helper.GetField(n,S).GetValue(null);}
    static void B(string n,object v){binding.GetType().GetField(n,I).SetValue(binding,v);}
    static object BG(string n){return binding.GetType().GetField(n,I).GetValue(binding);}
    public enum PathKind{Absolute=0}
    public enum Api{MediaFoundation=0}
    public enum Audio{Unity=1}
    public sealed class Scene{
        public Player player;
        [MethodImpl(MethodImplOptions.NoInlining)]
        public void BeginOpenMedia(){player.OpenMedia(PathKind.Absolute,good,false);}
    }
    public sealed class Player{
        public Backend backend;
        [MethodImpl(MethodImplOptions.NoInlining)]
        public bool OpenMedia(PathKind kind,string path,bool autoplay){return backend.OpenMedia(path,0,"headers",0,0,false);}
    }
    public sealed class Backend{
        public Api api=Api.MediaFoundation;public bool hw=true,low=true;
        public IntPtr[] filters=new[]{new IntPtr(71),new IntPtr(92)};
        [MethodImpl(MethodImplOptions.NoInlining)]
        public bool OpenMedia(string path,long offset,string headers,int hints,int flag,bool option){
            return NativeStub.Begin(new IntPtr(47),api,Audio.Unity,hw,false,true,false,low,true,"device",48000,filters,2,13,headers,option)!=IntPtr.Zero;
        }
    }
    public static class NativeStub{
        public static int Calls;public static bool LastLow,Args;
        public static Backend Expected;
        [MethodImpl(MethodImplOptions.NoInlining)]
        public static IntPtr Begin(IntPtr instance,Api api,Audio audio,bool hw,bool sync,bool mips,bool alpha,bool low,bool ten,string device,int rate,IntPtr[] filters,uint count,int audio360,string headers,bool option){
            Calls++;LastLow=low;Args=instance==new IntPtr(47)&&api==Api.MediaFoundation&&audio==Audio.Unity&&hw&&!sync&&mips&&!alpha&&ten&&device=="device"&&rate==48000&&Object.ReferenceEquals(filters,Expected.filters)&&count==2&&audio360==13&&headers=="headers"&&!option;
            return new IntPtr(123);
        }
    }
    public static int Run(string candidate,string managed,string native){
        Harmony harm=null;
        string stage="load";
        try{
            var optimizer=Assembly.LoadFrom(candidate);
            helper=optimizer.GetType("AvProStandardLatency",true);
            var game=Assembly.LoadFrom(Path.Combine(managed,"Assembly-CSharp.dll"));
            var av=Assembly.LoadFrom(Path.Combine(managed,"AVProVideo.Runtime.dll"));
            stage="binding-rejection";
            bool rejected=false;
            try{Call("Bind",game,av,native+".absent");}catch(TargetInvocationException ex){rejected=ex.GetBaseException() is InvalidDataException;}
            Check(rejected,"incompatible-native-rejected");
            Call("Configure",game,true,(Action<string>)(x=>{}));
            Check(!(bool)Get("armed")&&Get("harmony")==null,"configure-alone-no-patches");
            Call("Configure",typeof(C3DesktopFixture).Assembly,true,(Action<string>)(x=>{}));
            Check(!(bool)Call("ArmQaScope",(Func<object,string,int>)((o,p)=>1))&&Get("harmony")==null&&!(bool)Get("armed"),"failed-binding-arm-rejected");
            Call("Disable");
            stage="synthetic-binding";
            binding=Activator.CreateInstance(helper.GetNestedType("Binding",BindingFlags.NonPublic),true);
            B("Scene",typeof(Scene).GetMethod("BeginOpenMedia"));
            B("SceneOpen",typeof(Player).GetMethod("OpenMedia"));
            B("BackendOpen",typeof(Backend).GetMethod("OpenMedia"));
            B("Begin",typeof(NativeStub).GetMethod("Begin"));
            B("ScenePlayer",typeof(Scene).GetField("player"));B("PlayerBackend",typeof(Player).GetField("backend"));
            B("VideoApi",typeof(Backend).GetField("api"));B("Hardware",typeof(Backend).GetField("hw"));B("LowLatency",typeof(Backend).GetField("low"));
            B("SceneBridge",M("OpenScoped").MakeGenericMethod(typeof(Player),typeof(PathKind)));
            B("NativeBridge",M("ForwardNative").MakeGenericMethod(typeof(Api),typeof(Audio)));
            M("BindSceneDelegate").MakeGenericMethod(typeof(Player),typeof(PathKind)).Invoke(null,new object[]{BG("SceneOpen")});
            M("BindNativeDelegate").MakeGenericMethod(typeof(Api),typeof(Audio)).Invoke(null,new object[]{BG("Begin")});
            Set("binding",binding);Set("thread",System.Threading.Thread.CurrentThread.ManagedThreadId);
            var backend=new Backend();var scene=new Scene{player=new Player{backend=backend}};NativeStub.Expected=backend;
            Set("gate",(Func<object,string,int>)((o,p)=>Object.ReferenceEquals(o,scene)&&p==good?1:0));
            Set("moduleReady",(Func<bool>)(()=>true));Set("configured",true);
            harm=new Harmony("org.ddoptimizer.core.avpro-standard-latency");Set("harmony",harm);
            var originalScene=(MethodInfo)BG("Scene");var originalBackend=(MethodInfo)BG("BackendOpen");
            stage="patch-scene";
            harm.Patch(originalScene,transpiler:new HarmonyMethod(M("RewriteScene")));
            stage="patch-backend";
            harm.Patch(originalBackend,transpiler:new HarmonyMethod(M("RewriteNative")));
            Check(new[]{originalScene,originalBackend}.All(m=>Harmony.GetPatchInfo(m).Owners.Contains(harm.Id)),"actual-two-owner-detours-installed");
            stage="invoke-on";
            Set("armed",true);
            NativeStub.Calls=0;scene.BeginOpenMedia();
            Check(NativeStub.Calls==1&&!NativeStub.LastLow&&NativeStub.Args&&backend.low,"actual-harmony-forward-on");
            stage="invoke-off";
            Set("configured",false);NativeStub.Calls=0;scene.BeginOpenMedia();
            Check(NativeStub.Calls==1&&NativeStub.LastLow&&NativeStub.Args&&backend.low,"actual-harmony-forward-off");
            stage="disarm";
            Call("Disarm");
            Check(new[]{originalScene,originalBackend}.All(m=>Harmony.GetPatchInfo(m)==null||!Harmony.GetPatchInfo(m).Owners.Contains(harm.Id)),"actual-two-owner-detours-removed");
            NativeStub.Calls=0;scene.BeginOpenMedia();
            Check(NativeStub.Calls==1&&NativeStub.LastLow&&NativeStub.Args,"actual-native-restored");
            Call("Disable");Check(Get("game")==null&&Get("gate")==null&&Get("current")==null&&!(bool)Get("armed"),"disable-clears-state");
            Console.WriteLine("PASS desktop-lifecycle-complete");return 0;
        }catch(Exception ex){
            Console.WriteLine("FAIL "+stage+" "+ex.GetBaseException().GetType().FullName);
            for(Exception e=ex;e!=null;e=e.InnerException){
                if(e is InvalidDataException)Console.WriteLine("CHECK "+e.Message);
                var frames=new System.Diagnostics.StackTrace(e,false).GetFrames();
                if(frames!=null)foreach(var f in frames.Take(12)){var m=f.GetMethod();Console.WriteLine("FRAME "+(m.DeclaringType==null?"unknown":m.DeclaringType.FullName)+"."+m.Name);}
            }
            return 1;
        }finally{if(harm!=null){try{harm.UnpatchSelf();}catch{}}}
    }
}
