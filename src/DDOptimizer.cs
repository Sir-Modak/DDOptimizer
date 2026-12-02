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
    private bool report, fpsChanged, vsyncChanged;
    private int pid, previousFps, previousVsync, appliedFps;
    private string pluginHash, gameHash, patchState = "disabled";
    private float nextReport;

    private void Awake()
    {
        bool enabled = Config.Bind("General", "Enabled", true, "Enable optimizations.").Value;
        bool previews = Config.Bind("Thumbnails", "Enabled", false, "Experimental video previews. Enable only after reviewing the local IL and lifetime.").Value;
        string frameHash = Config.Bind("Thumbnails", "ReviewedProcessFrameSHA256", "", "SHA256 of locally reviewed ProcessFrame IL bytes.").Value;
        int edge = Math.Max(128, Math.Min(1024, Config.Bind("Thumbnails", "MaxEdge", 384, "Maximum video preview edge.").Value));
        int fps = Config.Bind("Performance", "MaxFPS", 60, "FPS cap when VSync is off. Set 0 to disable.").Value;
        bool overrideVsync = Config.Bind("Performance", "OverrideVSync", false, "Opt in to replacing VSync with the FPS cap.").Value;
        report = Config.Bind("Diagnostics", "Enabled", false, "Write structured local benchmark markers.").Value;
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
            if (!enabled) return;
            if (previews)
            {
                harmony = new Harmony(Id);
                try
                {
                    ThumbnailPatch.Install(harmony, game, frameHash, edge, Thread.CurrentThread.ManagedThreadId);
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
                WriteMarker("start");
                nextReport = Time.realtimeSinceStartup + 5f;
            }
            else report = false;
        }
    }

    private void Update()
    {
        if (!report || Time.realtimeSinceStartup < nextReport) return;
        nextReport = Time.realtimeSinceStartup + 5f;
        WriteMarker("sample");
    }

    private void WriteMarker(string kind)
    {
        Logger.LogInfo(String.Format(CultureInfo.InvariantCulture,
            "DDOPT02 {0} {1:O} {2} {3} {4} {5} {6} {7} {8} {9} {10} {11}",
            kind, DateTime.UtcNow, pid, Version, gameHash, pluginHash,
            patchState == "active" && !ThumbnailPatch.IsEnabled ? "fallback" : patchState,
            QualitySettings.vSyncCount, Application.targetFrameRate, ThumbnailPatch.Committed,
            ThumbnailPatch.SourceBytes, ThumbnailPatch.PreviewBytes));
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
