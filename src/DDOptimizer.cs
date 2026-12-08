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

[assembly: AssemblyVersion("0.2.0.0")]

[BepInPlugin(Id, "DD Optimizer", Version)]
public sealed class DDOptimizer : BaseUnityPlugin
{
    internal const string Id = "org.ddoptimizer.core";
    private const string Version = "0.2.0";
    private const string GameHash = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
    private static DDOptimizer measurement;
    private Harmony harmony, layoutHarmony, lazyHarmony, importHarmony;
    private string layoutState = "disabled", lazyState = "disabled", allocationState = "disabled";
    private bool quitting, report, fpsChanged, vsyncChanged, previews, decoders;
    private int pid, previousFps, previousVsync, appliedFps;
    private string pluginHash, gameHash, patchState = "disabled";
    private float nextReport;
    private readonly Stopwatch frameTimer = Stopwatch.StartNew();
    private SessionMonitor sessionMonitor;
    private double lastFrameTime;
    private int lastFrameCount;

    private void Awake()
    {
        bool enabled = Config.Bind("General", "Enabled", true, "Enable optimizations.").Value;
        bool trial = Environment.GetCommandLineArgs().Contains("-ddoptimizer-trial", StringComparer.Ordinal);
        previews = Feature("Thumbnails", "ExperimentalReleaseCpuCopy", trial, "-ddoptimizer-no-cpu-copy");
        decoders = Feature("Thumbnails", "ExperimentalReleasePooledDecoder", trial, "-ddoptimizer-no-decoder");
        bool direct = Feature("Thumbnails", "ExperimentalDirectAllocation", trial, "-ddoptimizer-no-direct");
        bool layout = Feature("Catalog", "ExperimentalDeferredLayout", trial, "-ddoptimizer-no-layout");
        bool lazy = Feature("Catalog", "ExperimentalLazyVideoThumbnails", trial, "-ddoptimizer-no-lazy");
        int edge = Math.Max(128, Math.Min(4096, Config.Bind("Thumbnails", "MinimumEdgeToReleaseCpuCopy", 512,
            "Minimum long edge of a video preview eligible for CPU-copy release.").Value));
        int fps = Config.Bind("Performance", "MaxFPS", 60, "FPS cap when VSync is off. Set 0 to disable.").Value;
        bool overrideVsync = Config.Bind("Performance", "OverrideVSync", false, "Opt in to replacing VSync with the FPS cap.").Value;
        report = Config.Bind("Diagnostics", "Enabled", false, "Write structured local benchmark markers.").Value || trial;
        bool avproStandardLatency = Config.Bind(AvProStandardLatency.Section, AvProStandardLatency.Key, AvProStandardLatency.Default, AvProStandardLatency.Description).Value;
        bool control = Environment.GetCommandLineArgs().Contains("-ddoptimizer-control", StringComparer.Ordinal);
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
            if (report)
            {
                pluginHash = HashFile(typeof(DDOptimizer).Assembly.Location);
                using (Process process = Process.GetCurrentProcess()) pid = process.Id;
            }
            if (!String.Equals(gameHash, GameHash, StringComparison.Ordinal))
            {
                patchState = "unsupported";
                Logger.LogWarning("Unsupported game assembly. Optimizations disabled.");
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
            if (control) return;
            if (!enabled && !trial) return;
            if (!trial) AvProStandardLatency.Configure(game, avproStandardLatency, message => Logger.LogInfo(message));
            if (previews || decoders || direct || lazy)
            {
                harmony = new Harmony(Id);
                try
                {
                    ThumbnailPatch.Install(harmony, game, edge, Thread.CurrentThread.ManagedThreadId, previews, decoders, direct, lazy);
                    patchState = previews || decoders ? "active" : "disabled";
                    if (direct) allocationState = ThumbnailPatch.DirectEnabled ? "active" : "rejected";
                }
                catch (Exception)
                {
                    ThumbnailPatch.Disable();
                    RemovePatch();
                    patchState = "rejected";
                    if (direct) allocationState = "rejected";
                    if (lazy) lazyState = "rejected";
                    Logger.LogWarning("Video preview patch rejected by compatibility checks.");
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
            patchState = "rejected";
            ThumbnailPatch.Disable();
            RemovePatch();
            RestoreSettings();
            Logger.LogWarning("DDOptimizer initialization failed. Optimizations disabled.");
        }
        finally
        {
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
            if (SessionMonitor.ShouldStart(enabled, trial, control, true)) TryStartSessionMonitor(edge, fps, overrideVsync, direct, lazy, layout);
        }
    }

    private void TryStartSessionMonitor(int edge, int fps, bool overrideVsync, bool direct, bool lazy, bool layout)
    {
        try {
            if (!Config.Bind("SessionMonitor", "Enabled", true, "Record local prerelease load samples every ten seconds; restart to change.").Value) return;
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

    private void Update()
    {
        if (lazyState == "active") CatalogTexturePatch.Tick();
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
        AvProStandardLatency.Disable();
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

    private void OnApplicationQuit() { quitting = true; if (sessionMonitor != null) sessionMonitor.Stop(true); }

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

    internal static string HashFile(string path)
    {
        using (var sha = SHA256.Create())
        using (var file = File.OpenRead(path))
            return BitConverter.ToString(sha.ComputeHash(file)).Replace("-", "");
    }
}
