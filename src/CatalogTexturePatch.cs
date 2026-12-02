using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.CompilerServices;
using HarmonyLib;
using UnityEngine;
using UnityEngine.Video;
using UnityEngine.UI;

internal static class CatalogTexturePatch
{
    public sealed class Import
    {
        private int ended;
        internal void End(bool success)
        {
            if (System.Threading.Interlocked.Exchange(ref ended, 1) != 0) return;
            if (success) System.Threading.Interlocked.Increment(ref imported);
            else System.Threading.Interlocked.Increment(ref importFailed);
            System.Threading.Interlocked.Decrement(ref importPending);
        }
    }
    private static long importStarted, imported, importFailed;
    private static int importPending;
    private static MethodInfo wrapLoad;
    internal static long TotalStarted => Started + System.Threading.Interlocked.Read(ref importStarted);
    internal static long TotalCompleted => Completed + System.Threading.Interlocked.Read(ref imported);
    internal static long TotalFailed => Failed + System.Threading.Interlocked.Read(ref importFailed);
    private sealed class Deferred { public WeakReference Row; }
    private sealed class Lease
    {
        public object Owner;
        public GameObject Object;
        public VideoPlayer.FrameReadyEventHandler Frame;
        public VideoPlayer.EventHandler Prepare;
        public bool Error;
    }
    private static readonly ConditionalWeakTable<object, Deferred> DeferredAssets = new ConditionalWeakTable<object, Deferred>();
    private static readonly List<WeakReference> Queue = new List<WeakReference>();
    private static readonly Dictionary<VideoPlayer, Lease> Leases = new Dictionary<VideoPlayer, Lease>();
    private static readonly Vector3[] Corners = new Vector3[4];
    private static MethodInfo generate, frame, prepare, returnObject;
    private static FieldInfo disposed, prefab, pool;
    private static PropertyInfo loadedAsset, mainAsset, rowFile;
    private static FieldInfo hoverRow, boundProp, inspectorImage, thumbnail;
    private static bool hasError;
    private static readonly ConditionalWeakTable<object, WeakReference> Inspectors = new ConditionalWeakTable<object, WeakReference>();
    private static int cursor;
    private static float nextTick;
    internal static bool Active { get; private set; }
    internal static long DeferredCount { get; private set; }
    internal static long Started { get; private set; }
    internal static long Completed { get; private set; }
    internal static long Cancelled { get; private set; }
    internal static long Failed { get; private set; }
    internal static int Pending { get { return Leases.Count + importPending; } }

    private const BindingFlags Instance = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;

    internal static void Install(Harmony harmony, Assembly game, Type row)
    {
        Type video = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl", true);
        Type prop = game.GetType("DynamicDungeons.Props.PropVideo", true);
        Type inspector = game.GetType("DynamicDungeons.Props.Inspector.BasePropInspector", true);
        var constructor = video.GetConstructors().Single();
        var create = video.GetMethod("CreateVideoThumbnail", Instance);
        var destroy = video.GetMethod("Dispose", Instance, null, new[] { typeof(bool) }, null);
        var setFile = row.GetMethod("set_LoadedFile");
        var drag = row.GetMethod("OnBeginDrag");
        var open = prop.GetMethod("BeginOpenMedia", Instance);
        var bind = inspector.GetMethod("Bind");
        Type hover = game.GetType("DynamicDungeons.HoverMouseMenu", true);
        var overlay = hover.GetMethod("SetOverlay", Instance);
        hoverRow = hover.GetField("TempLoaded", Instance);
        boundProp = inspector.GetField("boundProp", Instance);
        inspectorImage = inspector.GetField("thumbnailImage", Instance);
        thumbnail = video.BaseType.BaseType.GetField("thumbnail", Instance);
        Type fileHandler = game.GetType("DynamicDungeons.FileHandling.OpenFileHandler", true);
        var load = fileHandler.GetMethods().Single(m => m.Name == "Load" && m.GetParameters().Length == 5);
        var parameters = load.GetParameters();
        var action = parameters[1].ParameterType;
        if (!action.IsGenericType || action.GetGenericTypeDefinition() != typeof(Action<,>) ||
            parameters[0].ParameterType != typeof(string) || parameters[2].ParameterType != typeof(bool) ||
            parameters[3].ParameterType != typeof(Action<Exception>) || parameters[4].ParameterType != typeof(Action))
            throw new InvalidOperationException("Unexpected file load callbacks.");
        wrapLoad = typeof(CatalogTexturePatch).GetMethod(nameof(WrapLoad), BindingFlags.Static | BindingFlags.NonPublic)
            .MakeGenericMethod(action.GetGenericArguments());
        var refresh = video.GetMethod("Refresh", new[] { typeof(string) });
        generate = video.GetMethod("GenerateThumbnail", Instance);
        frame = video.GetMethod("ProcessFrame", Instance);
        prepare = video.GetMethod("OnPrepareCompleted", Instance);
        prefab = video.GetField("videoPlayerPrefab", Instance);
        pool = video.GetField("videoPlayerPooler", Instance);
        disposed = video.BaseType.BaseType.GetField("disposed", Instance);
        returnObject = pool?.FieldType.GetMethod("RemoveObject", new[] { typeof(GameObject) });
        rowFile = row.GetProperty("LoadedFile");
        loadedAsset = prop.GetProperty("LoadedAsset", Instance);
        mainAsset = bind?.GetParameters().Single().ParameterType.GetProperty("MainAsset", Instance);
        if (generate == null || frame == null || prepare == null || prefab?.FieldType != typeof(GameObject) ||
            disposed?.FieldType != typeof(bool) || returnObject == null || rowFile == null || loadedAsset == null || mainAsset == null ||
            new MethodBase[] { constructor, create, setFile, open, bind }.Any(m => m == null || Harmony.GetPatchInfo(m) != null) ||
            destroy == null || drag == null || overlay == null || hoverRow == null || refresh == null ||
            boundProp == null || inspectorImage?.FieldType != typeof(Image) || thumbnail?.FieldType != typeof(Sprite))
            throw new InvalidOperationException("Unexpected lazy thumbnail methods.");

        harmony.Patch(create, prefix: Hook(nameof(BeforeCreate)), transpiler: Hook(nameof(FixFailedCreate)),
            finalizer: Hook(nameof(AfterCreate)));
        var cancel = Hook(nameof(BeforeDispose));
        cancel.priority = Priority.First;
        harmony.Patch(destroy, prefix: cancel);
        harmony.Patch(setFile, postfix: Hook(nameof(Attach)));
        harmony.Patch(drag, prefix: Hook(nameof(BeforeDrag)));
        harmony.Patch(open, prefix: Hook(nameof(BeforeScene)));
        harmony.Patch(bind, prefix: Hook(nameof(BeforeInspect)), postfix: Hook(nameof(AfterInspect)));
        harmony.Patch(overlay, prefix: Hook(nameof(BeforeOverlay)));
        harmony.Patch(load, prefix: Hook(nameof(BeforeLoad)), finalizer: Hook(nameof(AfterLoad)));
        harmony.Patch(refresh, prefix: Hook(nameof(BeforeRefresh)));
        harmony.Patch(constructor, transpiler: Hook(nameof(DeferConstructor)));
        Active = true;
    }

    private static HarmonyMethod Hook(string name) => new HarmonyMethod(typeof(CatalogTexturePatch), name);

    public static void BeforeLoad(object[] __args, out Import __state)
    {
        __state = null;
        if (!Active) return;
        try { __state = (Import)wrapLoad.Invoke(null, new object[] { __args }); }
        catch (Exception) { Active = false; }
    }

    private static Import WrapLoad<TType, TFile>(object[] args)
    {
        var measurement = new Import();
        var success = (Action<TType, TFile>)args[1];
        var error = (Action<Exception>)args[3];
        var unavailable = (Action)args[4];
        args[1] = (Action<TType, TFile>)((type, file) =>
        {
            try { success?.Invoke(type, file); }
            finally { measurement.End(true); }
        });
        args[3] = (Action<Exception>)(exception =>
        {
            try { error?.Invoke(exception); }
            finally { measurement.End(false); }
        });
        args[4] = (Action)(() =>
        {
            try { unavailable?.Invoke(); }
            finally { measurement.End(false); }
        });
        System.Threading.Interlocked.Increment(ref importStarted);
        System.Threading.Interlocked.Increment(ref importPending);
        return measurement;
    }

    public static void AfterLoad(Import __state, Exception __exception)
    {
        if (__exception != null) __state?.End(false);
    }

    public static IEnumerable<CodeInstruction> DeferConstructor(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        var calls = list.Where(i => i.opcode == OpCodes.Callvirt && i.operand is MethodInfo m &&
            m.Name == "GenerateThumbnail" && m.GetBaseDefinition().Equals(generate.GetBaseDefinition())).ToArray();
        if (calls.Length != 1 || list.Count < 4 || !ReferenceEquals(calls[0], list[list.Count - 2]) ||
            list[list.Count - 4].opcode != OpCodes.Brfalse_S)
            throw new InvalidOperationException("Video thumbnail preference no longer guards the constructor request.");
        calls[0].opcode = OpCodes.Call;
        calls[0].operand = typeof(CatalogTexturePatch).GetMethod(nameof(Defer));
        return list;
    }

    public static IEnumerable<CodeInstruction> FixFailedCreate(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        int putBack = list.FindIndex(i => Equals(i.operand, returnObject));
        int clearLocal = putBack - 5;
        if (putBack < 6 || list[clearLocal].opcode != OpCodes.Stloc_0 || list[clearLocal - 1].opcode != OpCodes.Ldnull ||
            list[clearLocal].labels.Count != 0 || list[clearLocal - 1].labels.Count != 0 ||
            list.Count(i => Equals(i.operand, returnObject)) != 1)
            throw new InvalidOperationException("Thumbnail preparation exception path changed.");
        // The catch still performs its notification, original pool return and handler detachment.
        list[clearLocal - 1].opcode = list[clearLocal].opcode = OpCodes.Nop;
        return list;
    }

    public static void Defer(object owner)
    {
        if (!Active)
        {
            generate.Invoke(owner, null);
            return;
        }
        DeferredAssets.GetValue(owner, key => new Deferred());
        Queue.Add(new WeakReference(owner));
        DeferredCount++;
    }

    public static void Attach(Component __instance, object __0)
    {
        Deferred asset;
        if (__0 != null && DeferredAssets.TryGetValue(__0, out asset)) asset.Row = new WeakReference(__instance);
    }

    public static void BeforeRefresh(object __instance) { DeferredAssets.Remove(__instance); }

    public static void BeforeOverlay(object __instance)
    {
        try { RequestFrom(rowFile, hoverRow.GetValue(__instance)); }
        catch (Exception) { Active = false; }
    }

    public static void AfterInspect(object __instance, object __0)
    {
        try
        {
            if (!Active || __0 == null) return;
            object owner = mainAsset.GetValue(__0, null);
            if (owner == null || !prefab.DeclaringType.IsInstanceOfType(owner)) return;
            Inspectors.Remove(owner);
            Inspectors.Add(owner, new WeakReference(__instance));
        }
        catch (Exception) { Active = false; }
    }

    public static void BeforeDrag(Component __instance) { RequestFrom(rowFile, __instance); }
    public static void BeforeScene(object __instance) { RequestFrom(loadedAsset, __instance); }
    public static void BeforeInspect(object __0) { RequestFrom(mainAsset, __0); }

    private static void RequestFrom(PropertyInfo property, object target)
    {
        try { if (Active && target != null) Request(property.GetValue(target, null)); }
        catch (Exception) { Active = false; }
    }

    private static void Request(object owner)
    {
        if (owner == null || !DeferredAssets.TryGetValue(owner, out _)) return;
        if (!(bool)disposed.GetValue(owner)) generate.Invoke(owner, null);
        DeferredAssets.Remove(owner);
    }

    internal static void Tick()
    {
        if (hasError)
        {
            hasError = false;
            foreach (var entry in Leases.Where(pair => pair.Value.Error).ToArray())
            {
                try
                {
                    if (Take(entry.Key, entry.Value.Owner, true) == null) continue;
                    Failed++;
                    if (ReferenceEquals(prefab.GetValue(entry.Value.Owner), entry.Value.Object))
                        ReturnFailed(entry.Key, entry.Value);
                }
                catch (Exception) { Active = false; }
            }
        }
        if (Queue.Count == 0 || Time.realtimeSinceStartup < nextTick) return;
        nextTick = Time.realtimeSinceStartup + 0.1f;
        int started = 0;
        for (int i = 0; i < Math.Min(Queue.Count, 32) && started < 2; i++)
        {
            if (cursor >= Queue.Count) cursor = 0;
            object owner = Queue[cursor].Target;
            Deferred asset;
            if (owner == null || !DeferredAssets.TryGetValue(owner, out asset))
            {
                Queue[cursor] = Queue[Queue.Count - 1];
                Queue.RemoveAt(Queue.Count - 1);
                continue;
            }
            try
            {
                if (!Active || IsVisible(asset.Row?.Target as Behaviour, owner))
                {
                    Request(owner);
                    started++;
                }
            }
            catch (Exception) { Active = false; }
            cursor++;
        }
    }

    private static bool IsVisible(Behaviour item, object owner)
    {
        if (item == null || !item.isActiveAndEnabled || !ReferenceEquals(rowFile.GetValue(item, null), owner)) return false;
        var scroll = item.GetComponentInParent<ScrollRect>();
        var rect = item.transform as RectTransform;
        var view = scroll == null ? null : (scroll.viewport != null ? scroll.viewport : scroll.transform as RectTransform);
        // Outside a recognised scrolling list, preserve normal generation for active rows.
        if (rect == null || view == null) return true;
        rect.GetWorldCorners(Corners);
        Vector2 min = new Vector2(float.PositiveInfinity, float.PositiveInfinity);
        Vector2 max = new Vector2(float.NegativeInfinity, float.NegativeInfinity);
        foreach (Vector3 point in Corners)
        {
            Vector2 local = view.InverseTransformPoint(point);
            min = Vector2.Min(min, local);
            max = Vector2.Max(max, local);
        }
        return max.x > min.x && max.y > min.y && view.rect.Overlaps(Rect.MinMaxRect(min.x, min.y, max.x, max.y));
    }

    public static void BeforeCreate(object __instance, out VideoPlayer __state)
    {
        __state = null;
        if (!Active) return;
        try
        {
            var go = prefab.GetValue(__instance) as GameObject;
            var player = go == null ? null : go.GetComponent<VideoPlayer>();
            if (player == null || Leases.ContainsKey(player)) return;
            var lease = new Lease { Owner = __instance, Object = go,
                Frame = (VideoPlayer.FrameReadyEventHandler)Delegate.CreateDelegate(typeof(VideoPlayer.FrameReadyEventHandler), __instance, frame),
                Prepare = (VideoPlayer.EventHandler)Delegate.CreateDelegate(typeof(VideoPlayer.EventHandler), __instance, prepare) };
            player.errorReceived += OnError;
            Leases.Add(player, lease);
            __state = player;
            Started++;
        }
        catch (Exception) { Active = false; }
    }

    public static void AfterCreate(object __instance, VideoPlayer __state, Exception __exception)
    {
        if (__state == null) return;
        try
        {
            var lease = Take(__state, __instance, __exception != null || prefab.GetValue(__instance) == null);
            if (lease == null) return;
            Failed++;
            if (ReferenceEquals(prefab.GetValue(__instance), lease.Object)) ReturnFailed(__state, lease);
            else ThumbnailPatch.ReleaseDecoder(__state);
        }
        catch (Exception) { Active = false; }
    }

    public static void TakenFrame(VideoPlayer player)
    {
        try
        {
            var lease = Take(player, null, true);
            if (lease == null) return;
            Completed++;
            WeakReference weak;
            if (!Inspectors.TryGetValue(lease.Owner, out weak)) return;
            Inspectors.Remove(lease.Owner);
            var inspector = weak.Target as Component;
            if (inspector == null) return;
            var bound = boundProp.GetValue(inspector);
            if (bound != null && ReferenceEquals(mainAsset.GetValue(bound, null), lease.Owner))
            {
                var image = inspectorImage.GetValue(inspector) as Image;
                if (image != null) image.sprite = thumbnail.GetValue(lease.Owner) as Sprite;
            }
        }
        catch (Exception) { Active = false; }
    }

    public static void BeforeDispose(object __instance, bool __0)
    {
        if (!__0) return;
        DeferredAssets.Remove(__instance);
        try
        {
            var go = prefab.GetValue(__instance) as GameObject;
            var player = go == null ? null : go.GetComponent<VideoPlayer>();
            var lease = Take(player, __instance, true);
            if (lease == null) return;
            Cancelled++;
            player.frameReady -= lease.Frame;
            player.prepareCompleted -= lease.Prepare;
        }
        catch (Exception) { Active = false; }
    }

    private static Lease Take(VideoPlayer player, object owner, bool remove)
    {
        Lease lease;
        if (!remove || player == null || !Leases.TryGetValue(player, out lease) ||
            (owner != null && !ReferenceEquals(lease.Owner, owner))) return null;
        Leases.Remove(player);
        player.errorReceived -= OnError;
        return lease;
    }

    private static void OnError(VideoPlayer player, string unused)
    {
        Lease lease;
        if (player != null && Leases.TryGetValue(player, out lease))
        {
            lease.Error = true;
            hasError = true;
        }
    }

    private static void ReturnFailed(VideoPlayer player, Lease lease)
    {
        player.frameReady -= lease.Frame;
        player.prepareCompleted -= lease.Prepare;
        returnObject.Invoke(pool.GetValue(lease.Owner), new object[] { lease.Object });
        prefab.SetValue(lease.Owner, null);
        ThumbnailPatch.ReleaseDecoder(player);
    }

    internal static void Disable()
    {
        Active = false;
        foreach (var reference in Queue)
        {
            try { Request(reference.Target); }
            catch (Exception) { }
        }
        Queue.Clear();
        foreach (var player in Leases.Keys) if (player != null) player.errorReceived -= OnError;
        Leases.Clear();
    }
}
