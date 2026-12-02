using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using BepInEx;
using BepInEx.Logging;
using HarmonyLib;
using UnityEngine;
using UnityEngine.Video;
using UnityEngine.Profiling;
using Object = UnityEngine.Object;

[BepInPlugin("org.ddoptimizer.core", "DD Optimizer", "0.1.0")]
public sealed class DDOptimizer : BaseUnityPlugin
{
    const string ExpectedHash = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
    static ManualLogSource log;
    static FieldInfo thumbnail, disposed;
    static int edge;
    static long count, totalSourceBytes, totalThumbnailBytes;
    static ConditionalWeakTable<object, Owned> owned = new ConditionalWeakTable<object, Owned>();
    sealed class Owned { public Sprite Sprite; public Texture2D Texture; }
    Harmony harmony;
    float nextReport;
    double lastCpu;
    Stopwatch timer = Stopwatch.StartNew();
    double lastTime;
    int previousFps, previousVsync, appliedFps;
    bool capApplied, vsyncChanged;

    void Awake()
    {
        log = Logger;
        edge = Math.Max(128, Math.Min(1024, Config.Bind("Thumbnails", "MaxEdge", 384, "Maximum edge of a video thumbnail, not the played video.").Value));
        bool enabled = Config.Bind("General", "Enabled", true, "Enable optimization modules.").Value;
        bool optimizeThumbnails = Config.Bind("Thumbnails", "Enabled", true, "Reduce video preview textures. Existing image assets are unchanged.").Value;
        int fps = Config.Bind("Performance", "MaxFPS", 60, "Frame rate limit when VSync is off. Set 0 to disable.").Value;
        bool overrideVsync = Config.Bind("Performance", "OverrideVSync", false, "Allow FPS limit to replace VSync (may cause tearing).").Value;
        if (!enabled) { log.LogInfo("Disabled by configuration."); return; }
        try
        {
            var game = AppDomain.CurrentDomain.GetAssemblies().FirstOrDefault(a => a.GetName().Name == "Assembly-CSharp");
            if (game == null) game = Assembly.Load("Assembly-CSharp");
            string hash;
            using (var sha = SHA256.Create()) using (var stream = File.OpenRead(game.Location)) hash = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
            if (!String.Equals(hash, ExpectedHash, StringComparison.OrdinalIgnoreCase)) { log.LogWarning("Unsupported game assembly; all optimizations disabled: " + hash); return; }
            harmony = new Harmony("org.ddoptimizer.core");
            if (optimizeThumbnails)
            {
                try
                {
                    var type = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl", true);
                    var baseType = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedFile", true);
                    thumbnail = AccessTools.Field(baseType, "thumbnail");
                    disposed = AccessTools.Field(baseType, "disposed");
                    var frame = AccessTools.Method(type, "ProcessFrame", new Type[] {typeof(VideoPlayer), typeof(long)});
                    var dispose = AccessTools.Method(type, "Dispose", new Type[] {typeof(bool)});
                    if (thumbnail == null || thumbnail.FieldType != typeof(Sprite) || disposed == null || disposed.FieldType != typeof(bool) || frame == null || frame.GetMethodBody().GetILAsByteArray().Length != 255 || dispose == null || dispose.GetMethodBody().GetILAsByteArray().Length != 107) throw new InvalidOperationException("Target signatures do not match.");
                    harmony.Patch(dispose, postfix: new HarmonyMethod(typeof(DDOptimizer), "AfterDispose"));
                    harmony.Patch(frame, postfix: new HarmonyMethod(typeof(DDOptimizer), "AfterFrame"), transpiler: new HarmonyMethod(typeof(DDOptimizer), "Transpile"));
                    log.LogInfo("Video thumbnail optimization installed; edge=" + edge);
                }
                catch (Exception ex) { harmony.UnpatchSelf(); log.LogError("Thumbnail patch disabled: " + ex); }
            }
            previousFps = Application.targetFrameRate; previousVsync = QualitySettings.vSyncCount;
            if (fps > 0 && (previousVsync == 0 || overrideVsync))
            {
                appliedFps = Mathf.Clamp(fps, 20, 240);
                if (previousFps > 0) appliedFps = Math.Min(appliedFps, previousFps);
                if (previousVsync != 0 && overrideVsync) { QualitySettings.vSyncCount = 0; vsyncChanged = true; }
                Application.targetFrameRate = appliedFps; capApplied = true;
            }
            log.LogInfo("FPS: " + previousFps + " -> " + Application.targetFrameRate + "; VSync: " + previousVsync + " -> " + QualitySettings.vSyncCount);
            nextReport = Time.realtimeSinceStartup + 10f;
            using (var p = Process.GetCurrentProcess()) lastCpu = p.TotalProcessorTime.TotalSeconds;
            lastTime = timer.Elapsed.TotalSeconds;
        }
        catch (Exception ex) { if (harmony != null) harmony.UnpatchSelf(); log.LogError("Initialization failed: " + ex); }
    }

    // Keep the entire original path as a fallback. Only jump to the original
    // thumbnail assignment after our helper succeeds. Original pool/event/UI cleanup stays intact.
    public static IEnumerable<CodeInstruction> Transpile(IEnumerable<CodeInstruction> instructions, ILGenerator generator)
    {
        var list = instructions.ToList();
        int store = list.FindIndex(x => x.opcode == OpCodes.Stfld && Equals(x.operand, thumbnail));
        if (store <= 0 || list[0].opcode != OpCodes.Ldarg_1 || list[0].labels.Count != 0 || list[0].blocks.Count != 0 || list[store].blocks.Count != 0 || list.Count(x => x.opcode == OpCodes.Stfld && Equals(x.operand, thumbnail)) != 1)
            throw new InvalidOperationException("Unexpected ProcessFrame instruction layout.");
        var original = generator.DefineLabel(); var assign = generator.DefineLabel();
        var local = generator.DeclareLocal(typeof(Sprite));
        list[0].labels.Add(original); list[store].labels.Add(assign);
        var prologue = new List<CodeInstruction> {
            new CodeInstruction(OpCodes.Ldarg_0), new CodeInstruction(OpCodes.Ldarg_1),
            new CodeInstruction(OpCodes.Ldloca, local),
            new CodeInstruction(OpCodes.Call, AccessTools.Method(typeof(DDOptimizer), "TryThumbnail")),
            new CodeInstruction(OpCodes.Brfalse, original), new CodeInstruction(OpCodes.Ldarg_0),
            new CodeInstruction(OpCodes.Ldloc, local), new CodeInstruction(OpCodes.Br, assign)
        };
        prologue.AddRange(list); return prologue;
    }

    public static bool TryThumbnail(object owner, VideoPlayer player, out Sprite sprite)
    {
        sprite = null;
        RenderTexture temp = null, previous = RenderTexture.active;
        Texture2D texture = null;
        Sprite result = null;
        try
        {
            var source = player.texture as RenderTexture;
            if (source == null || source.width < 1 || source.height < 1) return false;
            float scale = Math.Min(1f, (float)edge / Math.Max(source.width, source.height));
            int w = Math.Max(1, Mathf.RoundToInt(source.width * scale));
            int h = Math.Max(1, Mathf.RoundToInt(source.height * scale));
            temp = RenderTexture.GetTemporary(w, h, 0, RenderTextureFormat.ARGB32, RenderTextureReadWrite.Default);
            Graphics.Blit(source, temp);
            RenderTexture.active = temp;
            texture = new Texture2D(w, h, TextureFormat.RGBA32, false);
            texture.ReadPixels(new Rect(0, 0, w, h), 0, 0, false);
            texture.Apply(false, false);
            result = Sprite.Create(texture, new Rect(0, 0, w, h), new Vector2(.5f, .5f), 100f, 0, SpriteMeshType.FullRect);
            if (result == null) throw new InvalidOperationException("Sprite.Create failed");
            texture.Apply(false, true);
            // Transfer ownership only after all image operations have succeeded.
            Owned old;
            if (owned.TryGetValue(owner, out old)) { owned.Remove(owner); }
            owned.Add(owner, new Owned { Sprite = result, Texture = texture });
            // Old preview may still be bound during this frame; Unity Destroy is deferred.
            if (old != null) { if (old.Sprite != null) Object.Destroy(old.Sprite); if (old.Texture != null) Object.Destroy(old.Texture); }
            count++; totalSourceBytes += 4L * source.width * source.height; totalThumbnailBytes += 4L * w * h;
            sprite = result; return true;
        }
        catch (Exception ex)
        {
            if (result != null) Object.Destroy(result);
            if (texture != null) Object.Destroy(texture);
            log.LogWarning("Thumbnail fallback: " + ex.Message); return false;
        }
        finally { RenderTexture.active = previous; if (temp != null) RenderTexture.ReleaseTemporary(temp); }
    }

    public static void AfterFrame(object __instance)
    {
        // If a later generation used the original fallback, release only our superseded preview.
        try {
            Owned old;
            if (owned.TryGetValue(__instance, out old) && !ReferenceEquals(thumbnail.GetValue(__instance), old.Sprite)) {
                owned.Remove(__instance); if (old.Sprite != null) Object.Destroy(old.Sprite); if (old.Texture != null) Object.Destroy(old.Texture);
            }
        } catch (Exception ex) { log.LogWarning("Preview cleanup: " + ex.Message); }
    }
    public static void AfterDispose(object __instance)
    {
        try {
            if (!(bool)disposed.GetValue(__instance)) return;
            Owned old;
            if (owned.TryGetValue(__instance, out old)) { owned.Remove(__instance); if (old.Sprite != null) Object.Destroy(old.Sprite); if (old.Texture != null) Object.Destroy(old.Texture); }
        } catch (Exception ex) { log.LogWarning("Dispose cleanup: " + ex.Message); }
    }
    void Update()
    {
        if (nextReport <= 0 || Time.realtimeSinceStartup < nextReport) return;
        nextReport = Time.realtimeSinceStartup + 30f;
        try {
            using (var p = Process.GetCurrentProcess()) {
                double now = timer.Elapsed.TotalSeconds, cpu = p.TotalProcessorTime.TotalSeconds;
                double usage = 100.0 * (cpu-lastCpu) / Math.Max(.001, now-lastTime) / Math.Max(1, Environment.ProcessorCount);
                lastCpu=cpu; lastTime=now;
                log.LogInfo(String.Format(System.Globalization.CultureInfo.InvariantCulture, "METRICS CPU={0:F1}% Private={1:F1}MiB WorkingSet={2:F1}MiB UnityAllocated={3:F1}MiB Thumbnails={4} SourceRGBA_Cumulative={5:F1}MiB PreviewRGBA_Cumulative={6:F1}MiB", usage, p.PrivateMemorySize64/1048576.0, p.WorkingSet64/1048576.0, Profiler.GetTotalAllocatedMemoryLong()/1048576.0, count, totalSourceBytes/1048576.0, totalThumbnailBytes/1048576.0));
            }
        } catch (Exception ex) { log.LogWarning("Metrics: " + ex.Message); }
    }
    void OnDestroy()
    {
        if (harmony != null) harmony.UnpatchSelf();
        if (capApplied && Application.targetFrameRate == appliedFps) Application.targetFrameRate = previousFps;
        if (vsyncChanged && QualitySettings.vSyncCount == 0) QualitySettings.vSyncCount = previousVsync;
    }
}
