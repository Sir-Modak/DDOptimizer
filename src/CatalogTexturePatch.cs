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
    internal const string LoadBodyHash13 = "888D7E43632697D471ECA0BC9ADBD301B889E61311132E20EC896DF04DA5B840";
    public sealed class Import
    {
        private readonly string path;
        private int ended;
        internal Import Parent;
        internal string SynchronousFailure;
        internal string DispatchKind = "unknown";
        internal bool DuplicateCurrent;
        internal bool SpriteNullPublication;
        internal string SpriteRequestFailure;
        internal string DeclineReason => DispatchKind != "sprite" ? "native-declined-" + DispatchKind :
            DuplicateCurrent ? "sprite-duplicate-current" :
            SpriteNullPublication ? "sprite-null-publication-unverified" :
            SpriteRequestFailure ?? "native-declined-sprite";
        // Load normalizes the caller's path before dispatch (native IL_001F).
        // Keep the actual cache key; early rejections still use the raw input.
        internal string NativePath;
        internal string PathForClassification => NativePath ?? path;
        internal Import(string path) { this.path = path; }
        internal void Decline(string reason)
        {
            if (ReferenceEquals(currentImport, this)) SynchronousFailure = reason;
            else End(false, reason);
        }
        internal void End(bool success, string failure = null, bool nonMedia = false)
        {
            if (System.Threading.Interlocked.Exchange(ref ended, 1) != 0) return;
            if (success) System.Threading.Interlocked.Increment(ref imported);
            else
            {
                if (nonMedia) System.Threading.Interlocked.Increment(ref importNonMedia);
                System.Threading.Interlocked.Increment(ref importFailed);
                RecordImportFailure(PathForClassification, failure);
            }
            RecordImportOutcome(PathForClassification, success ? "completed" : failure ?? "unknown");
            System.Threading.Interlocked.Decrement(ref importPending);
        }
    }
    private static long importStarted, imported, importFailed, importNonMedia;
    private static int importPending;
    [ThreadStatic] private static Import currentImport;
    private static byte[] importKey;
    private static bool fingerprintFailed;
    private static readonly List<string> ImportFailures = new List<string>();
    private static readonly List<string> ImportOutcomes = new List<string>();
    private static bool outcomeEvidenceFailed;
    private static readonly ConditionalWeakTable<Action, Import> SpriteCallbacks = new ConditionalWeakTable<Action, Import>();
    private static FieldInfo spriteUnable, spriteHandler, spriteFileInfo, spriteCache, spriteDisposed;
    private static PropertyInfo spritePath, spriteContent, spriteModified;
    private static FieldInfo textureUnable, textureLoader;
    private static PropertyInfo textureResult;
    internal static string ImportOutcomeEvidence()
    {
        lock (ImportFailures)
        {
            if (importKey == null || outcomeEvidenceFailed || ImportsPending != 0 ||
                ImportOutcomes.Count != ImportsStarted || ImportsStarted != ImportsCompleted + ImportsFailed)
                return "unavailable";
            return string.Join("\n", ImportOutcomes.OrderBy(x => x, StringComparer.Ordinal));
        }
    }

    private static void RecordImportOutcome(string path, string kind)
    {
        if (importKey == null) return;
        lock (ImportFailures)
        {
            if (outcomeEvidenceFailed) return;
            if (ImportOutcomes.Count >= 4096) { outcomeEvidenceFailed = true; return; }
            try
            {
                if (kind.StartsWith("native-error-", StringComparison.Ordinal)) kind = "native-error";
                else if (kind.StartsWith("load-exception-", StringComparison.Ordinal)) kind = "load-exception";
                using (var hmac = new System.Security.Cryptography.HMACSHA256(importKey))
                    ImportOutcomes.Add(Hex(hmac.ComputeHash(System.Text.Encoding.UTF8.GetBytes((path ?? "").ToUpperInvariant()))) + " " + kind);
            }
            catch (Exception) { outcomeEvidenceFailed = true; }
        }
    }
    private static readonly Dictionary<string, long> ImportFailureKinds = new Dictionary<string, long>(StringComparer.Ordinal);
    internal static string ImportFailureSummary
    {
        get
        {
            lock (ImportFailures)
                return ImportFailureKinds.Count == 0 ? "none" :
                    string.Join(",", ImportFailureKinds.OrderBy(x => x.Key, StringComparer.Ordinal)
                        .Select(x => x.Key + ":" + x.Value.ToString(System.Globalization.CultureInfo.InvariantCulture)));
        }
    }
    internal static string ImportFailureFingerprint
    {
        get
        {
            if (importKey == null) return "unavailable";
            lock (ImportFailures)
            {
                if (fingerprintFailed || ImportFailures.Count > 64 || ImportFailures.Count != ImportsFailed) return "unavailable";
                using (var hmac = new System.Security.Cryptography.HMACSHA256(importKey))
                    return Hex(hmac.ComputeHash(System.Text.Encoding.UTF8.GetBytes(string.Join("\n", ImportFailures.OrderBy(x => x, StringComparer.Ordinal)))));
            }
        }
    }

    private static string Hex(byte[] value) => BitConverter.ToString(value).Replace("-", "");

    internal static void ConfigureImportFingerprint(string[] args)
    {
        int index = Array.IndexOf(args, "-ddoptimizer-scenario");
        if (index < 0 || index + 1 >= args.Length || !Guid.TryParseExact(args[index + 1], "N", out _)) return;
        try
        {
            var directory = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "ddoptimizer-ab-" + args[index + 1]);
            var permit = System.IO.Path.Combine(directory, "permit");
            var keyPath = System.IO.Path.Combine(directory, "manifest-key");
            if (!System.IO.File.Exists(permit) || !System.IO.File.Exists(keyPath) ||
                System.IO.File.ReadAllText(permit) != "reference-benchmark" || new System.IO.FileInfo(keyPath).Length != 64) return;
            importKey = System.IO.File.ReadAllBytes(keyPath);
        }
        catch (System.IO.IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static void RecordImportFailure(string path, string failure)
    {
        lock (ImportFailures)
        {
            // Fixed reason codes only. Do not retain or export a file path.
            string kind = failure ?? "unknown";
            if (kind.StartsWith("native-error-", StringComparison.Ordinal)) kind = "native-error";
            else if (kind.StartsWith("load-exception-", StringComparison.Ordinal)) kind = "load-exception";
            ImportFailureKinds.TryGetValue(kind, out long count);
            ImportFailureKinds[kind] = count + 1;
            if (importKey == null || fingerprintFailed || ImportFailures.Count >= 65) return;
            try
            {
                using (var hmac = new System.Security.Cryptography.HMACSHA256(importKey))
                    ImportFailures.Add(Hex(hmac.ComputeHash(System.Text.Encoding.UTF8.GetBytes((path ?? "").ToUpperInvariant() + "\n" + failure))));
            }
            catch (Exception) { fingerprintFailed = true; }
        }
    }
    private static FieldInfo openableTypes;
    private static MethodInfo matchesFile;
    internal static long ImportsStarted => System.Threading.Interlocked.Read(ref importStarted);
    internal static long ImportsCompleted => System.Threading.Interlocked.Read(ref imported);
    internal static long ImportsFailed => System.Threading.Interlocked.Read(ref importFailed);
    internal static long ImportsNonMedia => System.Threading.Interlocked.Read(ref importNonMedia);
    internal static int ImportsPending => importPending;

    private sealed class Preview
    {
        public readonly List<WeakReference> Rows = new List<WeakReference>();
        public readonly List<WeakReference> Inspectors = new List<WeakReference>();
        public bool Deferred, Waiting, Escaped, RetryBlocked, HasCatalogBinding;
        // A queued request must keep its owner alive until started/cancelled.
        public object WaitingOwner;
        public float LastVisible;
        public Sprite Owned;
        public Lease Decoder;
    }
    internal sealed class Lease
    {
        public object Owner;
        public GameObject Object;
        public VideoPlayer Player;
        public VideoPlayer.FrameReadyEventHandler Frame;
        public VideoPlayer.EventHandler Prepare;
        public bool Error;
        public float Deadline;
        public Texture2D Texture;
        public Sprite Retired;
    }
    private static readonly ConditionalWeakTable<object, Preview> Assets = new ConditionalWeakTable<object, Preview>();
    private static readonly List<WeakReference> Queue = new List<WeakReference>();
    private static readonly Dictionary<VideoPlayer, Lease> Leases = new Dictionary<VideoPlayer, Lease>();
    private static readonly Vector3[] Corners = new Vector3[4];
    private static MethodInfo generate, frame, prepare, returnObject, spawnObject, createThumbnail;
    private static FieldInfo disposed, prefab, pool;
    private static PropertyInfo mainAsset, rowFile;
    private static MethodInfo getThumbnail;
    private static MethodInfo rowRefresh;
    private static FieldInfo preference;
    private static FieldInfo defaultThumbnail, rowImage, siblingImage, contentRefresh, refreshed;
    private static readonly HashSet<Preview> WaitingOwners = new HashSet<Preview>();
    private static int waiting => WaitingOwners.Count;
    private static FieldInfo hoverRow, boundProp, inspectorImage, thumbnail;

    private static int cursor;
    private static float nextTick;
    internal static bool Active { get; private set; }
    internal static long DeferredCount { get; private set; }
    internal static long Started { get; private set; }
    internal static long Completed { get; private set; }
    internal static long Cancelled { get; private set; }
    internal static long Failed { get; private set; }
    internal static int Pending => Leases.Count + waiting;
    internal static long Evicted { get; private set; }
    internal static long RefreshCallbackFailures { get; private set; }
    internal static string LastRefreshCallback { get; private set; } = "none";
    internal static long QueuedCancelled { get; private set; }
    internal static int Waiting => waiting;
    internal static string Failure { get; private set; } = "none";

    internal static string InstallStage { get; private set; } = "not-started";
    internal static void RejectInstall() { Fallback("install-rejected"); }

    private static void Fallback(string reason)
    {
        if (Failure == "none") Failure = reason;
        Active = false;
    }

    private static Preview Track(object owner)
    {
        if (Assets.TryGetValue(owner, out var existing)) return existing;
        var state = new Preview();
        Assets.Add(owner, state);
        Queue.Add(new WeakReference(owner));
        return state;
    }

    private const BindingFlags Instance = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;

    internal static Dictionary<string, MethodBase> Bind(Assembly game, Type row)
    {
        InstallStage = "resolve-bindings";
        Type video = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl", true);
        Type inspector = game.GetType("DynamicDungeons.Props.Inspector.BasePropInspector", true);
        var constructor = video.GetConstructors().Single();
        var create = video.GetMethod("CreateVideoThumbnail", Instance);
        var destroy = video.GetMethod("Dispose", Instance, null, new[] { typeof(bool) }, null);
        var setFile = row.GetMethod("set_LoadedFile");
        var setSibling = row.GetMethod("set_SiblingImageGO");
        var redraw = rowRefresh = row.GetMethod("OnRefresh");
        var visualizer = game.GetType("DynamicDungeons.FileHandling.UI.LoadedFilesVisualizer", true);
        var createRow = visualizer.GetMethod("CreateDragable", Instance);
        rowImage = row.GetField("image", Instance);
        siblingImage = row.GetField("siblingsImage", Instance);
        defaultThumbnail = video.GetField("defaultThumbnail", Instance);
        contentRefresh = video.GetField("contentRefreshPending", Instance);
        refreshed = video.BaseType.BaseType.GetField("refreshed", Instance);
        var drag = row.GetMethod("OnBeginDrag");
        var hasThumbnail = video.GetProperty("HasGeneratedThumbnail", Instance)?.GetGetMethod();
        var createProp = video.GetMethod("CreateProp", new[] { typeof(Vector3) });
        preference = game.GetType("DynamicDungeons.UI.FileBasedPlayerPrefs.DDPlayerPrefs", true)
            .GetField("VideoThumbnails", BindingFlags.Public | BindingFlags.Static);
        var bind = inspector.GetMethod("Bind");
        Type hover = game.GetType("DynamicDungeons.HoverMouseMenu", true);
        var overlay = hover.GetMethod("SetOverlay", Instance);
        hoverRow = hover.GetField("TempLoaded", Instance);
        boundProp = inspector.GetField("boundProp", Instance);
        inspectorImage = inspector.GetField("thumbnailImage", Instance);
        thumbnail = video.BaseType.BaseType.GetField("thumbnail", Instance);
        getThumbnail = video.BaseType.BaseType.GetProperty("Thumbnail", Instance)?.GetGetMethod();
        var load = LoadMethod(game);
        var refresh = video.GetMethod("Refresh", new[] { typeof(string) });
        generate = video.GetMethod("GenerateThumbnail", Instance);
        frame = video.GetMethod("ProcessFrame", Instance);
        prepare = video.GetMethod("OnPrepareCompleted", Instance);
        prefab = video.GetField("videoPlayerPrefab", Instance);
        pool = video.GetField("videoPlayerPooler", Instance);
        disposed = video.BaseType.BaseType.GetField("disposed", Instance);
        returnObject = pool?.FieldType.GetMethod("RemoveObject", new[] { typeof(GameObject) });
        spawnObject = pool?.FieldType.GetMethod("SpawnObject", new[] { typeof(Vector3?), typeof(Quaternion?) });
        createThumbnail = create;
        rowFile = row.GetProperty("LoadedFile");
        mainAsset = bind?.GetParameters().Single().ParameterType.GetProperty("MainAsset", Instance);
        InstallStage = "validate-bindings";
        if (generate == null || frame == null || prepare == null || prefab?.FieldType != typeof(GameObject) ||
            disposed?.FieldType != typeof(bool) || returnObject == null || spawnObject?.ReturnType != typeof(GameObject) || rowFile == null || hasThumbnail == null || mainAsset == null || preference == null ||
            new MethodBase[] { constructor, create, setFile, createProp, bind, hasThumbnail }.Any(m => m == null || Harmony.GetPatchInfo(m) != null) ||
            destroy == null || drag == null || overlay == null || hoverRow == null || refresh == null ||
            boundProp == null || inspectorImage?.FieldType != typeof(Image) || thumbnail?.FieldType != typeof(Sprite) ||
            getThumbnail == null || defaultThumbnail?.FieldType != typeof(Sprite) ||
            contentRefresh?.FieldType != typeof(bool) || refreshed?.FieldType != typeof(Action) ||
            setSibling == null || redraw == null || createRow == null ||
            rowImage?.FieldType != typeof(Image) || siblingImage?.FieldType != typeof(Image) ||
            Harmony.GetPatchInfo(getThumbnail) != null || Harmony.GetPatchInfo(createRow) != null)
            throw new InvalidOperationException("Unexpected lazy thumbnail methods.");

        return new Dictionary<string, MethodBase>
        {
            ["create"] = create, ["destroy"] = destroy, ["setFile"] = setFile, ["setSibling"] = setSibling,
            ["redraw"] = redraw, ["createRow"] = createRow, ["getThumbnail"] = getThumbnail,
            ["generate"] = generate, ["frame"] = frame, ["drag"] = drag,
            ["createProp"] = createProp, ["hasThumbnail"] = hasThumbnail, ["bind"] = bind, ["overlay"] = overlay,
            ["load"] = load, ["refresh"] = refresh, ["constructor"] = constructor
        };
    }

    private static MethodInfo LoadMethod(Assembly game)
    {
        Type fileHandler = game.GetType("DynamicDungeons.FileHandling.OpenFileHandler", true);
        var load = fileHandler.GetMethods().Single(m => m.Name == "Load" && m.GetParameters().Length == 5);
        var parameters = load.GetParameters();
        var action = parameters[1].ParameterType;
        if (!action.IsGenericType || action.GetGenericTypeDefinition() != typeof(Action<,>) ||
            parameters[0].ParameterType != typeof(string) || parameters[2].ParameterType != typeof(bool) ||
            parameters[3].ParameterType != typeof(Action<Exception>) || parameters[4].ParameterType != typeof(Action))
            throw new InvalidOperationException("Unexpected file load callbacks.");
        Type fileType = game.GetType("DynamicDungeons.FileHandling.OpenableType", true);
        openableTypes = fileType.GetField("AllTypes");
        matchesFile = fileType.GetMethod("MatchesFile", new[] { typeof(string) });
        if (openableTypes?.FieldType != fileType.MakeArrayType() || matchesFile?.ReturnType != typeof(bool))
            throw new InvalidOperationException("Unexpected file type classification.");
        return load;
    }

    internal static void InstallImportObserver(Harmony harmony, Assembly game) => InstallImportObserver(harmony, LoadMethod(game));

    private static readonly string[] NativeDispatchNames = {
        "HandleAudioLoading", "HandleSpriteLoading", "HandleVideoLoading",
        "HandleGameObjectLoading", "HandleAnimationLoading", "HandleObjLoading"
    };

    private static void InstallImportObserver(Harmony harmony, MethodBase load)
    {
        MethodBody loadBody = load.GetMethodBody();
        if (loadBody != null && loadBody.GetILAsByteArray().Length == 736)
            ThumbnailPatch.VerifyBody((MethodInfo)load, 736, LoadBodyHash13);
        var action = load.GetParameters()[1].ParameterType;
        // Exact seven-argument internal dispatches; the three-argument GameObject
        // overload has a different purpose and is deliberately not hooked.
        var handlers = NativeDispatchNames.Select(name => load.DeclaringType.GetMethod(name, Instance, null,
            new[] { typeof(string), typeof(System.IO.FileInfo), typeof(DateTime), typeof(string),
                typeof(bool), action, typeof(Action) }, null)).ToArray();
        if (handlers.Any(method => method == null || method.ReturnType != typeof(void)))
            throw new InvalidOperationException("Native import dispatch signatures changed.");
        var prefix = typeof(CatalogTexturePatch).GetMethod(nameof(BeforeLoad)).MakeGenericMethod(action.GetGenericArguments());
        var dispatch = typeof(CatalogTexturePatch).GetMethod(nameof(BeforeNativeDispatch)).MakeGenericMethod(action.GetGenericArguments());
        harmony.Patch(load, prefix: new HarmonyMethod(prefix), transpiler: Hook(nameof(ObserveLoadExits)),
            finalizer: Hook(nameof(AfterLoad)));
        foreach (var handler in handlers) harmony.Patch(handler, prefix: new HarmonyMethod(dispatch));
        // Only a reference benchmark has an ephemeral HMAC key. Observe the
        // exact native sprite completion boundary without changing its result.
        if (importKey != null)
        {
            var owner = load.DeclaringType;
            var create = owner.GetMethods(Instance).Single(m => m.Name == "CreateOrUpdateLoadedSprite" &&
                m.GetParameters().Length == 4);
            var closure = owner.GetNestedTypes(BindingFlags.Public | BindingFlags.NonPublic)
                .Single(t => t.GetMethod("<HandleSpriteLoading>b__0", Instance) != null);
            var completion = closure.GetMethod("<HandleSpriteLoading>b__0", Instance);
            spriteUnable = closure.GetField("onLoadUnableToFinish", Instance);
            spriteHandler = closure.GetField("<>4__this", Instance);
            spriteFileInfo = closure.GetField("fileInfo", Instance);
            spriteCache = owner.GetField("loadedSprites", Instance);
            var loaded = create.ReturnType;
            spriteDisposed = loaded.BaseType.BaseType.GetField("disposed", Instance);
            spritePath = loaded.GetProperty("Path", Instance);
            spriteContent = loaded.GetProperty("Asset", Instance);
            spriteModified = loaded.GetProperty("LastModifiedTime", Instance);
            if (spriteUnable?.FieldType != typeof(Action) || spriteHandler?.FieldType != owner ||
                spriteFileInfo?.FieldType != typeof(System.IO.FileInfo) || spriteCache == null ||
                !typeof(System.Collections.IDictionary).IsAssignableFrom(spriteCache.FieldType) ||
                spriteDisposed?.FieldType != typeof(bool) || spritePath?.PropertyType != typeof(string) ||
                spriteContent?.PropertyType != typeof(Sprite) || spriteModified?.PropertyType != typeof(DateTime))
                throw new InvalidOperationException("Native sprite evidence bindings changed.");
            // The exact LoadImage method passes this same failure callback
            // unchanged to LoadTexture. Observe the first native get_error
            // branch, before the callback is invoked, without replacing it.
            var iterator = owner.Assembly.GetType("DynamicDungeons.FileHandling.FileHandler+<LoadTexture>d__5", true);
            var moveNext = iterator.GetMethod("MoveNext", Instance);
            textureUnable = iterator.GetField("onLoadFailed", Instance);
            textureLoader = iterator.GetField("<loader>5__2", Instance);
            textureResult = textureLoader?.FieldType.GetProperty("result", Instance);
            if (moveNext?.ReturnType != typeof(bool) || textureUnable?.FieldType != typeof(Action) ||
                textureResult == null || !textureResult.PropertyType.IsEnum ||
                Enum.GetName(textureResult.PropertyType, 2) != "ConnectionError" ||
                Enum.GetName(textureResult.PropertyType, 3) != "ProtocolError" ||
                Enum.GetName(textureResult.PropertyType, 4) != "DataProcessingError")
                throw new InvalidOperationException("Native texture request evidence bindings changed.");
            harmony.Patch(completion, transpiler: Hook(nameof(ObserveSpriteCompletion)));
            harmony.Patch(moveNext, transpiler: Hook(nameof(ObserveTextureRequest)));
        }
    }

    public static IEnumerable<CodeInstruction> ObserveTextureRequest(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        var reads = list.Where(i => i.opcode == OpCodes.Callvirt && i.operand is MethodInfo m &&
            m.Name == "get_error" && m.DeclaringType.FullName == "UnityEngine.Networking.UnityWebRequest").ToArray();
        if (reads.Length != 2) throw new InvalidOperationException("Native texture error reads changed.");
        int at = list.IndexOf(reads[0]) + 1;
        if (at + 1 >= list.Count || list[at].opcode != OpCodes.Call ||
            !(list[at].operand is MethodInfo check) || check.DeclaringType != typeof(string) ||
            check.Name != "IsNullOrEmpty" || (list[at + 1].opcode != OpCodes.Brfalse &&
            list[at + 1].opcode != OpCodes.Brfalse_S) || list[at].labels.Count != 0 ||
            list[at].blocks.Count != 0)
            throw new InvalidOperationException("Native texture error decision changed.");
        // Original string remains on the stack; only the observer sees a copy.
        list.InsertRange(at, new[] {
            new CodeInstruction(OpCodes.Dup), new CodeInstruction(OpCodes.Ldarg_0),
            new CodeInstruction(OpCodes.Call, typeof(CatalogTexturePatch).GetMethod(nameof(ObserveTextureError)))
        });
        return list;
    }

    public static void ObserveTextureError(string error, object iterator)
    {
        if (string.IsNullOrEmpty(error) || importKey == null) return;
        try
        {
            var callback = (Action)textureUnable.GetValue(iterator);
            if (callback == null || !SpriteCallbacks.TryGetValue(callback, out var import) ||
                import.DispatchKind != "sprite") return;
            // Do not store/log the original error text, URI or file path.
            import.SpriteRequestFailure = "sprite-request-error";
            var request = textureLoader.GetValue(iterator);
            if (request == null) return;
            switch (Convert.ToInt32(textureResult.GetValue(request)))
            {
                case 2: import.SpriteRequestFailure = "sprite-request-connection"; break;
                case 3: import.SpriteRequestFailure = "sprite-request-protocol"; break;
                case 4: import.SpriteRequestFailure = "sprite-request-decode"; break;
            }
        }
        catch (Exception) { /* Evidence unavailable; never affect the native request. */ }
    }

    public static IEnumerable<CodeInstruction> ObserveSpriteCompletion(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        var calls = list.Where(i => i.opcode == OpCodes.Call && i.operand is MethodInfo m &&
            m.Name == "CreateOrUpdateLoadedSprite").ToArray();
        if (calls.Length != 1) throw new InvalidOperationException("Native sprite publication boundary changed.");
        int at = list.IndexOf(calls[0]) + 1;
        if (at >= list.Count || list[at].opcode != OpCodes.Stloc_0 ||
            list[at].labels.Count != 0 || list[at].blocks.Count != 0)
            throw new InvalidOperationException("Native sprite publication stack changed.");
        // Preserve the actual result on the stack. The original notification,
        // callback and return value are untouched.
        list.InsertRange(at, new[] {
            new CodeInstruction(OpCodes.Dup), new CodeInstruction(OpCodes.Ldarg_0),
            new CodeInstruction(OpCodes.Call, typeof(CatalogTexturePatch).GetMethod(nameof(ObserveSpriteResult)))
        });
        return list;
    }

    public static void ObserveSpriteResult(object result, object closure)
    {
        if (result != null || importKey == null) return;
        try
        {
            var callback = (Action)spriteUnable.GetValue(closure);
            if (callback == null || !SpriteCallbacks.TryGetValue(callback, out var import) ||
                import.DispatchKind != "sprite") return;
            import.SpriteNullPublication = true;
            var handler = spriteHandler.GetValue(closure);
            var file = (System.IO.FileInfo)spriteFileInfo.GetValue(closure);
            var cache = (System.Collections.IDictionary)spriteCache.GetValue(handler);
            // The pinned native method returns null only if the cache already
            // has the decoded path and neither source timestamp is newer.
            // Verify that the retained sprite is actually usable; otherwise
            // retain the original failure classification.
            string path = import.PathForClassification;
            if (string.IsNullOrEmpty(path) || file == null ||
                !string.Equals(System.IO.Path.GetFullPath(path), file.FullName, StringComparison.OrdinalIgnoreCase) ||
                !cache.Contains(path)) return;
            object cached = cache[path];
            if (cached == null || (bool)spriteDisposed.GetValue(cached) ||
                !string.Equals((string)spritePath.GetValue(cached), path, StringComparison.Ordinal)) return;
            var modified = (DateTime)spriteModified.GetValue(cached);
            var image = spriteContent.GetValue(cached) as Sprite;
            if (file.Exists && file.LastWriteTimeUtc <= modified && file.CreationTimeUtc <= modified &&
                image != null && image.texture != null && image.texture.width > 0 && image.texture.height > 0)
                import.DuplicateCurrent = true;
        }
        catch (Exception) { /* Evidence unavailable; never affect native loading. */ }
    }

    public static void BeforeNativeDispatch<TType, TFile>(MethodBase __originalMethod, string __0,
        ref Action<TType, TFile> __5, ref Action __6)
    {
        var measurement = currentImport;
        if (measurement == null) return;
        switch (__originalMethod.Name)
        {
            case "HandleAudioLoading": measurement.DispatchKind = "audio"; break;
            case "HandleSpriteLoading": measurement.DispatchKind = "sprite"; break;
            case "HandleVideoLoading": measurement.DispatchKind = "video"; break;
            case "HandleGameObjectLoading": measurement.DispatchKind = "game-object"; break;
            case "HandleAnimationLoading": measurement.DispatchKind = "animation"; break;
            case "HandleObjLoading": measurement.DispatchKind = "obj"; break;
            default: return;
        }
        measurement.NativePath = __0;
        // Public Load receives the original optional arguments unchanged. At the
        // verified internal dispatch, absent callbacks only guard notifications:
        // cache hit, successful material creation, or native failure. Supply a
        // diagnostic-only notification at that boundary, never a fake outcome.
        // Animation can delegate to Video; the existing observer is forwarded.
        if (__5 == null)
            __5 = (type, file) => measurement.End(file != null, "null-result");
        if (__6 == null)
            __6 = () => measurement.Decline(measurement.DeclineReason);
        if (importKey != null && measurement.DispatchKind == "sprite")
        {
            // The callback is a per-Load wrapper, not a shared native subscriber.
            if (!SpriteCallbacks.TryGetValue(__6, out var previous))
                SpriteCallbacks.Add(__6, measurement);
            else if (!ReferenceEquals(previous, measurement)) outcomeEvidenceFailed = true;
        }
    }

    internal static void Install(Harmony harmony, Assembly game, Type row)
    {
        var methods = Bind(game, row);
        InstallStage = "patch-create";
        harmony.Patch(methods["create"], prefix: Hook(nameof(BeforeCreate)), transpiler: Hook(nameof(FixFailedCreate)),
            finalizer: Hook(nameof(AfterCreate)));
        var cancel = Hook(nameof(BeforeDispose));
        cancel.priority = Priority.First;
        InstallStage = "patch-destroy";
        harmony.Patch(methods["destroy"], prefix: cancel);
        InstallStage = "patch-setFile";
        harmony.Patch(methods["setFile"], prefix: Hook(nameof(Detach)), postfix: Hook(nameof(Attach)));
        InstallStage = "patch-setSibling";
        harmony.Patch(methods["setSibling"], postfix: Hook(nameof(AttachSibling)));
        InstallStage = "patch-redraw";
        harmony.Patch(methods["redraw"], transpiler: Hook(nameof(ReadCatalogThumbnail)));
        InstallStage = "patch-createRow";
        harmony.Patch(methods["createRow"], transpiler: Hook(nameof(ReadCatalogThumbnail)));
        InstallStage = "patch-getThumbnail";
        harmony.Patch(methods["getThumbnail"], postfix: Hook(nameof(ProtectEscapedThumbnail)));
        InstallStage = "patch-generate";
        harmony.Patch(methods["generate"], prefix: Hook(nameof(BeforeGenerate)));
        InstallStage = "patch-frame";
        harmony.Patch(methods["frame"], prefix: Hook(nameof(BeforeFrame)), finalizer: Hook(nameof(AfterFrame)));
        InstallStage = "patch-drag";
        harmony.Patch(methods["drag"], prefix: Hook(nameof(BeforeDrag)));
        InstallStage = "patch-createProp";
        harmony.Patch(methods["createProp"], prefix: Hook(nameof(ProtectEscapedThumbnail)));
        InstallStage = "patch-hasThumbnail";
        harmony.Patch(methods["hasThumbnail"], prefix: Hook(nameof(ProtectEscapedThumbnail)));
        InstallStage = "patch-bind";
        harmony.Patch(methods["bind"], prefix: Hook(nameof(BeforeInspect)), postfix: Hook(nameof(AfterInspect)));
        InstallStage = "patch-overlay";
        harmony.Patch(methods["overlay"], prefix: Hook(nameof(BeforeOverlay)));
        // The import observer is installed independently, only for diagnostics.
        InstallStage = "patch-refresh";
        harmony.Patch(methods["refresh"], prefix: Hook(nameof(BeforeRefresh)));
        InstallStage = "patch-constructor";
        harmony.Patch(methods["constructor"], transpiler: Hook(nameof(DeferConstructor)));
        InstallStage = "complete";
        Active = true;
    }

    private static HarmonyMethod Hook(string name) => new HarmonyMethod(typeof(CatalogTexturePatch), name);

    public static void BeforeLoad<TType, TFile>(string __0, ref Action<TType, TFile> __1,
        ref Action<Exception> __3, ref Action __4, out Import __state)
    {
        // Preserve the actual optional callback values. SelectLoading intentionally
        // supplies null error/unavailable handlers. The exact native early returns
        // are observed separately, without making those arguments non-null.
        var measurement = new Import(__0) { Parent = currentImport };
        currentImport = measurement;
        var success = __1;
        var error = __3;
        var unavailable = __4;
        if (success != null)
            __1 = (type, file) =>
            {
                try { success(type, file); measurement.End(file != null, "null-result"); }
                catch { measurement.End(false, "subscriber-exception"); throw; }
            };
        if (error != null)
            __3 = exception =>
            {
                try { error(exception); }
                catch { measurement.End(false, "subscriber-exception"); throw; }
                measurement.Decline("native-error-" + (exception?.GetType().Name ?? "unknown"));
            };
        if (unavailable != null)
            __4 = () =>
            {
                try { unavailable(); }
                catch { measurement.End(false, "subscriber-exception"); throw; }
                measurement.Decline(measurement.DeclineReason);
            };
        System.Threading.Interlocked.Increment(ref importStarted);
        System.Threading.Interlocked.Increment(ref importPending);
        __state = measurement;
    }

    // Original Build 26266074 OpenFileHandler.Load has ten returns: four
    // synchronous rejection branches and six dispatches to native loaders.
    // The branch target must include the observation even when a callback is null.
    public static IEnumerable<CodeInstruction> ObserveLoadExits(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        var exits = list.Where(i => i.opcode == OpCodes.Ret).ToArray();
        var calls = list.Where(i => i.opcode == OpCodes.Call && i.operand is MethodInfo m &&
            m.Name.StartsWith("Handle", StringComparison.Ordinal) &&
            m.Name.EndsWith("Loading", StringComparison.Ordinal)).ToArray();
        string[] names = { "HandleAudioLoading", "HandleSpriteLoading", "HandleVideoLoading",
            "HandleGameObjectLoading", "HandleAnimationLoading", "HandleObjLoading" };
        if (calls.Length != names.Length || !calls.Select(i => ((MethodInfo)i.operand).Name).SequenceEqual(names))
            throw new InvalidOperationException("Native load dispatch boundaries changed.");
        int[] reason;
        bool legacy;
        if (exits.Length == 10)
        {
            legacy = true;
            if (calls.Where((i, index) => list.IndexOf(i) + 1 != list.IndexOf(exits[index + 3])).Any())
                throw new InvalidOperationException("Native load dispatch boundaries changed.");
            reason = new[] { 0, 1, 2, 9 };
        }
        else if (exits.Length == 14)
        {
            legacy = false;
            if (calls.Where((i, index) => list.IndexOf(i) + 1 != list.IndexOf(exits[index + 7])).Any())
                throw new InvalidOperationException("Native load dispatch boundaries changed.");
            // 1.3 split AppleDouble, missing-path and callback-null branches.
            reason = new[] { 0, 2, 2, 1, 1, -1, 2, -1, -1, -1, -1, -1, -1, 9 };
        }
        else throw new InvalidOperationException("Native load dispatch boundaries changed.");
        for (int index = 0; index < reason.Length; index++)
        {
            if (reason[index] < 0) continue;
            var ret = exits[index];
            int at = list.IndexOf(ret);
            if (at == 0 || (legacy && ret.labels.Count == 0) || ret.blocks.Count != 0)
                throw new InvalidOperationException("Native load rejection boundary changed.");
            var observed = new CodeInstruction(OpCodes.Ldc_I4, reason[index]);
            observed.labels.AddRange(ret.labels);
            ret.labels.Clear();
            list.Insert(at, observed);
            list.Insert(at + 1, new CodeInstruction(OpCodes.Call,
                typeof(CatalogTexturePatch).GetMethod(nameof(ObserveNativeLoadExit))));
        }
        return list;
    }

    public static void ObserveNativeLoadExit(int index)
    {
        var state = currentImport;
        if (state == null) return;
        switch (index)
        {
            case 0: state.Decline("empty-path"); break;
            case 1: state.Decline("missing-path"); break;
            case 2: state.Decline("excluded-extension"); break;
            case 9: state.Decline("unsupported-extension"); break;
        }
    }

    private static bool IsNativeNonMedia(string path)
    {
        try
        {
            if (!System.IO.File.Exists(path) && !System.IO.Directory.Exists(path)) return false;
            var types = (Array)openableTypes.GetValue(null);
            return types.Length > 0 && !types.Cast<object>().Any(type => (bool)matchesFile.Invoke(type, new object[] { path }));
        }
        catch (Exception) { return false; }
    }

    public static void AfterLoad(Import __state, Exception __exception)
    {
        if (__state == null) return;
        try
        {
            if (__exception != null) __state.End(false, "load-exception-" + __exception.GetType().Name);
            else if (__state.SynchronousFailure != null)
                __state.End(false, __state.SynchronousFailure,
                    __state.SynchronousFailure == "unsupported-extension" && IsNativeNonMedia(__state.PathForClassification));
            // An unobservable asynchronous outcome remains pending, never success.
        }
        finally
        {
            if (ReferenceEquals(currentImport, __state)) currentImport = __state.Parent;
            __state.Parent = null;
        }
    }

    public static IEnumerable<CodeInstruction> DeferConstructor(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        var calls = list.Where(i => i.opcode == OpCodes.Callvirt && i.operand is MethodInfo m &&
            m.Name == "GenerateThumbnail" && m.GetBaseDefinition().Equals(generate.GetBaseDefinition())).ToArray();
        if (calls.Length != 1 || list.Count < 6 || !ReferenceEquals(calls[0], list[list.Count - 2]))
            throw new InvalidOperationException("Unexpected constructor thumbnail dispatch.");
        var tail = list.Skip(list.Count - 6).ToArray();
        // Harmony expands short branches before the transpiler receives them.
        if (tail[0].opcode != OpCodes.Ldsfld || !Equals(tail[0].operand, preference) ||
            tail[1].opcode != OpCodes.Call || !(tail[1].operand is MethodInfo conversion) ||
            conversion.Name != "op_Implicit" || conversion.ReturnType != typeof(bool) ||
            (tail[2].opcode != OpCodes.Brfalse && tail[2].opcode != OpCodes.Brfalse_S) ||
            !(tail[2].operand is Label target) || tail[3].opcode != OpCodes.Ldarg_0 ||
            tail[5].opcode != OpCodes.Ret || !tail[5].labels.Contains(target))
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

    public static IEnumerable<CodeInstruction> ReadCatalogThumbnail(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        var reads = list.Where(i => i.opcode == OpCodes.Callvirt && Equals(i.operand, getThumbnail)).ToArray();
        if (reads.Length != 2) throw new InvalidOperationException("Catalog thumbnail reads changed.");
        foreach (var read in reads)
        {
            read.opcode = OpCodes.Call;
            read.operand = typeof(CatalogTexturePatch).GetMethod(nameof(CatalogThumbnail));
        }
        return list;
    }

    public static Sprite CatalogThumbnail(object owner) => (Sprite)thumbnail.GetValue(owner);

    // Every ordinary getter remains protected. Only the two verified row-writing methods
    // use the unpinned accessor, and both of their Image bindings are tracked below.
    public static void ProtectEscapedThumbnail(object __instance)
    {
        try
        {
            if (Assets.TryGetValue(__instance, out var state))
            {
                state.Escaped = true;
                TryRequest(__instance, state);
            }
        }
        catch (Exception) { Fallback("thumbnail-read"); }
    }

    public static void Defer(object owner)
    {
        if (!Active)
        {
            generate.Invoke(owner, null);
            return;
        }
        Track(owner).Deferred = true;
        DeferredCount++;
    }

    public static void Detach(Component __instance)
    {
        try
        {
            var owner = rowFile.GetValue(__instance, null);
            if (owner == null || !Assets.TryGetValue(owner, out var state)) return;
            state.Rows.RemoveAll(reference => !reference.IsAlive || ReferenceEquals(reference.Target, __instance));
            ReplaceRowSprite(__instance, state.Owned, (Sprite)defaultThumbnail.GetValue(owner));
        }
        catch (Exception) { Fallback("row-detach"); }
    }

    public static void Attach(Component __instance, object __0)
    {
        try
        {
            if (__0 == null || !prefab.DeclaringType.IsInstanceOfType(__0) ||
                (!Active && !Assets.TryGetValue(__0, out _))) return;
            // Bind even when the editor preference skipped constructor generation.
            // A later native Refresh can publish into those original rows.
            var state = Track(__0);
            state.HasCatalogBinding = true;
            state.Rows.Add(new WeakReference(__instance));
            AttachSibling(__instance);
        }
        catch (Exception) { Fallback("row-attach"); }
    }

    public static void AttachSibling(Component __instance)
    {
        try
        {
            var owner = rowFile.GetValue(__instance, null);
            if (owner == null || !Assets.TryGetValue(owner, out _)) return;
            var sprite = CatalogThumbnail(owner);
            var image = (Image)rowImage.GetValue(__instance);
            var sibling = (Image)siblingImage.GetValue(__instance);
            if (image != null) image.sprite = sprite;
            if (sibling != null) sibling.sprite = sprite;
        }
        catch (Exception) { Fallback("row-image"); }
    }

    public static void BeforeRefresh(object __instance)
    {
        try
        {
            if (!Active && !Assets.TryGetValue(__instance, out _)) return;
            var state = Track(__instance);
            state.Deferred = false;
            state.RetryBlocked = false;
            CancelDecoder(state);
            // Queued work reads the updated path when the main-thread pump starts it.
        }
        catch (Exception) { Fallback("reload"); }
    }

    public static void BeforeOverlay(object __instance)
    {
        try { RequestFrom(rowFile, hoverRow.GetValue(__instance)); }
        catch (Exception) { Fallback("overlay"); }
    }

    public static void AfterInspect(object __instance, object __0)
    {
        try
        {
            if (__0 == null) return;
            object owner = mainAsset.GetValue(__0, null);
            if (owner == null || !Assets.TryGetValue(owner, out var state)) return;
            state.Inspectors.RemoveAll(reference => !reference.IsAlive || ReferenceEquals(reference.Target, __instance));
            state.Inspectors.Add(new WeakReference(__instance));
        }
        catch (Exception) { Fallback("inspector"); }
    }

    public static void BeforeDrag(Component __instance) { RequestFrom(rowFile, __instance, false); }
    public static void BeforeInspect(object __0) { RequestFrom(mainAsset, __0); }

    private static void RequestFrom(PropertyInfo property, object target, bool pin = true)
    {
        try
        {
            var owner = target == null ? null : property.GetValue(target, null);
            if (owner == null || !Assets.TryGetValue(owner, out var state)) return;
            if (pin) state.Escaped = true;
            TryRequest(owner, state);
        }
        catch (Exception) { Fallback("consumer-request"); }
    }

    private static void TryRequest(object owner, Preview state)
    {
        if (!state.Deferred || state.Waiting || state.Decoder != null || state.RetryBlocked) return;
        bool wasActive = Active;
        try
        {
            if (!(bool)disposed.GetValue(owner)) generate.Invoke(owner, null);
        }
        catch (Exception)
        {
            state.Deferred = true;
            if (!wasActive) state.RetryBlocked = true;
            Fallback("request");
        }
    }

    public static bool BeforeGenerate(object __instance)
    {
        if (!Active) return true;
        var state = Track(__instance);
        if ((bool)disposed.GetValue(__instance) || state.Waiting || state.Decoder != null) return false;
        state.Waiting = true;
        state.Deferred = false;
        state.WaitingOwner = __instance;
        WaitingOwners.Add(state);
        StartQueued(__instance, state);
        return false;
    }

    private static void StartQueued(object owner, Preview state)
    {
        if (!state.Waiting || Leases.Count >= 2) return;
        EndWait(state);
        try
        {
            if ((bool)disposed.GetValue(owner)) return;
            if (prefab.GetValue(owner) == null)
            {
                var player = spawnObject.Invoke(pool.GetValue(owner), new object[] { null, null });
                if (player == null) throw new InvalidOperationException("No pooled thumbnail decoder.");
                prefab.SetValue(owner, player);
            }
            createThumbnail.Invoke(owner, null);
        }
        catch (Exception)
        {
            state.Deferred = true;
            Fallback("native-prepare");
        }
    }

    private static void EndWait(Preview state)
    {
        if (!state.Waiting) return;
        state.Waiting = false;
        WaitingOwners.Remove(state);
        state.WaitingOwner = null;
    }

    private static void ReplaceRowSprite(Component row, Sprite old, Sprite replacement)
    {
        if (old == null || row == null) return;
        var image = (Image)rowImage.GetValue(row);
        var sibling = (Image)siblingImage.GetValue(row);
        if (image != null && image.sprite == old) image.sprite = replacement;
        if (sibling != null && sibling.sprite == old) sibling.sprite = replacement;
    }

    private static bool CatalogOwns(object owner, Preview state)
    {
        if (!Active || state.Escaped || !state.HasCatalogBinding) return false;
        var callbacks = (Action)refreshed.GetValue(owner);
        if (callbacks == null || rowRefresh == null) return true;
        if (callbacks.GetInvocationList().All(callback => Equals(callback.Method, rowRefresh))) return true;
        state.Escaped = true;
        return false;
    }

    private static void ReleaseOwned(object owner, Preview state, Sprite old, Sprite replacement)
    {
        if (old == null || !CatalogOwns(owner, state)) return;
        foreach (var reference in state.Rows)
            ReplaceRowSprite(reference.Target as Component, old, replacement);
        DestroyPair(old);
    }

    private static void DestroyPair(Sprite old)
    {
        var texture = old.texture;
        UnityEngine.Object.Destroy(old);
        if (texture != null) UnityEngine.Object.Destroy(texture);
    }

    internal static void Tick()
    {
        float now = Time.realtimeSinceStartup;
        if (now < nextTick) return;
        nextTick = now + 0.1f;
        foreach (var entry in Leases.Where(pair => pair.Value.Error || now >= pair.Value.Deadline).ToArray())
        {
            FailLease(entry.Key, entry.Value);
        }
        for (int i = 0, count = Math.Min(Queue.Count, 32); i < count && Queue.Count != 0; i++)
        {
            if (cursor >= Queue.Count) cursor = 0;
            object owner = Queue[cursor].Target;
            if (owner == null || !Assets.TryGetValue(owner, out var state))
            {
                Queue[cursor] = Queue[Queue.Count - 1];
                Queue.RemoveAt(Queue.Count - 1);
                continue;
            }
            cursor++;
            try
            {
                if ((bool)disposed.GetValue(owner))
                {
                    if (state.Waiting) QueuedCancelled++;
                    EndWait(state);
                    CancelDecoder(state);
                    continue;
                }
                if (!Active)
                {
                    if (state.Waiting) { EndWait(state); state.Deferred = true; }
                    TryRequest(owner, state);
                    continue;
                }
                if (state.Waiting) StartQueued(owner, state);
                state.Rows.RemoveAll(reference => (reference.Target as Component) == null);
                if (state.Rows.Any(reference => IsVisible(reference.Target as Behaviour, owner)))
                {
                    state.LastVisible = now;
                    if (Leases.Count < 2 && waiting == 0) TryRequest(owner, state);
                }
                else if (!state.Waiting && state.Decoder == null && state.Owned != null &&
                    state.Owned == CatalogThumbnail(owner) && now - state.LastVisible >= 5f && CatalogOwns(owner, state))
                {
                    var old = state.Owned;
                    var placeholder = (Sprite)defaultThumbnail.GetValue(owner);
                    foreach (var reference in state.Rows)
                        ReplaceRowSprite(reference.Target as Component, old, placeholder);
                    if (state.Escaped)
                    {
                        foreach (var reference in state.Rows)
                            ReplaceRowSprite(reference.Target as Component, placeholder, old);
                        continue;
                    }
                    thumbnail.SetValue(owner, placeholder);
                    state.Owned = null;
                    state.Deferred = true;
                    DestroyPair(old);
                    Evicted++;
                }
            }
            catch (Exception) { Fallback("catalog-tick"); }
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
        if (!Active && !Assets.TryGetValue(__instance, out _)) return;
        try
        {
            var state = Track(__instance);
            var go = prefab.GetValue(__instance) as GameObject;
            var player = go == null ? null : go.GetComponent<VideoPlayer>();
            if (player == null || Leases.ContainsKey(player))
            {
                Fallback("pool");
                return;
            }
            var lease = new Lease { Owner = __instance, Object = go, Player = player, Deadline = Time.realtimeSinceStartup + 30f,
                Frame = (VideoPlayer.FrameReadyEventHandler)Delegate.CreateDelegate(typeof(VideoPlayer.FrameReadyEventHandler), __instance, frame),
                Prepare = (VideoPlayer.EventHandler)Delegate.CreateDelegate(typeof(VideoPlayer.EventHandler), __instance, prepare) };
            player.errorReceived += OnError;
            Leases.Add(player, lease);
            state.Decoder = lease;
            __state = player;
            Started++;
        }
        catch (Exception) { Fallback("prepare-hook"); }
    }

    public static void AfterCreate(object __instance, VideoPlayer __state, Exception __exception)
    {
        if (__state != null && Leases.TryGetValue(__state, out var lease) &&
            (__exception != null || prefab.GetValue(__instance) == null)) FailLease(__state, lease);
    }

    [ThreadStatic] private static Lease frameLease;

    public sealed class FrameState
    {
        internal Lease Current, Parent;
        internal RenderTexture RenderTarget;
    }

    public static void BeforeFrame(VideoPlayer __0, out FrameState __state)
    {
        Leases.TryGetValue(__0, out var current);
        __state = current == null && frameLease == null ? null :
            new FrameState { Current = current, Parent = frameLease, RenderTarget = RenderTexture.active };
        frameLease = current;
    }

    public static Texture2D RecordTexture(Texture2D texture)
    {
        if (frameLease != null) frameLease.Texture = texture;
        return texture;
    }

    public static void TakenFrame(VideoPlayer player)
    {
        try
        {
            var lease = Take(player);
            if (lease == null) return;
            var state = Track(lease.Owner);
            var current = CatalogThumbnail(lease.Owner);
            if (current == null || current.texture != lease.Texture)
            {
                Failed++;
                Fallback("unexpected-publication");
                return;
            }
            lease.Retired = state.Owned;
            state.Owned = current;
            Completed++;
            state.LastVisible = Time.realtimeSinceStartup;
            state.RetryBlocked = false;
            UpdateInspectors(lease.Owner, state, current);
        }
        catch (Exception) { Fallback("publish"); }
    }

    private static void UpdateInspectors(object owner, Preview state, Sprite sprite)
    {
        for (int i = state.Inspectors.Count - 1; i >= 0; i--)
        {
            var inspector = state.Inspectors[i].Target as Component;
            var bound = inspector == null ? null : boundProp.GetValue(inspector);
            if (bound == null || !ReferenceEquals(mainAsset.GetValue(bound, null), owner))
            {
                state.Inspectors.RemoveAt(i);
                continue;
            }
            var image = inspectorImage.GetValue(inspector) as Image;
            if (image != null) image.sprite = sprite;
        }
    }

    public static void NotifyRefresh(Action callbacks)
    {
        if (callbacks == null) return;
        if (frameLease == null)
        {
            callbacks();
            return;
        }

        // A delayed publication can cross a scene boundary. Notify live subscribers
        // independently and retain the original exception after the other callbacks run.
        System.Runtime.ExceptionServices.ExceptionDispatchInfo failure = null;
        foreach (Action callback in callbacks.GetInvocationList())
        {
            if (callback.Target is UnityEngine.Object target && target == null) continue;
            try { callback(); }
            catch (Exception ex)
            {
                RefreshCallbackFailures++;
                var method = callback.Method;
                LastRefreshCallback = (method.DeclaringType?.Name ?? "unknown") + "." + method.Name + "." + ex.GetType().Name;
                if (failure == null)
                    failure = System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(ex);
            }
        }
        failure?.Throw();
    }

    public static void AfterFrame(VideoPlayer __0, FrameState __state, Exception __exception)
    {
        if (__state == null) return;
        var lease = __state.Current;
        frameLease = __state.Parent;
        if (lease == null) return;
        try
        {
            var state = Track(lease.Owner);
            if (__exception != null)
            {
                RenderTexture.active = __state.RenderTarget;
                if (ReferenceEquals(state.Decoder, lease))
                {
                    var current = CatalogThumbnail(lease.Owner);
                    if (current == null || current.texture != lease.Texture)
                    {
                        if (lease.Texture != null) UnityEngine.Object.Destroy(lease.Texture);
                    }
                    else
                    {
                        lease.Retired = state.Owned;
                        state.Owned = current;
                        state.Escaped = true;
                    }
                    FailLease(__0, lease);
                }
                else
                {
                    // The native frame and pool return succeeded. A subscriber may
                    // already hold this sprite, so quarantine this asset only.
                    state.Escaped = true;
                    state.RetryBlocked = true;
                }
            }
            ReleaseOwned(lease.Owner, state, lease.Retired, state.Owned);
        }
        catch (Exception) { Fallback("frame-cleanup"); }
    }

    public static void BeforeDispose(object __instance, bool __0)
    {
        if (!__0 || !Assets.TryGetValue(__instance, out var state)) return;
        try
        {
            state.Deferred = false;
            if (state.Waiting && state.Decoder == null) QueuedCancelled++;
            EndWait(state);
            CancelDecoder(state);
            if (state.Owned != null && state.Owned == CatalogThumbnail(__instance) && CatalogOwns(__instance, state))
            {
                thumbnail.SetValue(__instance, defaultThumbnail.GetValue(__instance));
                ReleaseOwned(__instance, state, state.Owned, CatalogThumbnail(__instance));
            }
            Assets.Remove(__instance);
        }
        catch (Exception) { Fallback("dispose"); }
    }

    private static Lease Take(VideoPlayer player)
    {
        if (ReferenceEquals(player, null) || !Leases.TryGetValue(player, out var lease)) return null;
        Leases.Remove(player);
        if (Assets.TryGetValue(lease.Owner, out var state)) state.Decoder = null;
        if (player != null) player.errorReceived -= OnError;
        return lease;
    }

    private static void OnError(VideoPlayer player, string unused)
    {
        if (Leases.TryGetValue(player, out var lease)) lease.Error = true;
    }

    private static void FailLease(VideoPlayer player, Lease lease)
    {
        try
        {
            if (!Leases.TryGetValue(player, out var current) || !ReferenceEquals(lease, current) || Take(player) == null) return;
            Failed++;
            var state = Track(lease.Owner);
            state.RetryBlocked = true;
            ReturnFailed(player, lease);
            if ((bool)contentRefresh.GetValue(lease.Owner))
            {
                var old = state.Owned;
                var placeholder = (Sprite)defaultThumbnail.GetValue(lease.Owner);
                thumbnail.SetValue(lease.Owner, placeholder);
                state.Owned = null;
                UpdateInspectors(lease.Owner, state, placeholder);
                ReleaseOwned(lease.Owner, state, old, placeholder);
                // Refresh also carries the replacement path. Let the original scene subscriber
                // reopen the media even when preparation of its catalog thumbnail failed.
                ((Action)refreshed.GetValue(lease.Owner))?.Invoke();
            }
        }
        catch (Exception) { Fallback("failed-decoder-cleanup"); }
    }

    private static void CancelDecoder(Preview state)
    {
        var lease = state.Decoder;
        if (lease == null) return;
        var player = lease.Player;
        if (Take(player) == null) return;
        Cancelled++;
        ReturnFailed(player, lease);
    }

    private static void ReturnFailed(VideoPlayer player, Lease lease)
    {
        if (player != null)
        {
            player.frameReady -= lease.Frame;
            player.prepareCompleted -= lease.Prepare;
            // A cancelled or failed decoder must be stopped before it can serve another URL.
            ThumbnailPatch.StopCancelledDecoder(player);
        }
        if (ReferenceEquals(prefab.GetValue(lease.Owner), lease.Object))
        {
            prefab.SetValue(lease.Owner, null);
            if (lease.Object != null)
                returnObject.Invoke(pool.GetValue(lease.Owner), new object[] { lease.Object });
        }
    }

    internal static void Disable(bool quitting)
    {
        Active = false;
        foreach (var reference in Queue.ToArray())
        {
            var owner = reference.Target;
            if (owner == null || !Assets.TryGetValue(owner, out var state)) continue;
            try
            {
                if (state.Decoder != null)
                {
                    CancelDecoder(state);
                    state.Deferred = true;
                }
                if (state.Waiting) { EndWait(state); state.Deferred = true; }
                if (!quitting && state.Deferred && !(bool)disposed.GetValue(owner))
                    generate.Invoke(owner, null);
            }
            catch (Exception) { Fallback("shutdown"); }
        }
    }
}
