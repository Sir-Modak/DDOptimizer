using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Runtime.InteropServices;
using BepInEx;
using HarmonyLib;
using DynamicDungeons;
using DynamicDungeons.Campaigns;
using DynamicDungeons.MainMenu;
using DynamicDungeons.FileHandling;
using DynamicDungeons.FileHandling.LoadedFiles;
using DynamicDungeons.SaveLoadSystem;
using DynamicDungeons.SaveLoadSystem.SceneHandling;
using DynamicDungeons.Stories;
using DynamicDungeons.Props;
using DynamicDungeons.StoryBackground;
using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;
using UIMisc;

// Token-gated owned-process experiment. Never patches or replaces product runtime.
[BepInPlugin("org.ddoptimizer.texv1probe", "TEX-V1 temporary static texture experiment", "0.1.0")]
[BepInDependency("org.ddoptimizer.core", BepInDependency.DependencyFlags.HardDependency)]
internal sealed class TexV1Probe : BaseUnityPlugin
{
    private static readonly BindingFlags Members=BindingFlags.Public|BindingFlags.NonPublic|BindingFlags.Instance;
    private static readonly BindingFlags StaticMembers=BindingFlags.Public|BindingFlags.NonPublic|BindingFlags.Static;
    private string root, stage="boot";
    private IEnumerator scenario;
    private SaveFileStorage storage;
    private int focusEpoch;
    private float nextPermitCheck;
    private bool armed, quitRequested;
    private static readonly CultureInfo Inv=CultureInfo.InvariantCulture;
    private string StoryPath { get { return Path.Combine(root,"scenario.ddstory"); } }
    [DllImport("user32.dll")]private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]private static extern uint GetWindowThreadProcessId(IntPtr window,out uint process);
    private void OnApplicationFocus(bool focused){if(armed)focusEpoch++;}
    private void Awake()
    {
        string[] args=Environment.GetCommandLineArgs();
        int at=Array.IndexOf(args,"-ddoptimizer-scenario");
        Guid token;
        if(at<0 || at+1>=args.Length || !Guid.TryParseExact(args[at+1],"N",out token))return;
        root=Path.Combine(Path.GetTempPath(),"ddoptimizer-tex-v1-"+args[at+1]);
        try{
            string permit=Path.Combine(root,"permit");
            if(!File.Exists(permit) || File.ReadAllText(permit)!="tex-v1-apply" ||
                !File.Exists(StoryPath) || Hash(StoryPath)!="50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702"){
                root=null;return;
            }
            using(var p=System.Diagnostics.Process.GetCurrentProcess())Write("pid",p.Id.ToString(Inv));
            armed=true;Application.logMessageReceived+=Log;
            scenario=Run();
        }catch(Exception ex){if(armed)Fail(ex);}
    }
    private void Update()
    {
        if(!armed || quitRequested)return;
        try{
            if(File.Exists(Path.Combine(root,"quit"))){Quit();return;}
            if(Time.realtimeSinceStartup>=nextPermitCheck){
                nextPermitCheck=Time.realtimeSinceStartup+1f;
                if(!PermitValid()){Disarm();return;}
            }
            if(scenario!=null && !scenario.MoveNext())scenario=null;
        }catch(Exception ex){Fail(ex);}
    }
    private bool PermitValid()
    {
        try{return File.ReadAllText(Path.Combine(root,"permit"))=="tex-v1-apply";}
        catch{return false;}
    }
    private void Disarm()
    {
        armed=false;scenario=null;Application.logMessageReceived-=Log;
    }
    private void OnDestroy(){Disarm();}
    private static string Hash(string path)
    {using(var sha=SHA256.Create())using(var stream=File.OpenRead(path))return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-","");}
    private void Write(string key,string value)
    {string path=Path.Combine(root,key);File.WriteAllText(path+".tmp",value,new UTF8Encoding(false));File.Move(path+".tmp",path);}
    private static T[] Find<T>() where T:UnityEngine.Object
    {return UnityEngine.Object.FindObjectsByType<T>(FindObjectsInactive.Exclude,FindObjectsSortMode.None);}
    private IEnumerable Wait(string label,Func<bool> test,float timeout)
    {
        stage=label;float end=Time.realtimeSinceStartup+timeout;
        while(!test()){
            float next=Time.realtimeSinceStartup+.25f;
            if(next>=end)throw new TimeoutException();
            while(Time.realtimeSinceStartup<next)yield return null;
        }
    }
    private bool Owned()
    {return storage!=null && storage.IsSaveFileOpen && String.Equals(Path.GetFullPath(storage.OpenSaveFileFullPath),StoryPath,StringComparison.OrdinalIgnoreCase);}
    private void AssertOwned(){if(!Owned() || !PermitValid())throw new InvalidOperationException("foreign-or-revoked");}
    private void Fail(Exception ex)
    {
        if(!PermitValid()){Disarm();return;}
        try{Write("error",stage+"-"+ex.GetType().Name);Write("log-counts",LogCounts());}catch{}
        scenario=null;
        try{Quit();}catch{}
    }
    private void Quit()
    {
        if(quitRequested)return;
        var stores=Find<SaveFileStorage>();
        if(stores.Length!=1 || (stores[0].IsSaveFileOpen && !Owned())){
            Write("quit-refused","foreign-or-unknown");quitRequested=true;return;
        }
        quitRequested=true;scenario=null;
        Write("quit-accepted","native-force-quit");
        ConfirmExitOnApplication.ForceQuit();
    }
    private static Assembly Core(){return AppDomain.CurrentDomain.GetAssemblies().Single(a=>a.GetName().Name=="DDOptimizer");}
    private static object StaticValue(string type,string property)
    {return Core().GetType(type,true).GetProperty(property,StaticMembers).GetValue(null,null);}
    private static void AssertFive()
    {
        if(!Convert.ToBoolean(StaticValue("ThumbnailPatch","IsEnabled")) ||
           !Convert.ToBoolean(StaticValue("ThumbnailPatch","DecoderEnabled")) ||
           !Convert.ToBoolean(StaticValue("ThumbnailPatch","DirectEnabled")) ||
           !Convert.ToBoolean(StaticValue("CatalogLayoutPatch","Active")) ||
           !Convert.ToBoolean(StaticValue("CatalogTexturePatch","Active")))
           throw new InvalidOperationException("five");
        var type=Core().GetType("DDOptimizer",true);
        var instances=UnityEngine.Object.FindObjectsOfType(type);
        if(instances.Length!=1 || Convert.ToBoolean(type.GetField("fpsChanged",Members).GetValue(instances[0])))throw new InvalidOperationException("cap");
    }

    private int errors, textureErrors, readableErrors;
    private void Log(string message,string stack,LogType kind)
    {
        if(kind!=LogType.Error && kind!=LogType.Exception && kind!=LogType.Assert && kind!=LogType.Warning)return;
        if(kind!=LogType.Warning)errors++;
        string s=message??"";
        if(s.IndexOf("texture",StringComparison.OrdinalIgnoreCase)>=0)textureErrors++;
        if(s.IndexOf("readable",StringComparison.OrdinalIgnoreCase)>=0 ||
           s.IndexOf("GetPixels",StringComparison.OrdinalIgnoreCase)>=0 ||
           s.IndexOf("GetPixelBilinear",StringComparison.OrdinalIgnoreCase)>=0)readableErrors++;
    }
    private string LogCounts(){return errors+" "+textureErrors+" "+readableErrors;}
    private sealed class AssetSpec
    {
        public string Id,Source,Path,Sha;
        public int Width,Height;
        public long Bytes;
    }
    private sealed class Candidate
    {
        public AssetSpec Spec;
        public LoadedSprite Owner;
        public Sprite Sprite;
        public Texture2D Texture;
        public string Geometry;
        public string GpuHash,SmallHash;
        public long Payload;
    }
    private AssetSpec[] Plan()
    {
        var list=File.ReadAllLines(Path.Combine(root,"reference-plan"),Encoding.UTF8).Select(line=>{
            var a=line.Split('\t');
            if(a.Length!=11)throw new InvalidDataException("plan");
            return new AssetSpec{Id=a[0],Source=a[2],Path=Encoding.UTF8.GetString(Convert.FromBase64String(a[3])),
                Width=int.Parse(a[4],Inv),Height=int.Parse(a[5],Inv),Bytes=long.Parse(a[9],Inv),Sha=a[10]};
        }).ToArray();
        if(list.Length!=13 || list.Select(a=>a.Id).Distinct().Count()!=13)throw new InvalidDataException("plan-count");
        return list;
    }
    private static bool SamePath(string a,string b)
    {
        return !String.IsNullOrEmpty(a) && !String.IsNullOrEmpty(b) &&
            String.Equals(Path.GetFullPath(a),Path.GetFullPath(b),StringComparison.OrdinalIgnoreCase);
    }
    private static bool SafeSource(AssetSpec a)
    {
        // Only the already hash-pinned reference DLC assets. Merely residing
        // inside a DLC folder does not prove a user's added file is stock.
        if(a.Source!="DLC" || !Path.IsPathRooted(a.Path) || a.Path.StartsWith(@"\\",StringComparison.Ordinal))return false;
        var f=new FileInfo(a.Path);
        if(!f.Exists || f.Length!=a.Bytes || (f.Attributes&FileAttributes.ReparsePoint)!=0)return false;
        for(var d=f.Directory;d!=null;d=d.Parent)
            if((d.Attributes&FileAttributes.ReparsePoint)!=0)return false;
        return Hash(a.Path)==a.Sha;
    }
    private static string F(double n){return n.ToString("F4",Inv);}
    private static string Geometry(Sprite s)
    {
        var t=s.texture;var rect=s.rect;var bounds=s.bounds;
        var b=new StringBuilder();
        b.Append(t.width).Append(' ').Append(t.height).Append(' ').Append(t.format).Append(' ').Append(t.mipmapCount)
            .Append(' ').Append(t.filterMode).Append(' ').Append(t.wrapMode).Append(' ').Append(t.anisoLevel).Append(' ').Append(F(t.mipMapBias));
        foreach(float v in new[]{rect.x,rect.y,rect.width,rect.height,s.pivot.x,s.pivot.y,s.pixelsPerUnit,
            bounds.center.x,bounds.center.y,bounds.center.z,bounds.size.x,bounds.size.y,bounds.size.z})b.Append(' ').Append(F(v));
        foreach(Vector2 p in s.vertices)b.Append(' ').Append(F(p.x)).Append(' ').Append(F(p.y));
        foreach(Vector2 p in s.uv)b.Append(' ').Append(F(p.x)).Append(' ').Append(F(p.y));
        foreach(ushort i in s.triangles)b.Append(' ').Append(i);
        return b.ToString();
    }
    private static bool FullRect(Sprite s)
    {
        var r=s.rect;return !s.packed && r.x==0 && r.y==0 &&
            Math.Abs(r.width-s.texture.width)<.01f && Math.Abs(r.height-s.texture.height)<.01f;
    }
    private static bool FullMip(Texture2D t)
    {
        // Reject streaming/limited textures rather than changing any global setting.
        var p=typeof(Texture2D).GetProperty("activeMipmapLimit",Members);
        if(p!=null && Convert.ToInt32(p.GetValue(t,null),Inv)!=0)return false;
        if(t.streamingMipmaps)return false;
        return t.mipmapCount>0;
    }
    private static LoadedFile[] Registered(OpenFileHandler loader)
    {
        // The installed method returns named tuple entries. C# 5 does not
        // understand their tuple aliases; resolve the single LoadedFile field.
        var cache=loader.LoadAllFromCache();
        var list=new List<LoadedFile>(cache.Count);
        FieldInfo binding=null;
        foreach(object entry in cache){
            if(entry==null)continue;
            if(binding==null){
                var fields=entry.GetType().GetFields(BindingFlags.Instance|BindingFlags.Public)
                    .Where(x=>typeof(LoadedFile).IsAssignableFrom(x.FieldType)).ToArray();
                if(fields.Length!=1)throw new MissingFieldException("cache-entry");
                binding=fields[0];
            }
            if(binding.DeclaringType!=entry.GetType())throw new InvalidOperationException("cache-type");
            var asset=binding.GetValue(entry) as LoadedFile;
            if(asset!=null)list.Add(asset);
        }
        return list.ToArray();
    }
    private Candidate Select(AssetSpec a,LoadedFile f,LoadedFile[] all,HashSet<int> seen)
    {
        if(f==null || f.GetType()!=typeof(LoadedSprite) || !SamePath(f.Path,a.Path))return null;
        var o=(LoadedSprite)f;Sprite s=o.Asset;
        if(s==null || s.texture==null || o.Thumbnail!=s)return null;
        var t=s.texture;
        if(t.width!=a.Width||t.height!=a.Height||!FullMip(t))return null;
        if(!TexV1Policy.Eligible(armed,SafeSource(a),true,t.format==TextureFormat.RGB24,t.isReadable,
            s.packed,t.streamingMipmaps,FullRect(s),t.width,t.height,t.mipmapCount,a.Path))return null;
        // Reject a distinct registered owner of the same texture unless it is
        // literally the same object. Avoid touching unknown alias owners.
        if(all.OfType<LoadedSprite>().Any(x=>!object.ReferenceEquals(x,o) &&
            x.Asset!=null && x.Asset.texture==t))return null;
        if(!TexV1Policy.Take(seen,t.GetInstanceID()))return null;
        return new Candidate{Spec=a,Owner=o,Sprite=s,Texture=t,Geometry=Geometry(s),
            Payload=TexV1Policy.Payload(t.width,t.height,t.mipmapCount)};
    }
    private void CheckIdentity(Candidate c,bool readable)
    {
        AssertOwned();AssertFive();
        if(!TexV1Policy.Same(c.Owner.Asset,c.Sprite) || !TexV1Policy.Same(c.Sprite.texture,c.Texture) ||
            c.Owner.Thumbnail!=c.Sprite || c.Texture.isReadable!=readable || Geometry(c.Sprite)!=c.Geometry)
            throw new InvalidOperationException("identity");
    }
    private static string PixelHash(RenderTexture rt)
    {
        var old=RenderTexture.active;
        Texture2D copy=null;
        try{
            RenderTexture.active=rt;
            copy=new Texture2D(rt.width,rt.height,TextureFormat.RGBA32,false,true);
            copy.ReadPixels(new Rect(0,0,rt.width,rt.height),0,0,false);
            // Hash only, never retain a CPU backup or emit raw pixels.
            byte[] data=copy.GetRawTextureData();
            using(var sha=SHA256.Create())return BitConverter.ToString(sha.ComputeHash(data)).Replace("-","");
        }finally{
            RenderTexture.active=old;
            if(copy!=null)UnityEngine.Object.DestroyImmediate(copy);
        }
    }
    private static string GpuHash(Texture2D t,int width,int height)
    {
        RenderTexture rt=new RenderTexture(width,height,0,RenderTextureFormat.ARGB32,RenderTextureReadWrite.Linear);
        var old=RenderTexture.active;
        try{
            if(!rt.Create())throw new InvalidOperationException("gpu-target");
            Graphics.Blit(t,rt);
            return PixelHash(rt);
        }finally{
            RenderTexture.active=old;rt.Release();UnityEngine.Object.DestroyImmediate(rt);
        }
    }
    private static string TryCameraHash(Camera cam)
    {
        try{return CameraHash(cam);}catch(Exception){return "unavailable";}
    }
    private static string CameraHash(Camera cam)
    {
        if(cam==null)throw new InvalidOperationException("camera");
        int w=cam.pixelWidth,h=cam.pixelHeight;
        if(w<1||h<1||w>8192||h>8192)throw new InvalidOperationException("camera-size");
        RenderTexture rt=new RenderTexture(w,h,24,RenderTextureFormat.ARGB32,RenderTextureReadWrite.Linear);
        var old=RenderTexture.active;var previous=cam.targetTexture;
        try{
            if(!rt.Create())throw new InvalidOperationException("camera-target");
            cam.targetTexture=rt;cam.Render();
            return PixelHash(rt);
        }finally{
            cam.targetTexture=previous;RenderTexture.active=old;rt.Release();UnityEngine.Object.DestroyImmediate(rt);
        }
    }
    private static void WarmReadback()
    {
        // No retained readback arrays/temporary textures in measured windows.
        GC.Collect();GC.WaitForPendingFinalizers();GC.Collect();
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct MemoryCounters
    {
        public uint Size,PageFaultCount;
        public UIntPtr PeakWorkingSet,WorkingSet,QuotaPeakPagedPool,QuotaPagedPool,QuotaPeakNonPagedPool,QuotaNonPagedPool,Pagefile,PeakPagefile,PrivateUsage;
    }
    [DllImport("kernel32.dll")]private static extern IntPtr GetCurrentProcess();
    [DllImport("psapi.dll",SetLastError=true)]private static extern bool GetProcessMemoryInfo(IntPtr process,ref MemoryCounters counters,uint bytes);
    private static string Memory()
    {
        var m=new MemoryCounters();m.Size=(uint)Marshal.SizeOf(typeof(MemoryCounters));
        if(m.Size!=80 || !GetProcessMemoryInfo(GetCurrentProcess(),ref m,m.Size) ||
            m.PrivateUsage.ToUInt64()==0 || m.WorkingSet.ToUInt64()==0)throw new InvalidOperationException("memory");
        return m.PrivateUsage.ToUInt64().ToString(Inv)+" "+m.WorkingSet.ToUInt64().ToString(Inv);
    }
    private static int NativeFocused(uint own){uint pid;GetWindowThreadProcessId(GetForegroundWindow(),out pid);return pid==own?1:0;}
    private IEnumerable Observe(string label,List<string> lines,int intervals)
    {
        stage=label;
        using(var p=System.Diagnostics.Process.GetCurrentProcess()){
            for(int i=0;i<intervals;i++){
                AssertOwned();AssertFive();int epoch=focusEpoch;bool f=Application.isFocused;int native=NativeFocused((uint)p.Id);
                p.Refresh();long cpu=p.TotalProcessorTime.Ticks,start=System.Diagnostics.Stopwatch.GetTimestamp();
                double maxFrame=0;long prev=start;
                while((prev-start)/(double)System.Diagnostics.Stopwatch.Frequency<2.0){
                    yield return null;
                    long next=System.Diagnostics.Stopwatch.GetTimestamp();
                    maxFrame=Math.Max(maxFrame,(next-prev)*1000.0/System.Diagnostics.Stopwatch.Frequency);prev=next;
                }
                AssertOwned();p.Refresh();double seconds=(System.Diagnostics.Stopwatch.GetTimestamp()-start)/(double)System.Diagnostics.Stopwatch.Frequency;
                double usage=(p.TotalProcessorTime.Ticks-cpu)/10000000.0/seconds/Environment.ProcessorCount*100;
                bool agree=focusEpoch==epoch && f==Application.isFocused && native==NativeFocused((uint)p.Id) && (native==1)==f;
                lines.Add(label+" "+i+" "+F(seconds)+" "+Memory()+" "+F(usage)+" "+F(maxFrame)+" "+(f?1:0)+" "+(agree?1:0));
            }
        }
    }
    private IEnumerable EnterStory(int index)
    {
        foreach(object frame in Wait("campaign",()=>Owned() && Find<DDSceneManager>().Any(x=>x.IsCurrentSceneCampaign) &&
            Find<StoryHeaderUI>().Length>=2 && EventSystem.current!=null,90f))yield return frame;
        var headers=Find<StoryHeaderUI>().OrderBy(x=>x.IdInStoryMatrix.y).ThenBy(x=>x.IdInStoryMatrix.x).ToArray();
        if(headers[0].IdInStoryMatrix==headers[1].IdInStoryMatrix)throw new InvalidOperationException("headers");
        AssertOwned();headers[index].OnPointerClick(new PointerEventData(EventSystem.current){pointerId=-1});
        foreach(object frame in Wait("story",()=>Owned() && Find<DDSceneManager>().Any(x=>x.IsCurrentSceneStory && !x.IsTransitioningToStory) &&
            Find<StoryMainUI>().Length==1 && Find<OpenFileHandler>().Length==1 && Find<StoryBackgroundManager>().Length==1 && Camera.main!=null,90f))yield return frame;
    }
    private IEnumerable ReturnStory()
    {
        AssertOwned();Find<DDSceneManager>().Single().ReturnFromStoryToCampaign();
        foreach(object frame in Wait("return",()=>Owned()&&Find<DDSceneManager>().Any(x=>x.IsCurrentSceneCampaign)&&Find<StoryHeaderUI>().Length>=2,90f))yield return frame;
    }
    private static PropSprite Map()
    {
        var m=Find<StoryBackgroundManager>().SingleOrDefault();
        return m!=null&&m.HasBackground?m.BackgroundProp as PropSprite:null;
    }
    private static DragableLoadedFile Row(LoadedSprite owner)
    {
        return UnityEngine.Object.FindObjectsByType<DragableLoadedFile>(FindObjectsInactive.Include,FindObjectsSortMode.None)
            .FirstOrDefault(r=>r.LoadedFile==owner);
    }
    private static bool Visible(DragableLoadedFile row,ScrollRect scroll)
    {
        if(row==null||!row.isActiveAndEnabled||scroll==null||!scroll.isActiveAndEnabled)return false;
        RectTransform view=scroll.viewport!=null?scroll.viewport:(RectTransform)scroll.transform;
        var rect=(RectTransform)row.transform;var p=view.InverseTransformPoint(rect.TransformPoint(rect.rect.center));
        return view.rect.Contains(new Vector2(p.x,p.y));
    }
    private static void ScrollTo(DragableLoadedFile row,ScrollRect scroll)
    {
        var view=scroll.viewport!=null?scroll.viewport:(RectTransform)scroll.transform;
        var rect=(RectTransform)row.transform;var corners=new Vector3[4];
        scroll.content.GetWorldCorners(corners);
        var ys=corners.Select(c=>view.InverseTransformPoint(c).y).ToArray();
        float extent=ys.Max()-ys.Min()-view.rect.height;
        if(extent<=0)throw new InvalidOperationException("scroll");
        float y=view.InverseTransformPoint(rect.TransformPoint(rect.rect.center)).y;
        scroll.StopMovement();scroll.verticalNormalizedPosition=Mathf.Clamp01(scroll.verticalNormalizedPosition+(y-view.rect.center.y)/extent);
        Canvas.ForceUpdateCanvases();
    }
    private static Image[] ImagesFor(Sprite s)
    {
        return UnityEngine.Object.FindObjectsByType<Image>(FindObjectsInactive.Include,FindObjectsSortMode.None)
            .Where(i=>i.sprite==s || i.overrideSprite==s).ToArray();
    }
    private static string ImageBindings(Sprite s)
    {
        var images=ImagesFor(s);
        int alpha=images.Count(i=>i.alphaHitTestMinimumThreshold>0);
        return images.Length+" "+alpha;
    }
    private static int RaycastCount(Sprite s)
    {
        int count=0;
        foreach(var image in ImagesFor(s).Where(i=>i.isActiveAndEnabled)){
            var canvas=image.canvas;
            Camera cam=canvas!=null&&canvas.renderMode!=RenderMode.ScreenSpaceOverlay?canvas.worldCamera:null;
            Vector2 point=RectTransformUtility.WorldToScreenPoint(cam,image.rectTransform.TransformPoint(image.rectTransform.rect.center));
            if(image.IsRaycastLocationValid(point,cam))count++;
        }
        return count;
    }
    private void AssertNoAlphaHit(Sprite s)
    {
        if(ImagesFor(s).Any(i=>i.alphaHitTestMinimumThreshold>0))throw new InvalidOperationException("alpha-consumer");
    }
    private void Release(Candidate c,int ordinal)
    {
        // One irreversible operation, after all checks and native publication.
        CheckIdentity(c,true);AssertNoAlphaHit(c.Sprite);
        var watch=System.Diagnostics.Stopwatch.StartNew();
        Write("apply-attempt-"+ordinal,c.Spec.Id+" "+c.Payload);
        c.Texture.Apply(false,true);watch.Stop();
        Write("apply-"+ordinal,c.Spec.Id+" "+c.Texture.width+" "+c.Texture.height+" "+
            c.Texture.format+" "+c.Texture.mipmapCount+" "+c.Payload+" "+F(watch.Elapsed.TotalMilliseconds)+" "+(c.Texture.isReadable?1:0));
        CheckIdentity(c,false);
    }
    private IEnumerator Run()
    {
        foreach(object frame in Wait("permit",()=>File.Exists(Path.Combine(root,"start")),60f))yield return frame;
        foreach(object frame in Wait("menu",()=>Find<SaveFileStorage>().Length==1 && Find<CampaignLoader>().Length==1,90f))yield return frame;
        storage=Find<SaveFileStorage>().Single();
        if(storage.IsSaveFileOpen || Find<StoryMainUI>().Length!=0)throw new InvalidOperationException("open");
        AssertFive();Write("features","1 1 1 1 1");
        var plan=Plan();var spec=plan.Single(x=>x.Id=="static-background");
        if(!SafeSource(spec))throw new InvalidOperationException("fixed-source");
        storage.OpenSaveFile(StoryPath,null,null);
        foreach(object frame in EnterStory(1))yield return frame;
        foreach(object frame in Wait("static-map",()=>Map()!=null&&Map().Sprite!=null&&Map().MainAsset!=null&&
            SamePath(Map().MainAsset.Path,spec.Path),90f))yield return frame;
        var loader=Find<OpenFileHandler>().Single();
        foreach(object frame in Wait("registered",()=>Registered(loader).Length>=845,90f))yield return frame;
        var all=Registered(loader);Write("manifest-count",all.Length.ToString(Inv));
        var map=Map();var seen=new HashSet<int>();
        var candidates=new List<Candidate>();
        // Fixed QA DLC set only; the fixed PNG is small, so this workload
        // may yield just one eligible texture. Do not silently widen scope.
        foreach(var a in plan.Where(a=>a.Source=="DLC" &&
            (a.Id=="static-background"||a.Id=="tile")).OrderBy(a=>a.Id=="static-background"?0:1)){
            foreach(var owner in all.Where(x=>SamePath(x.Path,a.Path))){
                var c=Select(a,owner,all,seen);
                if(c!=null)candidates.Add(c);
            }
        }
        Write("eligible",candidates.Count.ToString(Inv));
        var first=candidates.SingleOrDefault(c=>c.Spec.Id=="static-background"&&c.Owner==map.MainAsset&&c.Sprite==map.Sprite);
        if(first==null)throw new InvalidOperationException("fixed-identity-ineligible");
        // Record alpha control from an already bound fixed QA prop, never mutate it.
        // Wait for the already loaded fixed alpha prop(s) to settle. Native
        // serialization may resolve to an identical service copy.
        stage="alpha-control";
        LoadedSprite alpha=null;
        float alphaEnd=Time.realtimeSinceStartup+15f;
        while(alpha==null && Time.realtimeSinceStartup<alphaEnd){
            foreach(var p in Find<PropSprite>()){
                var owner=p.MainAsset as LoadedSprite;var s=p.Sprite;
                if(owner==null||s==null||s.texture==null||owner.Asset!=s||
                   (s.texture.format!=TextureFormat.ARGB32&&s.texture.format!=TextureFormat.RGBA32))continue;
                var match=plan.FirstOrDefault(a=>(a.Id=="ship"||a.Id=="leviathan")&&
                    s.texture.width==a.Width&&s.texture.height==a.Height&&SamePath(a.Path,owner.Path));
                if(match!=null){alpha=owner;break;}
            }
            if(alpha==null){
                // Fixed small DLC tile is also a valid alpha negative control.
                var tile=plan.Single(x=>x.Id=="tile");
                alpha=Registered(loader).OfType<LoadedSprite>().FirstOrDefault(x=>SamePath(x.Path,tile.Path)&&x.Asset!=null&&
                    x.Asset.texture!=null&&(x.Asset.texture.format==TextureFormat.ARGB32||x.Asset.texture.format==TextureFormat.RGBA32));
            }
            if(alpha==null)yield return null;
        }
        Sprite alphaSprite=alpha==null?null:alpha.Asset;
        Texture2D alphaTexture=alphaSprite==null?null:alphaSprite.texture;
        string alphaGeometry=alphaSprite==null?null:Geometry(alphaSprite);
        bool alphaReadable=alphaTexture!=null&&alphaTexture.isReadable;
        Write("alpha-before",alphaTexture==null?"unavailable":alphaTexture.format+" "+(alphaReadable?1:0));
        // Preview bindings before Apply, on the real catalog. No OS input.
        Find<StoryMainUI>().Single().OpenLibrary();
        DragableLoadedFile row=null;
        // Lack of a preview row must not prevent the core texture smoke.
        // No guessed tab, no external click. Only use the actual native row.
        float previewEnd=Time.realtimeSinceStartup+15f;
        while(Time.realtimeSinceStartup<previewEnd){
            row=Row(first.Owner);
            if(row!=null&&row.isActiveAndEnabled&&row.GetComponentInParent<ScrollRect>(true)!=null)break;
            yield return null;
        }
        ScrollRect scroll=row==null?null:row.GetComponentInParent<ScrollRect>(true);
        bool previewReady=false;
        if(row!=null&&scroll!=null&&row.isActiveAndEnabled&&scroll.isActiveAndEnabled){
            stage="preview-scroll";
            try{ScrollTo(row,scroll);}catch(InvalidOperationException){scroll=null;}
            float visibleEnd=Time.realtimeSinceStartup+5f;
            while(scroll!=null&&!Visible(row,scroll)&&Time.realtimeSinceStartup<visibleEnd)yield return null;
            previewReady=scroll!=null&&Visible(row,scroll);
        }
        Write("preview-before",previewReady?ImageBindings(first.Sprite):"not-tested");
        int rayBefore=previewReady?RaycastCount(first.Sprite):-1;
        AssertNoAlphaHit(first.Sprite);
        stage="gpu-before";
        CheckIdentity(first,true);
        first.GpuHash=GpuHash(first.Texture,first.Texture.width,first.Texture.height);
        first.SmallHash=GpuHash(first.Texture,Math.Max(1,first.Texture.width/2),Math.Max(1,first.Texture.height/2));
        Write("gpu-before",first.GpuHash+" "+first.SmallHash);
        // Initial equal adjacent renders do NOT establish long-term camera
        // stability. Capture control drift before Apply, then an immediate
        // before/after pair without any Unity Update between the two.
        string cameraStart=TryCameraHash(Camera.main);
        Write("camera-start",cameraStart);
        WarmReadback();foreach(object frame in WaitFrames(4f))yield return frame;
        var samples=new List<string>();
        Write("log-before",LogCounts());int readableBefore=readableErrors;
        foreach(object frame in Observe("control",samples,5))yield return frame;
        Write("samples-control",String.Join("\n",samples.ToArray()));
        samples.Clear();foreach(object frame in Observe("before",samples,5))yield return frame;
        Write("samples-before",String.Join("\n",samples.ToArray()));
        Write("gpu-before-ready","sample");foreach(object frame in WaitFrames(3f))yield return frame;
        stage="camera-immediate";
        string cameraA=TryCameraHash(Camera.main);string cameraA2=TryCameraHash(Camera.main);
        Write("camera-before",cameraA+" "+(cameraA=="unavailable"?"not-tested":cameraA==cameraA2?"stable":"unstable"));
        Write("camera-control",cameraStart=="unavailable"||cameraA=="unavailable"?"not-tested":cameraStart==cameraA?"equal":"drift-without-apply");
        stage="apply-single";Release(first,1);
        string cameraImmediate=TryCameraHash(Camera.main);
        string cameraImmediate2=TryCameraHash(Camera.main);
        Write("camera-immediate",cameraImmediate+" "+cameraImmediate2+" "+
            (cameraA=="unavailable"||cameraA2=="unavailable"||cameraImmediate=="unavailable"||cameraImmediate2=="unavailable"?"not-tested":
             cameraA!=cameraA2||cameraImmediate!=cameraImmediate2?"unstable":cameraA==cameraImmediate?"equal":"different"));
        // Clear only our temporary GPU readbacks before the post window.
        WarmReadback();
        // Keep the measured post-Apply window before creating any new readback texture.
        foreach(object frame in WaitFrames(4f))yield return frame;
        samples.Clear();foreach(object frame in Observe("after",samples,5))yield return frame;
        Write("samples-after",String.Join("\n",samples.ToArray()));
        Write("gpu-after-ready","sample");foreach(object frame in WaitFrames(3f))yield return frame;
        stage="gpu-after";CheckIdentity(first,false);
        string gpuAfter=GpuHash(first.Texture,first.Texture.width,first.Texture.height);
        string smallAfter=GpuHash(first.Texture,Math.Max(1,first.Texture.width/2),Math.Max(1,first.Texture.height/2));
        string cameraB=TryCameraHash(Camera.main);
        Write("gpu-after",gpuAfter+" "+smallAfter);
        Write("camera-after",cameraB+" "+(cameraImmediate=="unavailable"||cameraB=="unavailable"?"not-tested":cameraImmediate==cameraB?"equal":"delayed-drift"));
        if(gpuAfter!=first.GpuHash || smallAfter!=first.SmallHash){stage="gpu-pixel-mismatch";throw new InvalidOperationException("gpu-pixels");}
        if(cameraA!="unavailable"&&cameraA2!="unavailable"&&cameraImmediate!="unavailable"&&cameraImmediate2!="unavailable"&&
            cameraA==cameraA2&&cameraImmediate==cameraImmediate2&&cameraA!=cameraImmediate){
            stage="immediate-camera-mismatch";throw new InvalidOperationException("camera-pixels");
        }
        if(readableErrors>readableBefore)throw new InvalidOperationException("readable-consumer");
        Write("single-smoke","gpu-and-identity-equal");
        // Native preview refresh path; does not reload, write or reimport source.
        stage="native-preview";
        if(previewReady){
            row.OnRefresh();CheckIdentity(first,false);
            AssertNoAlphaHit(first.Sprite);Write("preview-after",ImageBindings(first.Sprite));
            if(!Visible(row,scroll))throw new InvalidOperationException("row-visible");
            if(ImagesFor(first.Sprite).Length==0)throw new InvalidOperationException("preview-binding");
            int rayAfter=RaycastCount(first.Sprite);
            Write("raycast",rayBefore+" "+rayAfter);
            if(rayBefore!=rayAfter)throw new InvalidOperationException("raycast-changed");
        }else Write("preview-after","not-tested");
        if(alphaTexture!=null && (alpha.Asset!=alphaSprite||alphaSprite.texture!=alphaTexture||
            alphaTexture.isReadable!=alphaReadable||Geometry(alphaSprite)!=alphaGeometry))throw new InvalidOperationException("alpha-changed");
        Write("alpha-after",alphaTexture==null?"unavailable":alphaTexture.format+" "+(alphaReadable?1:0));
        // Fixed asset native drag path, owned scene only. No save. If native
        // background is replaced rather than a prop created, record the result.
        stage="native-drag";AssertOwned();
        if(previewReady){
            var original=Find<Prop>().Where(p=>p.MainAsset==first.Owner).Select(p=>p.PropId).ToArray();
            var pointer=new PointerEventData(EventSystem.current){pointerId=-1,position=new Vector2(Screen.width*.50f,Screen.height*.55f),delta=new Vector2(16,0)};
            row.OnBeginDrag(pointer);row.OnDrag(pointer);row.OnEndDrag(pointer);
            foreach(object frame in Wait("drag-result",()=>Find<PropSprite>().Any(p=>p.MainAsset==first.Owner&&p.Sprite==first.Sprite&&!original.Contains(p.PropId)),25f))yield return frame;
            Write("drag","native-new-prop");
            CheckIdentity(first,false);
            // Observe an inspector if the native drag selected the new prop.
            // Do not invent a selection method or force an unrelated panel.
            var type=typeof(Prop).Assembly.GetType("DynamicDungeons.Props.Inspector.BasePropInspector",true);
            var bound=type.GetField("boundProp",Members);var image=type.GetField("thumbnailImage",Members);
            var panels=UnityEngine.Object.FindObjectsOfType(type).Cast<Component>().ToArray();
            bool inspector=bound!=null&&image!=null&&panels.Any(p=>{
                var prop=bound.GetValue(p) as Prop;
                var img=image.GetValue(p) as Image;
                return prop!=null&&prop.MainAsset==first.Owner&&img!=null&&img.sprite==first.Sprite;
            });
            Write("inspector",inspector?"native-bound":"not-tested");
        }else{Write("drag","not-tested");Write("inspector","not-tested");}
        if(readableErrors>readableBefore)throw new InvalidOperationException("readable-consumer");
        // Expand only to other already verified fixed-DLC instances, never
        // arbitrary JPEGs discovered in the user's library. Max 4 releases.
        int released=1;var additional=candidates.Where(x=>x!=first).Take(3).ToArray();
        if(additional.Length>0){
            stage="group-before";
            foreach(var next in additional){
                CheckIdentity(next,true);AssertNoAlphaHit(next.Sprite);
                next.GpuHash=GpuHash(next.Texture,next.Texture.width,next.Texture.height);
            }
            WarmReadback();foreach(object frame in WaitFrames(4f))yield return frame;
            samples.Clear();foreach(object frame in Observe("group-before",samples,5))yield return frame;
            Write("samples-group-before",String.Join("\n",samples.ToArray()));
            stage="apply-group";
            foreach(var next in additional)Release(next,++released);
            foreach(object frame in WaitFrames(4f))yield return frame;
            samples.Clear();foreach(object frame in Observe("group-after",samples,5))yield return frame;
            Write("samples-group-after",String.Join("\n",samples.ToArray()));
            foreach(var next in additional){
                CheckIdentity(next,false);
                if(GpuHash(next.Texture,next.Texture.width,next.Texture.height)!=next.GpuHash)throw new InvalidOperationException("group-pixels");
            }
            Write("group","fixed-dlc-gpu-equal "+released);
        }else Write("group","single-eligible");
        if(readableErrors>readableBefore)throw new InvalidOperationException("readable-consumer");
        // One transition away and return. A recreated texture is not a rollback
        // of the old instance, and does not count as a second release.
        foreach(object frame in ReturnStory())yield return frame;
        foreach(object frame in EnterStory(0))yield return frame;
        foreach(object frame in ReturnStory())yield return frame;
        foreach(object frame in EnterStory(1))yield return frame;
        foreach(object frame in Wait("static-return-map",()=>Map()!=null&&Map().MainAsset!=null&&Map().Sprite!=null&&SamePath(Map().MainAsset.Path,spec.Path),90f))yield return frame;
        var returned=Map().Sprite;
        Write("transition",returned.texture.width+" "+returned.texture.height+" "+returned.texture.format+" "+
            returned.texture.mipmapCount+" "+(returned.texture.isReadable?1:0)+" "+(returned.texture==first.Texture?"same":"recreated"));
        if(returned.texture.width!=spec.Width||returned.texture.height!=spec.Height||returned.texture.format!=TextureFormat.RGB24)
            throw new InvalidOperationException("return-format");
        if(GpuHash(returned.texture,returned.texture.width,returned.texture.height)!=first.GpuHash)
            throw new InvalidOperationException("return-pixels");
        if(readableErrors>readableBefore)throw new InvalidOperationException("readable-consumer");
        Write("log-counts",LogCounts());Write("released-count",released.ToString(Inv));
        AssertFive();Write("complete","single-smoke-observed");
        Quit();
    }
    private IEnumerable WaitFrames(float seconds)
    {
        float end=Time.realtimeSinceStartup+seconds;
        while(Time.realtimeSinceStartup<end){if(!Owned())throw new InvalidOperationException("foreign");yield return null;}
    }
}
