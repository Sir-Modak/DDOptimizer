using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using DynamicDungeons.Campaigns;
using DynamicDungeons.FileHandling;
using DynamicDungeons.FileHandling.LoadedFiles;
using DynamicDungeons.Props;
using DynamicDungeons.SaveLoadSystem;
using DynamicDungeons.Stories;
using DynamicDungeons.StoryBackground;
using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.Rendering;
using UnityEngine.UI;
using UIMisc;

internal sealed partial class EditorScenario
{
    private const string PngHash = "D79315AB6BCFB59ADA997865C6DEC74DEEE5C5A8BAB4ECD24B92ADC290D39344";
    private const string WebmHash = "5F544A4F4A8BA1CD349B652003C7DD4BC85FF12287BAF67AD67F5BF5F2CEE0EF";
    private static string Canonical(string path) => Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
    private static bool EqualPath(string a, string b) => string.Equals(Canonical(a), Canonical(b), StringComparison.OrdinalIgnoreCase);
    private static bool Under(string path, string parent) => Canonical(path).StartsWith(Canonical(parent) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);
    private static string HashFile(string path)
    {
        using (var stream = File.OpenRead(path))
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
    }
    private void AssertImportPermit()
    {
        stage = "external-import-ownership";
        var lines = File.ReadAllLines(Path.Combine(root, "import-roots"));
        if (lines.Length != 2 || !EqualPath(lines[0], Application.persistentDataPath) ||
            !EqualPath(lines[1], Application.temporaryCachePath) ||
            !File.Exists(Path.Combine(root, "permit")))
            throw new InvalidOperationException("external-native-path-mismatch");
        foreach (var path in lines.Concat(new[] { root }))
        {
            var dir = new DirectoryInfo(path);
            while (dir != null)
            {
                if (dir.Exists && (dir.Attributes & FileAttributes.ReparsePoint) != 0)
                    throw new InvalidOperationException("external-reparse-point");
                dir = dir.Parent;
            }
        }
        Write("import-roots-verified", "1");
    }
    private ReferenceAsset ImportFixture(string id, string extension, int width, int height, string hash)
    {
        var path = Path.Combine(root, "media", "Вложенная папка", "Тест импорта", id + extension);
        if (!Under(path, root) || !File.Exists(path) || HashFile(path) != hash)
            throw new InvalidDataException("external-fixture-hash");
        return new ReferenceAsset { Id = id, Path = path, Role = id == "webm" ? "video-prop" : "sprite-prop",
            Width = width, Height = height, SHA256 = hash, Bytes = new FileInfo(path).Length };
    }
    private void VerifyExternalContent(Prop prop, ReferenceAsset a, string phase)
    {
        stage = "external-" + phase + "-content-" + a.Id;
        if (prop == null || prop.MainAsset == null || string.IsNullOrEmpty(prop.MainAsset.Path))
            throw new InvalidOperationException("external-missing-asset");
        string path = prop.MainAsset.Path;
        if (!Path.IsPathRooted(path) || !(Under(path, root) || Under(path, Application.persistentDataPath)))
            throw new InvalidOperationException("external-unowned-asset");
        VerifyReferenceContent(prop, a, phase);
        if (a.Id == "png")
        {
            var sprite = (prop as PropSprite)?.Sprite;
            if (sprite == null || sprite.texture == null || sprite.rect.width != a.Width || sprite.rect.height != a.Height)
                throw new InvalidOperationException("external-png-resolution");
        }
        else
        {
            var video = prop as PropVideo;
            if (video == null || !(bool)VideoReady.GetValue(video) || !VideoReadyFor(video, a))
                throw new InvalidOperationException("external-webm-resolution");
            var first = FrameRenderer.GetValue(video) as SpriteRenderer;
            if (first != null && first.enabled && first.gameObject.activeInHierarchy)
                throw new InvalidOperationException("external-webm-placeholder");
        }
    }
    private static void VerifyNativeRegistration(SaveFileStorage storage, LoadedFile asset)
    {
        object save = typeof(SaveFileStorage).GetField("openSaveFile", Members)?.GetValue(storage);
        if (save == null || !(Property(save, "LoadedAssets") is IEnumerable<string> registered) ||
            !registered.Any(path => Path.IsPathRooted(path) && EqualPath(path, asset.Path)))
            throw new InvalidOperationException("external-native-registration-missing");
    }
    private static Vector4 ImportRect(Camera camera, Prop prop)
    {
        Bounds b = prop.Bounds;
        Vector3 p = camera.WorldToViewportPoint(b.min), q = camera.WorldToViewportPoint(b.max);
        var r = new Vector4(Mathf.Min(p.x,q.x), Mathf.Min(p.y,q.y), Mathf.Max(p.x,q.x), Mathf.Max(p.y,q.y));
        if (p.z <= 0 || q.z <= 0 || r.x < .03f || r.y < .03f || r.z > .97f || r.w > .97f ||
            r.z-r.x < .10f || r.w-r.y < .10f) throw new InvalidOperationException("external-projected-bounds");
        return r;
    }
    private static bool Overlap(Vector4 a, Vector4 b) => a.x < b.z && a.z > b.x && a.y < b.w && a.w > b.y;
    private static void FitImportProp(Camera camera, Prop prop, ReferenceAsset a, float x)
    {
        Vector3 pos = prop.Position.Value;
        float depth = camera.WorldToViewportPoint(pos).z;
        if (depth <= 0) throw new InvalidOperationException("external-placement-depth");
        Vector3 left = camera.ViewportToWorldPoint(new Vector3(x-.12f,.55f,depth));
        Vector3 right = camera.ViewportToWorldPoint(new Vector3(x+.12f,.55f,depth));
        Vector3 center = camera.ViewportToWorldPoint(new Vector3(x,.55f,depth));
        float width = Vector3.Distance(left,right);
        if (width <= 0) throw new InvalidOperationException("external-placement-width");
        var old = prop.WorldSize.Value;
        prop.WorldSize.Value = new Vector3(width, width * a.Height / a.Width, old.z);
        prop.Position.Value = new Vector3(center.x, center.y, pos.z);
    }
    private string ImportGeometry(Camera camera, Prop prop, ReferenceAsset a)
    {
        var r = ImportRect(camera, prop);
        var b = prop.Bounds.size;
        if (Mathf.Abs(b.x / b.y - (float)a.Width/a.Height) > .04f)
            throw new InvalidOperationException("external-world-aspect");
        var p = prop.Position.Value;
        var s = prop.WorldSize.Value;
        return FormattableString.Invariant($"{prop.PropId} {a.Width} {a.Height} {p.x:F4} {p.y:F4} {s.x:F4} {s.y:F4} {r.x:F4} {r.y:F4} {r.z:F4} {r.w:F4}");
    }
    // A real main-camera render target, never a desktop screenshot. All camera
    // and grid changes are limited to the owned scenario and restored in finally.
    private sealed class ImportCameraFrames : IDisposable
    {
        private readonly Camera camera;
        private readonly RenderTexture previous, target;
        private readonly CameraClearFlags flags;
        private readonly Color background;
        private readonly Texture2D pixels;
        private int rendered;
        public ImportCameraFrames(Camera camera)
        {
            this.camera = camera;
            previous = camera.targetTexture;
            flags = camera.clearFlags;
            background = camera.backgroundColor;
            if (previous != null || Screen.width < 640 || Screen.height < 360 ||
                Screen.width > 4096 || Screen.height > 2160 || camera.rect != new Rect(0,0,1,1))
                throw new InvalidOperationException("external-camera-target");
            target = new RenderTexture(Screen.width, Screen.height, 24, RenderTextureFormat.ARGB32, RenderTextureReadWrite.Linear);
            pixels = new Texture2D(target.width, target.height, TextureFormat.RGBA32, false, true);
            target.Create();
            camera.targetTexture = target;
            camera.clearFlags = CameraClearFlags.SolidColor;
            Camera.onPostRender += Post;
            RenderPipelineManager.endCameraRendering += End;
        }
        private void Post(Camera c) { if (c == camera && c.targetTexture == target) rendered = Time.frameCount; }
        private void End(ScriptableRenderContext context, Camera c) { Post(c); }
        public void Color(Color color) { camera.backgroundColor = color; }
        public int Frame => rendered;
        public int Width => target.width;
        public int Height => target.height;
        public Color32[] Read()
        {
            if (rendered == 0 || camera.targetTexture != target) throw new InvalidOperationException("external-no-camera-frame");
            var active = RenderTexture.active;
            try
            {
                RenderTexture.active = target;
                pixels.ReadPixels(new Rect(0,0,target.width,target.height),0,0,false);
                return pixels.GetPixels32();
            }
            finally { RenderTexture.active = active; }
        }
        public void Dispose()
        {
            Camera.onPostRender -= Post;
            RenderPipelineManager.endCameraRendering -= End;
            if (camera != null)
            {
                camera.targetTexture = previous;
                camera.clearFlags = flags;
                camera.backgroundColor = background;
            }
            target.Release();
            UnityEngine.Object.Destroy(target);
            UnityEngine.Object.Destroy(pixels);
        }
    }
    private IEnumerable ReadImportFrame(ImportCameraFrames frames, Action<Color32[]> receive)
    {
        int initial = frames.Frame;
        foreach (var step in Wait("external-real-camera-frame", () => frames.Frame > initial, 12f)) yield return step;
        receive(frames.Read());
    }
    private static float Mean(Color32 c) => (c.r+c.g+c.b)/3f;
    private static float PatchDelta(Color32[] a, Color32[] b, int w, int h, float x, float y)
    {
        int cx = Mathf.Clamp(Mathf.RoundToInt(x*(w-1)),3,w-4), cy = Mathf.Clamp(Mathf.RoundToInt(y*(h-1)),3,h-4);
        float sum = 0f;
        for (int dy=-2;dy<=2;dy++) for (int dx=-2;dx<=2;dx++)
        {
            int i=(cy+dy)*w+cx+dx;
            sum += Mean(b[i])-Mean(a[i]);
        }
        return sum/25f;
    }
    private static string AlphaSamples(Color32[] dark, Color32[] light, int w, int h, Vector4 r, bool png, float background)
    {
        var values = new List<string>();
        foreach (float t in new[] {.05f,.25f,.50f,.75f,.95f})
        {
            float x = Mathf.Lerp(r.x,r.z,png ? .5f : t);
            float y = Mathf.Lerp(r.y,r.w,png ? 1f-t : .5f);
            float a = 1f - PatchDelta(dark,light,w,h,x,y)/background;
            if (float.IsNaN(a) || Mathf.Abs(a-t) > .15f) throw new InvalidOperationException("external-alpha-render-mismatch");
            if(t >= .75f)
            {
                int px=Mathf.RoundToInt(x*(w-1)), py=Mathf.RoundToInt(y*(h-1));
                Color32 color=dark[py*w+px];
                if(png ? !(color.b>color.g+8 && color.g>color.r+8) : !(color.r>color.g+8 && color.g>color.b+8))
                    throw new InvalidOperationException("external-render-color-mismatch");
            }
            values.Add(a.ToString("F3",CultureInfo.InvariantCulture));
        }
        foreach(var p in new[]{new Vector2(r.x-.012f,(r.y+r.w)/2),new Vector2(r.z+.012f,(r.y+r.w)/2),
            new Vector2((r.x+r.z)/2,r.y-.012f),new Vector2((r.x+r.z)/2,r.w+.012f)})
            if(Mathf.Abs(1f-PatchDelta(dark,light,w,h,p.x,p.y)/background)>.15f)
                throw new InvalidOperationException("external-render-bounds-mismatch");
        return string.Join(" ",values);
    }
    private static string GridPixels(Color32[] noGrid, Color32[] grid, int w, int h, Vector4 a, Vector4 b)
    {
        // Count actual changed pixels outside both prop bounds; require repeated
        // line crossings along a row and column, not merely a color change.
        int tested=0, changed=0, horizontal=0, vertical=0;
        bool In(Vector4 r,float x,float y) => x>=r.x && x<=r.z && y>=r.y && y<=r.w;
        bool Different(int i) => Mathf.Abs(Mean(noGrid[i])-Mean(grid[i]))>24;
        for(int y=2;y<h-2;y+=2) for(int x=2;x<w-2;x+=2)
        {
            float u=(float)x/w,v=(float)y/h;
            if(In(a,u,v)||In(b,u,v))continue;
            tested++; if(Different(y*w+x))changed++;
        }
        int row=(int)(h*.12f), col=(int)(w*.08f);
        for(int x=2;x<w-2;x++)if(Different(row*w+x)&&!Different(row*w+x-1))horizontal++;
        for(int y=2;y<h-2;y++)if(Different(y*w+col)&&!Different((y-1)*w+col))vertical++;
        float ratio=(float)changed/Mathf.Max(1,tested);
        if(ratio<.001f||ratio>.30f||horizontal<3||vertical<3)throw new InvalidOperationException("external-grid-render-mismatch");
        return FormattableString.Invariant($"{ratio:F4} {horizontal} {vertical}");
    }
    private static GridData ControlledGrid(GridData original, bool visible)
    {
        if (original == null) throw new InvalidOperationException("external-grid-data");
        var grid = new GridData { color = new Color(1,1,1,visible?1:0), offset = Vector2.zero, size = original.size, isFixed = false };
        var field = typeof(GridData).GetField("type", Members);
        var names = Enum.GetNames(field.FieldType).Where(n => n.Equals("Square",StringComparison.OrdinalIgnoreCase) || n.Equals("SquareGrid",StringComparison.OrdinalIgnoreCase)).ToArray();
        if(names.Length!=1)throw new InvalidOperationException("external-grid-square-type-unverified");
        field.SetValue(grid, Enum.Parse(field.FieldType,names[0]));
        return grid;
    }
    private IEnumerable CheckExternalRender(SaveFileStorage storage, Prop[] props, ReferenceAsset[] assets, string phase)
    {
        if (!OwnsCampaign(storage) || props.Length != 2) throw new InvalidOperationException("external-render-ownership");
        var camera=Camera.main;
        var gridManager=Find<DynamicDungeons.Grid.GridManager>().Single();
        // Story.ToDataClass also serializes temporary masks; use native grid
        // getter directly during rendering, without producing intermediate saves.
        var getGrid=gridManager.GetType().GetMethod("ToDataClass",Members, null,Type.EmptyTypes,null);
        var apply=gridManager.GetType().GetMethod("FromDataClass",Members,null,new[]{typeof(GridData),typeof(bool)},null);
        if(getGrid==null||apply==null)throw new MissingMethodException("external-grid-binding");
        var original=(GridData)getGrid.Invoke(gridManager,null);
        if(phase=="initial")
        {
            var configured=ControlledGrid(original,true);
            Vector3 center=props[0].Position.Value;
            float depth=camera.WorldToViewportPoint(center).z;
            configured.size=Vector3.Distance(camera.ViewportToWorldPoint(new Vector3(0,.5f,depth)),
                camera.ViewportToWorldPoint(new Vector3(1,.5f,depth)))/12f;
            apply.Invoke(gridManager,new object[]{configured,false});
            original=(GridData)getGrid.Invoke(gridManager,null);
        }
        if(original==null||original.size<=0||original.color.a<.9f||original.isFixed||
            !original.type.ToString().StartsWith("Square",StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("external-grid-config-unverified");
        Write("import-grid-config-"+phase,FormattableString.Invariant($"{original.size:F4} {original.offset.x:F4} {original.offset.y:F4}"));
        var video=(PropVideo)props[1];
        video.IsPlaying.Value=true;
        float start=video.PlaybackTime;
        foreach(var frame in Wait("external-webm-playback",()=>Mathf.Abs(video.PlaybackTime-start)>.1f,12f))yield return frame;
        video.IsPlaying.Value=false;
        Write("import-playback-"+phase,"1");
        foreach (var i in Enumerable.Range(0,2)) VerifyExternalContent(props[i],assets[i],phase);
        var a=ImportRect(camera,props[0]);var b=ImportRect(camera,props[1]);
        if(Overlap(a,b))throw new InvalidOperationException("external-overlap");
        // Verify retained placement/scale and exact native ID across save/reopen.
        for(int i=0;i<2;i++)Write("import-geometry-"+assets[i].Id+"-"+phase,ImportGeometry(camera,props[i],assets[i]));
        try
        {
            using(var frames=new ImportCameraFrames(camera))
            {
                Color32[] dark=null,light=null,grid=null;
                apply.Invoke(gridManager,new object[]{ControlledGrid(original,false),false});
                frames.Color(Color.black);
                foreach(var frame in ReadImportFrame(frames,x=>dark=x))yield return frame;
                frames.Color(Color.white);
                foreach(var frame in ReadImportFrame(frames,x=>light=x))yield return frame;
                float backdrop=PatchDelta(dark,light,frames.Width,frames.Height,.06f,.06f);
                if(backdrop<180f)throw new InvalidOperationException("external-contrast-background-unverified");
                Write("import-alpha-png-"+phase,AlphaSamples(dark,light,frames.Width,frames.Height,a,true,backdrop));
                Write("import-alpha-webm-"+phase,AlphaSamples(dark,light,frames.Width,frames.Height,b,false,backdrop));
                apply.Invoke(gridManager,new object[]{ControlledGrid(original,true),false});
                frames.Color(Color.black);
                foreach(var frame in ReadImportFrame(frames,x=>grid=x))yield return frame;
                Write("import-grid-"+phase,GridPixels(dark,grid,frames.Width,frames.Height,a,b));
                Write("import-render-"+phase,"3");
            }
        }
        finally { apply.Invoke(gridManager,new object[]{original,false}); }
    }
    private IEnumerator RunExternalImport()
    {
        bool old=Application.runInBackground;
        Application.runInBackground=true;
        try
        {
            AssertImportPermit();
            var assets=new[]{ImportFixture("png",".png",512,512,PngHash),ImportFixture("webm",".webm",640,360,WebmHash)};
            foreach(var frame in Wait("external-startup",()=>Find<SaveFileStorage>().Length==1,90f))yield return frame;
            var storage=Find<SaveFileStorage>().Single();
            if(storage.IsSaveFileOpen||File.Exists(CampaignPath)||Find<StoryMainUI>().Length!=0)throw new InvalidOperationException("external-foreign-campaign");
            var campaign=new CampaignData { name="DDOptimizer external import", splashScreenData=CampaignData.DefaultCampaignData.splashScreenData,
                StoryMatrix=new StoryHeaderData[2,1]{{new StoryHeaderData{UID=string.Empty}},{new StoryHeaderData{UID=string.Empty}}} };
            storage.CreateSaveFileThenOpen(CampaignPath,campaign);
            foreach(var frame in ReferenceHeader(storage,0))yield return frame;
            var loader=Find<OpenFileHandler>().Single();
            var ui=Find<StoryMainUI>().Single();
            var props=new Prop[2];
            Write("display",FormattableString.Invariant($"{Screen.width} {Screen.height} {Display.displays.Length}"));
            Write("settings",FormattableString.Invariant($"{QualitySettings.vSyncCount} {Application.targetFrameRate}"));
            Write("import-focus-initial",Application.isFocused?"1":"0");
            for(int i=0;i<assets.Length;i++)
            {
                var a=assets[i];int callbacks=0;LoadedFile asset=null;
                if(!OwnsCampaign(storage)||loader.LoadAllFromCache().Any(e=>SameAsset(e.LoadedFile,a))||MatchingProps(a).Length!=0)
                    throw new InvalidOperationException("external-asset-not-new");
                ui.OpenLibrary();
                stage="external-select-"+a.Id;
                loader.SelectLoading(a.Path,false,(kind,value)=>{callbacks++;asset=value;},"DDOptimizer external fixture");
                foreach(var frame in Wait("external-select-callback-"+a.Id,()=>callbacks>0,45f))yield return frame;
                if(callbacks!=1||!SameAsset(asset,a)|| (i==0 ? !(asset is LoadedSprite):!(asset is LoadedVideoUrl)))
                    throw new InvalidOperationException("external-native-import-callback");
                if(!loader.LoadAllFromCache().Any(e=>ReferenceEquals(e.LoadedFile,asset)))throw new InvalidOperationException("external-cache-missing");
                DragableLoadedFile row=null;
                foreach(var frame in Wait("external-native-row-"+a.Id,()=> (row=Row(a.Path))!=null&&row.isActiveAndEnabled&&ReferenceEquals(row.LoadedFile,asset),45f))yield return frame;
                var viewport=row.GetComponentInParent<ScrollRect>(true);
                if(viewport==null||!CatalogViewport(viewport))throw new InvalidOperationException("external-drag-viewport");
                ScrollTo(row,viewport);
                foreach(var frame in Wait("external-row-visible-"+a.Id,()=>Visible(row,viewport),12f))yield return frame;
                float x=i==0?.27f:.56f;
                var pointer=new PointerEventData(EventSystem.current){pointerId=-1,position=new Vector2(Screen.width*x,Screen.height*.55f),delta=new Vector2(16,0)};
                stage="external-native-drag-"+a.Id;
                row.OnBeginDrag(pointer);row.OnDrag(pointer);row.OnEndDrag(pointer);
                foreach(var frame in Wait("external-dropped-prop-"+a.Id,()=>MatchingProps(a).Length==1,45f))yield return frame;
                var prop=MatchingProps(a).Single();props[i]=prop;
                var placed=Camera.main.WorldToViewportPoint(prop.Position.Value);
                if(Mathf.Abs(placed.x-x)>.12f||Mathf.Abs(placed.y-.55f)>.12f)throw new InvalidOperationException("external-drag-placement");
                if(i==1)foreach(var frame in Wait("external-video-ready",()=>prop is PropVideo v&&(bool)VideoReady.GetValue(v)&&VideoReadyFor(v,a),60f))yield return frame;
                else foreach(var frame in Wait("external-image-ready",()=>prop is PropSprite s&&s.Sprite!=null,45f))yield return frame;
                VerifyExternalContent(prop,a,"native");
                VerifyNativeRegistration(storage,asset);
                FitImportProp(Camera.main,prop,a,x);
                if(i==1){SetReactive(prop,"Autoplay",true);SetReactive(prop,"Loop",true);SetReactive(prop,"Mute",true);}
                Write("import-native-"+a.Id,a.SHA256);
            }
            yield return null;
            foreach(var frame in CheckExternalRender(storage,props,assets,"initial"))yield return frame;
            var story=Find<Story>().Single();
            var campaignData=storage.LoadCampaignData();
            var header=campaignData.StoryMatrix[0,0];
            if(string.IsNullOrEmpty(story.UID))story.UID=string.IsNullOrEmpty(header.UID)?Guid.NewGuid().ToString("N"):header.UID;
            if(!string.IsNullOrEmpty(header.UID)&&header.UID!=story.UID)throw new InvalidOperationException("external-story-id");
            header.UID=story.UID;header.title="External import";
            campaignData.StoryMatrix[0,0]=header;
            if(!storage.SaveCampaignData(campaignData))throw new InvalidOperationException("external-header-save");
            int[] ids=props.Select(p=>p.PropId).ToArray();
            string uid=story.UID;
            StoryData data=story.ToDataClass();
            if(data==null||data.UID!=uid||data.props==null||data.props.Length!=2||ids.Distinct().Count()!=2||
                !new HashSet<int>(ids).SetEquals(data.props.Select(x=>x.propId))||!storage.SaveStoryData(data,false))
                throw new InvalidOperationException("external-story-save");
            Step("import-saved");
            foreach(var frame in ReturnReference(storage))yield return frame;
            if(!storage.SaveCampaignData(Find<Campaign>().Single().ToDataClass()))throw new InvalidOperationException("external-campaign-save");
            storage.CloseCurrentSaveFile(null,null);
            if(storage.IsSaveFileOpen||!File.Exists(CampaignPath))throw new InvalidOperationException("external-close-failed");
            storage.OpenSaveFile(CampaignPath,null,null);
            foreach(var frame in ReferenceHeader(storage,0))yield return frame;
            if(Find<Story>().Single().UID!=uid)throw new InvalidOperationException("external-reopened-story-id");
            var saved=storage.LoadStoryData(uid);
            if(saved==null||saved.props==null||saved.props.Length!=2||!new HashSet<int>(ids).SetEquals(saved.props.Select(x=>x.propId)))
                throw new InvalidOperationException("external-reopened-ids");
            for(int i=0;i<2;i++)
            {
                int id=ids[i];
                foreach(var frame in Wait("external-reopened-prop-"+assets[i].Id,()=>Find<Prop>().Any(p=>p.PropId==id&&p.MainAsset!=null),60f))yield return frame;
                props[i]=Find<Prop>().Single(p=>p.PropId==id);
                if(i==1)foreach(var frame in Wait("external-reopened-video",()=>props[1] is PropVideo v&&(bool)VideoReady.GetValue(v)&&VideoReadyFor(v,assets[1]),60f))yield return frame;
                else foreach(var frame in Wait("external-reopened-image",()=>props[0] is PropSprite s&&s.Sprite!=null,45f))yield return frame;
                VerifyExternalContent(props[i],assets[i],"reopened");
            }
            foreach(var frame in CheckExternalRender(storage,props,assets,"reopened"))yield return frame;
            foreach(var frame in ReturnReference(storage))yield return frame;
            storage.CloseCurrentSaveFile(null,null);
            if(storage.IsSaveFileOpen||!File.Exists(CampaignPath))throw new InvalidOperationException("external-final-close");
            Write("import-focus-final",Application.isFocused?"1":"0");
            Step("import-ready");
            while(true) yield return null;
        }
        finally { Application.runInBackground=old; }
    }
}
