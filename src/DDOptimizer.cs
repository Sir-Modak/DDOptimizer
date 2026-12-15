using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Threading;
using BepInEx;
using HarmonyLib;
using UnityEngine;

[assembly: AssemblyVersion("0.2.6.0")]

[BepInPlugin(Id, "DD Optimizer", Version)]
public sealed class DDOptimizer : BaseUnityPlugin
{
    internal const string Id = "org.ddoptimizer.core";
    private const string Version = "0.2.6";
    private const string GameHash = CompatibilityGate.GameSHA256;
    private static DDOptimizer measurement;
    private Harmony harmony, layoutHarmony, lazyHarmony, importHarmony, staticHarmony;
    private string layoutState = "disabled", lazyState = "disabled", allocationState = "disabled";
    private bool quitting, report, fpsChanged, vsyncChanged, previews, decoders;
    private int pid, previousFps, previousVsync, appliedFps;
    private string pluginHash, gameHash, patchState = "disabled";
    private float nextReport;
    private readonly Stopwatch frameTimer = Stopwatch.StartNew();
    private SessionMonitor sessionMonitor;
    private StatusOverlay statusOverlay;
    private MainMenuGate menuGate;
    private CompatibilityResult compatibility;
    private bool generalEnabled, requestedPreviews, requestedDecoders, requestedDirect, requestedLayout, requestedLazy, requestedStatic;
    private bool initializationFailed, controlMode, trialMode;
    private BepInEx.Configuration.ConfigEntry<bool> staticConfig;
    private float nextStatusRefresh;
    private double lastFrameTime;
    private int lastFrameCount;

    private void Awake()
    {
        bool enabled = Config.Bind("General", "Enabled", true, "Enable optimizations.").Value;
        bool trial = Environment.GetCommandLineArgs().Contains("-ddoptimizer-trial", StringComparer.Ordinal);
        trialMode = trial;
        generalEnabled = enabled;
        // Status state is always maintained, but the renderer is visible only
        // while MainMenuGate proves the real DD main menu. Keeping the status
        // out of BepInEx config preserves byte-exact 0.2.0 config rollback.
        statusOverlay = new StatusOverlay(true);
        previews = Feature("Thumbnails", "ExperimentalReleaseCpuCopy", trial, "-ddoptimizer-no-cpu-copy");
        decoders = Feature("Thumbnails", "ExperimentalReleasePooledDecoder", trial, "-ddoptimizer-no-decoder");
        bool direct = Feature("Thumbnails", "ExperimentalDirectAllocation", trial, "-ddoptimizer-no-direct");
        bool layout = Feature("Catalog", "ExperimentalDeferredLayout", trial, "-ddoptimizer-no-layout");
        bool lazy = Feature("Catalog", "ExperimentalLazyVideoThumbnails", trial, "-ddoptimizer-no-lazy");
        requestedPreviews = previews;
        requestedDecoders = decoders;
        requestedDirect = direct;
        requestedLayout = layout;
        requestedLazy = lazy;
        staticConfig = Config.Bind("StaticTextures", "ReleaseStockCpuCopy", false, "Release CPU copies of seven verified stock backgrounds. Disable stops future releases; restart restores CPU copies and is required to enable.");
        requestedStatic = staticConfig.Value && !trial;
        int edge = Math.Max(128, Math.Min(4096, Config.Bind("Thumbnails", "MinimumEdgeToReleaseCpuCopy", 512,
            "Minimum long edge of a video preview eligible for CPU-copy release.").Value));
        int fps = Config.Bind("Performance", "MaxFPS", 0, "FPS cap when VSync is off. Set 0 to disable.").Value;
        bool overrideVsync = Config.Bind("Performance", "OverrideVSync", false, "Opt in to replacing VSync with the FPS cap.").Value;
        report = Config.Bind("Diagnostics", "Enabled", false, "Write structured local benchmark markers.").Value || trial;
        bool control = Environment.GetCommandLineArgs().Contains("-ddoptimizer-control", StringComparer.Ordinal);
        controlMode = control;
        if (control)
        {
            enabled = previews = decoders = direct = layout = lazy = false;
            report = true;
        }
        if (trial || control) fps = 0;
        try
        {
            Assembly game = AppDomain.CurrentDomain.GetAssemblies().FirstOrDefault(a => a.GetName().Name == "Assembly-CSharp")
                ?? Assembly.Load("Assembly-CSharp");
            gameHash = HashFile(game.Location);
            menuGate = new MainMenuGate(game);
            if (report)
            {
                pluginHash = HashFile(typeof(DDOptimizer).Assembly.Location);
                using (Process process = Process.GetCurrentProcess()) pid = process.Id;
            }
            string coreHash = HashAssembly(typeof(Application).Assembly);
            string videoHash = HashAssembly(typeof(UnityEngine.Video.VideoPlayer).Assembly);
            string unityUiHash = HashAssembly(typeof(UnityEngine.UI.Image).Assembly);
            string uiModuleHash = HashAssembly(typeof(Canvas).Assembly);
            string bepInExHash = HashAssembly(typeof(BaseUnityPlugin).Assembly);
            string harmonyHash = HashAssembly(typeof(Harmony).Assembly);
            compatibility = CompatibilityGate.Evaluate(gameHash, Application.unityVersion, Application.dataPath,
                typeof(DDOptimizer).Assembly.Location, coreHash, videoHash, unityUiHash, uiModuleHash, bepInExHash, harmonyHash);
            if (!compatibility.Supported)
            {
                patchState = "unsupported";
                report = false;
                Logger.LogWarning("DDOptimizer compatibility rejected: " + compatibility.Reason + ". " + compatibility.Detail);
                SetUserStatus(OptimizerUserState.Unsupported,
                    "DDOptimizer " + Version + " — НЕ РАБОТАЕТ",
                    compatibility.Detail + " Оптимизации не применены.");
                return;
            }
            if (control || trial) CatalogTexturePatch.ConfigureImportFingerprint(Environment.GetCommandLineArgs());
            if (report)
            {
                // Identical diagnostic observer in both arms. No callback changes
                // in ordinary release use when diagnostics are disabled.
                importHarmony = new Harmony(Id + ".imports");
                try { CatalogTexturePatch.InstallImportObserver(importHarmony, game); }
                catch (Exception)
                {
                    importHarmony.UnpatchSelf();
                    importHarmony = null;
                    Logger.LogWarning("Native import observation rejected.");
                }
            }
            if (control)
            {
                SetUserStatus(OptimizerUserState.Disabled,
                    "DDOptimizer " + Version + " — КОНТРОЛЬНЫЙ РЕЖИМ",
                    "Оптимизации намеренно отключены.");
                return;
            }
            if (!enabled && !trial)
            {
                SetUserStatus(OptimizerUserState.Disabled,
                    "DDOptimizer " + Version + " — ОТКЛЮЧЁН",
                    "General.Enabled = false.");
                return;
            }
            bool thumbnailTrackingReady = !lazy;
            if (previews || decoders || direct || lazy)
            {
                bool installed = false;
                ThumbnailInstallAttempt actual = default(ThumbnailInstallAttempt);
                foreach (ThumbnailInstallAttempt attempt in ThumbnailInstallPlan.Build(previews, decoders, direct, lazy))
                {
                    if (!TryInstallThumbnailGroup(game, edge, attempt.CpuCopy, attempt.Decoder, attempt.Direct, attempt.Track))
                        continue;
                    installed = true;
                    actual = attempt;
                    break;
                }

                if (installed)
                {
                    thumbnailTrackingReady = !lazy || actual.Track;
                    patchState = previews || decoders
                        ? (ThumbnailPatch.IsEnabled || ThumbnailPatch.DecoderEnabled ? "active" : "rejected")
                        : "disabled";
                    if (decoders && !actual.Decoder)
                        Logger.LogWarning("Pooled decoder release rejected by its address guard; other compatible thumbnail functions remain eligible.");
                    if (direct) allocationState = ThumbnailPatch.DirectEnabled ? "active" : "rejected";
                    if (lazy && !actual.Track)
                    {
                        lazyState = "rejected";
                        Logger.LogWarning("Lazy-thumbnail tracking boundary rejected; independent thumbnail functions remain active.");
                    }
                }
                else
                {
                    patchState = previews || decoders ? "rejected" : "disabled";
                    if (direct) allocationState = "rejected";
                    if (lazy) lazyState = "rejected";
                    Logger.LogWarning("Thumbnail ProcessFrame group rejected by its address guard.");
                }
            }

            Type row = game.GetType("DynamicDungeons.FileHandling.DragableLoadedFile");
            if (layout)
            {
                layoutHarmony = new Harmony(Id + ".layout");
                try { CatalogLayoutPatch.Install(layoutHarmony, row); layoutState = "active"; }
                catch (Exception ex)
                {
                    layoutState = "rejected";
                    Logger.LogWarning("Catalog layout installation failed: " + ex);
                    CatalogLayoutPatch.Disable();
                    layoutHarmony.UnpatchSelf();
                }
            }
            if (lazy && !thumbnailTrackingReady)
                lazyState = "rejected";
            if (lazy && lazyState != "rejected")
            {
                lazyHarmony = new Harmony(Id + ".lazy");
                try { CatalogTexturePatch.Install(lazyHarmony, game, row); lazyState = "active"; }
                catch (Exception ex)
                {
                    lazyState = "rejected";
                    Logger.LogWarning("Catalog lazy installation failed at " + CatalogTexturePatch.InstallStage + ": " + ex);
                    CatalogTexturePatch.RejectInstall();
                    lazyHarmony.UnpatchSelf();
                }
            }

            if (requestedStatic)
            {
                staticHarmony = new Harmony(Id + ".static");
                try { StaticTexturePatch.Install(staticHarmony, game, Thread.CurrentThread.ManagedThreadId, report); }
                catch (Exception ex) { StaticTexturePatch.Disable(); try { staticHarmony.UnpatchSelf(); } catch { } staticHarmony=null; Logger.LogWarning("Static texture address guard rejected: " + ex.GetType().Name); }
            }

            previousFps = Application.targetFrameRate;
            previousVsync = QualitySettings.vSyncCount;
            if (fps > 0 && (previousVsync == 0 || overrideVsync))
            {
                appliedFps = Mathf.Clamp(fps, 20, 240);
                if (previousFps > 0) appliedFps = Math.Min(appliedFps, previousFps);
                if (previousVsync != 0)
                {
                    QualitySettings.vSyncCount = 0;
                    vsyncChanged = true;
                }
                if (appliedFps != previousFps)
                {
                    Application.targetFrameRate = appliedFps;
                    fpsChanged = true;
                }
            }
        }
        catch (Exception)
        {
            initializationFailed = true;
            patchState = "rejected";
            ThumbnailPatch.Disable();
            RemovePatch();
            if (importHarmony != null)
            {
                try { importHarmony.UnpatchSelf(); } catch { }
                importHarmony = null;
            }
            report = false;
            RestoreSettings();
            SetUserStatus(OptimizerUserState.Error,
                "DDOptimizer " + Version + " — ОШИБКА",
                "Инициализация не завершена. Оптимизации отключены.");
            Logger.LogWarning("DDOptimizer initialization failed. Optimizations disabled.");
        }
        finally
        {
            RefreshUserStatus(true);
            if (statusOverlay != null && !statusOverlay.Available)
                Logger.LogWarning("DDOptimizer status badge renderer unavailable; runtime safety checks remain active.");
            if (menuGate == null || !menuGate.Available)
                Logger.LogWarning("DDOptimizer main-menu lifecycle binding unavailable; badge remains hidden outside a proven menu state.");
            Logger.LogInfo("Video preview patch: " + patchState);
            if (report && pluginHash != null && gameHash != null && pid > 0)
            {
                measurement = this;
                lastFrameCount = Time.frameCount;
                lastFrameTime = frameTimer.Elapsed.TotalSeconds;
                WriteMarker("start", -1);
                nextReport = Time.realtimeSinceStartup + 5f;
            }
            else report = false;
            // Independent local monitor. It must never activate the import observer,
            // and must not run when the whole mod is disabled or in trial/control.
            if (compatibility != null && compatibility.Supported && !initializationFailed &&
                SessionMonitor.ShouldStart(enabled, trial, control, true))
                TryStartSessionMonitor(edge, fps, overrideVsync, direct, lazy, layout);
        }
    }

    private void TryStartSessionMonitor(int edge, int fps, bool overrideVsync, bool direct, bool lazy, bool layout)
    {
        try {
            if (!Config.Bind("SessionMonitor", "Enabled", false, "Record local prerelease load samples every ten seconds; restart to change.").Value) return;
            if (gameHash == null) return;
            if (pluginHash == null) pluginHash = HashFile(typeof(DDOptimizer).Assembly.Location);
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (!Path.IsPathRooted(local)) return;
            string fields = ",\"gameSHA256\":" + SessionMonitor.Text(gameHash) +
                ",\"pluginSHA256\":" + SessionMonitor.Text(pluginHash) + ",\"version\":" + SessionMonitor.Text(Version) +
                ",\"pinnedSteamBuild\":\"26266074\",\"gameHashMatched\":" + SessionMonitor.Bool(gameHash == GameHash) +
                ",\"config\":{\"enabled\":true,\"monitor\":true,\"diagnostics\":" + SessionMonitor.Bool(report) +
                ",\"cpuCopy\":" + SessionMonitor.Bool(previews) + ",\"decoder\":" + SessionMonitor.Bool(decoders) +
                ",\"direct\":" + SessionMonitor.Bool(direct) + ",\"lazy\":" + SessionMonitor.Bool(lazy) +
                ",\"layout\":" + SessionMonitor.Bool(layout) + ",\"edge\":" + edge + ",\"maxFPS\":" + fps +
                ",\"overrideVSync\":" + SessionMonitor.Bool(overrideVsync) + "}";
            sessionMonitor = new SessionMonitor(Path.Combine(local,"DDOptimizer","SessionMonitor"), fields, CaptureSessionFrame);
            sessionMonitor.Start();
        } catch { sessionMonitor = null; Logger.LogWarning("Session monitor unavailable; editor unaffected."); }
    }

    private SessionMonitor.Frame CaptureSessionFrame()
    {
        // Only this method runs on Unity's main thread, at most once per sample.
        string cpu = previews ? (ThumbnailPatch.IsEnabled ? "active" : patchState == "rejected" || patchState == "unsupported" ? patchState : "fallback") : "disabled";
        string decoder = decoders ? (ThumbnailPatch.DecoderEnabled ? "active" : patchState == "rejected" || patchState == "unsupported" ? patchState : "fallback") : "disabled";
        string allocation = allocationState == "active" && !ThumbnailPatch.DirectEnabled ? "fallback" : allocationState;
        string lazy = lazyState == "active" && !CatalogTexturePatch.Active ? "fallback" : lazyState;
        string layout = layoutState == "active" && !CatalogLayoutPatch.Active ? "fallback" : layoutState;
        return new SessionMonitor.Frame { Count = Time.frameCount, Fields = FormattableString.Invariant(
            $"\"frameCount\":{Time.frameCount},\"focused\":{SessionMonitor.Bool(Application.isFocused)},\"vSync\":{QualitySettings.vSyncCount},\"targetFPS\":{Application.targetFrameRate},\"capApplied\":{SessionMonitor.Bool(fpsChanged && Application.targetFrameRate == appliedFps && QualitySettings.vSyncCount == 0)},\"cpuCopy\":\"{cpu}\",\"decoder\":\"{decoder}\",\"direct\":\"{allocation}\",\"lazy\":\"{lazy}\",\"layout\":\"{layout}\",\"released\":{ThumbnailPatch.Released},\"decoderReleased\":{ThumbnailPatch.DecodersReleased},\"directAllocations\":{ThumbnailPatch.DirectAllocations},\"deferred\":{CatalogTexturePatch.DeferredCount},\"started\":{CatalogTexturePatch.Started},\"completed\":{CatalogTexturePatch.Completed},\"cancelled\":{CatalogTexturePatch.Cancelled},\"failed\":{CatalogTexturePatch.Failed},\"pending\":{CatalogTexturePatch.Pending},\"waiting\":{CatalogTexturePatch.Waiting},\"evicted\":{CatalogTexturePatch.Evicted},\"refreshFailures\":{CatalogTexturePatch.RefreshCallbackFailures},\"layoutCalls\":{CatalogLayoutPatch.Calls},\"layoutQueued\":{CatalogLayoutPatch.Queued},\"importsStarted\":{(report ? CatalogTexturePatch.ImportsStarted.ToString(CultureInfo.InvariantCulture) : "null")},\"importsCompleted\":{(report ? CatalogTexturePatch.ImportsCompleted.ToString(CultureInfo.InvariantCulture) : "null")},\"importsFailed\":{(report ? CatalogTexturePatch.ImportsFailed.ToString(CultureInfo.InvariantCulture) : "null")},\"importsPending\":{(report ? CatalogTexturePatch.ImportsPending.ToString(CultureInfo.InvariantCulture) : "null")}") };
    }

    private bool Feature(string section, string name, bool trial, string disable)
    {
        return !Environment.GetCommandLineArgs().Contains(disable, StringComparer.Ordinal) &&
            (Config.Bind(section, name, false, "Experimental optimization for validated workloads.").Value || trial);
    }

    private bool TryInstallThumbnailGroup(Assembly game, int edge, bool releaseCpuCopy, bool releaseDecoder, bool direct, bool track)
    {
        Harmony candidate = new Harmony(Id + ".thumbnail." + Guid.NewGuid().ToString("N"));
        try
        {
            ThumbnailPatch.Install(candidate, game, edge, Thread.CurrentThread.ManagedThreadId,
                releaseCpuCopy, releaseDecoder, direct, track);
            harmony = candidate;
            return true;
        }
        catch (Exception ex)
        {
            try { candidate.UnpatchSelf(); } catch { }
            ThumbnailPatch.Disable();
            Logger.LogWarning("Thumbnail address-guard attempt rejected: " + ex.GetType().Name);
            return false;
        }
    }

    private void Update()
    {
        if (lazyState == "active") CatalogTexturePatch.Tick();
        if (requestedStatic && staticConfig != null && !staticConfig.Value) { requestedStatic=false; StaticTexturePatch.Disable(); }
        if (StaticTexturePatch.Active) StaticTexturePatch.Tick();
        if (Time.realtimeSinceStartup >= nextStatusRefresh)
        {
            nextStatusRefresh = Time.realtimeSinceStartup + 1f;
            RefreshUserStatus(false);
        }
        if (sessionMonitor != null)
        {
            sessionMonitor.Poll();
            if (sessionMonitor.Status == "stopped")
            {
                Logger.LogWarning("Local session monitor stopped: " + sessionMonitor.StopReason);
                sessionMonitor = null;
            }
        }
        if (!report || Time.realtimeSinceStartup < nextReport) return;
        nextReport = Time.realtimeSinceStartup + 5f;
        double now = frameTimer.Elapsed.TotalSeconds;
        int frames = Time.frameCount;
        int fps = now > lastFrameTime && frames >= lastFrameCount
            ? (int)Math.Min(1000000, Math.Round(1000 * (frames - lastFrameCount) / (now - lastFrameTime))) : -1;
        lastFrameCount = frames;
        lastFrameTime = now;
        WriteMarker("sample", fps);
    }

    private void OnGUI()
    {
        if (statusOverlay == null) return;
        bool mainMenu = menuGate != null && menuGate.IsMainMenu();
        statusOverlay.Draw(mainMenu);
    }

    private void SetUserStatus(OptimizerUserState state, string title, string detail)
    {
        if (statusOverlay != null) statusOverlay.Set(state, title, detail);
    }

    private void RefreshUserStatus(bool force)
    {
        if (statusOverlay == null) return;
        if (compatibility != null && !compatibility.Supported) return;
        if (initializationFailed) return;
        if (controlMode) return;
        if (!generalEnabled && !trialMode) return;

        int requested = 0, active = 0;
        if (requestedPreviews) { requested++; if (ThumbnailPatch.IsEnabled) active++; }
        if (requestedDecoders) { requested++; if (ThumbnailPatch.DecoderEnabled) active++; }
        if (requestedDirect) { requested++; if (allocationState == "active" && ThumbnailPatch.DirectEnabled) active++; }
        if (requestedLayout) { requested++; if (layoutState == "active" && CatalogLayoutPatch.Active) active++; }
        if (requestedLazy) { requested++; if (lazyState == "active" && CatalogTexturePatch.Active) active++; }

        if (requestedStatic) { requested++; if (StaticTexturePatch.Active) active++; }
        int total = requestedStatic ? 6 : 5;
        if (requested == 0)
        {
            SetUserStatus(OptimizerUserState.Disabled,
                "DDOptimizer " + Version + " — ОТКЛЮЧЁН (0/5)",
                "Все пять оптимизаций отключены настройками.");
        }
        else if (active == requested && requested == total)
        {
            SetUserStatus(OptimizerUserState.Active,
                "DDOptimizer " + Version + " — РАБОТАЕТ (" + total + "/" + total + ")",
                null);
        }
        else if (active == requested)
        {
            SetUserStatus(OptimizerUserState.Partial,
                "DDOptimizer " + Version + " — РАБОТАЕТ ПО НАСТРОЙКАМ (" + active + "/" + total + ")",
                (total - requested) + " оптимизаций отключено в конфигурации.");
        }
        else if (active > 0)
        {
            SetUserStatus(OptimizerUserState.Partial,
                "DDOptimizer " + Version + " — ЧАСТИЧНО (" + active + "/" + total + ")",
                "Часть запрошенных оптимизаций отключена защитными проверками.");
        }
        else
        {
            SetUserStatus(OptimizerUserState.Error,
                "DDOptimizer " + Version + " — НЕ РАБОТАЕТ (0/" + total + ")",
                "Запрошенные оптимизации не активировались.");
        }

        if (force)
            Logger.LogInfo("User status: requested=" + requested + " active=" + active +
                (compatibility == null ? "" : " compatibility=" + compatibility.Reason));
    }

    internal static void MeasureBoundary()
    {
        if (measurement != null && measurement.report) measurement.WriteMarker("sample", -1);
    }

    private void WriteMarker(string kind, int measuredFpsMilli)
    {
        Logger.LogInfo(String.Format(CultureInfo.InvariantCulture,
            "DDOPT03 {0} {1:O} {2} {3} {4} {5} {6} {7} {8} {9} {10} {11} {12} {13} {14} {15} {16} {17} {18} {19} {20} {21} {22} {23} {24} {25} {26} {27} {28} {29} {30} {31} {32} {33} {34} {35} {36} {37} {38} {39} {40} {41} {42}",
            kind, DateTime.UtcNow, pid, Version, gameHash, pluginHash,
            patchState == "active" && ((previews && !ThumbnailPatch.IsEnabled) || (decoders && !ThumbnailPatch.DecoderEnabled))
                ? "fallback" : patchState,
            QualitySettings.vSyncCount, Application.targetFrameRate, ThumbnailPatch.Released,
            fpsChanged && Application.targetFrameRate == appliedFps && QualitySettings.vSyncCount == 0 ? 1 : 0,
            measuredFpsMilli, ThumbnailPatch.DecodersReleased,
            previews ? (ThumbnailPatch.IsEnabled ? "active" : patchState == "rejected" || patchState == "unsupported" ? patchState : "fallback") : "disabled",
            decoders ? (ThumbnailPatch.DecoderEnabled ? "active" : patchState == "rejected" || patchState == "unsupported" ? patchState : "fallback") : "disabled",
            allocationState == "active" && !ThumbnailPatch.DirectEnabled ? "fallback" : allocationState,
            lazyState == "active" && !CatalogTexturePatch.Active ? "fallback" : lazyState,
            layoutState == "active" && !CatalogLayoutPatch.Active ? "fallback" : layoutState,
            ThumbnailPatch.DirectAllocations, CatalogTexturePatch.DeferredCount, CatalogLayoutPatch.Queued,
            CatalogTexturePatch.Started, CatalogTexturePatch.Completed, CatalogTexturePatch.Cancelled,
            CatalogTexturePatch.Failed, CatalogTexturePatch.Pending,
            CatalogTexturePatch.ImportsStarted, CatalogTexturePatch.ImportsCompleted, CatalogTexturePatch.ImportsFailed,
            CatalogTexturePatch.ImportsPending, CatalogTexturePatch.Evicted, CatalogTexturePatch.Waiting,
            CatalogTexturePatch.QueuedCancelled, CatalogTexturePatch.Failure, CatalogLayoutPatch.Calls,
            CatalogLayoutPatch.Forced, CatalogLayoutPatch.LastForce, CatalogTexturePatch.InstallStage,
            CatalogTexturePatch.RefreshCallbackFailures,
            System.Text.RegularExpressions.Regex.IsMatch(CatalogTexturePatch.LastRefreshCallback, @"^[A-Za-z0-9_.-]{1,120}$")
                ? CatalogTexturePatch.LastRefreshCallback : "unknown", CatalogTexturePatch.ImportsNonMedia, CatalogTexturePatch.ImportFailureFingerprint,
            CatalogTexturePatch.ImportFailureSummary));
    }

    private void RemovePatch()
    {
        StaticTexturePatch.Disable();
        if (staticHarmony != null) { try { staticHarmony.UnpatchSelf(); } catch { } staticHarmony=null; }
        if (lazyHarmony != null)
        {
            lazyHarmony.UnpatchSelf();
            CatalogTexturePatch.Disable(quitting);
            lazyHarmony = null;
        }
        if (layoutHarmony != null)
        {
            CatalogLayoutPatch.Disable();
            layoutHarmony.UnpatchSelf();
            layoutHarmony = null;
        }
        if (harmony == null) return;
        try { harmony.UnpatchSelf(); }
        catch (Exception) { Logger.LogWarning("Harmony teardown failed. Preview helper remains disabled."); }
        harmony = null;
    }

    private void RestoreSettings()
    {
        if (fpsChanged && Application.targetFrameRate == appliedFps) Application.targetFrameRate = previousFps;
        if (vsyncChanged && QualitySettings.vSyncCount == 0) QualitySettings.vSyncCount = previousVsync;
        fpsChanged = vsyncChanged = false;
    }

    private void OnApplicationQuit() { quitting = true; StaticTexturePatch.Disable(); if (sessionMonitor != null) sessionMonitor.Stop(true); }

    private void OnDestroy()
    {
        measurement = null;
        if (sessionMonitor != null) { if (!quitting) sessionMonitor.Stop(false); sessionMonitor = null; }
        ThumbnailPatch.Disable();
        RemovePatch();
        if (importHarmony != null)
        {
            try { importHarmony.UnpatchSelf(); }
            catch (Exception) { Logger.LogWarning("Import observer teardown failed."); }
            importHarmony = null;
        }
        RestoreSettings();
    }

    private static string HashAssembly(Assembly assembly)
    {
        if (assembly == null || String.IsNullOrEmpty(assembly.Location)) return null;
        return HashFile(assembly.Location);
    }

    internal static string HashFile(string path)
    {
        using (var sha = SHA256.Create())
        using (var file = File.OpenRead(path))
            return BitConverter.ToString(sha.ComputeHash(file)).Replace("-", "");
    }
}
