using System;
using System.Collections;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using BepInEx;
using DynamicDungeons;
using DynamicDungeons.Campaigns;
using DynamicDungeons.FileHandling;
using DynamicDungeons.FileHandling.LoadedFiles;
using DynamicDungeons.Props;
using DynamicDungeons.SaveLoadSystem;
using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;
using UIMisc;

[BepInPlugin("org.ddoptimizer.scenario", "DDOptimizer A/B scenario", "0.2.0")]
internal sealed partial class EditorScenario : BaseUnityPlugin
{
    private string root, stage = "boot";
    private bool quitRequested, watchFocus, expectedFocus, referenceMeasurement, p6Idle, p6Edit;
    private float p6NextPoll;
    private int focusEpoch;
    private float nextCatalogProbe;
    private uint ownPid;
    private ReferenceWindowWatch p4Watch;
    private bool p4Measure;
    private IEnumerator scenario;
    private static readonly BindingFlags Members = BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance;
    private static readonly FieldInfo Thumbnail = typeof(LoadedFile).GetField("thumbnail", Members);
    private static readonly FieldInfo Placeholder = typeof(LoadedVideoUrl).GetField("defaultThumbnail", Members);
    private static readonly FieldInfo VideoReady = typeof(PropVideo).GetField("videoReady", Members);
    private static readonly FieldInfo FrameRenderer = typeof(PropVideo).GetField("firstFrameRenderer", Members);

    private void Awake()
    {
        string[] args = Environment.GetCommandLineArgs();
        int index = Array.IndexOf(args, "-ddoptimizer-scenario");
        if (index < 0 || index + 1 >= args.Length || !Guid.TryParseExact(args[index + 1], "N", out _)) return;
        root = Path.Combine(Path.GetTempPath(), "ddoptimizer-ab-" + args[index + 1]);
        string permit = Path.Combine(root, "permit");
        if (!File.Exists(permit)) { root = null; return; }
        string mode = File.ReadAllText(permit);
        if (mode != "catalog" && mode != "synthetic" && mode != "reference" && mode != "reference-benchmark" && mode != "external-import" && mode != "p6-idle" && mode != "p6-edit" && mode != "p6-edit-probe") { root = null; return; }
        p6Edit = mode == "p6-edit" || mode == "p6-edit-probe";
        p6Idle = mode == "p6-idle";
        referenceMeasurement = mode == "reference-benchmark";
        if (referenceMeasurement) RecordFocus(Application.isFocused);
        using (var process = System.Diagnostics.Process.GetCurrentProcess()) { ownPid = (uint)process.Id; Write("pid", process.Id.ToString()); }
        // No campaign, scene, library, focus or optimizer control operations in this mode.
        if (p6Idle) return;
        p4Measure = referenceMeasurement && File.Exists(Path.Combine(root, "performance"));
        scenario = mode == "p6-edit-probe" ? RunP6EditProbe() : p6Edit ? RunP6Edit() : mode == "reference" ? RunReference() : mode == "reference-benchmark" ? RunReferenceBenchmark() :
            mode == "external-import" ? RunExternalImport() : mode == "catalog" ? RunCatalog() : RunSynthetic();
    }

    private void Update()
    {
        if (root == null) return;
        if (p6Idle) { PollP6IdleClose(); return; }
        if (referenceMeasurement && !quitRequested && Application.isFocused != expectedFocus)
            RecordFocus(Application.isFocused);
        if (!quitRequested && File.Exists(Path.Combine(root, "quit")))
        {
            quitRequested = true;
            FinishScenario();
            var storage = Find<SaveFileStorage>().FirstOrDefault();
            if (storage != null && storage.IsSaveFileOpen && !OwnsCampaign(storage))
            {
                Write("quit-refused", "foreign-campaign");
                return;
            }
            // Native noninteractive exit removes only the editor's confirmation handler.
            // Application.quitting and the original SaveFileStorage.OnQuit still run.
            Write("quit-accepted", "native-force-quit");
            ConfirmExitOnApplication.ForceQuit();
            return;
        }
        if (scenario == null) return;
        if (p6Edit && !File.Exists(Path.Combine(root, "permit"))) { FinishScenario(); return; }
        try
        {
            p4Watch?.Tick();
            if (!scenario.MoveNext()) scenario = null;
        }
        catch (Exception ex)
        {
            Logger.LogWarning("Automated scenario failed at " + stage + ": " + ex);
            // Report only type/method names, never exception messages, asset paths or user data.
            var frames = new System.Diagnostics.StackTrace(ex, false).GetFrames();
            if (frames != null)
            {
                var names = frames.Select(f => f.GetMethod()).Where(m => m != null)
                    .Take(8).Select(m => (m.DeclaringType == null ? "" : m.DeclaringType.Name + ".") + m.Name);
                Write("error-stack", string.Join("|", names));
            }
            string safeReason = File.Exists(Path.Combine(root, "import-roots")) &&
                System.Text.RegularExpressions.Regex.IsMatch(ex.Message, "^external-[a-z-]{2,100}$") ? "-" + ex.Message : "";
            Write("error", stage + "-" + ex.GetType().Name + safeReason);
            FinishScenario();
        }
    }

    private void PollP6IdleClose()
    {
        if (quitRequested || Time.realtimeSinceStartup < p6NextPoll) return;
        p6NextPoll = Time.realtimeSinceStartup + 0.25f;
        try {
            string permit = Path.Combine(root, "permit");
            if (!File.Exists(permit) || File.ReadAllText(permit) != "p6-idle") { root=null; return; }
            if (!File.Exists(Path.Combine(root, "quit"))) return;
            quitRequested=true;
            var storage=Find<SaveFileStorage>();
            var manager=Find<DynamicDungeons.SaveLoadSystem.SceneHandling.DDSceneManager>();
            // Unlike the existing scenario path, even a test campaign is not allowed.
            if (storage.Length!=1 || storage[0].IsSaveFileOpen || manager.Length!=1 ||
                manager[0].IsCurrentSceneCampaign || manager[0].IsCurrentSceneStory ||
                manager[0].IsTransitioningToStory || Find<StoryMainUI>().Length!=0 || Find<Campaign>().Length!=0) {
                Write("quit-refused","p6-not-idle");return;
            }
            // Native orderly exit; retains original Application.quitting and OnQuit subscribers.
            Write("quit-accepted","native-force-quit");
            ConfirmExitOnApplication.ForceQuit();
        } catch {
            quitRequested=true;
            try { Write("quit-refused","p6-close-exception"); } catch { }
        }
    }

    private void FinishScenario()
    {
        p4Watch?.Dispose();
        p4Watch = null;
        (scenario as IDisposable)?.Dispose();
        scenario = null;
    }

    private void OnApplicationFocus(bool focused)
    {
        if (referenceMeasurement)
        {
            if (focused != expectedFocus && !quitRequested) RecordFocus(focused);
            return;
        }
        if (!watchFocus || focused == expectedFocus || quitRequested) return;
        watchFocus = false;
        if (!File.Exists(Path.Combine(root, "error"))) Write("error", "catalog-focus-changed");
        FinishScenario();
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    // Read-only: never activate, disable or move any window.
    private bool NativeFocusAgrees()
    {
        IntPtr window = GetForegroundWindow();
        if (window == IntPtr.Zero || GetWindowThreadProcessId(window, out uint pid) == 0) return false;
        return Application.isFocused == (pid == ownPid);
    }

    private void RecordFocus(bool focused)
    {
        expectedFocus = focused;
        // Leave the preceding record available until the new epoch is complete.
        Write("focus-" + (++focusEpoch).ToString(System.Globalization.CultureInfo.InvariantCulture), focused ? "1" : "0");
    }

    private static T[] Find<T>() where T : UnityEngine.Object =>
        UnityEngine.Object.FindObjectsByType<T>(FindObjectsInactive.Exclude, FindObjectsSortMode.None);

    private void Write(string name, string value)
    {
        string path = Path.Combine(root, name);
        File.WriteAllText(path + ".tmp", value);
        File.Move(path + ".tmp", path);
    }

    private void Step(string name)
    {
        stage = name;
        var optimizer = AppDomain.CurrentDomain.GetAssemblies().First(a => a.GetName().Name == "DDOptimizer");
        optimizer.GetType("DDOptimizer").GetMethod("MeasureBoundary", BindingFlags.Static | BindingFlags.NonPublic)
            .Invoke(null, null);
        Write(name, DateTime.UtcNow.ToString("O"));
    }

    private IEnumerable Wait(string name, Func<bool> test, float timeout = 45f)
    {
        stage = name;
        float deadline = Time.realtimeSinceStartup + timeout;
        while (!test())
        {
            if (Time.realtimeSinceStartup >= deadline) throw new TimeoutException(name);
            yield return null;
        }
    }

    private static DragableLoadedFile[] Rows(string path)
    {
        string expected;
        try { expected = Path.GetFullPath(path); }
        catch (ArgumentException) { return Array.Empty<DragableLoadedFile>(); }
        return UnityEngine.Object.FindObjectsByType<DragableLoadedFile>(FindObjectsInactive.Include, FindObjectsSortMode.None)
            .Where(row =>
            {
                if (row.LoadedFile == null || string.IsNullOrEmpty(row.LoadedFile.Path)) return false;
                try { return string.Equals(Path.GetFullPath(row.LoadedFile.Path), expected, StringComparison.OrdinalIgnoreCase); }
                catch (ArgumentException) { return false; }
            }).ToArray();
    }

    private static DragableLoadedFile Row(string path)
    {
        var rows = Rows(path);
        return rows.FirstOrDefault(row => row.isActiveAndEnabled && row.gameObject.activeInHierarchy) ?? rows.FirstOrDefault();
    }

    private static DynamicDungeons.FileHandling.UI.CollapsibleHeader CatalogHeader(DragableLoadedFile row)
    {
        if (row == null || row.LoadedFile == null) return null;
        var panel = row.GetComponentInParent<DynamicDungeons.FileHandling.UI.LoadedFilesPanel>(true);
        if (panel == null) return null;
        var headers = panel.GetType().GetField("tagToCollapsibleHeader", Members);
        var dictionary = headers == null ? null : headers.GetValue(panel) as IDictionary;
        return dictionary == null || !dictionary.Contains(row.LoadedFile.Tag) ? null :
            dictionary[row.LoadedFile.Tag] as DynamicDungeons.FileHandling.UI.CollapsibleHeader;
    }

    private void CatalogProbe(string id, DragableLoadedFile row, ScrollRect viewport)
    {
        if (Time.realtimeSinceStartup < nextCatalogProbe) return;
        nextCatalogProbe = Time.realtimeSinceStartup + 1f;
        try
        {
            var optimizer = AppDomain.CurrentDomain.GetAssemblies().FirstOrDefault(a => a.GetName().Name == "DDOptimizer");
            Type texturePatch = optimizer == null ? null : optimizer.GetType("CatalogTexturePatch", false);
            Type thumbnailPatch = optimizer == null ? null : optimizer.GetType("ThumbnailPatch", false);
            Func<Type, string, string> read = (type, name) =>
            {
                if (type == null) return "missing";
                var property = type.GetProperty(name, BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
                if (property == null) return "missing";
                object value = property.GetValue(null, null);
                return value == null ? "null" : Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture);
            };
            LoadedVideoUrl video = row == null ? null : row.LoadedFile as LoadedVideoUrl;
            var matchingRows = row == null || row.LoadedFile == null ? Array.Empty<DragableLoadedFile>() : Rows(row.LoadedFile.Path);
            bool generated = Generated(row);
            bool visible = row != null && viewport != null && Visible(row, viewport);
            object previewState = null;
            if (texturePatch != null && video != null)
            {
                var assets = texturePatch.GetField("Assets", BindingFlags.Static | BindingFlags.NonPublic);
                var weak = assets == null ? null : assets.GetValue(null);
                if (weak != null)
                {
                    object[] args = { video, null };
                    if ((bool)weak.GetType().GetMethod("TryGetValue").Invoke(weak, args)) previewState = args[1];
                }
            }
            string stateText = "missing";
            if (previewState != null)
            {
                Type stateType = previewState.GetType();
                Func<string, string> field = name =>
                {
                    object value = stateType.GetField(name, Members)?.GetValue(previewState);
                    return value == null ? "0" : value is bool ? ((bool)value ? "1" : "0") :
                        Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture);
                };
                stateText = "deferred=" + field("Deferred") + ";waiting=" + field("Waiting") +
                    ";escaped=" + field("Escaped") + ";catalog=" + field("HasCatalogBinding") +
                    ";owned=" + field("Owned") + ";decoder=" + field("Decoder");
            }
            IntPtr foreground = GetForegroundWindow();
            uint foregroundPid = 0;
            if (foreground != IntPtr.Zero) GetWindowThreadProcessId(foreground, out foregroundPid);
            string line =
                $"\"utc\":\"{DateTime.UtcNow:O}\",\"id\":\"{id}\",\"focused\":{Application.isFocused.ToString().ToLowerInvariant()}," +
                $"\"nativeFocus\":{NativeFocusAgrees().ToString().ToLowerInvariant()},\"focusPid\":{foregroundPid},\"epoch\":{focusEpoch}," +
                $"\"row\":\"{(row == null ? "none" : "found")}\",\"rowActive\":{(row != null && row.isActiveAndEnabled ? 1 : 0)}," +
                $"\"rowMatches\":{matchingRows.Length},\"activeMatches\":{matchingRows.Count(candidate => candidate.isActiveAndEnabled && candidate.gameObject.activeInHierarchy)}," +
                $"\"visible\":{(visible ? 1 : 0)},\"generated\":{(generated ? 1 : 0)},\"video\":\"{(video == null ? "none" : "found")}\"," +
                $"\"prefab\":{(video != null && video.GetType().GetField("videoPlayerPrefab", Members)?.GetValue(video) != null ? 1 : 0)}," +
                $"\"textureActive\":\"{read(texturePatch, "Active")}\",\"textureFailure\":\"{read(texturePatch, "Failure")}\"," +
                $"\"installStage\":\"{read(texturePatch, "InstallStage")}\",\"deferred\":\"{read(texturePatch, "DeferredCount")}\"," +
                $"\"started\":\"{read(texturePatch, "Started")}\",\"completed\":\"{read(texturePatch, "Completed")}\"," +
                $"\"pending\":\"{read(texturePatch, "Pending")}\",\"waiting\":\"{read(texturePatch, "Waiting")}\"," +
                $"\"cancelled\":\"{read(texturePatch, "Cancelled")}\",\"failed\":\"{read(texturePatch, "Failed")}\"," +
                $"\"evicted\":\"{read(texturePatch, "Evicted")}\",\"cpu\":\"{read(thumbnailPatch, "IsEnabled")}\"," +
                $"\"decoder\":\"{read(thumbnailPatch, "DecoderEnabled")}\",\"state\":\"{stateText}\"";
            File.AppendAllText(Path.Combine(root, "catalog-probe.jsonl"), "{" + line + "}" + Environment.NewLine,
                new UTF8Encoding(false));
        }
        catch (Exception ex)
        {
            try { Write("catalog-probe-error", ex.GetType().Name); } catch { }
        }
    }

    private static bool Generated(DragableLoadedFile row) => row?.LoadedFile is LoadedVideoUrl video &&
        Thumbnail.GetValue(video) is Sprite sprite && sprite != null && sprite != (Sprite)Placeholder.GetValue(video);

    private static bool Visible(DragableLoadedFile row, ScrollRect scroll)
    {
        if (row == null || !row.isActiveAndEnabled) return false;
        RectTransform view = scroll.viewport != null ? scroll.viewport : (RectTransform)scroll.transform;
        var point = view.InverseTransformPoint(((RectTransform)row.transform).TransformPoint(((RectTransform)row.transform).rect.center));
        return view.rect.Contains(new Vector2(point.x, point.y));
    }

    private static bool CatalogViewport(ScrollRect view) =>
        view != null && view.isActiveAndEnabled && view.vertical && view.content != null &&
        view.content.rect.height > (view.viewport != null ? view.viewport.rect.height : ((RectTransform)view.transform).rect.height) + 1f;

    private string Manifest(SaveFileStorage storage)
    {
        var loader = Find<OpenFileHandler>().FirstOrDefault();
        var items = loader == null ? Array.Empty<LoadedFile>() :
            loader.LoadAllFromCache().Select(entry => entry.LoadedFile).Where(asset => asset != null).ToArray();
        using (var sha = new HMACSHA256(File.ReadAllBytes(Path.Combine(root, "manifest-key"))))
        using (var bytes = new MemoryStream())
        {
            using (var writer = new BinaryWriter(bytes, Encoding.UTF8, true))
            {
                writer.Write(UnityEngine.SceneManagement.SceneManager.GetActiveScene().buildIndex);
                writer.Write(OwnsCampaign(storage) ? "temporary-campaign" : "no-campaign");
                writer.Write(items.Length);
                foreach (var item in items.OrderBy(asset => asset.Path, StringComparer.Ordinal)
                    .ThenBy(asset => asset.LastModifiedTime.Ticks).ThenBy(asset => asset.GetType().FullName, StringComparer.Ordinal))
                {
                    string path = item.Path ?? "";
                    string ownedMedia = Path.Combine(root, "media") + Path.DirectorySeparatorChar;
                    bool testAsset = path.StartsWith(ownedMedia, StringComparison.OrdinalIgnoreCase);
                    writer.Write(testAsset ? Path.GetFileName(path) : path);
                    writer.Write(item.GetType().FullName);
                    writer.Write(testAsset ? new FileInfo(path).Length : item.LastModifiedTime.Ticks);
                }
            }
            string hash = BitConverter.ToString(sha.ComputeHash(bytes.ToArray())).Replace("-", "");
            return FormattableString.Invariant($"{hash} {items.Length} {items.Count(asset => asset is LoadedVideoUrl)} {items.Count(asset => asset is LoadedSprite)}");
        }
    }

    private static RectTransform Viewport(ScrollRect scroll) =>
        scroll.viewport != null ? scroll.viewport : (RectTransform)scroll.transform;

    private static float RowY(DragableLoadedFile row, ScrollRect scroll)
    {
        var rect = (RectTransform)row.transform;
        return Viewport(scroll).InverseTransformPoint(rect.TransformPoint(rect.rect.center)).y;
    }

    private static void ScrollTo(DragableLoadedFile row, ScrollRect scroll)
    {
        var view = Viewport(scroll);
        var corners = new Vector3[4];
        scroll.content.GetWorldCorners(corners);
        var heights = corners.Select(corner => view.InverseTransformPoint(corner).y).ToArray();
        float extent = heights.Max() - heights.Min() - view.rect.height;
        if (extent <= 0f) throw new InvalidOperationException("catalog-scroll-range");
        scroll.StopMovement();
        scroll.verticalNormalizedPosition = Mathf.Clamp01(
            scroll.verticalNormalizedPosition + (RowY(row, scroll) - view.rect.center.y) / extent);
        Canvas.ForceUpdateCanvases();
    }

    private string CampaignPath => Path.Combine(root, "scenario.ddstory");

    private bool OwnsCampaign(SaveFileStorage storage) => storage != null && storage.IsSaveFileOpen &&
        string.Equals(Path.GetFullPath(storage.OpenSaveFileFullPath), CampaignPath, StringComparison.OrdinalIgnoreCase);

    private IEnumerable OpenTestScene()
    {
        foreach (var frame in Wait("startup", () => Find<SaveFileStorage>().Length == 1 && Application.isFocused, 90f))
            yield return frame;
        var storage = Find<SaveFileStorage>().Single();
        stage = "create-temporary-campaign";
        if (storage.IsSaveFileOpen || Find<StoryMainUI>().Length != 0 || File.Exists(CampaignPath))
            throw new InvalidOperationException("unexpected-open-scene");
        storage.CreateSaveFileThenOpen(CampaignPath, CampaignData.DefaultCampaignData);
        foreach (var frame in Wait("campaign", () => OwnsCampaign(storage) && Find<StoryHeaderUI>().Length > 0 &&
            EventSystem.current != null)) yield return frame;
        Find<StoryHeaderUI>().OrderBy(x => x.IdInStoryMatrix.y).ThenBy(x => x.IdInStoryMatrix.x).First()
            .OnPointerClick(new PointerEventData(EventSystem.current) { pointerId = -1 });
        foreach (var frame in Wait("story", () => OwnsCampaign(storage) && Find<StoryMainUI>().Length == 1 &&
            Find<OpenFileHandler>().Length == 1 && Camera.main != null && Application.isFocused)) yield return frame;
        if (!File.Exists(Path.Combine(root, "permit"))) throw new InvalidOperationException("scenario-revoked");
    }

    private IEnumerator RunCatalog()
    {
        foreach (var frame in OpenTestScene()) yield return frame;
        var storage = Find<SaveFileStorage>().Single();
        Write("display", FormattableString.Invariant($"{Screen.width} {Screen.height} {Display.displays.Length}"));
        expectedFocus = Application.isFocused;
        Write("settings", FormattableString.Invariant($"{QualitySettings.vSyncCount} {Application.targetFrameRate} {(expectedFocus ? 1 : 0)}"));
        Step("startup-end");
        foreach (var frame in Wait("start-catalog", () => File.Exists(Path.Combine(root, "catalog")), 60f)) yield return frame;
        var ui = Find<StoryMainUI>().Single();
        if (!OwnsCampaign(storage)) throw new InvalidOperationException("temporary-scene-not-ready");
        Step("catalog-start");
        ui.OpenLibrary();
        var loader = Find<OpenFileHandler>().Single();
        string[] videos = Directory.GetFiles(Path.Combine(root, "media"), "*.mp4").OrderBy(path => path, StringComparer.Ordinal).ToArray();
        if (videos.Length != 48) throw new InvalidOperationException("missing-test-videos");
        int completed = 0;
        bool failed = false;
        foreach (var path in videos)
            loader.SelectLoading(path, false, (kind, asset) => { if (asset == null) failed = true; else completed++; }, "DDOptimizer fixture");
        foreach (var frame in Wait("catalog-import", () => failed || completed == videos.Length)) yield return frame;
        if (failed || !OwnsCampaign(storage)) throw new InvalidOperationException("temporary-catalog-import-failed");
        foreach (var frame in Wait("catalog-viewport", () => Find<DragableLoadedFile>().Any(row =>
            row.LoadedFile is LoadedVideoUrl && videos.Contains(row.LoadedFile.Path) &&
            CatalogViewport(row.GetComponentInParent<ScrollRect>())))) yield return frame;
        string initial = Manifest(storage);
        Write("catalog-manifest", initial);
        var candidates = Find<DragableLoadedFile>().Where(row =>
                row.LoadedFile is LoadedVideoUrl && videos.Contains(row.LoadedFile.Path))
            .GroupBy(row => row.GetComponentInParent<ScrollRect>())
            .Where(group => CatalogViewport(group.Key))
            .OrderByDescending(group => group.Count()).First();
        var viewport = candidates.Key;
        var rows = candidates.ToArray();
        float originalPosition = viewport.verticalNormalizedPosition;
        try
        {
            viewport.StopMovement();
            viewport.verticalNormalizedPosition = 1f;
            Canvas.ForceUpdateCanvases();
            DragableLoadedFile top = null;
            foreach (var frame in Wait("catalog-generated-preview", () =>
            {
                top = rows.Where(row => Visible(row, viewport))
                    .OrderBy(row => Path.GetFileName(row.LoadedFile.Path), StringComparer.Ordinal).FirstOrDefault();
                return top != null && Generated(top);
            }, 90f)) yield return frame;
            if (!OwnsCampaign(storage)) throw new InvalidOperationException("temporary-scene-changed");
            Step("catalog-ready");
            Write("catalog-scope", "catalog-scroll");
            using (var hmac = new HMACSHA256(File.ReadAllBytes(Path.Combine(root, "manifest-key"))))
            {
                string id = BitConverter.ToString(hmac.ComputeHash(Encoding.UTF8.GetBytes(Path.GetFileName(top.LoadedFile.Path)))).Replace("-", "");
                Write("catalog-viewport", FormattableString.Invariant($"{id} {rows.Length}"));
            }
            for (int cycle = 1; cycle <= 2; cycle++)
            {
                if (!Generated(top)) throw new InvalidOperationException("catalog-preview-missing");
                Step("scroll-away-" + cycle);
                var away = rows.Where(row => row != top && row != null && row.isActiveAndEnabled)
                    .OrderByDescending(row => Mathf.Abs(RowY(row, viewport) - RowY(top, viewport))).FirstOrDefault();
                if (away == null) throw new InvalidOperationException("catalog-away-row-missing");
                ScrollTo(away, viewport);
                foreach (var frame in Wait("scroll-away-visible", () => Visible(away, viewport) && !Visible(top, viewport), 20f))
                    yield return frame;
                foreach (var frame in Wait("scroll-away-generated", () => Generated(away), 65f)) yield return frame;
                float until = Time.realtimeSinceStartup + 10f;
                while (Time.realtimeSinceStartup < until) yield return null;
                if (!OwnsCampaign(storage) || !Visible(away, viewport) || Visible(top, viewport))
                    throw new InvalidOperationException("scroll-away-not-stable");
                bool released = !Generated(top);
                Step("offscreen-" + cycle);
                ScrollTo(top, viewport);
                foreach (var frame in Wait("scroll-return-generated", () => Visible(top, viewport) && Generated(top), 60f))
                    yield return frame;
                Write("cycle-" + cycle, released ? "1 1 1" : "1 0 1");
                Step("scroll-return-" + cycle);
            }
        }
        finally
        {
            if (viewport != null && OwnsCampaign(storage))
            {
                viewport.StopMovement();
                viewport.verticalNormalizedPosition = originalPosition;
            }
        }
        if (Manifest(storage) != initial) throw new InvalidOperationException("workload-changed");
        expectedFocus = Application.isFocused;
        Write("steady-focus", expectedFocus ? "1" : "0");
        Step("steady-ready");
        watchFocus = true;
    }

    private static bool ActualPlaceholder(PropVideo prop, int width, int height)
    {
        var renderer = FrameRenderer.GetValue(prop) as SpriteRenderer;
        Sprite sprite = renderer == null ? null : renderer.sprite;
        if (sprite == null || !renderer.gameObject.activeInHierarchy ||
            sprite != Thumbnail.GetValue(prop.LoadedAsset) as Sprite ||
            sprite == Placeholder.GetValue(prop.LoadedAsset) as Sprite) return false;
        Rect rect = sprite.rect;
        return sprite.texture != null && rect.width == width && rect.height == height &&
            sprite.bounds.size.x > 0 && sprite.bounds.size.y > 0;
    }

    private static bool HasAlphaGradient(Texture source)
    {
        if (source == null) return false;
        var target = RenderTexture.GetTemporary(32, 8, 0, RenderTextureFormat.ARGB32);
        var pixels = new Texture2D(32, 8, TextureFormat.RGBA32, false);
        var previous = RenderTexture.active;
        try
        {
            Graphics.Blit(source, target);
            RenderTexture.active = target;
            pixels.ReadPixels(new Rect(0, 0, 32, 8), 0, 0);
            var alpha = pixels.GetPixels32().Select(pixel => (int)pixel.a).ToArray();
            return alpha.Min() < 48 && alpha.Max() > 207 && alpha.Any(value => value > 80 && value < 176);
        }
        finally
        {
            RenderTexture.active = previous;
            Destroy(pixels);
            RenderTexture.ReleaseTemporary(target);
        }
    }

    private IEnumerator RunSynthetic()
    {
        foreach (var frame in OpenTestScene()) yield return frame;
        QualitySettings.vSyncCount = 1;
        Application.targetFrameRate = -1;
        var ui = Find<StoryMainUI>().Single();
        ui.OpenLibrary();
        var loader = Find<OpenFileHandler>().Single();
        var files = Directory.GetFiles(Path.Combine(root, "media")).OrderBy(p => p, StringComparer.Ordinal).ToArray();
        if (files.Length != 50 || Find<DragableLoadedFile>().Any(row => row.LoadedFile is LoadedVideoUrl))
            throw new InvalidOperationException("unexpected-library");
        Write("display", FormattableString.Invariant($"{Screen.width} {Screen.height} {Display.displays.Length}"));
        Step("startup-end");
        foreach (var frame in Wait("start-import", () => File.Exists(Path.Combine(root, "import")), 60f)) yield return frame;
        Step("import-start");
        int completed = 0;
        bool error = false;
        foreach (string file in files)
        {
            loader.SelectLoading(file, false, (kind, asset) => { if (asset == null) error = true; else completed++; }, "DDOptimizer fixture");
        }
        var videos = files.Where(p => p.EndsWith(".mp4", StringComparison.OrdinalIgnoreCase)).ToArray();
        foreach (var frame in Wait("import-callbacks", () => error || (completed == files.Length && Row(videos[0]) != null))) yield return frame;
        if (error) throw new InvalidOperationException("import-callback");
        Step("import-end");
        var first = Row(videos[0]);
        var scroll = first.GetComponentInParent<ScrollRect>(true);
        if (scroll == null || !Application.isFocused) throw new InvalidOperationException("catalog-viewport");
        foreach (var frame in Wait("catalog-active", () => scroll.isActiveAndEnabled && first.isActiveAndEnabled)) yield return frame;
        scroll.verticalNormalizedPosition = 1f;
        Canvas.ForceUpdateCanvases();
        var pointer = new PointerEventData(EventSystem.current)
        {
            pointerId = -1,
            position = new Vector2(Screen.width * 0.4f, Screen.height * 0.5f),
            delta = new Vector2(16f, 0f)
        };
        first.OnBeginDrag(pointer);
        first.OnDrag(pointer);
        first.OnEndDrag(pointer);
        PropVideo prop = null;
        foreach (var frame in Wait("drag-scene-prop", () =>
        {
            prop = Find<PropVideo>().FirstOrDefault(p => p.LoadedAsset != null && p.LoadedAsset.Path == videos[0]);
            return prop != null;
        })) yield return frame;
        foreach (var frame in Wait("first-frame-or-playback", () => ActualPlaceholder(prop, 960, 540) ||
            (bool)VideoReady.GetValue(prop))) yield return frame;
        Write("first-frame-evidence", ActualPlaceholder(prop, 960, 540) ? "generated-placeholder" : "not-observed");
        Step("first-frame");
        foreach (var frame in Wait("video-ready", () => (bool)VideoReady.GetValue(prop) && prop.PlaybackLength > 0)) yield return frame;
        if (prop.Resolution.x != 960 || prop.Resolution.y != 540) throw new InvalidOperationException("video-geometry");
        prop.IsPlaying.Value = true;
        float startTime = prop.PlaybackTime;
        foreach (var frame in Wait("playback", () => Mathf.Abs(prop.PlaybackTime - startTime) > 0.1f)) yield return frame;
        prop.IsPlaying.Value = false;
        Step("playback");

        string alphaPath = files.Single(path => path.EndsWith(".webm", StringComparison.OrdinalIgnoreCase));
        LoadedVideoUrl alphaAsset = null;
        foreach (var frame in Wait("alpha-asset", () =>
        {
            alphaAsset = loader.LoadAllFromCache().Select(entry => entry.LoadedFile).OfType<LoadedVideoUrl>()
                .FirstOrDefault(asset => asset.Path == alphaPath);
            return alphaAsset != null;
        })) yield return frame;
        alphaAsset.CreateProp(Camera.main.transform.position + Camera.main.transform.forward * 10f);
        PropVideo alphaProp = null;
        foreach (var frame in Wait("alpha-scene-playback", () =>
        {
            alphaProp = Find<PropVideo>().FirstOrDefault(video => ReferenceEquals(video.LoadedAsset, alphaAsset));
            return alphaProp != null && (bool)VideoReady.GetValue(alphaProp) && alphaProp.PlaybackLength > 0;
        })) yield return frame;
        if (alphaProp.Resolution.x != 640 || alphaProp.Resolution.y != 360) throw new InvalidOperationException("alpha-geometry");
        alphaProp.IsPlaying.Value = true;
        startTime = alphaProp.PlaybackTime;
        foreach (var frame in Wait("alpha-playback", () => Mathf.Abs(alphaProp.PlaybackTime - startTime) > 0.1f)) yield return frame;
        alphaProp.IsPlaying.Value = false;
        Step("alpha-playback");
        foreach (var frame in Wait("alpha-thumbnail", () => Thumbnail.GetValue(alphaAsset) is Sprite sprite && sprite != null &&
            sprite != Placeholder.GetValue(alphaAsset) as Sprite)) yield return frame;
        if (!HasAlphaGradient(((Sprite)Thumbnail.GetValue(alphaAsset)).texture)) throw new InvalidOperationException("alpha-thumbnail-pixels");
        Step("alpha-thumbnail");
        ui.OpenLibrary();
        scroll.verticalNormalizedPosition = 1f;
        Canvas.ForceUpdateCanvases();
        DragableLoadedFile top = null;
        foreach (var frame in Wait("visible-preview", () =>
        {
            top = videos.Skip(1).Select(Row).FirstOrDefault(row => Visible(row, scroll) && Generated(row));
            return top != null;
        })) yield return frame;
        scroll.verticalNormalizedPosition = 0f;
        Canvas.ForceUpdateCanvases();
        foreach (var frame in Wait("scroll-bottom", () => !Visible(top, scroll) &&
            videos.Reverse().Take(8).Select(Row).Any(row => Visible(row, scroll) && Generated(row)))) yield return frame;
        float hold = Time.realtimeSinceStartup + 10f;
        foreach (var frame in Wait("offscreen", () => Time.realtimeSinceStartup >= hold)) yield return frame;
        Write("offscreen-preview", Generated(top) ? "resident" : "released");
        scroll.verticalNormalizedPosition = 1f;
        Canvas.ForceUpdateCanvases();
        foreach (var frame in Wait("scroll-return", () => Visible(top, scroll) && Generated(top))) yield return frame;
        Step("scroll-return");
        // Re-import the same unplaced test video via the original catalog handler.
        string repeat = videos[videos.Length - 1];
        var old = Row(repeat);
        if (old == null) throw new InvalidOperationException("reimport-missing-row");
        var previous = old.LoadedFile;
        var menu = Find<HoverMouseMenu>().Single();
        menu.TempLoaded = old;
        typeof(HoverMouseMenu).GetMethod("DeleteUserAsset", Members).Invoke(menu, null);
        foreach (var frame in Wait("remove-test-row", () => old == null)) yield return frame;
        if (!File.Exists(repeat)) throw new InvalidOperationException("test-source-was-removed");
        completed = 0;
        loader.SelectLoading(repeat, false, (kind, asset) => { if (asset != null && !ReferenceEquals(asset, previous)) completed++; }, "DDOptimizer fixture");
        foreach (var frame in Wait("reimport", () => completed == 1 && Row(repeat) != null && !ReferenceEquals(Row(repeat).LoadedFile, previous)))
            yield return frame;
        Step("reimport");
        if (!Application.isFocused) throw new InvalidOperationException("focus-lost");
        Step("steady-ready");
    }
}
