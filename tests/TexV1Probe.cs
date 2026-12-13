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
        root=Path.Combine(Path.GetTempPath(),"ddoptimizer-tex-v1-"+args[at+1]);
        try{
            string permit=Path.Combine(root,"permit");
            if(!File.Exists(permit)){root=null;return;}
            permitValue=File.ReadAllText(permit);
            mode=permitValue=="tex-v1-control"?"control":permitValue=="tex-v1-group-apply"?"group-apply":null;
            if(mode==null ||
                !File.Exists(StoryPath) || Hash(StoryPath)!="50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702"){
                root=null;return;
            }
            allowlistHash=File.ReadAllText(Path.Combine(root,"allowlist-hash"));
            if(!System.Text.RegularExpressions.Regex.IsMatch(allowlistHash,@"^[A-F0-9]{64}$")||Hash(Path.Combine(root,"group.tsv"))!=allowlistHash){root=null;return;}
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
        try{return mode!=null && File.ReadAllText(Path.Combine(root,"permit"))==permitValue;}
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
        public string Id,Source,Path,Sha,Role;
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
                lines.Add(label+" "+i+" "+F(seconds)+" "+Memory()+" "+F(usage)+" "+F(maxFrame)+" "+(f?1:0)+" "+(agree?1:0)+" "+native+" "+NativeFocused((uint)p.Id)+" "+(focusEpoch-epoch));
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
        if(!TexV1Policy.ShouldRelease(mode))throw new InvalidOperationException("mode");
        CheckIdentity(c,true);AssertNoAlphaHit(c.Sprite);
        var watch=System.Diagnostics.Stopwatch.StartNew();
        Write("apply-attempt-"+ordinal,c.Spec.Id+" "+c.Payload);
        c.Texture.Apply(false,true);watch.Stop();
        Write("apply-"+ordinal,c.Spec.Id+" "+c.Texture.width+" "+c.Texture.height+" "+
            c.Texture.format+" "+c.Texture.mipmapCount+" "+c.Payload+" "+F(watch.Elapsed.TotalMilliseconds)+" "+(c.Texture.isReadable?1:0));
        CheckIdentity(c,false);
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
                foreach(var f in all.OrderBy(x=>x.Path,StringComparer.Ordinal).ThenBy(x=>x.GetType().FullName,StringComparer.Ordinal)){
                    w.Write(f.Path??"");w.Write(f.GetType().FullName);w.Write(f.LastModifiedTime.Ticks);
                }
            }
            return BitConverter.ToString(mac.ComputeHash(stream.ToArray())).Replace("-","");
        }
    }
    private static string ListStamp(List<Candidate> list)
    {
        return String.Join("\n",list.Select(c=>c.Spec.Id+" "+c.Texture.width+" "+c.Texture.height+" "+
            c.Texture.format+" "+c.Texture.mipmapCount+" "+c.Payload).ToArray());
    }
    private static long Pending()
    {return Convert.ToInt64(StaticValue("CatalogTexturePatch","Pending"),Inv);}
    // Predeclared plateau rule for the one targeted correction: all four
    // consecutive memory observations (6 s span) within 8 MiB, >=20 s
    // after each identical readback/GC boundary, unchanged manifest and no
    // pending catalog work. Never discard an observed measurement window.
    private const long ReadyRange=8L*1024*1024;
    private const long WindowRange=16L*1024*1024;
    private IEnumerable Ready(string label,OpenFileHandler loader,List<Candidate> list,bool readable,byte[] key,string manifest)
    {
        stage="plateau-"+label;
        float start=Time.realtimeSinceStartup;
        var pc=new Queue<long>();var ws=new Queue<long>();
        using(var process=System.Diagnostics.Process.GetCurrentProcess()){
            int epoch=focusEpoch;
            bool focus=Application.isFocused;
            int native=NativeFocused((uint)process.Id);
            while(true){
                foreach(object frame in WaitFrames(2f))yield return frame;
                foreach(var c in list)CheckIdentity(c,readable);
                bool now=Application.isFocused;int n=NativeFocused((uint)process.Id);
                if(epoch!=focusEpoch||now!=focus||n!=native||
                    Fingerprint(Registered(loader),key)!=manifest||Pending()!=0){pc.Clear();ws.Clear();}
                epoch=focusEpoch;focus=now;native=n;
                var m=Memory().Split(' ');
                pc.Enqueue(long.Parse(m[0],Inv));ws.Enqueue(long.Parse(m[1],Inv));
                if(pc.Count>4){pc.Dequeue();ws.Dequeue();}
                float elapsed=Time.realtimeSinceStartup-start;
                long pr=pc.Max()-pc.Min(),wr=ws.Max()-ws.Min();
                if(elapsed>=20f&&pc.Count==4&&pr<=ReadyRange&&wr<=ReadyRange&&Pending()==0){
                    Write("ready-"+label,"stable "+F(elapsed)+" "+pr+" "+wr+" "+(focus?1:0)+" "+native);
                    break;
                }
                if(elapsed>=70f){
                    Write("ready-"+label,"timeout "+F(elapsed)+" "+pr+" "+wr+" "+(focus?1:0)+" "+native);
                    throw new TimeoutException("memory-plateau");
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
    private IEnumerator Run()
    {
        foreach(object frame in Wait("permit",()=>File.Exists(Path.Combine(root,"start")),60f))yield return frame;
        foreach(object frame in Wait("menu",()=>Find<SaveFileStorage>().Length==1&&Find<CampaignLoader>().Length==1,90f))yield return frame;
        storage=Find<SaveFileStorage>().Single();
        if(storage.IsSaveFileOpen||Find<StoryMainUI>().Length!=0)throw new InvalidOperationException("open");
        AssertFive();Write("features","1 1 1 1 1");Write("mode",mode);Write("allowlist",allowlistHash);
        var plan=Plan();var spec=plan.Single(x=>x.Id=="static-background");var stock=GroupPlan(spec);
        byte[] key=File.ReadAllBytes(Path.Combine(root,"manifest-key"));if(key.Length!=32)throw new InvalidOperationException("manifest-key");
        storage.OpenSaveFile(StoryPath,null,null);
        foreach(object frame in EnterStory(1))yield return frame;
        foreach(object frame in Wait("static-map",()=>Map()!=null&&Map().Sprite!=null&&Map().MainAsset!=null&&SamePath(Map().MainAsset.Path,spec.Path),90f))yield return frame;
        var loader=Find<OpenFileHandler>().Single();
        foreach(object frame in Wait("registered",()=>Registered(loader).Length>=845,90f))yield return frame;
        var all=Registered(loader);var manifest=Fingerprint(all,key);
        Write("manifest-count",all.Length.ToString(Inv));Write("manifest",manifest);
        var candidates=new List<Candidate>();var seen=new HashSet<int>();
        foreach(var a in stock.OrderBy(x=>SamePath(x.Path,spec.Path)?0:1).ThenBy(x=>x.Id,StringComparer.Ordinal)){
            var matches=all.Where(x=>SamePath(x.Path,a.Path)).ToArray();
            if(matches.Length!=1)continue;
            var candidate=Select(a,matches[0],all,seen);
            if(candidate!=null)candidates.Add(candidate);
        }
        Write("eligible",candidates.Count.ToString(Inv));Write("candidate-list",ListStamp(candidates));
        if(candidates.Count<2||candidates.Count>8||candidates[0].Owner!=Map().MainAsset||candidates[0].Sprite!=Map().Sprite)
            throw new InvalidOperationException("group-eligibility");
        Write("payload",candidates.Sum(x=>x.Payload).ToString(Inv));
        // Use the same fixed alpha control in both fresh processes.
        LoadedSprite alpha=null;var tile=plan.Single(x=>x.Id=="tile");
        foreach(object frame in Wait("alpha-control",()=>{
            alpha=Registered(loader).OfType<LoadedSprite>().FirstOrDefault(x=>SamePath(x.Path,tile.Path)&&x.Asset!=null&&
                x.Asset.texture!=null&&(x.Asset.texture.format==TextureFormat.ARGB32||x.Asset.texture.format==TextureFormat.RGBA32)&&x.Asset.texture.isReadable);
            if(alpha==null){
                foreach(var a in plan.Where(x=>x.Id=="ship"||x.Id=="leviathan").OrderBy(x=>x.Id)){
                    alpha=Find<PropSprite>().Where(p=>p.MainAsset is LoadedSprite&&p.Sprite!=null&&p.Sprite.texture!=null&&
                        p.Sprite.texture.isReadable&&(p.Sprite.texture.format==TextureFormat.ARGB32||p.Sprite.texture.format==TextureFormat.RGBA32)&&
                        SamePath(p.MainAsset.Path,a.Path)).Select(p=>p.MainAsset as LoadedSprite).FirstOrDefault();
                    if(alpha!=null)break;
                }
            }
            return alpha!=null;
        },30f))yield return frame;
        Sprite alphaSprite=alpha.Asset;Texture2D alphaTexture=alphaSprite.texture;string alphaGeometry=Geometry(alphaSprite);
        Write("alpha-before",alphaTexture.format+" 1");
        foreach(var t in candidates){CheckIdentity(t,true);AssertNoAlphaHit(t.Sprite);}
        stage="group-pre-readback";
        foreach(var t in candidates){
            t.GpuHash=GpuHash(t.Texture,t.Texture.width,t.Texture.height);
            t.SmallHash=GpuHash(t.Texture,Math.Max(1,t.Texture.width/2),Math.Max(1,t.Texture.height/2));
        }
        Write("gpu-before",String.Join("\n",candidates.Select(t=>t.Spec.Id+" "+t.GpuHash+" "+t.SmallHash).ToArray()));
        // Symmetric readback/GC and readiness in both arms. No readback or GC in sample windows.
        WarmReadback();foreach(object frame in Ready("before",loader,candidates,true,key,manifest))yield return frame;
        Write("settings",Screen.width+" "+Screen.height+" "+Display.displays.Length+" "+QualitySettings.vSyncCount+" "+Application.targetFrameRate+" "+F(Camera.main.orthographicSize));
        if(mode=="group-apply"){
            foreach(string k in new[]{"manifest","candidate-list","payload","settings","gpu-before","alpha-before"}){
                if(File.ReadAllText(Path.Combine(root,"expected-"+k))!=File.ReadAllText(Path.Combine(root,k)))
                    throw new InvalidOperationException("control-mismatch-"+k);
            }
        }
        Write("log-before",LogCounts());int readableBefore=readableErrors;
        var samples=new List<string>();
        foreach(object frame in Observe("before",samples,5))yield return frame;
        Write("samples-before",String.Join("\n",samples.ToArray()));
        WindowQuality("before",samples);
        Write("gpu-before-ready","sample");foreach(object frame in WaitFrames(3f))yield return frame;
        stage="group-camera-before";
        string a1=TryCameraHash(Camera.main),a2=TryCameraHash(Camera.main);
        Write("camera-before",a1+" "+a2);
        // Same serial per-instance GPU verification in both arms. No frame yield
        // between immediate camera pair. Stop at the first identity/pixel failure.
        int released=0;var pixelLines=new List<string>();
        for(int i=0;i<candidates.Count;i++){
            var t=candidates[i];stage="group-instance-"+t.Spec.Id;
            CheckIdentity(t,true);AssertNoAlphaHit(t.Sprite);
            if(TexV1Policy.ShouldRelease(mode)){Release(t,i+1);released++;}
            CheckIdentity(t,mode=="control");
            string full=GpuHash(t.Texture,t.Texture.width,t.Texture.height);
            string small=GpuHash(t.Texture,Math.Max(1,t.Texture.width/2),Math.Max(1,t.Texture.height/2));
            Write("checked-"+(i+1),t.Spec.Id+" "+full+" "+small+" "+(t.Texture.isReadable?1:0));
            if(full!=t.GpuHash||small!=t.SmallHash)throw new InvalidOperationException("pixels");
            if(readableErrors>readableBefore)throw new InvalidOperationException("readability");
            pixelLines.Add(t.Spec.Id+" "+full+" "+small);
        }
        Write("gpu-after",String.Join("\n",pixelLines.ToArray()));
        string b1=TryCameraHash(Camera.main),b2=TryCameraHash(Camera.main);
        string camera=a1=="unavailable"||a2=="unavailable"||b1=="unavailable"||b2=="unavailable"?"not-tested":
            a1!=a2||b1!=b2?"unstable":a1==b1?"equal":"different";
        Write("camera-immediate",b1+" "+b2+" "+camera);
        if(camera=="different")throw new InvalidOperationException("camera");
        WarmReadback();foreach(object frame in Ready("after",loader,candidates,mode=="control",key,manifest))yield return frame;
        samples.Clear();foreach(object frame in Observe("after",samples,5))yield return frame;
        Write("samples-after",String.Join("\n",samples.ToArray()));
        WindowQuality("after",samples);
        Write("gpu-after-ready","sample");foreach(object frame in WaitFrames(3f))yield return frame;
        if(Fingerprint(Registered(loader),key)!=manifest)throw new InvalidOperationException("manifest-changed");
        // Consumer tests after quantitative windows. Native panel association
        // is exact even when the tab has not yet been visibly opened.
        stage="native-panel";
        Find<StoryMainUI>().Single().OpenLibrary();
        Component panel=null;float panelEnd=Time.realtimeSinceStartup+20f;
        while(panel==null&&Time.realtimeSinceStartup<panelEnd){panel=SpritePanel();yield return null;}
        bool opened=panel!=null&&OpenSpriteTab(panel);
        Write("panel",panel==null?"not-tested":opened?"native-tab-bound":"native-sprite-panel");
        foreach(object frame in WaitFrames(2f))yield return frame;
        int refreshed=0,visible=0;Candidate dragCandidate=null;DragableLoadedFile dragRow=null;
        foreach(var t in candidates){
            var row=NativeRow(panel,t.Owner);
            if(row==null)continue;
            if(!RefreshRow(row,t))throw new InvalidOperationException("native-refresh");
            CheckIdentity(t,mode=="control");AssertNoAlphaHit(t.Sprite);refreshed++;
            var scroll=row.GetComponentInParent<ScrollRect>(true);
            if(row.isActiveAndEnabled&&scroll!=null&&scroll.isActiveAndEnabled){
                try{ScrollTo(row,scroll);}catch(InvalidOperationException){continue;}
                foreach(object frame in WaitFrames(.5f))yield return frame;
                if(Visible(row,scroll)){visible++;Write("raycast",t.Spec.Id+" "+RaycastCount(t.Sprite));dragCandidate=t;dragRow=row;break;}
            }
        }
        Write("preview",refreshed+" "+visible);
        // Actual native drag only for a currently visible row, in owned scratch.
        stage="native-drag";
        if(dragRow!=null&&dragCandidate!=null){
            AssertOwned();
            var existing=Find<Prop>().Where(p=>p.MainAsset==dragCandidate.Owner).Select(p=>p.PropId).ToArray();
            var pointer=new PointerEventData(EventSystem.current){pointerId=-1,position=new Vector2(Screen.width*.50f,Screen.height*.55f),delta=new Vector2(16,0)};
            dragRow.OnBeginDrag(pointer);dragRow.OnDrag(pointer);dragRow.OnEndDrag(pointer);
            foreach(object frame in Wait("drag-result",()=>Find<PropSprite>().Any(p=>p.MainAsset==dragCandidate.Owner&&p.Sprite==dragCandidate.Sprite&&!existing.Contains(p.PropId)),25f))yield return frame;
            Write("drag","native-new-prop "+dragCandidate.Spec.Id);CheckIdentity(dragCandidate,mode=="control");
            var type=typeof(Prop).Assembly.GetType("DynamicDungeons.Props.Inspector.BasePropInspector",true);
            var bound=type.GetField("boundProp",Members);var image=type.GetField("thumbnailImage",Members);
            bool inspector=bound!=null&&image!=null&&UnityEngine.Object.FindObjectsOfType(type).Cast<Component>().Any(p=>{
                var prop=bound.GetValue(p) as Prop;var img=image.GetValue(p) as Image;
                return prop!=null&&prop.MainAsset==dragCandidate.Owner&&img!=null&&img.sprite==dragCandidate.Sprite;
            });
            Write("inspector",inspector?"native-bound":"not-tested");
        }else{Write("drag","not-tested");Write("inspector","not-tested");}
        if(alpha.Asset!=alphaSprite||alphaSprite.texture!=alphaTexture||!alphaTexture.isReadable||Geometry(alphaSprite)!=alphaGeometry)
            throw new InvalidOperationException("alpha");
        Write("alpha-after",alphaTexture.format+" 1");
        if(readableErrors>readableBefore)throw new InvalidOperationException("readability");
        foreach(object frame in ReturnStory())yield return frame;
        foreach(object frame in EnterStory(0))yield return frame;
        foreach(object frame in ReturnStory())yield return frame;
        foreach(object frame in EnterStory(1))yield return frame;
        foreach(object frame in Wait("return-map",()=>Map()!=null&&Map().MainAsset==candidates[0].Owner&&Map().Sprite==candidates[0].Sprite,90f))yield return frame;
        stage="transition-group";
        var registered=Registered(Find<OpenFileHandler>().Single());
        foreach(var t in candidates){
            CheckIdentity(t,mode=="control");
            if(!registered.Any(x=>object.ReferenceEquals(x,t.Owner))||
                GpuHash(t.Texture,t.Texture.width,t.Texture.height)!=t.GpuHash)
                throw new InvalidOperationException("return-instance");
        }
        Write("transition","same "+candidates.Count);
        if(readableErrors>readableBefore)throw new InvalidOperationException("readability");
        Write("log-counts",LogCounts());Write("released-count",released.ToString(Inv));AssertFive();
        Write("complete","group-observed");Quit();
    }
    private IEnumerable WaitFrames(float seconds)
    {
        float end=Time.realtimeSinceStartup+seconds;
        while(Time.realtimeSinceStartup<end){if(!Owned()||!PermitValid())throw new InvalidOperationException("foreign");yield return null;}
    }
}