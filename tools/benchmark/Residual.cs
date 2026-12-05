using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using DynamicDungeons.FileHandling;
using DynamicDungeons.FileHandling.LoadedFiles;
using DynamicDungeons.Props;
using DynamicDungeons.SaveLoadSystem;
using UnityEngine;
using UnityEngine.UI;
using UnityEngine.Video;
using HarmonyLib;

internal sealed partial class EditorScenario
{
    // Diagnostic adapter only. Labels overlap. No persistent references to Unity
    // objects, cache owners, textures or sprites; only numeric IDs/events persist.
    private const int RStaticSource=1, RSceneStatic=2, RVideoCurrent=4,
        ROwned=8, REscaped=16, RCatalogVisible=32, RCatalogOffscreen=64,
        RPlaceholder=128, RVideoSurface=256, RUi=512, RLease=1024,
        RRetired=2048, RDeparted=4096, ROtherScene=8192, RDefault=16384;
    private static readonly List<string> residualEvents = new List<string>();
    private static readonly Dictionary<int,int> residualPlayerOwners = new Dictionary<int,int>();
    private readonly HashSet<int> residualSeenProps = new HashSet<int>();
    private Harmony residualHarmony;
    private string residualCloseBinding="unavailable", residualDestroyBinding="unavailable";
    private bool ResidualEnabled => File.Exists(Path.Combine(root,"residual"));
    private static FieldInfo RField(Type type, string name)
    {
        for (;type!=null;type=type.BaseType)
        {
            var f=type.GetField(name,BindingFlags.DeclaredOnly|BindingFlags.Instance|BindingFlags.Public|BindingFlags.NonPublic);
            if(f!=null)return f;
        }
        return null;
    }
    private static object RValue(object obj,string name) => obj==null?null:RField(obj.GetType(),name)?.GetValue(obj);
    private static int RId(UnityEngine.Object obj) => obj==null?0:obj.GetInstanceID();
    private static int RBool(bool v)=>v?1:0;
    private static string RToken(object v)
    {
        string s=Convert.ToString(v,CultureInfo.InvariantCulture);
        return !string.IsNullOrEmpty(s)&&System.Text.RegularExpressions.Regex.IsMatch(s,@"^[A-Za-z0-9_.+-]{1,100}$")?s:"unknown";
    }
    private static string RLine(params object[] fields) => string.Join("\t",fields.Select(x=>Convert.ToString(x,CultureInfo.InvariantCulture)));
    private static Type RPatch => AppDomain.CurrentDomain.GetAssemblies().Single(a=>a.GetName().Name=="DDOptimizer").GetType("CatalogTexturePatch",true);
    private static object RStatic(Type t,string n) => t.GetField(n,BindingFlags.Static|BindingFlags.NonPublic|BindingFlags.Public)?.GetValue(null);
    private static long RCounter(Type t,string n)
    {
        var p=t.GetProperty(n,BindingFlags.Static|BindingFlags.Public|BindingFlags.NonPublic);
        return p==null?-1:Convert.ToInt64(p.GetValue(null,null),CultureInfo.InvariantCulture);
    }
    private static bool RSettled()
    {
        var t=RPatch;
        return RCounter(t,"Pending")==0 && RCounter(t,"Waiting")==0 && RCounter(t,"ImportsPending")==0 &&
               RCounter(t,"Failed")==0 && RCounter(t,"ImportsFailed")==0 && RCounter(t,"RefreshCallbackFailures")==0 &&
               RCounter(t,"Started")==RCounter(t,"Completed")+RCounter(t,"Cancelled")+RCounter(t,"Failed") &&
               RCounter(t,"ImportsStarted")==RCounter(t,"ImportsCompleted")+RCounter(t,"ImportsFailed");
    }
    private static Type RAvType => RField(typeof(PropVideo),"videoPlayer")?.FieldType;
    private static void REvent(MethodBase method,object instance,string phase)
    {
        try {
            var c=instance as Component;
            if(c==null||residualEvents.Count>=4096)return;
            int id=c.GetInstanceID(),owner;
            if(!residualPlayerOwners.TryGetValue(id,out owner))owner=RId(c.GetComponentInParent<Prop>());
            residualEvents.Add(RLine("E",residualEvents.Count+1,DateTime.UtcNow.ToString("O"),method.Name,phase,id,owner,RBool(c.gameObject.activeInHierarchy)));
        } catch { /* observer must never affect native lifecycle */ }
    }
    private static void REnter(MethodBase __originalMethod,object __instance) => REvent(__originalMethod,__instance,"enter");
    private static void RReturn(MethodBase __originalMethod,object __instance) => REvent(__originalMethod,__instance,"return");
    private void ResidualBegin()
    {
        residualEvents.Clear();residualPlayerOwners.Clear();residualSeenProps.Clear();
        var type=RAvType;
        if(type==null||type.FullName!="RenderHeads.Media.AVProVideo.MediaPlayer")return;
        residualHarmony=new Harmony("org.ddoptimizer.residual.qa");
        foreach(string name in new[]{"CloseMedia","OnDestroy"})
        {
            string status="unavailable";
            try {
                var m=type.GetMethod(name,Members,null,Type.EmptyTypes,null);
                if(m!=null&&m.DeclaringType==type&&m.ReturnType==typeof(void)&&m.GetMethodBody()!=null)
                {
                    residualHarmony.Patch(m,new HarmonyMethod(typeof(EditorScenario).GetMethod(nameof(REnter),BindingFlags.Static|BindingFlags.NonPublic)),
                        new HarmonyMethod(typeof(EditorScenario).GetMethod(nameof(RReturn),BindingFlags.Static|BindingFlags.NonPublic)));
                    status="observed";
                }
            } catch {status="rejected";}
            if(name=="CloseMedia")residualCloseBinding=status;else residualDestroyBinding=status;
        }
    }
    private void ResidualEnd()
    {
        if(residualHarmony!=null)try{residualHarmony.UnpatchSelf();}catch{}
        residualHarmony=null;residualPlayerOwners.Clear();
    }
    // Logical payload for the actual storage format, including full mip chain.
    // Unknown/unsupported formats remain -1, not RGBA32 guesses.
    private static long RCpuBytes(string format,int w,int h,int mips,bool readable)
    {
        if(!readable)return 0;
        int bytes=0,bw=1,bh=1;
        switch(format)
        {
            case "Alpha8":case "R8":bytes=1;break;
            case "ARGB4444":case "RGBA4444":case "RGB565":case "R16":case "RHalf":case "RG16":bytes=2;break;
            case "RGB24":bytes=3;break;
            case "RGBA32":case "ARGB32":case "BGRA32":case "RFloat":case "RGHalf":case "RG32":case "RGB9e5Float":bytes=4;break;
            case "RGB48":bytes=6;break;
            case "RGBAHalf":case "RGFloat":case "RGBA64":bytes=8;break;
            case "RGBAFloat":bytes=16;break;
            case "DXT1":case "BC4":case "ETC_RGB4":case "ETC2_RGB":case "ETC2_RGBA1":bytes=8;bw=bh=4;break;
            case "DXT5":case "BC5":case "BC6H":case "BC7":case "ETC2_RGBA8":bytes=16;bw=bh=4;break;
            default:return -1;
        }
        if(w<=0||h<=0||mips<1||mips>32)return -1;
        long total=0;
        for(int i=0;i<mips;i++)
        {
            total+=(long)((w+bw-1)/bw)*((h+bh-1)/bh)*bytes;
            w=Math.Max(1,w/2);h=Math.Max(1,h/2);
        }
        return total;
    }
    private sealed class RInventory
    {
        internal readonly Dictionary<int,int> Tex=new Dictionary<int,int>(),Sprites=new Dictionary<int,int>();
        internal readonly Dictionary<int,int> SpriteTex=new Dictionary<int,int>();
        internal readonly List<string> Owners=new List<string>(),Videos=new List<string>(),Props=new List<string>();
        internal int UnknownBindings;
        internal void Mark(Texture t,int flags)
        {
            if(t==null)return;int id=t.GetInstanceID();int old;Tex.TryGetValue(id,out old);Tex[id]=old|flags;
        }
        internal int Mark(Sprite s,int flags)
        {
            if(s==null)return 0;int id=s.GetInstanceID(),old;Sprites.TryGetValue(id,out old);Sprites[id]=old|flags;
            try {Mark(s.texture,flags);SpriteTex[id]=RId(s.texture);}catch{UnknownBindings++;}
            return id;
        }
        internal void Material(Material m,int flags)
        {
            if(m==null)return;
            try {foreach(string k in m.GetTexturePropertyNames())Mark(m.GetTexture(k),flags);}
            catch{UnknownBindings++;}
        }
        internal void Image(Image im,int flags)
        {
            if(im==null)return;Mark(im.sprite,flags);Mark(im.overrideSprite,flags);
        }
        internal void Renderer(Renderer r,int flags)
        {
            if(r==null)return;
            if(r is SpriteRenderer sr)Mark(sr.sprite,flags);
            foreach(var m in r.sharedMaterials)Material(m,flags);
        }
    }
    private static bool RScene(Component c)=>c!=null&&c.gameObject.scene.IsValid();
    private static bool RVisible(Component row,object owner,MethodInfo visible)
    {
        if(row==null||visible==null)return false;
        return (bool)visible.Invoke(null,new object[]{row,owner});
    }
    private void ROwners(RInventory inv)
    {
        var patch=RPatch;
        var table=RStatic(patch,"Assets");
        var queue=RStatic(patch,"Queue") as IEnumerable;
        var leases=RStatic(patch,"Leases") as IDictionary;
        var visible=patch.GetMethod("IsVisible",BindingFlags.Static|BindingFlags.NonPublic);
        var tryGet=table?.GetType().GetMethod("TryGetValue");
        if(table==null||queue==null||leases==null||tryGet==null||visible==null)throw new MissingMemberException("residual-preview-bindings");
        var loader=Find<OpenFileHandler>().Single();
        // Native method already used by the accepted manifest. Read fields,
        // never get_Thumbnail (its postfix pins/requests) or CatalogOwns.
        var cache=loader.LoadAllFromCache().Select(x=>x.LoadedFile).Where(x=>x!=null).Distinct().ToList();
        var all=new HashSet<object>(cache.Cast<object>());
        foreach(WeakReference weak in queue){object o=weak.Target;if(o!=null)all.Add(o);}
        var cached=new HashSet<object>(cache.Cast<object>());
        int serial=0;
        foreach(var o in all)
        {
            if(o is LoadedSprite)
            {
                inv.Mark(RValue(o,"asset") as Sprite,RStaticSource);
                inv.Mark(RValue(o,"thumbnail") as Sprite,RStaticSource);
                continue;
            }
            if(!(o is LoadedVideoUrl))continue;
            var args=new object[]{o,null};
            bool tracked=(bool)tryGet.Invoke(table,args);
            object state=args[1];
            bool escaped=tracked&&RValue(state,"Escaped") is bool e&&e;
            bool waiting=tracked&&RValue(state,"Waiting") is bool w&&w;
            bool bound=tracked&&RValue(state,"HasCatalogBinding") is bool b&&b;
            var current=RValue(o,"thumbnail") as Sprite;
            var placeholder=RValue(o,"defaultThumbnail") as Sprite;
            var owned=RValue(state,"Owned") as Sprite;
            int rows=0,vis=0,activeRows=0,inspectors=0,nonRowCallbacks=0;
            var refs=RValue(state,"Rows") as IEnumerable;
            if(refs!=null)foreach(WeakReference weak in refs)
            {
                var row=weak.Target as Component;
                if(row==null)continue;rows++;
                if(row is Behaviour bh&&bh.isActiveAndEnabled)activeRows++;
                bool v=RVisible(row,o,visible);if(v)vis++;
                int label=v?RCatalogVisible:RCatalogOffscreen;
                var rowImage=RStatic(patch,"rowImage") as FieldInfo;
                var siblingImage=RStatic(patch,"siblingImage") as FieldInfo;
                if(rowImage!=null)inv.Image(rowImage.GetValue(row) as Image,label);
                if(siblingImage!=null)inv.Image(siblingImage.GetValue(row) as Image,label);
            }
            var irefs=RValue(state,"Inspectors") as IEnumerable;
            if(irefs!=null)foreach(WeakReference weak in irefs)if(weak.Target is Component c&&c!=null)inspectors++;
            var refreshed=RStatic(patch,"refreshed") as FieldInfo;
            var rowRefresh=RStatic(patch,"rowRefresh") as MethodInfo;
            if(refreshed!=null&&refreshed.GetValue(o) is Delegate del)
                nonRowCallbacks=del.GetInvocationList().Count(d=>d.Method!=rowRefresh);
            int flags=(escaped?REscaped:0)|(rows>0?(vis>0?RCatalogVisible:RCatalogOffscreen):0);
            int currId=inv.Mark(current,(current==placeholder?RDefault:RVideoCurrent)|flags);
            int ownId=inv.Mark(owned,ROwned|flags);
            int placeholderId=inv.Mark(placeholder,RDefault);
            inv.Owners.Add(RLine("A",++serial,RBool(cached.Contains(o)),RBool(tracked),escaped?1:tracked?0:-1,RBool(bound),rows,vis,activeRows,inspectors,nonRowCallbacks,RBool(waiting),currId,ownId,placeholderId));
        }
        foreach(DictionaryEntry pair in leases)
        {
            inv.Mark(RValue(pair.Value,"Texture") as Texture,RLease);
            inv.Mark(RValue(pair.Value,"Retired") as Sprite,RRetired);
        }
    }
    private static int RMethodBool(object o,string method)
    {
        if(o==null)return -1;
        try{
            var m=o.GetType().GetMethod(method,BindingFlags.Instance|BindingFlags.Public,null,Type.EmptyTypes,null);
            if(m==null)m=o.GetType().GetInterfaces().Select(t=>t.GetMethod(method,Type.EmptyTypes)).FirstOrDefault(x=>x!=null);
            return m!=null&&m.ReturnType==typeof(bool)?RBool((bool)m.Invoke(o,null)):-1;
        }catch{return -1;}
    }
    private static Texture RAvTexture(Component player)
    {
        if(player==null)return null;
        try{
            var producer=player.GetType().GetProperty("TextureProducer",Members)?.GetValue(player,null);
            if(producer==null)return null;
            var m=producer.GetType().GetMethod("GetTexture",new[]{typeof(int)})??
                producer.GetType().GetInterfaces().Select(t=>t.GetMethod("GetTexture",new[]{typeof(int)})).FirstOrDefault(x=>x!=null);
            return m?.Invoke(producer,new object[]{0}) as Texture;
        }catch{return null;}
    }
    private void RSceneOwners(RInventory inv,Prop[] current)
    {
        var currentIds=new HashSet<int>(current.Select(RId));
        var playerMap=new Dictionary<int,int>();
        foreach(var p in Resources.FindObjectsOfTypeAll<Prop>().Where(RScene))
        {
            int id=RId(p);bool isCurrent=currentIds.Contains(id);
            bool departed=!isCurrent&&residualSeenProps.Contains(id);
            if(isCurrent)residualSeenProps.Add(id);
            int state=isCurrent?1:departed?2:0;
            int extra=departed?RDeparted:!isCurrent?ROtherScene:0;
            string kind=p is PropVideo?"avpro":p is PropVideoUnity?"unity":p is PropSprite?"static":"other";
            var player=RValue(p,"videoPlayer") as Component;
            if(player!=null){playerMap[RId(player)]=id;residualPlayerOwners[RId(player)]=id;}
            var rt=RValue(p,"renderTexture") as RenderTexture;
            inv.Mark(rt,RVideoSurface|extra);
            var first=RValue(p,"firstFrameRenderer") as SpriteRenderer;
            int placeholder=first==null?0:inv.Mark(first.sprite,RPlaceholder|extra);
            if(p is PropSprite sp)inv.Mark(sp.Sprite,RSceneStatic|extra);
            foreach(var renderer in p.GetComponentsInChildren<Renderer>(true))
            {
                if(renderer==first)continue;
                inv.Renderer(renderer,(kind=="static"?RSceneStatic:kind=="avpro"||kind=="unity"?RVideoSurface:ROtherScene)|extra);
            }
            inv.Props.Add(RLine("P",id,p.PropId,kind,state,RBool(p.gameObject.activeInHierarchy),RId(player),RId(rt),placeholder,first==null?-1:RBool(first.gameObject.activeInHierarchy)));
        }
        foreach(var player in Resources.FindObjectsOfTypeAll<VideoPlayer>().Where(RScene))
        {
            int id=RId(player),owner;playerMap.TryGetValue(id,out owner);
            int previousOwner;residualPlayerOwners.TryGetValue(id,out previousOwner);
            int flags=RVideoSurface|(owner==0&&previousOwner!=0?RDeparted:0);
            inv.Mark(player.texture,flags);inv.Mark(player.targetTexture,flags);
            inv.Videos.Add(RLine("V",id,"unity",RBool(player.isActiveAndEnabled),RBool(player.isPlaying),RBool(player.isPrepared),owner,previousOwner,RId(player.texture),RId(player.targetTexture)));
        }
        var av=RAvType;
        if(av!=null)foreach(var obj in Resources.FindObjectsOfTypeAll(av))
        {
            var player=obj as Behaviour;if(!RScene(player))continue;
            int id=RId(player),owner;playerMap.TryGetValue(id,out owner);
            int prev;residualPlayerOwners.TryGetValue(id,out prev);
            var texture=RAvTexture(player);
            inv.Mark(texture,RVideoSurface|(owner==0&&prev!=0?RDeparted:0));
            object control=null;try{control=av.GetProperty("Control",Members)?.GetValue(player,null);}catch{inv.UnknownBindings++;}
            inv.Videos.Add(RLine("V",id,"avpro",RBool(player.isActiveAndEnabled),RMethodBool(control,"IsPlaying"),RMethodBool(control,"CanPlay"),owner,prev,RId(texture),0));
        }
        foreach(var im in Resources.FindObjectsOfTypeAll<Image>().Where(RScene))
            inv.Image(im,RUi);
        foreach(var im in Resources.FindObjectsOfTypeAll<RawImage>().Where(RScene))
            inv.Mark(im.texture,RUi);
        var cam=Camera.main;if(cam!=null)inv.Mark(cam.targetTexture,RVideoSurface);
    }
    private string RSnapshot(string name,Prop[] props,string manifest,bool settled,double cpu,double fps,int focusBefore,int epoch,double seconds,int frames)
    {
        var sw=System.Diagnostics.Stopwatch.StartNew();
        var inv=new RInventory();
        ROwners(inv);RSceneOwners(inv,props);
        var textures=Resources.FindObjectsOfTypeAll<Texture2D>().Cast<Texture>()
            .Concat(Resources.FindObjectsOfTypeAll<RenderTexture>()).Where(t=>t!=null)
            .GroupBy(t=>t.GetInstanceID()).Select(g=>g.First()).ToArray();
        if(textures.Length>30000)throw new InvalidOperationException("residual-texture-bound");
        var textureLines=new List<string>(textures.Length);
        foreach(var t in textures)
        {
            int flags;inv.Tex.TryGetValue(RId(t),out flags);
            long runtime=-1;try{runtime=UnityEngine.Profiling.Profiler.GetRuntimeMemorySizeLong(t);}catch{}
            var tex=t as Texture2D;var rt=t as RenderTexture;
            string format=tex!=null?RToken(tex.format):RToken(rt.format);
            int mips=tex!=null?tex.mipmapCount:rt.mipmapCount;
            int read=tex!=null?RBool(tex.isReadable):-1;
            long bytes=tex!=null?RCpuBytes(format,t.width,t.height,mips,tex.isReadable):-1;
            textureLines.Add(RLine("T",RId(t),tex!=null?"T2":"RT",t.width,t.height,format,mips,read,runtime,bytes,flags,
                rt!=null?rt.volumeDepth:1,rt!=null?rt.antiAliasing:1,rt!=null?RBool(rt.IsCreated()):-1,RToken(t.dimension)));
        }
        foreach(var s in Resources.FindObjectsOfTypeAll<Sprite>())if(s!=null)
        {
            int id=RId(s);if(!inv.Sprites.ContainsKey(id))inv.Mark(s,0);
        }
        var patch=RPatch;
        var av=RAvType;
        string avVersion=av==null?"unknown":RToken(av.Assembly.GetName().Version);
        var output=new StringBuilder();
        output.AppendLine(RLine("M",name,DateTime.UtcNow.ToString("O"),RBool(settled),Screen.width,Screen.height,Display.displays.Length,
            QualitySettings.vSyncCount,Application.targetFrameRate,focusBefore,RBool(Application.isFocused),RBool(epoch==focusEpoch),
            RBool(NativeFocusAgrees()),props.Length,props.Count(p=>p.MainAsset is LoadedVideoUrl),manifest.Replace(' ','|'),
            cpu.ToString("F4",CultureInfo.InvariantCulture),fps.ToString("F4",CultureInfo.InvariantCulture),
            seconds.ToString("F4",CultureInfo.InvariantCulture),frames,RCounter(patch,"Pending"),RCounter(patch,"Waiting"),
            RCounter(patch,"Started"),RCounter(patch,"Completed"),RCounter(patch,"Cancelled"),RCounter(patch,"Failed"),
            RCounter(patch,"Evicted"),RCounter(patch,"ImportsStarted"),RCounter(patch,"ImportsCompleted"),RCounter(patch,"ImportsFailed"),
            RCounter(patch,"ImportsPending"),RCounter(patch,"RefreshCallbackFailures"),inv.UnknownBindings,avVersion,
            residualCloseBinding,residualDestroyBinding,residualEvents.Count));
        foreach(string line in textureLines)output.AppendLine(line);
        foreach(var s in inv.Sprites.OrderBy(x=>x.Key)){int texId;inv.SpriteTex.TryGetValue(s.Key,out texId);output.AppendLine(RLine("S",s.Key,texId,s.Value));}
        foreach(string line in inv.Owners.Concat(inv.Props).Concat(inv.Videos).Concat(residualEvents))output.AppendLine(line);
        output.AppendLine(RLine("Z",sw.Elapsed.TotalMilliseconds.ToString("F3",CultureInfo.InvariantCulture),textureLines.Count,inv.Sprites.Count,inv.Owners.Count,inv.Props.Count,inv.Videos.Count));
        return output.ToString();
    }
    private IEnumerable ResidualSnapshot(SaveFileStorage storage,string name,string view)
    {
        if(!ResidualEnabled)yield break;
        stage="residual-"+name;
        // A bounded gate, not a forced collection or decoder flush.
        double until=Time.realtimeSinceStartupAsDouble+40,quiet=-1;
        while(Time.realtimeSinceStartupAsDouble<until)
        {
            if(RSettled()){if(quiet<0)quiet=Time.realtimeSinceStartupAsDouble;if(Time.realtimeSinceStartupAsDouble-quiet>=1.0)break;}
            else quiet=-1;
            yield return null;
        }
        if(!OwnsCampaign(storage))throw new InvalidOperationException("residual-foreign-campaign");
        var props=SmokeProps(view);
        var camera=Camera.main;
        var renderFrames=new HashSet<int>();
        Camera.CameraCallback cb=c=>{if(c==camera)renderFrames.Add(Time.frameCount);};
        Action<UnityEngine.Rendering.ScriptableRenderContext,Camera> srp=(ctx,c)=>cb(c);
        int epoch=focusEpoch,focus=RBool(Application.isFocused);
        double cpu=-1,fps=-1,seconds=0;
        Camera.onPostRender+=cb;UnityEngine.Rendering.RenderPipelineManager.endCameraRendering+=srp;
        try {
            using(var process=System.Diagnostics.Process.GetCurrentProcess())
            {
                double start=Time.realtimeSinceStartupAsDouble,initial=process.TotalProcessorTime.TotalSeconds;
                while(Time.realtimeSinceStartupAsDouble-start<1.5)yield return null;
                seconds=Time.realtimeSinceStartupAsDouble-start;
                process.Refresh();
                cpu=100*(process.TotalProcessorTime.TotalSeconds-initial)/seconds/Environment.ProcessorCount;
                if(renderFrames.Count>0)fps=renderFrames.Count/seconds;
            }
        }finally{Camera.onPostRender-=cb;UnityEngine.Rendering.RenderPipelineManager.endCameraRendering-=srp;}
        if(!OwnsCampaign(storage))throw new InvalidOperationException("residual-foreign-campaign");
        string manifest=Manifest(storage);
        Write("residual-"+name+"-pre",DateTime.UtcNow.ToString("O"));
        foreach(var frame in Wait("residual-pre-"+name,()=>File.Exists(Path.Combine(root,"residual-"+name+"-pre-ack")),20f))yield return frame;
        bool settled=RSettled();
        Write("residual-"+name+".tsv",RSnapshot(name,props,manifest,settled,cpu,fps,focus,epoch,seconds,renderFrames.Count));
        Write("residual-"+name+"-post",DateTime.UtcNow.ToString("O"));
        foreach(var frame in Wait("residual-post-"+name,()=>File.Exists(Path.Combine(root,"residual-"+name+"-post-ack")),20f))yield return frame;
    }
}
