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
[BepInPlugin("org.ddoptimizer.texprodprobe", "TEX-PROD observer only", "0.1.0")]
[BepInDependency("org.ddoptimizer.core", BepInDependency.DependencyFlags.HardDependency)]
internal sealed class TexProdProbe : BaseUnityPlugin
{
    private static readonly BindingFlags Members=BindingFlags.Public|BindingFlags.NonPublic|BindingFlags.Instance;
    private static readonly BindingFlags StaticMembers=BindingFlags.Public|BindingFlags.NonPublic|BindingFlags.Static;
    private string root, stage="boot";
    private IEnumerator scenario;
    private SaveFileStorage storage;
    private int focusEpoch;
    private float nextPermitCheck;
    private bool armed, quitRequested;
    private string mode;
    private string permitValue;
    private string allowlistHash;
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
        root=Path.Combine(Path.GetTempPath(),"ddoptimizer-tex-prod-arm-"+args[at+1]);
        try{
            string permit=Path.Combine(root,"permit");
            if(!File.Exists(permit)){root=null;return;}
            permitValue=File.ReadAllText(permit);
            mode=permitValue=="tex-prod-disabled"?"disabled":permitValue=="tex-prod-enabled"?"enabled":null;
            if(mode==null ||
                !File.Exists(StoryPath) || Hash(StoryPath)!="50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702"){
                root=null;return;
            }
            allowlistHash=File.ReadAllText(Path.Combine(root,"allowlist-hash"));
            if(!System.Text.RegularExpressions.Regex.IsMatch(allowlistHash,@"^[A-F0-9]{64}$")||Hash(Path.Combine(root,"group.tsv"))!=allowlistHash){root=null;return;}
            using(var p=System.Diagnostics.Process.GetCurrentProcess())Write("pid",p.Id.ToString(Inv));
            armed=true;Application.logMessageReceived+=Log;
            if(Hash(Core().Location)!=File.ReadAllText(Path.Combine(root,"candidate-hash")))throw new InvalidOperationException("candidate");
            BindObserver();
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
                AssertExcludedCaptured();
            }
            if(scenario!=null && !scenario.MoveNext())scenario=null;
        }catch(Exception ex){Fail(ex);}
    }
    private bool PermitValid()
    {
        try{return mode!=null && File.ReadAllText(Path.Combine(root,"permit"))==permitValue;}
        catch{return false;}
    }
    private void Disarm()
    {
        armed=false;scenario=null;Application.logMessageReceived-=Log;
        if(observer!=null){observer.UnpatchSelf();observer=null;}current=null;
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
        public string Id,Source,Path,Sha,Role;
        public int Width,Height;
        public long Bytes;
    }
    private sealed class Candidate
    {
        public AssetSpec Spec;
        public LoadedSprite Owner;
        public Sprite Sprite,Thumbnail;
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
            return new AssetSpec{Id=a[0],Role=a[1],Source=a[2],Path=Encoding.UTF8.GetString(Convert.FromBase64String(a[3])),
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
        if(!TexV1Policy.Eligible(armed,SafeSource(a),true,t.format==TextureFormat.RGB24,true,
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
    // PSAPI-only snapshots: no GPU readback, forced GC, or texture enumeration.
    // PeakWorkingSet is a process-lifetime peak, not the current physical RAM.
    private static string Snapshot()
    {
        var m=new MemoryCounters();m.Size=(uint)Marshal.SizeOf(typeof(MemoryCounters));
        if(m.Size!=80||!GetProcessMemoryInfo(GetCurrentProcess(),ref m,m.Size) ||
           m.PrivateUsage.ToUInt64()==0||m.WorkingSet.ToUInt64()==0)
            throw new InvalidOperationException("phase-memory");
        return F(Time.realtimeSinceStartup)+" "+m.PrivateUsage.ToUInt64().ToString(Inv)+" "+
            m.WorkingSet.ToUInt64().ToString(Inv)+" "+m.PeakWorkingSet.ToUInt64().ToString(Inv);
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
    private IEnumerable Observe(string label,List<string> lines,int intervals,int offset=0)
    {
        stage=label;
        using(var p=System.Diagnostics.Process.GetCurrentProcess()){
            for(int i=0;i<intervals;i++){
                AssertOwned();AssertFive();int epoch=focusEpoch;bool f=Application.isFocused;int native=NativeFocused((uint)p.Id);
                p.Refresh();long cpu=p.TotalProcessorTime.Ticks,start=System.Diagnostics.Stopwatch.GetTimestamp();
                double maxFrame=0;long prev=start;bool focusStable=true;
                while((prev-start)/(double)System.Diagnostics.Stopwatch.Frequency<2.0){
                    yield return null;
                    long next=System.Diagnostics.Stopwatch.GetTimestamp();
                    if(!TexV1Policy.SameFocus(epoch==focusEpoch,Application.isFocused,NativeFocused((uint)p.Id),f,native))focusStable=false;
                    maxFrame=Math.Max(maxFrame,(next-prev)*1000.0/System.Diagnostics.Stopwatch.Frequency);prev=next;
                }
                AssertOwned();p.Refresh();double seconds=(System.Diagnostics.Stopwatch.GetTimestamp()-start)/(double)System.Diagnostics.Stopwatch.Frequency;
                double usage=(p.TotalProcessorTime.Ticks-cpu)/10000000.0/seconds/Environment.ProcessorCount*100;
                int lastNative=NativeFocused((uint)p.Id);
                focusStable=focusStable&&TexV1Policy.SameFocus(epoch==focusEpoch,Application.isFocused,lastNative,f,native);
                bool agree=focusStable&&(native==1)==f;
                lines.Add(label+" "+(i+offset)+" "+F(seconds)+" "+Memory()+" "+F(usage)+" "+F(maxFrame)+" "+(f?1:0)+" "+(agree?1:0)+" "+native+" "+lastNative+" "+(focusEpoch-epoch)+" "+(focusStable?1:0));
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
    private AssetSpec[] GroupPlan(AssetSpec fixedMap)
    {
        if(Hash(Path.Combine(root,"group.tsv"))!=allowlistHash)throw new InvalidOperationException("allowlist");
        var list=File.ReadAllLines(Path.Combine(root,"group.tsv"),Encoding.UTF8).Select(line=>{
            var a=line.Split('\t');
            if(a.Length!=12||!System.Text.RegularExpressions.Regex.IsMatch(a[0],@"^stock-\d{2}$")||
                a[1]!="background"||a[2]!="DLC"||
                !System.Text.RegularExpressions.Regex.IsMatch(a[11],@"^\d+ \d+ [A-F0-9]{64} [A-F0-9]{40} [A-F0-9]{40}$"))
                throw new InvalidDataException("stock-proof");
            var spec=new AssetSpec{Id=a[0],Role=a[1],Source=a[2],Path=Encoding.UTF8.GetString(Convert.FromBase64String(a[3])),
                Width=int.Parse(a[4],Inv),Height=int.Parse(a[5],Inv),Bytes=long.Parse(a[9],Inv),Sha=a[10]};
            if(!SafeSource(spec))throw new InvalidOperationException("stock-source");
            return spec;
        }).ToArray();
        if(list.Length<2||list.Length>8||list.Select(x=>x.Id).Distinct().Count()!=list.Length||
           list.Select(x=>x.Path).Distinct(StringComparer.OrdinalIgnoreCase).Count()!=list.Length)
            throw new InvalidOperationException("stock-count");
        if(list.Count(x=>SamePath(x.Path,fixedMap.Path)&&x.Sha==fixedMap.Sha)!=1)throw new InvalidOperationException("stock-map");
        return list;
    }
    private static string Fingerprint(LoadedFile[] all,byte[] key)
    {
        using(var mac=new HMACSHA256(key))using(var stream=new MemoryStream()){
            using(var w=new BinaryWriter(stream,Encoding.UTF8,true)){
                w.Write(all.Length);
                foreach(var f in all.OrderBy(x=>x.Path,StringComparer.Ordinal).ThenBy(x=>x.GetType().FullName,StringComparer.Ordinal).ThenBy(x=>x.LastModifiedTime.Ticks)){
                    w.Write(f.Path??"");w.Write(f.GetType().FullName);w.Write(f.LastModifiedTime.Ticks);
                }
            }
            return BitConverter.ToString(mac.ComputeHash(stream.ToArray())).Replace("-","");
        }
    }
    // Native count >=845 is a minimum, never a completion signal.
    // Qualify publication stability before pinning source identities.
    private IEnumerable NativeSettled(OpenFileHandler loader,byte[] key)
    {
        stage="native-settle";
        string previous=Fingerprint(Registered(loader),key);
        float start=Time.realtimeSinceStartup;
        int consecutive=0;
        var trace=new List<string>();
        while(Time.realtimeSinceStartup-start<50f){
            foreach(object frame in WaitFrames(1f))yield return frame;
            AssertOwned();AssertProduct();
            var entries=Registered(loader);
            string current=Fingerprint(entries,key);
            bool same=current==previous;
            consecutive=TexV1Policy.StableRun(consecutive,same,entries.Length>=845);
            // Catalog pending is video work, not a native static publication barrier.
            // Retain separate bounded evidence; require quiescence for memory only.
            trace.Add(F(Time.realtimeSinceStartup-start)+" "+entries.Length+" "+(same?1:0)+" "+consecutive+" "+Pending()+" "+ImportsPending());
            if(consecutive>=3){
                Write("native-settle-trace",String.Join("\n",trace.ToArray()));
                Write("native-settle","stable "+F(Time.realtimeSinceStartup-start));
                yield break;
            }
            previous=current;
        }
        Write("native-settle-trace",String.Join("\n",trace.ToArray()));
        Write("native-settle","timeout");
        throw new TimeoutException("native-settle");
    }
    private static string ListStamp(List<Candidate> list)
    {
        return String.Join("\n",list.Select(c=>c.Spec.Id+" "+c.Texture.width+" "+c.Texture.height+" "+
            c.Texture.format+" "+c.Texture.mipmapCount+" "+c.Payload).ToArray());
    }
    private static long Pending()
    {return Convert.ToInt64(StaticValue("CatalogTexturePatch","Pending"),Inv);}
    private static long ImportsPending()
    {return Convert.ToInt64(StaticValue("CatalogTexturePatch","ImportsPending"),Inv);}
    private static long Waiting()
    {return Convert.ToInt64(StaticValue("CatalogTexturePatch","Waiting"),Inv);}
    private static string CatalogWorkStamp()
    {return String.Join(" ",new[]{"Started","Completed","Cancelled","Failed","Evicted","QueuedCancelled","ImportsStarted","ImportsCompleted","ImportsFailed","ImportsNonMedia"}
        .Select(p=>Convert.ToInt64(StaticValue("CatalogTexturePatch",p),Inv).ToString(Inv)).ToArray());}
    // Clean quantitative window: all four consecutive observations (6 s span)
    // within 8 MiB, >=20 s after completed native loading/product release,
    // before ANY QA GPU readback, forced GC or interactive UI checks.
    // Unchanged manifest, focus and zero pending catalog work are required.
    // Never discard an observed measurement window.
    private const long ReadyRange=8L*1024*1024;
    private const long WindowRange=16L*1024*1024;
    private IEnumerable Ready(string label,OpenFileHandler loader,List<Candidate> list,bool readable,byte[] key,string manifest)
    {
        stage="plateau-"+label;
        float start=Time.realtimeSinceStartup;
        var pc=new Queue<long>();var ws=new Queue<long>();
        var trace=new List<string>();float firstDrain=-1f;
        string previousWork=CatalogWorkStamp();
        using(var process=System.Diagnostics.Process.GetCurrentProcess()){
            int epoch=focusEpoch;
            bool focus=Application.isFocused;
            int native=NativeFocused((uint)process.Id);
            while(true){
                bool stayed=true;
                foreach(object frame in WaitFrames(2f)){
                    if(!TexV1Policy.SameFocus(epoch==focusEpoch,Application.isFocused,NativeFocused((uint)process.Id),focus,native))stayed=false;
                    yield return frame;
                }
                foreach(var c in list)CheckIdentity(c,readable);
                bool now=Application.isFocused;int n=NativeFocused((uint)process.Id);
                bool same=Fingerprint(Registered(loader),key)==manifest;
                long pending=Pending(),imports=ImportsPending(),waiting=Waiting();
                if(waiting<0||waiting>pending)throw new InvalidOperationException("catalog-counts");
                string work=CatalogWorkStamp();
                bool focusStable=TexV1Policy.SameFocus(stayed&&epoch==focusEpoch,now,n,focus,native);
                bool quiet=TexV1Policy.QuietSample(same&&work==previousWork,focusStable,pending,imports);
                previousWork=work;
                float elapsed=Time.realtimeSinceStartup-start;
                if(firstDrain<0&&pending==0&&imports==0)firstDrain=elapsed;
                epoch=focusEpoch;focus=now;native=n;
                if(!quiet){pc.Clear();ws.Clear();}
                else{
                    var m=Memory().Split(' ');
                    pc.Enqueue(long.Parse(m[0],Inv));ws.Enqueue(long.Parse(m[1],Inv));
                    if(pc.Count>4){pc.Dequeue();ws.Dequeue();}
                }
                long pr=pc.Count==0?0:pc.Max()-pc.Min(),wr=ws.Count==0?0:ws.Max()-ws.Min();
                trace.Add(F(elapsed)+" "+waiting+" "+(pending-waiting)+" "+imports+" "+(same?1:0)+" "+(quiet?1:0)+" "+pc.Count+" "+pr+" "+wr+" "+(now?1:0)+" "+n+" "+((n==1)==now?1:0)+" "+(focusStable?1:0));
                if(elapsed>=20f&&pc.Count==4&&pr<=ReadyRange&&wr<=ReadyRange&&quiet){
                    Write("ready-trace",String.Join("\n",trace.ToArray()));
                    Write("ready-"+label,"stable "+F(elapsed)+" "+pr+" "+wr+" "+(focus?1:0)+" "+native);
                    break;
                }
                // 656 queued jobs at ~12/s in 49419719591: at most 120s natural drain,
                // then the existing bounded 70s plateau. No work suppression.
                if((firstDrain<0&&elapsed>=120f)||(firstDrain>=0&&elapsed-firstDrain>=70f)){
                    Write("ready-trace",String.Join("\n",trace.ToArray()));
                    Write("ready-"+label,"timeout "+F(elapsed)+" "+pr+" "+wr+" "+(focus?1:0)+" "+native);
                    Write("ready-diagnostics",pc.Count+" "+(same?1:0)+" "+pending+" "+imports);
                    break; // Measurement inconclusive; continue independent functional checks.
                }
            }
        }
    }
    private void WindowQuality(string label,List<string> lines)
    {
        var samples=lines.Select(x=>x.Split(' ')).ToArray();
        if(samples.Length!=5)throw new InvalidOperationException("sample-count");
        var p=samples.Select(x=>long.Parse(x[3],Inv)).ToArray();
        var w=samples.Select(x=>long.Parse(x[4],Inv)).ToArray();
        long pr=p.Max()-p.Min(),wr=w.Max()-w.Min();
        bool stable=pr<=WindowRange&&wr<=WindowRange;
        bool sameNative=samples.All(x=>x[9]==samples[0][9]&&x[10]==samples[0][9]&&x[11]=="0");
        Write("quality-"+label,(stable?"stable":"drift")+" "+pr+" "+wr+" "+(sameNative?"native-stable":"native-changed")+" "+samples[0][9]);
        if(label=="before"&&(!stable||!sameNative))throw new InvalidOperationException("unsettled-before-window");
    }
    private static Component SpritePanel()
    {
        Type type=typeof(DragableLoadedFile).Assembly.GetType("DynamicDungeons.FileHandling.UI.LoadedFilesVisualizer",true);
        var field=type.GetField("spritePanel",Members);
        if(field==null)throw new MissingFieldException("sprite-panel");
        var visualizers=UnityEngine.Object.FindObjectsOfType(type,true).Cast<Component>().ToArray();
        if(visualizers.Length!=1)return null;
        return field.GetValue(visualizers[0]) as Component;
    }
    private static bool Inside(Transform item,Transform ancestor)
    {return item==ancestor||item.IsChildOf(ancestor);}
    private static bool OpenSpriteTab(Component panel)
    {
        // Native WindowManager.windows -> WindowItem.windowAnimator and
        // windowName, identified by ancestry, not by guessing a tab label.
        Type type=typeof(DragableLoadedFile).Assembly.GetType("Michsky.UI.ModernUIPack.WindowManager",true);
        var listField=type.GetField("windows",Members);
        var open=type.GetMethod("OpenPanel",Members,null,new[]{typeof(string)},null);
        if(listField==null||open==null)return false;
        Component match=null;string name=null;int matches=0,best=-1;
        foreach(var manager in UnityEngine.Object.FindObjectsOfType(type,true).Cast<Component>()){
            var windows=listField.GetValue(manager) as IList;
            if(windows==null)continue;
            foreach(var item in windows){
                if(item==null)continue;
                var a=item.GetType().GetField("windowAnimator",Members);
                var n=item.GetType().GetField("windowName",Members);
                if(a==null||n==null)continue;
                var animator=a.GetValue(item) as Animator;var label=n.GetValue(item) as string;
                if(animator!=null&&!String.IsNullOrEmpty(label)&&Inside(panel.transform,animator.transform)){
                    // Prefer the closest owning window if library is nested.
                    int depth=0;for(Transform tr=animator.transform;tr!=null;tr=tr.parent)depth++;
                    if(depth>best){best=depth;match=manager;name=label;matches=1;}
                    else if(depth==best)matches++;
                }
            }
        }
        // Ambiguous nested ownership is not a license to invoke arbitrary UI.
        if(matches!=1||match==null)return false;
        open.Invoke(match,new object[]{name});return true;
    }
    private static DragableLoadedFile NativeRow(Component panel,LoadedSprite owner)
    {
        if(panel==null)return null;
        var dict=panel.GetType().GetField("tagToCollapsibleHeader",Members);
        var def=panel.GetType().GetField("defaultHeader",Members);
        if(dict==null||def==null)return null;
        var headers=dict.GetValue(panel) as IDictionary;
        object header=String.IsNullOrEmpty(owner.Tag)?def.GetValue(panel):
            headers!=null&&headers.Contains(owner.Tag)?headers[owner.Tag]:null;
        if(header==null)return null;
        var items=header.GetType().GetProperty("ItemsParent",Members);
        var parent=items==null?null:items.GetValue(header,null) as RectTransform;
        if(parent==null)return null;
        var rows=parent.GetComponentsInChildren<DragableLoadedFile>(true).Where(r=>r.LoadedFile==owner&&
            r.TopLevelGameObject!=null&&r.TopLevelGameObject.transform.parent==parent).ToArray();
        return rows.Length==1?rows[0]:null;
    }
    private static bool RefreshRow(DragableLoadedFile row,Candidate c)
    {
        if(row==null||row.LoadedFile!=c.Owner)return false;
        var type=typeof(DragableLoadedFile);var field=type.GetField("image",Members);var sibling=type.GetField("siblingsImage",Members);
        if(field==null||sibling==null)return false;
        var a=field.GetValue(row) as Image;var b=sibling.GetValue(row) as Image;
        if(a==null||b==null||a.sprite!=c.Sprite||b.sprite!=c.Sprite)return false;
        row.OnRefresh();
        return row.LoadedFile==c.Owner&&a.sprite==c.Sprite&&b.sprite==c.Sprite;
    }

    private static readonly string[] ExpectedGpu = {
        "stock-01 6BD0532EB9A83353378513A42A9735049E610BDEC5A857550B20BE75420CD538 875500E4445F5BD9FF4EFE7D2D4B74B116CB61964F6B7304FAFE72471C925F58",
        "stock-02 309BD512752A32A962DC42096714D63E3D6024A64BBB02CE645C703DFAF27B7B 9939EC350ED0E97F27DC922B2718B9F395548F0638ED713D24DCFDCE46FD684F",
        "stock-03 F659C5D304F4DBB4F5D61411154A2158AAC11B5BD26D01A49D79A1C46E5C46C4 B42523CD8DF11BC4C7E1609474AE47E55043134FB0B02F6B2521E117CACD4E93",
        "stock-04 83D125740F4E649C9551339033D9CDF0D0FBE10B9F8F90D96010791FE4B96B4F 5547D49C197E06582A1A1205238920897F3E1B27A7218659979676C8A38C7954",
        "stock-05 4C07BF41588FDF7695D16CC2F97E893E0A032B14F1DA76639C988AF6A375AD1A 301DF4D254E7A886B60B64607753E2E7014C741AE31D4639AFA3CAAAD1917590",
        "stock-06 201896EE022E853EFC692599734DB179A080DAE7F4652B8CBF6B1AEDB1710286 265F82B4AEFED733DCD017C64CCE0669884BAAFCAA42D834788B422E709DCB2A",
        "stock-07 FDA112ECD14EAA6A9EBEB321CD567CDB8B5531D9E067DB78CBE8685AA1525AE7 F4F1BBFF019A5E124A707849B19E77595B9CED09DA144AC0EE8F2312132933EC",
        "stock-08 3DD1F0E57ABADE279718CAC7BFAFF6DA9D56B7C20777AD29C6681A69AF2F557B 413C49B67CD6EE663A26A67B832E609F809C8D2AF8CE82A99B6A6AD03EC27304"
    };

    private Harmony observer;
    private static TexProdProbe current;
    private AssetSpec[] observedStock;
    private sealed class Capture
    {
        internal WeakReference Owner,Sprite,Texture;
        internal string Id,Geometry;
        internal bool Readable;
    }
    private readonly List<Capture> captured=new List<Capture>();
    private bool excludedFault;
    private static bool InScope(AssetSpec s){return s.Id!="stock-01";}
    private Capture Captured(LoadedSprite owner,Sprite sprite,Texture2D texture)
    {return captured.FirstOrDefault(c=>object.ReferenceEquals(c.Owner.Target,owner)&&
        object.ReferenceEquals(c.Sprite.Target,sprite)&&object.ReferenceEquals(c.Texture.Target,texture));}
    private void AssertExcludedCaptured()
    {
        if(excludedFault)throw new InvalidOperationException("excluded-publication");
        foreach(var c in captured.Where(x=>x.Id=="stock-01")){
            var t=c.Texture.Target as Texture2D;
            if(t!=null&&(!c.Readable||!t.isReadable||WasReleased(t)))
                throw new InvalidOperationException("excluded-released");
        }
    }
    private readonly List<string> publicationMetrics=new List<string>();
    private int badgeFrames,badgeHidden,wrongBadge;
    private string BadgeText {get{return "DDOptimizer 0.2.6 — РАБОТАЕТ ("+(mode=="enabled"?"6/6":"5/5")+")";}}
    private void BindObserver()
    {
        var spec=Plan().Single(x=>x.Id=="static-background");observedStock=GroupPlan(spec);
        var type=typeof(OpenFileHandler);
        var create=type.GetMethods(Members).Single(m=>m.Name=="CreateOrUpdateLoadedSprite"&&m.GetParameters().Length==4);
        var cache=type.GetMethod("LoadAllFromCache",Members,null,Type.EmptyTypes,null);
        var draw=Core().GetType("StatusOverlay",true).GetMethod("Draw",Members,null,new[]{typeof(bool)},null);
        if(create.ReturnType!=typeof(LoadedSprite)||cache==null||draw==null)throw new InvalidOperationException("observer-binding");
        current=this;observer=new Harmony("org.ddoptimizer.texprod.observer");
        observer.Patch(create,postfix:new HarmonyMethod(typeof(TexProdProbe).GetMethod("Created",StaticMembers)));
        observer.Patch(cache,postfix:new HarmonyMethod(typeof(TexProdProbe).GetMethod("Cached",StaticMembers)));
        observer.Patch(draw,postfix:new HarmonyMethod(typeof(TexProdProbe).GetMethod("Drawn",StaticMembers)));
    }
    public static void Created(object __result){if(current!=null)current.CaptureOwner(__result as LoadedSprite);}
    public static void Cached(object __result)
    {
        if(current==null)return;
        try{
            var list=__result as IEnumerable;if(list==null)return;
            foreach(object x in list){
                if(x==null)continue;var field=x.GetType().GetField("Item1");
                if(field!=null)current.CaptureOwner(field.GetValue(x) as LoadedSprite);
            }
        }catch{}
    }
    private void CaptureOwner(LoadedSprite owner)
    {
        try{
            if(!armed||owner==null||owner.GetType()!=typeof(LoadedSprite)||owner.Asset==null||owner.Asset.texture==null)return;
            var spec=observedStock.FirstOrDefault(x=>SamePath(x.Path,owner.Path));
            if(spec==null)return;
            var s=owner.Asset;var t=s.texture;
            if(!InScope(spec)&&(!t.isReadable||WasReleased(t)))excludedFault=true;
            if(Captured(owner,s,t)!=null)return;
            if(captured.Count>=32){excludedFault=true;return;}
            captured.Add(new Capture{Id=spec.Id,Owner=new WeakReference(owner),Sprite=new WeakReference(s),Texture=new WeakReference(t),Geometry=Geometry(s),Readable=t.isReadable});
            if(publicationMetrics.Count<32)publicationMetrics.Add(spec.Id+" "+Snapshot());
        }catch{excludedFault=true;}
    }
    public static void Drawn(object __instance,bool mainMenu)
    {
        if(current==null||!current.armed)return;
        try{
            var type=__instance.GetType();
            var ev=Event.current;
            if(!mainMenu){current.badgeHidden++;return;}
            if(ev==null||ev.type!=EventType.Repaint||ev.displayIndex!=0)return;
            if(!(bool)type.GetProperty("Available",Members).GetValue(__instance,null)||
               !(bool)type.GetField("enabled",Members).GetValue(__instance))return;
            var text=type.GetField("text",Members).GetValue(__instance) as string;
            if(text==current.BadgeText)current.badgeFrames++;else current.wrongBadge++;
        }catch{}
    }
    private bool ProductActive(){return Convert.ToBoolean(StaticValue("StaticTexturePatch","Active"));}
    private bool WasReleased(Texture2D t)
    {return (bool)Core().GetType("StaticTexturePatch",true).GetMethod("WasReleased",StaticMembers).Invoke(null,new object[]{t});}
    private void AssertProduct(){AssertFive();if(ProductActive()!=(mode=="enabled"))throw new InvalidOperationException("product-active");}
    // LoadAllFromCache may expose one native owner under more than one tag.
    // Count distinct object identities, not repeated references to that owner.
    // Two DIFFERENT owners of one path still fail closed.
    private static LoadedFile[] UniqueOwners(LoadedFile[] matches)
    {return TexV1Policy.UniqueReferences(matches);}
    private List<Candidate> Resolve(OpenFileHandler loader,AssetSpec[] stock)
    {
        var all=Registered(loader);var result=new List<Candidate>();var seen=new HashSet<int>();
        foreach(var a in stock.Where(InScope).OrderBy(x=>x.Id,StringComparer.Ordinal)){
            var matches=UniqueOwners(all.Where(f=>SamePath(f.Path,a.Path)).ToArray());
            if(matches.Length!=1)continue;
            var c=Select(a,matches[0],all,seen);
            if(c!=null)result.Add(c);
        }
        return result;
    }
    // Failure-only, bounded QA diagnostics. Emits stock IDs and reasons,
    // never user asset names, paths, raw pixels or modified content.
    private static string SelectionReason(AssetSpec a,LoadedFile[] all)
    {
        var matches=UniqueOwners(all.Where(f=>SamePath(f.Path,a.Path)).ToArray());
        if(!InScope(a))return "scope-excluded";
        if(matches.Length==0)return "not-registered";
        if(matches.Length!=1)return "distinct-registered-owners";
        if(matches[0]==null||matches[0].GetType()!=typeof(LoadedSprite))return "owner-type";
        var owner=(LoadedSprite)matches[0];
        var sprite=owner.Asset;
        if(sprite==null||sprite.texture==null||owner.Thumbnail!=sprite)return "native-binding";
        var t=sprite.texture;
        if(t.width!=a.Width||t.height!=a.Height)return "dimensions";
        if(!FullMip(t))return "mip-or-streaming";
        if(t.format!=TextureFormat.RGB24||sprite.packed||!FullRect(sprite))return "format-or-rect";
        if(!SafeSource(a))return "source-identity";
        if(all.OfType<LoadedSprite>().Any(x=>!object.ReferenceEquals(x,owner)&&
            x.Asset!=null&&x.Asset.texture==t))return "texture-alias";
        return "selector-unclassified";
    }
    private static string TextHash(string value)
    {using(var sha=SHA256.Create())return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(value))).Replace("-","");}
    private List<Candidate> ExcludedInstances(LoadedFile[] all,AssetSpec spec)
    {
        AssertExcludedCaptured();
        var result=new List<Candidate>();
        foreach(var f in UniqueOwners(all.Where(x=>SamePath(x.Path,spec.Path)).ToArray())){
            if(f.GetType()!=typeof(LoadedSprite))throw new InvalidOperationException("excluded-owner");
            var o=(LoadedSprite)f;var s=o.Asset;
            if(s==null||s.texture==null)throw new InvalidOperationException("excluded-binding");
            var t=s.texture;var before=Captured(o,s,t);
            if(before==null||!before.Readable||before.Geometry!=Geometry(s)||!t.isReadable||WasReleased(t))
                throw new InvalidOperationException("excluded-identity");
            result.Add(new Candidate{Spec=spec,Owner=o,Sprite=s,Texture=t,Thumbnail=o.Thumbnail,Geometry=before.Geometry});
        }
        if(result.Count==0||Map()==null||!result.Any(c=>object.ReferenceEquals(c.Owner,Map().MainAsset)))
            throw new InvalidOperationException("excluded-map");
        return result;
    }
    private void CheckExcluded(List<Candidate> list)
    {
        AssertOwned();AssertExcludedCaptured();
        foreach(var c in list){
            if(!object.ReferenceEquals(c.Owner.Asset,c.Sprite)||!object.ReferenceEquals(c.Sprite.texture,c.Texture)||
                !object.ReferenceEquals(c.Owner.Thumbnail,c.Thumbnail)||!c.Texture.isReadable||WasReleased(c.Texture)||Geometry(c.Sprite)!=c.Geometry)
                throw new InvalidOperationException("excluded-release");
        }
    }
    private string ExcludedPixels(List<Candidate> list)
    {
        CheckExcluded(list);
        var rows=new List<string>();
        foreach(var c in list){
            var t=c.Texture;
            var full=GpuHash(t,t.width,t.height);
            var half=GpuHash(t,Math.Max(1,t.width/2),Math.Max(1,t.height/2));
            rows.Add((object.ReferenceEquals(c.Owner,Map().MainAsset)?"map":"other")+" "+TextHash(c.Geometry)+" "+full+" "+half);
        }
        return String.Join("\n",rows.OrderBy(x=>x,StringComparer.Ordinal).ToArray());
    }
    private void VerifyCounters(List<Candidate> list,bool enabled)
    {
        long released=Convert.ToInt64(StaticValue("StaticTexturePatch","Released"),Inv);
        long payload=Convert.ToInt64(StaticValue("StaticTexturePatch","Payload"),Inv);
        if(released!=(enabled?list.Count:0)||payload!=(enabled?list.Sum(c=>c.Payload):0L))
            throw new InvalidOperationException("product-counter");
    }
    private IEnumerator Run()
    {
        foreach(object frame in Wait("permit",()=>File.Exists(Path.Combine(root,"start")),60f))yield return frame;
        foreach(object frame in Wait("menu",()=>Find<SaveFileStorage>().Length==1&&Find<CampaignLoader>().Length==1,90f))yield return frame;
        storage=Find<SaveFileStorage>().Single();
        if(storage.IsSaveFileOpen||Find<StoryMainUI>().Length!=0)throw new InvalidOperationException("open");
        AssertProduct();Write("features","1 1 1 1 1 "+(mode=="enabled"?1:0));
        foreach(object frame in Wait("menu-badge",()=>badgeFrames>=2,30f))yield return frame;
        Write("badge",(mode=="enabled"?"6 6 ":"5 5 ")+badgeFrames);
        var plan=Plan();var spec=plan.Single(x=>x.Id=="static-background");
        var stock=GroupPlan(spec);byte[] key=File.ReadAllBytes(Path.Combine(root,"manifest-key"));
        Write("catalog-work-menu",CatalogWorkStamp());
        Write("phase-pre-load",Snapshot());
        storage.OpenSaveFile(StoryPath,null,null);
        foreach(object frame in EnterStory(1))yield return frame;
        foreach(object frame in Wait("map",()=>Map()!=null&&Map().Sprite!=null&&Map().MainAsset!=null&&SamePath(Map().MainAsset.Path,spec.Path),90f))yield return frame;
        var loader=Find<OpenFileHandler>().Single();
        foreach(object frame in Wait("registered",()=>Registered(loader).Length>=845,90f))yield return frame;
        // No exact native cache size assumption (845/855).
        foreach(object frame in NativeSettled(loader,key))yield return frame;
        stage="scope-selection";
        var all=Registered(loader);var manifest=Fingerprint(all,key);
        Write("manifest-count",all.Length.ToString(Inv));Write("manifest",manifest);
        var duplicates=stock.OrderBy(x=>x.Id,StringComparer.Ordinal).Select(x=>{
            var repeatedEntries=all.Where(f=>SamePath(f.Path,x.Path)).ToArray();
            return x.Id+" "+repeatedEntries.Length+" "+UniqueOwners(repeatedEntries).Length;
        }).Where(x=>x.Split(' ')[1]!="1").ToArray();
        Write("cache-multiplicity",duplicates.Length==0?"none":String.Join("\n",duplicates));
        // HMAC path/type/timestamp cannot distinguish duplicate owner identities.
        // Store bounded per-stock entry/owner/texture counts, never paths.
        var shape=stock.OrderBy(x=>x.Id,StringComparer.Ordinal).Select(x=>{
            var entries=all.OfType<LoadedSprite>().Where(f=>SamePath(f.Path,x.Path)).ToArray();
            var owners=UniqueOwners(entries);
            var textures=TexV1Policy.UniqueReferences(owners.OfType<LoadedSprite>().Select(o=>o.Asset==null?null:o.Asset.texture));
            return x.Id+" "+entries.Length+" "+owners.Length+" "+textures.Length;
        }).ToArray();
        Write("stock-owner-shape",String.Join("\n",shape));
        var scope=stock.Where(InScope).OrderBy(x=>x.Id,StringComparer.Ordinal).ToArray();
        Write("scope",String.Join(" ",scope.Select(x=>x.Id).ToArray()));
        var excluded=ExcludedInstances(all,stock.Single(x=>!InScope(x)));
        var mapOwner=Map().MainAsset;var mapSprite=Map().Sprite;
        Write("excluded-count",excluded.Count.ToString(Inv));
        var candidates=Resolve(loader,stock);
        Write("eligible",candidates.Count.ToString(Inv));
        Write("eligible-list",candidates.Count==0?"none":String.Join(" ",candidates.Select(x=>x.Spec.Id).ToArray()));
        Write("eligibility-debug",String.Join("\n",stock.OrderBy(x=>x.Id,StringComparer.Ordinal)
            .Select(x=>x.Id+" "+(candidates.Any(c=>c.Spec.Id==x.Id)?"eligible":SelectionReason(x,all))).ToArray()));
        Write("stock-stamp",candidates.Count==0?"none":ListStamp(candidates));
        Write("publication-memory",publicationMetrics.Count==0?"none":String.Join("\n",publicationMetrics.ToArray()));
        Write("phase-after-register",Snapshot());
        if(candidates.Count==0)throw new InvalidOperationException("no-safe-stock");
        stage="product-release";
        bool enabled=mode=="enabled";
        float end=Time.realtimeSinceStartup+65f;
        while(candidates.Any(c=>c.Texture.isReadable==enabled||WasReleased(c.Texture)!=enabled)){
            AssertOwned();AssertProduct();AssertExcludedCaptured();
            if(Time.realtimeSinceStartup>=end){
                Write("product-instances",String.Join("\n",candidates.Select(t=>t.Spec.Id+" "+(t.Texture.isReadable?1:0)+" "+(WasReleased(t.Texture)?1:0)).ToArray()));
                throw new TimeoutException("release");
            }
            yield return null;
        }
        Write("product-instances",String.Join("\n",candidates.Select(t=>t.Spec.Id+" "+(t.Texture.isReadable?1:0)+" "+(WasReleased(t.Texture)?1:0)).ToArray()));
        int identity=0,preReadable=0;
        foreach(var t in candidates){
            CheckIdentity(t,!enabled);AssertNoAlphaHit(t.Sprite);
            var before=Captured(t.Owner,t.Sprite,t.Texture);
            if(before!=null&&before.Geometry==t.Geometry){
                identity++;if(before.Readable)preReadable++;
            }
        }
        Write("publication-identity",identity+" "+preReadable);
        if(identity!=candidates.Count||preReadable!=candidates.Count)throw new InvalidOperationException("publication-observation");
        CheckExcluded(excluded);
        Write("release-count",Convert.ToInt64(StaticValue("StaticTexturePatch","Released"),Inv).ToString(Inv));
        Write("payload",Convert.ToInt64(StaticValue("StaticTexturePatch","Payload"),Inv).ToString(Inv));
        Write("eligible-payload",candidates.Sum(c=>c.Payload).ToString(Inv));
        VerifyCounters(candidates,enabled);
        Write("catalog-work-registration",CatalogWorkStamp());
        Write("phase-after-release",Snapshot());
        // Clean enabled/disabled A/B sanity: readbacks and UI come AFTER the window.
        // Neither the observer nor the runtime performs GC in this interval.
        Write("measurement-order","pre-readback-no-gc");
        foreach(object frame in Ready("sanity",loader,candidates,!enabled,key,manifest))yield return frame;
        var samples=new List<string>();var windowQuiet=new List<bool>();
        int windowEpoch=focusEpoch;
        // Sample workload and catalog state at each interval boundary, not just at the end.
        for(int interval=0;interval<3;interval++){
            string work=CatalogWorkStamp();
            bool before=TexV1Policy.QuietSample(Fingerprint(Registered(loader),key)==manifest,true,Pending(),ImportsPending());
            foreach(object frame in Observe("sanity",samples,1,interval))yield return frame;
            foreach(var c in candidates)CheckIdentity(c,!enabled);
            CheckExcluded(excluded);
            windowQuiet.Add(before&&work==CatalogWorkStamp()&&TexV1Policy.QuietSample(Fingerprint(Registered(loader),key)==manifest,true,Pending(),ImportsPending()));
        }
        Write("window-quiet",String.Join(" ",windowQuiet.Select(x=>x?"1":"0").ToArray()));
        Write("samples",String.Join("\n",samples.ToArray()));
        // The raw windows remain descriptive unless plateau and focus agree.
        string readiness=File.ReadAllText(Path.Combine(root,"ready-sanity"));
        var rows=samples.Select(x=>x.Split(' ')).ToArray();
        long pr=rows.Max(x=>long.Parse(x[3],Inv))-rows.Min(x=>long.Parse(x[3],Inv));
        long wr=rows.Max(x=>long.Parse(x[4],Inv))-rows.Min(x=>long.Parse(x[4],Inv));
        var readyFields=readiness.Split(' ');
        // Focus agreement is still recorded, but only identical, independently
        // stable (Unity, OS) pairs may be compared, including the mismatch stratum.
        bool stableDual=focusEpoch==windowEpoch&&rows.All(x=>x[12]=="1"&&x[7]==readyFields[4]&&x[9]==readyFields[5]&&
            x[10]==readyFields[5]&&x[11]=="0");
        Write("focus-state",rows[0][7]+" "+rows[0][9]+" "+rows[0][8]+" "+(stableDual?1:0));
        Write("catalog-work-window",CatalogWorkStamp());
        bool qualified=readiness.StartsWith("stable ",StringComparison.Ordinal)&&stableDual&&
            pr<=WindowRange&&wr<=WindowRange&&windowQuiet.All(x=>x)&&Pending()==0&&ImportsPending()==0&&Fingerprint(Registered(loader),key)==manifest;
        Write("memory-quality",(qualified?"qualified":"inconclusive")+" "+pr+" "+wr);
        Write("phase-after-window",Snapshot());
        // Quantitative result is frozen; expensive pixel/interaction assertions follow.
        // Compare exact native/half-scale pixels against previously accepted
        // fixed-stock evidence. No QA Apply, no replay of the TEX-V1 mechanism.
        var pixels=new List<string>();
        foreach(var t in candidates){
            t.GpuHash=GpuHash(t.Texture,t.Texture.width,t.Texture.height);
            t.SmallHash=GpuHash(t.Texture,Math.Max(1,t.Texture.width/2),Math.Max(1,t.Texture.height/2));
            pixels.Add(t.Spec.Id+" "+t.GpuHash+" "+t.SmallHash);
        }
        Write("gpu",String.Join("\n",pixels.ToArray()));
        if(!pixels.SequenceEqual(ExpectedGpu.Where(x=>candidates.Any(c=>x.StartsWith(c.Spec.Id+" ",StringComparison.Ordinal)))))
            throw new InvalidOperationException("pixels");
        stage="excluded-pixels";
        Write("excluded-gpu",ExcludedPixels(excluded));
        var tile=plan.Single(x=>x.Id=="tile");var alpha=Registered(loader).OfType<LoadedSprite>().FirstOrDefault(t=>SamePath(t.Path,tile.Path)&&t.Asset!=null&&
            t.Asset.texture!=null&&t.Asset.texture.isReadable&&(t.Asset.texture.format==TextureFormat.ARGB32||t.Asset.texture.format==TextureFormat.RGBA32));
        if(alpha==null)throw new InvalidOperationException("alpha");
        var alphaSprite=alpha.Asset;var alphaTexture=alphaSprite.texture;string alphaGeometry=Geometry(alphaSprite);
        Write("alpha-before",alphaTexture.format+" 1");
        Write("phase-after-readback",Snapshot());
        if(badgeHidden==0)throw new InvalidOperationException("editor-badge");
        Write("editor-badge","hidden-path "+badgeHidden);
        stage="native-panel";Find<StoryMainUI>().Single().OpenLibrary();
        Component panel=null;float panelEnd=Time.realtimeSinceStartup+20f;
        while(panel==null&&Time.realtimeSinceStartup<panelEnd){panel=SpritePanel();yield return null;}
        if(panel==null||!OpenSpriteTab(panel))throw new InvalidOperationException("panel");
        foreach(object frame in WaitFrames(2f))yield return frame;
        var target=candidates[0];var row=NativeRow(panel,target.Owner);
        if(row==null||!RefreshRow(row,target))throw new InvalidOperationException("row-refresh");
        var scroll=row.GetComponentInParent<ScrollRect>(true);
        if(scroll==null)throw new InvalidOperationException("scroll");
        ScrollTo(row,scroll);foreach(object frame in Wait("visible",()=>Visible(row,scroll),20f))yield return frame;
        int ray=RaycastCount(target.Sprite);if(ray!=2)throw new InvalidOperationException("raycast");
        Write("preview","native-refresh-visible "+ray);
        var existing=Find<Prop>().Where(p=>p.MainAsset==target.Owner).Select(p=>p.PropId).ToArray();
        var pointer=new PointerEventData(EventSystem.current){pointerId=-1,position=new Vector2(Screen.width*.50f,Screen.height*.55f),delta=new Vector2(16,0)};
        AssertOwned();row.OnBeginDrag(pointer);row.OnDrag(pointer);row.OnEndDrag(pointer);
        PropSprite added=null;
        foreach(object frame in Wait("drag",()=> (added=Find<PropSprite>().SingleOrDefault(p=>p.MainAsset==target.Owner&&p.Sprite==target.Sprite&&!existing.Contains(p.PropId)))!=null,30f))yield return frame;
        Write("drag","native-new-prop");
        // Exact native path from HoverMouseMenu.SetOverlay/DelayOverlay:
        // primary edit mode 0, SelectionManager.RequestSelection(Prop).
        stage="inspector-selection";
        var ui=Find<StoryMainUI>().Single();
        var edit=ui.GetType().GetProperty("PrimaryEditModeManager",Members).GetValue(ui,null);
        edit.GetType().GetMethod("EnterMode",Members,null,new[]{typeof(int)},null).Invoke(edit,new object[]{0});
        var selection=typeof(Prop).Assembly.GetType("DynamicDungeons.Props.SelectionManager",true);
        var managers=UnityEngine.Object.FindObjectsOfType(selection).Cast<Component>().ToArray();
        if(managers.Length!=1)throw new InvalidOperationException("selection");
        selection.GetMethod("RequestSelection",Members,null,new[]{typeof(Prop)},null).Invoke(managers[0],new object[]{added});
        var inspector=typeof(Prop).Assembly.GetType("DynamicDungeons.Props.Inspector.BasePropInspector",true);
        var bound=inspector.GetField("boundProp",Members);var image=inspector.GetField("thumbnailImage",Members);
        foreach(object frame in Wait("inspector-bound",()=>UnityEngine.Object.FindObjectsOfType(inspector).Cast<Component>().Any(p=>{
            var img=image.GetValue(p) as Image;return object.ReferenceEquals(bound.GetValue(p),added)&&img!=null&&img.sprite==target.Sprite;
        }),20f))yield return frame;
        Write("inspector","native-selection-bound");
        if(alpha.Asset!=alphaSprite||alphaSprite.texture!=alphaTexture||!alphaTexture.isReadable||Geometry(alphaSprite)!=alphaGeometry)throw new InvalidOperationException("alpha");
        Write("alpha-after",alphaTexture.format+" 1");
        foreach(object frame in ReturnStory())yield return frame;
        foreach(object frame in EnterStory(0))yield return frame;
        foreach(object frame in ReturnStory())yield return frame;
        foreach(object frame in EnterStory(1))yield return frame;
        foreach(object frame in Wait("return-map",()=>Map()!=null&&object.ReferenceEquals(Map().MainAsset,mapOwner)&&object.ReferenceEquals(Map().Sprite,mapSprite),90f))yield return frame;
        foreach(var t in candidates){
            CheckIdentity(t,!enabled);
            if(GpuHash(t.Texture,t.Texture.width,t.Texture.height)!=t.GpuHash)throw new InvalidOperationException("return-pixels");
        }
        CheckExcluded(excluded);
        var finalExcluded=ExcludedInstances(Registered(loader),stock.Single(x=>!InScope(x)));
        Write("excluded-final-count",finalExcluded.Count.ToString(Inv));
        Write("excluded-final-gpu",ExcludedPixels(finalExcluded));
        Write("excluded-observed",captured.Count(c=>c.Id=="stock-01").ToString(Inv));
        VerifyCounters(candidates,enabled);
        Write("transition","same "+candidates.Count);AssertProduct();
        Write("log-counts",LogCounts());if(readableErrors!=0||errors!=0)throw new InvalidOperationException("native-errors");
        Write("complete","product-functional");Quit();
    }
    private IEnumerable WaitFrames(float seconds)
    {
        float end=Time.realtimeSinceStartup+seconds;
        while(Time.realtimeSinceStartup<end){if(!Owned()||!PermitValid())throw new InvalidOperationException("foreign");yield return null;}
    }
}