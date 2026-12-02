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
    private Harmony harmony;
    private bool report, fpsChanged, vsyncChanged, previews, decoders;
    private int pid, previousFps, previousVsync, appliedFps;
    private string pluginHash, gameHash, patchState = "disabled";
    private float nextReport;
    private readonly Stopwatch frameTimer = Stopwatch.StartNew();
    private double lastFrameTime;
    private int lastFrameCount;

    private void Awake()
    {
        bool enabled = Config.Bind("General", "Enabled", true, "Enable optimizations.").Value;
        bool trial = Environment.GetCommandLineArgs().Contains("-ddoptimizer-trial", StringComparer.Ordinal);
        previews = Config.Bind("Thumbnails", "ExperimentalReleaseCpuCopy", false,
            "Release the CPU copy of large video previews. Enable only for validated workloads without CPU texture reads.").Value || trial;
        decoders = Config.Bind("Thumbnails", "ExperimentalReleasePooledDecoder", false,
            "Stop and clear completed APIOnly thumbnail players before they are reused.").Value || trial;
        int edge = Math.Max(128, Math.Min(4096, Config.Bind("Thumbnails", "MinimumEdgeToReleaseCpuCopy", 512,
            "Minimum long edge of a video preview eligible for CPU-copy release.").Value));
        int fps = Config.Bind("Performance", "MaxFPS", 60, "FPS cap when VSync is off. Set 0 to disable.").Value;
        bool overrideVsync = Config.Bind("Performance", "OverrideVSync", false, "Opt in to replacing VSync with the FPS cap.").Value;
        report = Config.Bind("Diagnostics", "Enabled", false, "Write structured local benchmark markers.").Value || trial;
        if (trial) fps = 0;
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
            if (!enabled && !trial) return;
            if (previews || decoders)
            {
                harmony = new Harmony(Id);
                try
                {
                    ThumbnailPatch.Install(harmony, game, edge, Thread.CurrentThread.ManagedThreadId, previews, decoders);
                    patchState = "active";
                }
                catch (Exception)
                {
                    ThumbnailPatch.Disable();
                    RemovePatch();
                    patchState = "rejected";
                    Logger.LogWarning("Video preview patch rejected by compatibility checks.");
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
                lastFrameCount = Time.frameCount;
                lastFrameTime = frameTimer.Elapsed.TotalSeconds;
                WriteMarker("start", -1);
                nextReport = Time.realtimeSinceStartup + 5f;
            }
            else report = false;
        }
    }

    private void Update()
    {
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

    private void WriteMarker(string kind, int measuredFpsMilli)
    {
        Logger.LogInfo(String.Format(CultureInfo.InvariantCulture,
            "DDOPT03 {0} {1:O} {2} {3} {4} {5} {6} {7} {8} {9} {10} {11} {12}",
            kind, DateTime.UtcNow, pid, Version, gameHash, pluginHash,
            patchState == "active" && ((previews && !ThumbnailPatch.IsEnabled) || (decoders && !ThumbnailPatch.DecoderEnabled))
                ? "fallback" : patchState,
            QualitySettings.vSyncCount, Application.targetFrameRate, ThumbnailPatch.Released,
            fpsChanged && Application.targetFrameRate == appliedFps && QualitySettings.vSyncCount == 0 ? 1 : 0,
            measuredFpsMilli, ThumbnailPatch.DecodersReleased));
    }

    private void RemovePatch()
    {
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

    private void OnDestroy()
    {
        ThumbnailPatch.Disable();
        RemovePatch();
        RestoreSettings();
    }

    internal static string HashFile(string path)
    {
        using (var sha = SHA256.Create())
        using (var file = File.OpenRead(path))
            return BitConverter.ToString(sha.ComputeHash(file)).Replace("-", "");
    }
}
