using System;
using System.Collections;
using System.IO;
using System.Linq;
using System.Reflection;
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
internal sealed class EditorScenario : BaseUnityPlugin
{
    private string root, stage = "boot";
    private bool quitRequested;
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
        if (!File.Exists(Path.Combine(root, "permit"))) { root = null; return; }
        using (var process = System.Diagnostics.Process.GetCurrentProcess()) Write("pid", process.Id.ToString());
        scenario = Run();
    }

    private void Update()
    {
        if (root == null) return;
        if (!quitRequested && File.Exists(Path.Combine(root, "quit")))
        {
            quitRequested = true;
            enabled = false;
            Application.Quit();
            return;
        }
        if (scenario == null) return;
        try
        {
            if (!scenario.MoveNext()) scenario = null;
        }
        catch (Exception ex)
        {
            Logger.LogWarning("Automated scenario failed at " + stage + ": " + ex);
            Write("error", stage + "-" + ex.GetType().Name);
            scenario = null;
        }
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
        using (var process = System.Diagnostics.Process.GetCurrentProcess())
        {
            Write(name + "-stats", FormattableString.Invariant(
                $"{process.TotalProcessorTime.TotalSeconds:R} {process.PrivateMemorySize64} {process.WorkingSet64}"));
        }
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

    private static DragableLoadedFile Row(string path) =>
        UnityEngine.Object.FindObjectsByType<DragableLoadedFile>(FindObjectsInactive.Include, FindObjectsSortMode.None)
        .FirstOrDefault(row => row.LoadedFile != null && row.LoadedFile.Path == path);

    private static bool Generated(DragableLoadedFile row) => row?.LoadedFile is LoadedVideoUrl video &&
        Thumbnail.GetValue(video) is Sprite sprite && sprite != null && sprite != (Sprite)Placeholder.GetValue(video);

    private static bool Visible(DragableLoadedFile row, ScrollRect scroll)
    {
        if (row == null || !row.isActiveAndEnabled) return false;
        RectTransform view = scroll.viewport != null ? scroll.viewport : (RectTransform)scroll.transform;
        var point = view.InverseTransformPoint(((RectTransform)row.transform).TransformPoint(((RectTransform)row.transform).rect.center));
        return view.rect.Contains(new Vector2(point.x, point.y));
    }

    private IEnumerator Run()
    {
        foreach (var frame in Wait("startup", () => Find<SaveFileStorage>().Length == 1 && Application.isFocused, 90f)) yield return frame;
        var storage = Find<SaveFileStorage>().Single();
        if (storage.IsSaveFileOpen) throw new InvalidOperationException("unexpected-open-scene");
        storage.CreateSaveFileThenOpen(Path.Combine(root, "scenario.ddstory"), CampaignData.DefaultCampaignData);
        foreach (var frame in Wait("campaign", () => Find<StoryHeaderUI>().Length > 0 && EventSystem.current != null)) yield return frame;
        Find<StoryHeaderUI>().OrderBy(x => x.IdInStoryMatrix.y).ThenBy(x => x.IdInStoryMatrix.x).First()
            .OnPointerClick(new PointerEventData(EventSystem.current) { pointerId = -1 });
        foreach (var frame in Wait("story", () => Find<StoryMainUI>().Length == 1 && Find<OpenFileHandler>().Length == 1 &&
            Camera.main != null && Application.isFocused)) yield return frame;
        if (!File.Exists(Path.Combine(root, "permit"))) throw new InvalidOperationException("scenario-revoked");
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
        foreach (var frame in Wait("first-frame", () => (bool)VideoReady.GetValue(prop) ||
            (FrameRenderer.GetValue(prop) is SpriteRenderer preview && preview != null && preview.sprite != null))) yield return frame;
        Step("first-frame");
        foreach (var frame in Wait("video-ready", () => (bool)VideoReady.GetValue(prop) && prop.PlaybackLength > 0)) yield return frame;
        prop.IsPlaying.Value = true;
        foreach (var frame in Wait("playback", () => prop.PlaybackTime > 0.1f)) yield return frame;
        prop.IsPlaying.Value = false;
        Step("playback");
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
