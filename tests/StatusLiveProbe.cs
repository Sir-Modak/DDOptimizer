using System;
using System.Collections;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using BepInEx;
using HarmonyLib;
using DynamicDungeons.Campaigns;
using DynamicDungeons.MainMenu;
using DynamicDungeons.MultiWindowSystem;
using DynamicDungeons.SaveLoadSystem;
using DynamicDungeons.SaveLoadSystem.SceneHandling;
using UnityEngine;
using UnityEngine.EventSystems;
using UIMisc;

[BepInPlugin("org.ddoptimizer.statuslive", "DDOptimizer 0.2.5 live acceptance probe", "0.2.5")]
[BepInDependency("org.ddoptimizer.core", BepInDependency.DependencyFlags.HardDependency)]
internal sealed class StatusLiveProbe : BaseUnityPlugin
{
    private static readonly BindingFlags InstanceMembers = BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance;
    private static readonly BindingFlags StaticMembers = BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static;
    private static StatusLiveProbe current;

    private string root;
    private string stage = "boot";
    private IEnumerator scenario;
    private Harmony harmony;
    private Type overlayType;
    private PropertyInfo overlayAvailable;
    private FieldInfo overlayEnabled;
    private FieldInfo overlayText;
    private FieldInfo overlayState;
    private bool eligiblePending;
    private int trueCalls;
    private int falseCalls;
    private int eligibleCalls;
    private int renderedCalls;
    private string lastText = "";
    private string phase = "boot";

    private string CampaignPath { get { return Path.Combine(root, "status-live.ddstory"); } }

    private void Awake()
    {
        string[] args = Environment.GetCommandLineArgs();
        int index = Array.IndexOf(args, "-ddoptimizer-status-live");
        Guid token;
        if (index < 0 || index + 1 >= args.Length || !Guid.TryParseExact(args[index + 1], "N", out token)) return;
        root = Path.Combine(Path.GetTempPath(), "ddoptimizer-status-live-" + args[index + 1]);
        string permit = Path.Combine(root, "permit");
        if (!File.Exists(permit) || File.ReadAllText(permit) != "status-live-025") { root = null; return; }

        try
        {
            using (var process = System.Diagnostics.Process.GetCurrentProcess()) Write("pid", process.Id.ToString());
            BindOverlayObserver();
            current = this;
            scenario = Run();
        }
        catch (Exception ex)
        {
            Fail(ex);
        }
    }

    private void Update()
    {
        if (root == null) return;
        if (File.Exists(Path.Combine(root, "quit")))
        {
            try { Write("quit-accepted", "native-force-quit"); } catch { }
            scenario = null;
            try { ConfirmExitOnApplication.ForceQuit(); } catch { try { Application.Quit(); } catch { } }
            return;
        }
        if (scenario == null) return;
        try
        {
            if (!scenario.MoveNext()) scenario = null;
        }
        catch (Exception ex)
        {
            Fail(ex);
        }
    }

    private void OnDestroy()
    {
        current = null;
        if (harmony != null)
        {
            try { harmony.UnpatchSelf(); } catch { }
            harmony = null;
        }
    }

    private void BindOverlayObserver()
    {
        Assembly core = AppDomain.CurrentDomain.GetAssemblies().FirstOrDefault(a => a.GetName().Name == "DDOptimizer");
        if (core == null) throw new InvalidOperationException("core-assembly");
        overlayType = core.GetType("StatusOverlay", false);
        if (overlayType == null) throw new InvalidOperationException("overlay-type");
        MethodInfo draw = overlayType.GetMethod("Draw", InstanceMembers, null, new[] { typeof(bool) }, null);
        overlayAvailable = overlayType.GetProperty("Available", InstanceMembers);
        overlayEnabled = overlayType.GetField("enabled", InstanceMembers);
        overlayText = overlayType.GetField("text", InstanceMembers);
        overlayState = overlayType.GetField("state", InstanceMembers);
        if (draw == null || overlayAvailable == null || overlayEnabled == null || overlayText == null || overlayState == null)
            throw new InvalidOperationException("overlay-contract");

        MethodInfo prefix = typeof(StatusLiveProbe).GetMethod("OverlayDrawPrefix", StaticMembers);
        MethodInfo postfix = typeof(StatusLiveProbe).GetMethod("OverlayDrawPostfix", StaticMembers);
        harmony = new Harmony("org.ddoptimizer.statuslive.overlay");
        harmony.Patch(draw, new HarmonyMethod(prefix), new HarmonyMethod(postfix));
    }

    private static void OverlayDrawPrefix(object __instance, bool mainMenu)
    {
        if (current != null) current.ObservePrefix(__instance, mainMenu);
    }

    private static void OverlayDrawPostfix(object __instance, bool mainMenu)
    {
        if (current != null) current.ObservePostfix(__instance, mainMenu);
    }

    private void ObservePrefix(object overlay, bool mainMenu)
    {
        eligiblePending = false;
        if (mainMenu) trueCalls++; else falseCalls++;
        if (!mainMenu || phase == "boot") return;
        try
        {
            bool available = Convert.ToBoolean(overlayAvailable.GetValue(overlay, null));
            string text = overlayText.GetValue(overlay) as string;
            Event evt = Event.current;
            if (!available || String.IsNullOrEmpty(text) || evt == null || evt.displayIndex != 0 || evt.type != EventType.Repaint ||
                Screen.width < 240 || Screen.height < 80) return;
            eligibleCalls++;
            eligiblePending = true;
            lastText = text;
        }
        catch { eligiblePending = false; }
    }

    private void ObservePostfix(object overlay, bool mainMenu)
    {
        if (!eligiblePending) return;
        eligiblePending = false;
        try
        {
            bool enabled = Convert.ToBoolean(overlayEnabled.GetValue(overlay));
            if (enabled) renderedCalls++;
        }
        catch { }
    }

    private IEnumerator Run()
    {
        stage = "menu-before";
        BeginPhase("menu-before");
        foreach (object frame in Wait("menu-ready", MainMenuReady, 90f)) yield return frame;
        AssertFiveActive();
        foreach (object frame in Wait("menu-badge", () => renderedCalls >= 2 && lastText.IndexOf("(5/5)", StringComparison.Ordinal) >= 0, 30f)) yield return frame;
        AssertUserBadge();
        Write("features", "1 1 1 1 1");
        Write("badge-contract", "pass");
        Write("menu-before", PhaseSnapshot());

        stage = "editor";
        SaveFileStorage storage = Find<SaveFileStorage>().Single();
        if (storage.IsSaveFileOpen || Find<StoryMainUI>().Length != 0 || File.Exists(CampaignPath))
            throw new InvalidOperationException("unexpected-open-scene");
        BeginPhase("editor-transition");
        storage.CreateSaveFileThenOpen(CampaignPath, CampaignData.DefaultCampaignData);
        foreach (object frame in Wait("campaign", () => storage.IsSaveFileOpen && Find<StoryHeaderUI>().Length > 0 && EventSystem.current != null, 60f)) yield return frame;
        Find<StoryHeaderUI>().OrderBy(x => x.IdInStoryMatrix.y).ThenBy(x => x.IdInStoryMatrix.x).First()
            .OnPointerClick(new PointerEventData(EventSystem.current) { pointerId = -1 });
        foreach (object frame in Wait("story", () => Find<StoryMainUI>().Length == 1 && Find<DDSceneManager>().Length == 1 &&
            Find<DDSceneManager>()[0].IsCurrentSceneStory && !Find<DDSceneManager>()[0].IsTransitioningToStory, 60f)) yield return frame;
        BeginPhase("editor");
        foreach (object frame in ObserveNoBadge(2.0f)) yield return frame;
        Write("editor", PhaseSnapshot());

        stage = "player-output";
        MultiWindow[] windows = Find<MultiWindow>();
        if (windows.Length != 1) throw new InvalidOperationException("multiwindow-count");
        MultiWindow window = windows[0];
        BeginPhase("player-output");
        MethodInfo show = typeof(MultiWindow).GetMethod("ProjectWindow", InstanceMembers, null, Type.EmptyTypes, null);
        MethodInfo hide = typeof(MultiWindow).GetMethod("HideProjectedWindow", InstanceMembers, null, Type.EmptyTypes, null);
        if (show == null || hide == null) throw new InvalidOperationException("multiwindow-contract");
        // Reproduce DD's real caller contract. ProjectWindow starts ShowWindow()
        // and sets IsPlayerWindowShown=true; ShowWindow alone never sets that property.
        show.Invoke(window, null);
        foreach (object frame in Wait("player-window", () => PlayerWindowShown(window) && NativePlayerWindowShown(), 30f)) yield return frame;
        foreach (object frame in ObserveNoBadge(2.0f)) yield return frame;
        Write("player-output", PhaseSnapshot() + " shown=1 displays=" + Display.displays.Length);
        hide.Invoke(window, null);
        foreach (object frame in Wait("player-window-hide", () => !PlayerWindowShown(window) && !NativePlayerWindowShown(), 30f)) yield return frame;

        stage = "return-menu";
        DDSceneManager manager = Find<DDSceneManager>().Single();
        manager.ReturnFromStoryToCampaign();
        foreach (object frame in Wait("campaign-return", () => Find<DDSceneManager>().Length == 1 && Find<DDSceneManager>()[0].IsCurrentSceneCampaign && Find<StoryMainUI>().Length == 0, 60f)) yield return frame;
        manager = Find<DDSceneManager>().Single();
        BeginPhase("menu-return");
        manager.TransitionToMainMenu();
        foreach (object frame in Wait("main-menu-return", MainMenuReady, 60f)) yield return frame;
        AssertFiveActive();
        foreach (object frame in Wait("menu-return-badge", () => renderedCalls >= 2 && lastText.IndexOf("(5/5)", StringComparison.Ordinal) >= 0, 30f)) yield return frame;
        AssertUserBadge();
        Write("menu-return", PhaseSnapshot());
        Write("done", "pass");
        stage = "complete";
        scenario = null;
        ConfirmExitOnApplication.ForceQuit();
    }

    private IEnumerable ObserveNoBadge(float seconds)
    {
        float deadline = Time.realtimeSinceStartup + seconds;
        while (Time.realtimeSinceStartup < deadline) yield return null;
        if (trueCalls != 0 || renderedCalls != 0 || falseCalls == 0) throw new InvalidOperationException("badge-leak-" + phase);
    }

    private void AssertFiveActive()
    {
        Assembly core = AppDomain.CurrentDomain.GetAssemblies().First(a => a.GetName().Name == "DDOptimizer");
        bool cpu = StaticBool(core, "ThumbnailPatch", "IsEnabled");
        bool decoder = StaticBool(core, "ThumbnailPatch", "DecoderEnabled");
        bool direct = StaticBool(core, "ThumbnailPatch", "DirectEnabled");
        bool layout = StaticBool(core, "CatalogLayoutPatch", "Active");
        bool lazy = StaticBool(core, "CatalogTexturePatch", "Active");
        if (!(cpu && decoder && direct && layout && lazy)) throw new InvalidOperationException("five-active");

        Type optimizerType = core.GetType("DDOptimizer", true);
        UnityEngine.Object[] optimizers = UnityEngine.Object.FindObjectsOfType(optimizerType);
        if (optimizers == null || optimizers.Length != 1) throw new InvalidOperationException("optimizer-instance");
        object compatibility = optimizerType.GetField("compatibility", InstanceMembers).GetValue(optimizers[0]);
        if (compatibility == null || !Convert.ToBoolean(compatibility.GetType().GetField("Supported", InstanceMembers).GetValue(compatibility)))
            throw new InvalidOperationException("compatibility-supported");
        object overlay = optimizerType.GetField("statusOverlay", InstanceMembers).GetValue(optimizers[0]);
        if (overlay == null || overlayState.GetValue(overlay).ToString() != "Active") throw new InvalidOperationException("status-active");
    }

    private static bool StaticBool(Assembly assembly, string typeName, string propertyName)
    {
        Type type = assembly.GetType(typeName, true);
        PropertyInfo property = type.GetProperty(propertyName, StaticMembers);
        if (property == null) throw new MissingMemberException(typeName, propertyName);
        return Convert.ToBoolean(property.GetValue(null, null));
    }

    private static bool PlayerWindowShown(MultiWindow window)
    {
        PropertyInfo property = typeof(MultiWindow).GetProperty("IsPlayerWindowShown", InstanceMembers);
        object reactive = property == null ? null : property.GetValue(window, null);
        if (reactive == null) return false;
        PropertyInfo value = reactive.GetType().GetProperty("Value", InstanceMembers);
        return value != null && Convert.ToBoolean(value.GetValue(reactive, null));
    }

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int maxCount);

    private static bool NativePlayerWindowShown()
    {
        uint ownPid;
        using (var process = System.Diagnostics.Process.GetCurrentProcess()) ownPid = (uint)process.Id;
        bool found = false;
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
        {
            uint pid;
            if (GetWindowThreadProcessId(hWnd, out pid) == 0 || pid != ownPid) return true;
            StringBuilder title = new StringBuilder(128);
            if (GetWindowText(hWnd, title, title.Capacity) <= 0) return true;
            if (!String.Equals(title.ToString(), "Dynamic Dungeon Player", StringComparison.Ordinal)) return true;
            found = true;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    private void AssertUserBadge()
    {
        const string expected = "DDOptimizer 0.2.5 — РАБОТАЕТ (5/5)";
        if (!String.Equals(lastText, expected, StringComparison.Ordinal) ||
            lastText.IndexOf('\n') >= 0 || lastText.IndexOf('\r') >= 0)
            throw new InvalidOperationException("user-badge-contract");
    }

    private static bool MainMenuReady()
    {
        CampaignLoader[] loaders = Find<CampaignLoader>();
        return loaders.Length == 1 && loaders[0].isActiveAndEnabled && loaders[0].gameObject != null && loaders[0].gameObject.activeInHierarchy;
    }

    private void BeginPhase(string name)
    {
        phase = name;
        trueCalls = falseCalls = eligibleCalls = renderedCalls = 0;
        lastText = "";
        eligiblePending = false;
    }

    private string PhaseSnapshot()
    {
        return "true=" + trueCalls + " false=" + falseCalls + " eligible=" + eligibleCalls + " rendered=" + renderedCalls +
            " active=" + (lastText.IndexOf("(5/5)", StringComparison.Ordinal) >= 0 ? "1" : "0");
    }

    private IEnumerable Wait(string name, Func<bool> test, float timeout)
    {
        stage = name;
        float deadline = Time.realtimeSinceStartup + timeout;
        while (!test())
        {
            if (Time.realtimeSinceStartup >= deadline) throw new TimeoutException(name);
            yield return null;
        }
    }

    private static T[] Find<T>() where T : UnityEngine.Object
    {
        return UnityEngine.Object.FindObjectsByType<T>(FindObjectsInactive.Exclude, FindObjectsSortMode.None);
    }

    private void Write(string name, string value)
    {
        string path = Path.Combine(root, name);
        File.WriteAllText(path + ".tmp", value);
        if (File.Exists(path)) File.Delete(path);
        File.Move(path + ".tmp", path);
    }

    private void Fail(Exception ex)
    {
        try { Write("error", stage + "-" + ex.GetType().Name); } catch { }
        scenario = null;
        try { ConfirmExitOnApplication.ForceQuit(); } catch { try { Application.Quit(); } catch { } }
    }
}
