using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Threading;
using HarmonyLib;
using UnityEngine;
using UnityEngine.UI;

internal static class StaticTexturePatch
{
    private const BindingFlags Instance=BindingFlags.Instance|BindingFlags.Public|BindingFlags.NonPublic;
    private static Type ordinary;
    private static PropertyInfo asset,path,thumbnail,modified,mipLimit;
    private static FieldInfo disposed,cache,closureHandler;
    private static MethodInfo cacheList;
    private static string root;
    private static int mainThread;
    private static bool enumerating,diagnostics;
    private static float next;
    private static readonly Queue<Job> Queue=new Queue<Job>();
    private static ConditionalWeakTable<object,State> States=new ConditionalWeakTable<object,State>();
    private static ConditionalWeakTable<Texture2D,object> ReleasedInstances=new ConditionalWeakTable<Texture2D,object>();
    private static Job pending;
    [ThreadStatic] private static Publication publication;
    private sealed class Publication {internal Publication Previous;internal object Handler,Owner;internal Sprite Sprite;}
    private static readonly object Sync=new object();
    internal static bool Active {get;private set;}
    internal static long Released {get;private set;}
    internal static long Payload {get;private set;}
    internal static long Skipped {get;private set;}
    internal static string Failure {get;private set;}="none";
    private sealed class State {internal WeakReference Texture;internal bool Invalidated;internal long Stamp;}
    private sealed class Job
    {
        internal WeakReference Handler,Owner,Sprite,Texture;
        internal StaticTexturePolicy.Stock Stock;
        internal string Path;
        internal long Stamp,Write,Creation;
        internal volatile bool Done;
        internal bool Verified,Cancelled;
        internal FileStream Lease;
    }
    private static bool Main {get{return Thread.CurrentThread.ManagedThreadId==mainThread;}}
    private static void Guard(MethodBase m,string hash)
    {
        if(m==null)throw new InvalidOperationException("binding");
        var body=m.GetMethodBody();
        if(body==null)throw new InvalidOperationException("body");
        using(var sha=SHA256.Create())
            if(BitConverter.ToString(sha.ComputeHash(body.GetILAsByteArray())).Replace("-","")!=hash)
                throw new InvalidOperationException("il");
    }
    private static HarmonyMethod Hook(string name){return new HarmonyMethod(typeof(StaticTexturePatch).GetMethod(name,BindingFlags.Static|BindingFlags.Public));}
    internal static void Install(Harmony h,Assembly game,int thread,bool diag)
    {
        mainThread=thread;diagnostics=diag;
        root=Directory.GetParent(Application.dataPath).FullName;
        ordinary=game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedSprite",true);
        Type loaded=ordinary.BaseType.BaseType;
        var handler=game.GetType("DynamicDungeons.FileHandling.OpenFileHandler",true);
        var closure=handler.GetNestedTypes(BindingFlags.Public|BindingFlags.NonPublic).Single(t=>t.GetMethod("<HandleSpriteLoading>b__0",Instance)!=null);
        var completion=closure.GetMethod("<HandleSpriteLoading>b__0",Instance);
        var create=handler.GetMethods(Instance).Single(m=>m.Name=="CreateOrUpdateLoadedSprite"&&m.GetParameters().Length==4);
        var tuple=typeof(ValueTuple<Sprite,string,float>);
        if(create.ReturnType!=ordinary||!create.GetParameters().Select(x=>x.ParameterType).SequenceEqual(new[]{tuple,typeof(FileInfo),typeof(DateTime),typeof(bool)})||
            completion.ReturnType!=typeof(void)||!completion.GetParameters().Select(x=>x.ParameterType).SequenceEqual(new[]{tuple}))throw new InvalidOperationException("signature");
        cacheList=handler.GetMethod("LoadAllFromCache",Instance,null,Type.EmptyTypes,null);
        var refresh=ordinary.GetMethod("Refresh",Instance,null,new[]{typeof(Sprite)},null);
        var refreshScale=ordinary.GetMethod("Refresh",Instance,null,new[]{typeof(Sprite),typeof(float)},null);
        var dispose=ordinary.GetMethod("Dispose",Instance,null,new[]{typeof(bool)},null);
        asset=ordinary.GetProperty("Asset",Instance);path=loaded.GetProperty("Path",Instance);
        thumbnail=loaded.GetProperty("Thumbnail",Instance);modified=loaded.GetProperty("LastModifiedTime",Instance);
        disposed=loaded.GetField("disposed",Instance);cache=handler.GetField("loadedSprites",Instance);
        closureHandler=closure.GetField("<>4__this",Instance);
        mipLimit=typeof(Texture2D).GetProperty("activeMipmapLimit",Instance);
        if(asset?.PropertyType!=typeof(Sprite)||path?.PropertyType!=typeof(string)||thumbnail?.PropertyType!=typeof(Sprite)||
           modified?.PropertyType!=typeof(DateTime)||disposed?.FieldType!=typeof(bool)||cache?.FieldType!=typeof(Dictionary<,>).MakeGenericType(typeof(string),ordinary)||
           closureHandler?.FieldType!=handler||mipLimit?.PropertyType!=typeof(int))
            throw new InvalidOperationException("fields");
        Guard(create,"DADFE89842490C4AA0F452E854927F3CD91B97EBC6C769C628F506F92B19FB4E");
        Guard(completion,"DA1A8BC13A32027E0777A2BEC1EBF1EE8034609BDC8DAB6885B2E607CCFF164B");
        Guard(cacheList,"64EB6848702CB3D1944B0B14FF7273DF00FE2810999C53099292A8B0C2FFE2FB");
        Guard(refresh,"1AAE50450BCC9720BC12DD7979C73827F5E70173304BDD01FD874E02618846B2");
        Guard(refreshScale,"13AC652E30C6F28C2320299C10D05ECC985346C25018C9D4493F9B7F21061CD4");
        Guard(dispose,"48EEAD3E6761BBEC3229AD2F9AE22B5350F00A484F8511ECF31F517FC9E0D70A");
        Guard(asset.GetGetMethod(true),"F0915BD20B9A052BC8033FA5E2A261B05CE9244DCCAE92ED9F6376A302EBEE2C");
        Guard(path.GetGetMethod(true),"06F272916193123777A747A1D2159A83D26B4A8890A90BA054B7FE3C8CD4E363");
        Guard(thumbnail.GetGetMethod(true),"4A9675FBE7B933BA3007392A2ABD9BC245C002DD7E7DA84CE90D1D4E47380ACE");
        Guard(modified.GetGetMethod(true),"3640E1F5ED3AC89F8795B25486DD53F15FA06C592BBFFF6B1599713C064CBAAB");
        foreach(var m in new MethodBase[]{create,completion,cacheList,refresh,refreshScale,dispose})
            if(Harmony.GetPatchInfo(m)!=null)throw new InvalidOperationException("foreign-hook");
        h.Patch(completion,prefix:Hook(nameof(BeginPublication)),postfix:Hook(nameof(Published)),finalizer:Hook(nameof(EndPublication)));
        h.Patch(create,postfix:Hook(nameof(Created)));
        h.Patch(cacheList,postfix:Hook(nameof(Cached)));
        h.Patch(refresh,prefix:Hook(nameof(Invalidating)));
        h.Patch(refreshScale,prefix:Hook(nameof(Invalidating)));
        h.Patch(dispose,prefix:Hook(nameof(Invalidating)));
        Failure="none";Active=true;
        Application.logMessageReceived+=Log;
    }
    // Only the actual successful native result, after completion callbacks,
    // is eligible. A null duplicate or failed callback never re-arms a refresh.
    public static void BeginPublication(object __instance,out object __state)
    {
        __state=null;
        if(!Active||!Main)return;
        try{
            var p=new Publication{Previous=publication,Handler=closureHandler.GetValue(__instance)};
            publication=p;__state=p;
        }catch{Stop("publication-begin");}
    }
    public static void Created(object __instance,object __result)
    {
        if(!Active||!Main||publication==null||!ReferenceEquals(publication.Handler,__instance))return;
        try{
            publication.Owner=__result;
            publication.Sprite=__result==null?null:asset.GetValue(__result) as Sprite;
        }catch{Stop("publication-result");}
    }
    public static void Published(object __state)
    {
        var p=__state as Publication;
        if(!Active||!Main||p==null||p.Owner==null||p.Sprite==null)return;
        try{
            if(!ReferenceEquals(asset.GetValue(p.Owner),p.Sprite))return;
            States.Remove(p.Owner);
            Offer(p.Handler,p.Owner);
        }catch{Stop("publication");}
    }
    public static Exception EndPublication(object __state,Exception __exception)
    {
        var p=__state as Publication;
        if(p!=null)publication=p.Previous;
        return __exception;
    }
    public static void Cached(object __instance)
    {
        if(!Active||!Main||enumerating)return;
        try{foreach(var owner in ((IDictionary)cache.GetValue(__instance)).Values)Offer(__instance,owner);}
        catch{Stop("cache");}
    }
    public static void Invalidating(object __instance)
    {
        if(!Active||!Main||__instance==null)return;
        // A direct refresh may publish non-source pixels. Only the exact native
        // completion can re-arm this owner; cached enumeration cannot override it.
        try{States.Remove(__instance);States.Add(__instance,new State{Invalidated=true});}catch{Stop("invalidate");}
    }
    private static void Offer(object handler,object owner)
    {
        if(owner==null||owner.GetType()!=ordinary||(bool)disposed.GetValue(owner))return;
        if(States.TryGetValue(owner,out var state)&&state.Invalidated)return;
        var s=asset.GetValue(owner) as Sprite;
        if(s==null||s!=thumbnail.GetValue(owner) as Sprite)return;
        var t=s.texture;
        if(t==null||!Valid(s,t)||ReleasedInstances.TryGetValue(t,out _))return;
        string source=(string)path.GetValue(owner);
        var stock=StaticTexturePolicy.Match(root,source,t.width,t.height,t.mipmapCount);
        if(stock==null)return;
        long stamp=((DateTime)modified.GetValue(owner)).Ticks;
        if(state!=null&&state.Stamp==stamp&&ReferenceEquals(state.Texture?.Target,t))return;
        if(Queue.Count>=16)return;
        States.Remove(owner);States.Add(owner,new State{Stamp=stamp,Texture=new WeakReference(t)});
        Queue.Enqueue(new Job{Handler=new WeakReference(handler),Owner=new WeakReference(owner),Sprite=new WeakReference(s),
            Texture=new WeakReference(t),Stock=stock,Path=Path.GetFullPath(source),Stamp=stamp});
    }
    private static bool Valid(Sprite s,Texture2D t)
    {
        if(s==null||t==null||s.texture!=t)return false;
        Rect r=s.rect;
        return StaticTexturePolicy.Eligible(Active,true,t.isReadable,t.format==TextureFormat.RGB24,s.packed,t.streamingMipmaps,
            r.x==0&&r.y==0&&Math.Abs(r.width-t.width)<.01f&&Math.Abs(r.height-t.height)<.01f,true,false,false)
            &&(int)mipLimit.GetValue(t)==0;
    }
    private static bool SafeFile(Job j,out FileInfo f)
    {
        f=new FileInfo(j.Path);
        if(!f.Exists||(f.Attributes&FileAttributes.ReparsePoint)!=0)return false;
        for(var d=f.Directory;d!=null;d=d.Parent)
            if((d.Attributes&FileAttributes.ReparsePoint)!=0)return false;
        return StaticTexturePolicy.Stamp(f.Length,f.LastWriteTimeUtc.Ticks,f.CreationTimeUtc.Ticks,j.Stock,j.Stamp);
    }
    private static void Verify(object value)
    {
        var j=(Job)value;FileStream file=null;
        try{
            if(!SafeFile(j,out var f))return;
            j.Write=f.LastWriteTimeUtc.Ticks;j.Creation=f.CreationTimeUtc.Ticks;
            // Keep the read handle until Apply; deny file writes/deletion.
            file=new FileStream(j.Path,FileMode.Open,FileAccess.Read,FileShare.Read);
            if(file.Length!=j.Stock.Length)return;
            using(var sha=SHA256.Create())if(BitConverter.ToString(sha.ComputeHash(file)).Replace("-","")!=j.Stock.Hash)return;
            if(!SafeFile(j,out f)||f.LastWriteTimeUtc.Ticks!=j.Write||f.CreationTimeUtc.Ticks!=j.Creation)return;
            lock(Sync){if(!j.Cancelled){j.Lease=file;file=null;j.Verified=true;}}
        }catch{}finally{file?.Dispose();j.Done=true;}
    }
    private static void Close(Job j)
    {lock(Sync){j.Cancelled=true;j.Lease?.Dispose();j.Lease=null;}}
    internal static void Tick()
    {
        if(!Active||!Main||Time.realtimeSinceStartup<next)return;
        next=Time.realtimeSinceStartup+.25f;
        try{
            if(pending!=null){
                if(!pending.Done)return;
                var j=pending;pending=null;
                try{if(j.Verified)Apply(j);else CountSkip();}finally{Close(j);}
            }
            if(Active&&Queue.Count>0){
                pending=Queue.Dequeue();
                if(!ThreadPool.QueueUserWorkItem(Verify,pending)){Close(pending);pending=null;CountSkip();}
            }
        }catch{Stop("runtime");}
    }
    internal static bool WasReleased(Texture2D t){return t!=null&&ReleasedInstances.TryGetValue(t,out _);}
    private static void CountSkip(){if(diagnostics)Skipped++;}
    private static void Apply(Job j)
    {
        var handler=j.Handler.Target as Component;var owner=j.Owner.Target;var s=j.Sprite.Target as Sprite;var t=j.Texture.Target as Texture2D;
        if(handler==null||owner==null||s==null||t==null||!Active||!Valid(s,t)||ReleasedInstances.TryGetValue(t,out _)||
           !States.TryGetValue(owner,out var state)||state.Invalidated||state.Stamp!=j.Stamp||!ReferenceEquals(state.Texture?.Target,t)||
           (bool)disposed.GetValue(owner)||!ReferenceEquals(asset.GetValue(owner),s)||!ReferenceEquals(thumbnail.GetValue(owner),s)||
           !String.Equals(Path.GetFullPath((string)path.GetValue(owner)),j.Path,StringComparison.OrdinalIgnoreCase)||
           ((DateTime)modified.GetValue(owner)).Ticks!=j.Stamp||StaticTexturePolicy.Match(root,j.Path,t.width,t.height,t.mipmapCount)!=j.Stock||
           !SafeFile(j,out var f)||f.LastWriteTimeUtc.Ticks!=j.Write||f.CreationTimeUtc.Ticks!=j.Creation){CountSkip();return;}
        var dict=(IDictionary)cache.GetValue(handler);
        if(!dict.Values.Cast<object>().Any(x=>ReferenceEquals(x,owner))){CountSkip();return;}
        // Bounded per candidate, not per frame; include all cached thumbnail
        // owners and distinct Sprite aliases, including inactive UI.
        IEnumerable entries;
        enumerating=true;
        try{entries=(IEnumerable)cacheList.Invoke(handler,null);}finally{enumerating=false;}
        foreach(object entry in entries){
            var field=entry.GetType().GetField("Item1");
            if(field==null){CountSkip();return;}
            var other=field.GetValue(entry);
            if(other==null||ReferenceEquals(other,owner))continue;
            var thumb=thumbnail.GetValue(other) as Sprite;
            if(thumb!=null&&thumb.texture==t){CountSkip();return;}
            if(other.GetType()==ordinary){
                // Same-reference duplicate cache tags are harmless.
                // A distinct native owner of the SAME stock source is not.
                if(StaticTexturePolicy.DifferentOwnerSameSource(owner,j.Path,other,path.GetValue(other) as string))
                    {CountSkip();return;}
                var a=asset.GetValue(other) as Sprite;
                if(a!=null&&a.texture==t){CountSkip();return;}
            }
        }
        foreach(var other in Resources.FindObjectsOfTypeAll<Sprite>())
            if(other!=null&&other!=s&&other.texture==t){CountSkip();return;}
        foreach(var image in Resources.FindObjectsOfTypeAll<Image>())
            if(image!=null&&image.alphaHitTestMinimumThreshold>0&&
               ((image.sprite!=null&&image.sprite.texture==t)||(image.overrideSprite!=null&&image.overrideSprite.texture==t))){CountSkip();return;}
        // All irreversible work is on main thread; never claim an in-process rollback.
        ReleasedInstances.Add(t,new object());
        t.Apply(false,true);
        if(t.isReadable||s.texture!=t||!ReferenceEquals(asset.GetValue(owner),s))throw new InvalidOperationException("apply");
        if(diagnostics){Released++;long bytes=0;int w=t.width,h=t.height;for(int n=0;n<t.mipmapCount;n++){bytes+=(long)w*h*3;w=Math.Max(1,w/2);h=Math.Max(1,h/2);}Payload+=bytes;}
    }
    private static void Log(string message,string stack,LogType kind)
    {
        if(!Active||kind==LogType.Log||message==null)return;
        if(message.IndexOf("readable",StringComparison.OrdinalIgnoreCase)>=0||
            message.IndexOf("GetPixelBilinear",StringComparison.OrdinalIgnoreCase)>=0||
            message.IndexOf("GetPixels",StringComparison.OrdinalIgnoreCase)>=0)Stop("native-readability");
    }
    private static void Stop(string reason){Failure=reason;Disable();}
    internal static void Disable()
    {
        Active=false;Application.logMessageReceived-=Log;
        if(pending!=null){Close(pending);pending=null;}
        Queue.Clear();States=new ConditionalWeakTable<object,State>();
        // Weak instance identities retained until restart; never re-enable readback.
    }
}
