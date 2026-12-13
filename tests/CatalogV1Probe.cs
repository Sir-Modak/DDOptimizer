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
using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;
using UIMisc;

// Baseline observer only. No virtualization, product/settings writes, or skipped native calls.
[BepInPlugin("org.ddoptimizer.catv1probe", "CAT-V1 temporary observer", "0.1.0")]
[BepInDependency("org.ddoptimizer.core", BepInDependency.DependencyFlags.HardDependency)]
internal sealed class CatalogV1Probe : BaseUnityPlugin
{
    private static readonly BindingFlags Members=BindingFlags.Public|BindingFlags.NonPublic|BindingFlags.Instance;
    private static readonly BindingFlags StaticMembers=BindingFlags.Public|BindingFlags.NonPublic|BindingFlags.Static;
    private static CatalogV1Probe current;
    private string root, stage="boot";
    private IEnumerator scenario;
    private Harmony observer;
    private SaveFileStorage storage;
    private long createCalls, createTicks;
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
        root=Path.Combine(Path.GetTempPath(),"ddoptimizer-cat-v1-"+args[at+1]);
        try{
            string permit=Path.Combine(root,"permit");
            if(!File.Exists(permit) || File.ReadAllText(permit)!="cat-v1-baseline" ||
                !File.Exists(StoryPath) || Hash(StoryPath)!="50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702"){
                root=null;return;
            }
            using(var p=System.Diagnostics.Process.GetCurrentProcess())Write("pid",p.Id.ToString(Inv));
            armed=true;current=this;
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
        try{return File.ReadAllText(Path.Combine(root,"permit"))=="cat-v1-baseline";}
        catch{return false;}
    }
    private void Disarm()
    {
        armed=false;scenario=null;current=null;
        if(observer!=null){observer.UnpatchSelf();observer=null;}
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
        try{Write("error",stage+"-"+ex.GetType().Name);}catch{}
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
    private static void Verify(MethodInfo m,int bytes,string hash)
    {
        if(m==null || m.ReturnType!=typeof(void))throw new MissingMethodException("binding");
        byte[] body=m.GetMethodBody().GetILAsByteArray();
        using(var sha=SHA256.Create()){
            if(body.Length!=bytes || BitConverter.ToString(sha.ComputeHash(body)).Replace("-","")!=hash)throw new InvalidOperationException("il");
        }
    }
    private void BindObserver()
    {
        Type t=typeof(DragableLoadedFile).Assembly.GetType("DynamicDungeons.FileHandling.UI.LoadedFilesVisualizer",true);
        Type panel=typeof(DragableLoadedFile).Assembly.GetType("DynamicDungeons.FileHandling.UI.LoadedFilesPanel",true);
        MethodInfo m=t.GetMethod("CreateDragable",Members,null,new[]{typeof(LoadedFile),panel},null);
        Verify(m,172,"08B5505A1B7CE35C9FCFA0B8B8E01105E11D9C422635AE1D9231815CF60D1485");
        observer=new Harmony("org.ddoptimizer.catv1probe.create");
        // Preserve the five old hooks. This observer never writes arguments/result.
        var before=new HarmonyMethod(typeof(CatalogV1Probe).GetMethod("BeforeCreate",StaticMembers));before.priority=Priority.First;
        var after=new HarmonyMethod(typeof(CatalogV1Probe).GetMethod("AfterCreate",StaticMembers));after.priority=Priority.Last;
        observer.Patch(m,before,after);
    }
    private static void BeforeCreate(out long __state){__state=System.Diagnostics.Stopwatch.GetTimestamp();}
    private static void AfterCreate(long __state)
    {if(current!=null){current.createCalls++;current.createTicks+=System.Diagnostics.Stopwatch.GetTimestamp()-__state;}}
    private static RectTransform View(ScrollRect s){return s.viewport!=null?s.viewport:(RectTransform)s.transform;}
    private static bool Intersects(DragableLoadedFile row,ScrollRect s,Vector3[] corners)
    {
        if(!row.isActiveAndEnabled)return false;
        RectTransform rect=row.transform as RectTransform;
        if(rect==null)return false;
        rect.GetWorldCorners(corners);
        RectTransform v=View(s);float x0=float.PositiveInfinity,x1=float.NegativeInfinity,y0=float.PositiveInfinity,y1=float.NegativeInfinity;
        foreach(Vector3 corner in corners){Vector3 p=v.InverseTransformPoint(corner);x0=Mathf.Min(x0,p.x);x1=Mathf.Max(x1,p.x);y0=Mathf.Min(y0,p.y);y1=Mathf.Max(y1,p.y);}
        return x0<v.rect.xMax && x1>v.rect.xMin && y0<v.rect.yMax && y1>v.rect.yMin;
    }
    private static DragableLoadedFile[] Rows(ScrollRect s)
    {return s.content.GetComponentsInChildren<DragableLoadedFile>(true).Where(r=>r.GetComponentInParent<ScrollRect>(true)==s).ToArray();}
    private static string F(double x){return x.ToString("F4",Inv);}
    private string Snapshot(ScrollRect s)
    {
        var rows=Rows(s);var corners=new Vector3[4];int active=0,visible=0;
        var owners=new HashSet<LoadedFile>();int duplicates=0,unbound=0;
        foreach(var row in rows){if(row.isActiveAndEnabled)active++;if(Intersects(row,s,corners))visible++;if(row.LoadedFile==null)unbound++;else if(!owners.Add(row.LoadedFile))duplicates++;}
        return rows.Length+" "+active+" "+visible+" "+owners.Count+" "+duplicates+" "+unbound+" "+F(View(s).rect.width)+" "+F(View(s).rect.height)+" "+F(s.content.rect.height);
    }
    private static RectTransform GroupParent(DragableLoadedFile row)
    {
        return row.TopLevelGameObject==null?null:row.TopLevelGameObject.transform.parent as RectTransform;
    }
    private string Groups(ScrollRect s)
    {
        // AddDragable parents the prefab root to header.ItemsParent. The header
        // component need not be an ancestor (it can be on a sibling UI object).
        // Group by that actual parent; resolve header identity via ItemsParent.
        var rows=Rows(s);var corners=new Vector3[4];var lines=new List<string>();int ordinal=0;
        Type header=typeof(DragableLoadedFile).Assembly.GetType("DynamicDungeons.FileHandling.UI.CollapsibleHeader",true);
        PropertyInfo items=header.GetProperty("ItemsParent",Members);
        if(items==null)throw new MissingMemberException("items-parent");
        var headers=UnityEngine.Object.FindObjectsOfType(header,true).Cast<Component>()
            .Select(h=>new { Header=h, Parent=items.GetValue(h,null) as RectTransform })
            .Where(x=>x.Parent!=null).ToArray();
        foreach(var g in rows.GroupBy(GroupParent)){
            RectTransform parent=g.Key;
            int n=++ordinal;
            if(parent==null){lines.Add(n+" "+g.Count()+" unmapped-root");continue;}
            int matched=headers.Count(h=>h.Parent==parent);
            GridLayoutGroup grid=parent.GetComponent<GridLayoutGroup>();
            LayoutGroup layout=parent.GetComponent<LayoutGroup>();
            string geometry=grid==null?"non-grid":String.Join(" ",new[]{F(grid.cellSize.x),F(grid.cellSize.y),F(grid.spacing.x),F(grid.spacing.y),grid.padding.left.ToString(),grid.padding.right.ToString(),grid.padding.top.ToString(),grid.padding.bottom.ToString(),grid.constraint.ToString(),grid.constraintCount.ToString(),grid.startAxis.ToString(),grid.startCorner.ToString(),Convert.ToString(typeof(LayoutGroup).GetProperty("childAlignment").GetValue(grid,null),Inv)});
            var top=g.Select(r=>r.TopLevelGameObject).Where(t=>t!=null).Distinct().ToArray();
            int direct=top.Count(t=>t.transform.parent==parent);
            int rects=top.Count(t=>t.transform is RectTransform);
            lines.Add(n+" "+g.Count()+" "+g.Count(r=>r.isActiveAndEnabled)+" "+g.Count(r=>Intersects(r,s,corners))+" "+(parent.gameObject.activeSelf?1:0)+" "+F(parent.rect.width)+" "+F(parent.rect.height)+" "+top.Length+" "+(layout==null?"none":layout.GetType().Name)+" "+geometry+" "+matched+" "+parent.childCount+" "+direct+" "+rects);
        }
        return String.Join("\n",lines.ToArray());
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
        if(!GetProcessMemoryInfo(GetCurrentProcess(),ref m,m.Size) || m.PrivateUsage.ToUInt64()==0 || m.WorkingSet.ToUInt64()==0)
            return "unavailable unavailable";
        return m.PrivateUsage.ToUInt64().ToString(Inv)+" "+m.WorkingSet.ToUInt64().ToString(Inv);
    }
    private static string RowCensus(ScrollRect view)
    {
        // Diagnostic only: a single bounded enumeration, outside measured intervals.
        // Object-reported memory is not necessarily additive or equal to process savings.
        var seen=new HashSet<UnityEngine.Object>();long total=0,maxGroup=0;int unknown=0,groups=0,objects=0;
        foreach(var group in Rows(view).GroupBy(GroupParent)){
            long groupBytes=0;groups++;
            foreach(var root in group.Select(r=>r.TopLevelGameObject).Where(t=>t!=null).Distinct()){
                foreach(var transform in root.GetComponentsInChildren<Transform>(true)){
                    if(seen.Add(transform.gameObject)){
                        objects++;long size=UnityEngine.Profiling.Profiler.GetRuntimeMemorySizeLong(transform.gameObject);
                        if(size<=0)unknown++;else groupBytes+=size;
                    }
                    foreach(var component in transform.GetComponents<Component>()){
                        if(component==null || !seen.Add(component))continue;
                        objects++;long size=UnityEngine.Profiling.Profiler.GetRuntimeMemorySizeLong(component);
                        if(size<=0)unknown++;else groupBytes+=size;
                    }
                }
            }
            total+=groupBytes;maxGroup=Math.Max(maxGroup,groupBytes);
        }
        return groups+" "+objects+" "+unknown+" "+(total>0?total.ToString(Inv):"unavailable")+" "+(maxGroup>0?maxGroup.ToString(Inv):"unavailable");
    }
    private static int NativeFocused(uint own){uint pid;IntPtr window=GetForegroundWindow();GetWindowThreadProcessId(window,out pid);return pid==own?1:0;}
    private static double Quantile(double[] sorted,double q){return sorted[Math.Max(0,Math.Min(sorted.Length-1,(int)Math.Ceiling(q*sorted.Length)-1))];}
    private static string LayoutCounts(){return StaticValue("CatalogLayoutPatch","Calls")+" "+StaticValue("CatalogLayoutPatch","Queued")+" "+StaticValue("CatalogLayoutPatch","Forced");}
    private IEnumerator Run()
    {
        foreach(object frame in Wait("permit",()=>File.Exists(Path.Combine(root,"start")),60f))yield return frame;
        foreach(object frame in Wait("menu",()=>Find<SaveFileStorage>().Length==1 && Find<CampaignLoader>().Length==1,90f))yield return frame;
        storage=Find<SaveFileStorage>().Single();
        if(storage.IsSaveFileOpen || Find<StoryMainUI>().Length!=0)throw new InvalidOperationException("open");
        if(!PermitValid()){Disarm();yield break;}
        AssertFive();BindObserver();
        Write("features","1 1 1 1 1");
        storage.OpenSaveFile(StoryPath,null,null);
        foreach(object frame in Wait("campaign",()=>Owned() && Find<DDSceneManager>().Any(x=>x.IsCurrentSceneCampaign) && Find<StoryHeaderUI>().Length>=2 && EventSystem.current!=null,90f))yield return frame;
        var headers=Find<StoryHeaderUI>().OrderBy(x=>x.IdInStoryMatrix.y).ThenBy(x=>x.IdInStoryMatrix.x).ToArray();
        if(headers[0].IdInStoryMatrix==headers[1].IdInStoryMatrix)throw new InvalidOperationException("headers");
        headers[1].OnPointerClick(new PointerEventData(EventSystem.current){pointerId=-1});
        foreach(object frame in Wait("story",()=>Owned() && Find<DDSceneManager>().Any(x=>x.IsCurrentSceneStory && !x.IsTransitioningToStory) && Find<StoryMainUI>().Length==1 && Find<OpenFileHandler>().Length==1 && Camera.main!=null,90f))yield return frame;
        AssertOwned();
        var loader=Find<OpenFileHandler>().Single();
        foreach(object frame in Wait("registered",()=>loader.LoadAllFromCache().Count>=845,90f))yield return frame;
        Write("manifest-count",loader.LoadAllFromCache().Count.ToString(Inv));
        string[] plan=File.ReadAllLines(Path.Combine(root,"reference-plan"));
        string[] targetPaths=new[]{"lightning","dragon-purple","crows"}.Select(id=>Encoding.UTF8.GetString(Convert.FromBase64String(plan.Single(l=>l.Split('\t')[0]==id).Split('\t')[3]))).ToArray();
        var clock=System.Diagnostics.Stopwatch.StartNew();
        Find<StoryMainUI>().Single().OpenLibrary();
        ScrollRect view=null;
        foreach(object frame in Wait("catalog",()=>{
            var all=UnityEngine.Object.FindObjectsByType<DragableLoadedFile>(FindObjectsInactive.Include,FindObjectsSortMode.None);
            var targets=targetPaths.Select(path=>all.FirstOrDefault(r=>r.LoadedFile!=null && r.LoadedFile.Path==path)).ToArray();
            if(targets.Any(r=>r==null))return false;
            var s=targets[0].GetComponentInParent<ScrollRect>(true);
            if(s==null || !s.isActiveAndEnabled || !s.vertical || s.content==null || targets.Any(r=>r.GetComponentInParent<ScrollRect>(true)!=s))return false;
            view=s;return true;
        },60f))yield return frame;
        clock.Stop();
        Write("catalog-ready-ms",F(clock.Elapsed.TotalMilliseconds));
        Write("settings",Screen.width+" "+Screen.height+" "+Display.displays.Length+" "+QualitySettings.vSyncCount+" "+Application.targetFrameRate+" "+(Application.isFocused?1:0));
        // Row presence is not layout completion. Wait for natural layout frames
        // and record row counts even if header classification is incomplete.
        stage="catalog-layout";
        foreach(object frame in Wait("catalog-scroll-range",()=>view!=null && view.isActiveAndEnabled &&
            view.content.rect.height>View(view).rect.height+1f,30f))yield return frame;
        yield return null;yield return null;
        Write("rows-initial",Snapshot(view));
        stage="groups-initial";
        Write("groups-initial",Groups(view));
        Write("layout-before",LayoutCounts());
        Write("startup-end","catalog-ready");
        stage="cost-census";
        Write("ui-census",RowCensus(view));
        Write("native-memory-initial",Memory());
        var samples=new List<string>();float original=view.verticalNormalizedPosition;
        var frameTimes=new List<double>(4096);
        stage="scroll";
        try{
            using(var p=System.Diagnostics.Process.GetCurrentProcess()){
                for(int cycle=0;cycle<1;cycle++){
                    foreach(float pos in new[]{1f,.5f,0f,1f}){
                        AssertOwned();AssertFive();
                        if(view==null || !view.isActiveAndEnabled)throw new InvalidOperationException("viewport");
                        p.Refresh();long cpu=p.TotalProcessorTime.Ticks;long start=System.Diagnostics.Stopwatch.GetTimestamp();
                        int epoch=focusEpoch;bool focused=Application.isFocused;int native=NativeFocused((uint)p.Id);
                        view.StopMovement();view.verticalNormalizedPosition=pos;
                        yield return null;
                        double first=(System.Diagnostics.Stopwatch.GetTimestamp()-start)*1000.0/System.Diagnostics.Stopwatch.Frequency;
                        long prev=System.Diagnostics.Stopwatch.GetTimestamp();frameTimes.Clear();
                        while((prev-start)/(double)System.Diagnostics.Stopwatch.Frequency<2.0){
                            yield return null;
                            long next=System.Diagnostics.Stopwatch.GetTimestamp();
                            if(frameTimes.Count<4096)frameTimes.Add((next-prev)*1000.0/System.Diagnostics.Stopwatch.Frequency);
                            prev=next;
                        }
                        p.Refresh();double seconds=(System.Diagnostics.Stopwatch.GetTimestamp()-start)/(double)System.Diagnostics.Stopwatch.Frequency;
                        double cpuPct=(p.TotalProcessorTime.Ticks-cpu)/10000000.0/seconds/Environment.ProcessorCount*100;
                        var sorted=frameTimes.OrderBy(v=>v).ToArray();
                        if(sorted.Length==0)throw new InvalidOperationException("frames");
                        bool agree=focusEpoch==epoch && focused==Application.isFocused && native==NativeFocused((uint)p.Id) && (native==1)==focused;
                        samples.Add(cycle+" "+F(pos)+" "+F(first)+" "+F(Quantile(sorted,.5))+" "+F(Quantile(sorted,.95))+" "+F(sorted.Last())+" "+F(cpuPct)+" "+Memory()+" "+F(seconds)+" "+(focused?1:0)+" "+(agree?1:0)+" "+native+" "+NativeFocused((uint)p.Id)+" "+(focusEpoch-epoch)+" "+Snapshot(view));
                    }
                }
            }
        }finally{if(Owned() && view!=null){view.StopMovement();view.verticalNormalizedPosition=original;}}
        AssertOwned();AssertFive();
        Write("samples",String.Join("\n",samples.ToArray()));
        Write("rows-final",Snapshot(view));
        stage="groups-final";
        Write("groups-final",Groups(view));
        Write("native-memory-final",Memory());
        Write("creation",createCalls+" "+F(createTicks*1000.0/System.Diagnostics.Stopwatch.Frequency));
        Write("layout-after",LayoutCounts());
        Write("baseline-ready","complete");
        Quit();
    }
}
