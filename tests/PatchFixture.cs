using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Security.Cryptography;
using System.Threading;
using HarmonyLib;
using UnityEngine;
using UnityEngine.UI;
using UnityEngine.Video;

internal sealed class PatchFixture
{
    public Sprite Thumbnail = null;

    private static int Main(string[] args)
    {
        try
        {
            Run(args);
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("Fixture failed: " + ex.Message);
            return 1;
        }
    }

    private static void Run(string[] args)
    {
        VerifyIlHashes(args[0]);
        FieldInfo target = typeof(PatchFixture).GetField(nameof(Thumbnail));
        Set("thumbnail", target);
        Set("installCpuCopy", true);
        var generator = new DynamicMethod("process_frame_fixture", typeof(void), Type.EmptyTypes).GetILGenerator();
        Label internalTarget = generator.DefineLabel();
        var valid = Frame(target, internalTarget);
        CodeInstruction[] patched = ThumbnailPatch.Transpile(valid).ToArray();
        if (patched.Length != valid.Count + 1 || !patched.Take(7).SequenceEqual(valid.Take(7)) ||
            ((MethodInfo)patched[7].operand).Name != nameof(ThumbnailPatch.ReleaseCpuCopy) ||
            !patched.Skip(8).SequenceEqual(valid.Skip(7)))
            throw new Exception("Narrow publication hook changed original instructions or branches.");

        var outside = Frame(target, internalTarget);
        outside[7].labels.Add(generator.DefineLabel());
        Reject(outside);
        var wrongCreation = Frame(target, internalTarget);
        wrongCreation[6] = new CodeInstruction(OpCodes.Nop);
        Reject(wrongCreation);
        var duplicate = Frame(target, internalTarget);
        duplicate.Insert(8, new CodeInstruction(OpCodes.Stfld, target));
        Reject(duplicate);

        Set("minimumEdge", 512);
        Set("mainThread", Thread.CurrentThread.ManagedThreadId);
        Sprite clip = Sprite.Create(new Texture2D(640, 480, TextureFormat.RGBA32, false), default(Rect), default(Vector2));
        if (ThumbnailPatch.ReleaseCpuCopy(clip) != clip || !clip.texture.isReadable)
            throw new Exception("Disabled patch changed the sprite.");
        Set("enabled", true);
        Sprite small = Sprite.Create(new Texture2D(384, 200, TextureFormat.RGBA32, false), default(Rect), default(Vector2));
        if (ThumbnailPatch.ReleaseCpuCopy(small) != small || !small.texture.isReadable)
            throw new Exception("Below-threshold sprite changed.");
        Sprite otherThread = null;
        var worker = new Thread(() => otherThread = ThumbnailPatch.ReleaseCpuCopy(clip));
        worker.Start();
        if (!worker.Join(2000) || otherThread != clip || !clip.texture.isReadable || ThumbnailPatch.Released != 0)
            throw new Exception("Worker thread touched a Unity preview.");
        Texture2D original = clip.texture;
        if (ThumbnailPatch.ReleaseCpuCopy(clip) != clip || clip.texture != original || original.isReadable ||
            clip.texture.width != 640 || clip.texture.height != 480 || ThumbnailPatch.Released != 1)
            throw new Exception("Publication did not preserve the original texture or failed to release its CPU copy.");
        clip.texture.isReadable = true;
        clip.texture.FailApply = true;
        if (ThumbnailPatch.ReleaseCpuCopy(clip) != clip || !clip.texture.isReadable ||
            ThumbnailPatch.IsEnabled || ThumbnailPatch.Released != 1)
            throw new Exception("CPU release exception did not preserve fallback.");
        Console.WriteLine("PASS synthetic publication guards, unchanged geometry, CPU-copy release and ordinary fallback.");
        VerifyCatalogLifecycle();
        VerifyWaitingLifetime();
    }

    private sealed class TestVideo
    {
        public Sprite Current, Default;
        public GameObject Player;
        public readonly TestPool Pool = new TestPool();
        public bool Disposed = false, ContentRefresh = false;
        public Action Refreshed = null;
        public void Frame(VideoPlayer player, long number) { }
        public void Prepare(VideoPlayer player) { }
        public void Create() { CatalogTexturePatch.BeforeCreate(this, out _); }
    }

    private sealed class TestPool
    {
        public int Returns;
        public GameObject SpawnObject(object position, object rotation)
        {
            var player = new VideoPlayer();
            player.gameObject = new GameObject { AttachedComponent = player };
            return player.gameObject;
        }
        public void RemoveObject(GameObject player) { player.activeSelf = false; Returns++; }
    }

    private sealed class TestRow : Behaviour
    {
        public TestVideo File { get; set; }
        public readonly Image Image = new Image(), Sibling = new Image();
    }

    private static void VerifyCatalogLifecycle()
    {
        var video = typeof(TestVideo);
        var row = typeof(TestRow);
        var patch = typeof(CatalogTexturePatch);
        var flags = BindingFlags.Static | BindingFlags.NonPublic;
        void Bind(string name, object member) => patch.GetField(name, flags).SetValue(null, member);
        patch.GetProperty("Active", flags).SetValue(null, true);
        Bind("disposed", video.GetField("Disposed"));
        Bind("spawnObject", typeof(TestPool).GetMethod("SpawnObject"));
        Bind("createThumbnail", video.GetMethod("Create"));
        Bind("thumbnail", video.GetField("Current"));
        Bind("defaultThumbnail", video.GetField("Default"));
        Bind("contentRefresh", video.GetField("ContentRefresh"));
        Bind("refreshed", video.GetField("Refreshed"));
        Bind("prefab", video.GetField("Player"));
        Bind("pool", video.GetField("Pool"));
        Bind("returnObject", typeof(TestPool).GetMethod("RemoveObject"));
        Bind("frame", video.GetMethod("Frame"));
        Bind("prepare", video.GetMethod("Prepare"));
        Bind("rowFile", row.GetProperty("File"));
        Bind("rowImage", row.GetField("Image"));
        Bind("siblingImage", row.GetField("Sibling"));

        var placeholder = Sprite.Create(new Texture2D(2, 2), default, default);
        TestVideo Asset() => new TestVideo { Default = placeholder, Current = placeholder };
        var first = Asset();
        var second = Asset();
        CatalogTexturePatch.Defer(first);
        CatalogTexturePatch.Defer(second);
        var third = Asset();
        CatalogTexturePatch.BeforeGenerate(first);
        CatalogTexturePatch.BeforeGenerate(first);
        CatalogTexturePatch.BeforeGenerate(second);
        CatalogTexturePatch.BeforeGenerate(third);
        if (CatalogTexturePatch.Waiting != 1 || CatalogTexturePatch.Pending != 3 || third.Player != null)
            throw new Exception("Native preparation did not deduplicate or respect the lease limit.");
        CatalogTexturePatch.BeforeDispose(third, true);
        third.Disposed = true;
        CatalogTexturePatch.BeforeDispose(second, true);
        second.Disposed = true;
        if (CatalogTexturePatch.Pending != 1) throw new Exception("Cancelling preparation retained a slot.");

        Action<int, string> callback = (kind, path) => { };
        Action<Exception> error = null;
        Action unavailable = null;
        CatalogTexturePatch.BeforeLoad("fixture.mp4", ref callback, ref error, ref unavailable, out var import);
        if (error != null || unavailable != null) throw new Exception("Optional native callbacks were replaced.");
        callback(0, "test");
        CatalogTexturePatch.AfterLoad(import, null);
        if (CatalogTexturePatch.ImportsPending != 0 || CatalogTexturePatch.ImportsCompleted != 1)
            throw new Exception("Native callback did not complete its import.");
        VerifyImportObservation();
        VerifyInternalDispatchObservation();
        VerifySpriteDuplicateEvidence();

        Sprite Publish(TestVideo owner, Action notification = null)
        {
            CatalogTexturePatch.BeforeGenerate(owner);
            var player = owner.Player.GetComponent<VideoPlayer>();
            CatalogTexturePatch.BeforeFrame(player, out var state);
            var texture = CatalogTexturePatch.RecordTexture(new Texture2D(640, 480));
            owner.Current = Sprite.Create(texture, default, default);
            owner.Player = null;
            CatalogTexturePatch.TakenFrame(player);
            Exception failure = null;
            try { CatalogTexturePatch.NotifyRefresh(notification); }
            catch (NullReferenceException ex) { failure = ex; }
            CatalogTexturePatch.AfterFrame(player, state, failure);
            if (notification != null && failure == null)
                throw new Exception("A native subscriber exception was lost.");
            return owner.Current;
        }

        var one = new TestRow { File = first };
        var two = new TestRow { File = first };
        CatalogTexturePatch.Attach(one, first);
        CatalogTexturePatch.Attach(two, first);
        var old = Publish(first);
        CatalogTexturePatch.AttachSibling(one);
        CatalogTexturePatch.AttachSibling(two);
        one.isActiveAndEnabled = true;
        Time.realtimeSinceStartup = 6;
        CatalogTexturePatch.Tick();
        if (old.Destroyed) throw new Exception("A live catalog binding lost its texture.");
        one.isActiveAndEnabled = false;
        Time.realtimeSinceStartup = 12;
        CatalogTexturePatch.Tick();
        if (first.Current != placeholder || one.Image.sprite != placeholder || one.Sibling.sprite != placeholder ||
            two.Image.sprite != placeholder || two.Sibling.sprite != placeholder || !old.Destroyed || !old.texture.Destroyed ||
            placeholder.Destroyed || CatalogTexturePatch.Evicted != 1)
            throw new Exception("Eviction did not release an exclusively owned pair after clearing every image.");

        var replacement = Publish(first);
        CatalogTexturePatch.ProtectEscapedThumbnail(first);
        Time.realtimeSinceStartup = 18;
        CatalogTexturePatch.Tick();
        if (!CatalogTexturePatch.Active || first.Current != replacement || replacement.Destroyed)
            throw new Exception("A preview borrowed by scene or inspector was evicted.");

        var initiallyDisabled = Asset();
        var laterRow = new TestRow { File = initiallyDisabled, isActiveAndEnabled = true };
        CatalogTexturePatch.Attach(laterRow, initiallyDisabled);
        CatalogTexturePatch.BeforeRefresh(initiallyDisabled);
        var reloaded = Publish(initiallyDisabled);
        CatalogTexturePatch.AttachSibling(laterRow);
        Time.realtimeSinceStartup = 24;
        CatalogTexturePatch.Tick();
        if (reloaded.Destroyed || laterRow.Image.sprite != reloaded)
            throw new Exception("A native reload lost a row created with video thumbnails disabled.");

        var wrong = new VideoPlayer { url = "old" };
        wrong.gameObject = new GameObject { AttachedComponent = wrong };
        first.Player = wrong.gameObject;
        CatalogTexturePatch.BeforeCreate(first, out _);
        CatalogTexturePatch.BeforeRefresh(first);
        if (first.Player != null || first.Pool.Returns != 1 || wrong.Stops != 1 || wrong.url != "" ||
            CatalogTexturePatch.Pending != 0 || CatalogTexturePatch.Cancelled != 2 || CatalogTexturePatch.QueuedCancelled != 1)
            throw new Exception("Reimport did not cancel its previous decoder before pool return.");
        var isolated = Asset();
        var isolatedRow = new TestRow { File = isolated };
        CatalogTexturePatch.Attach(isolatedRow, isolated);
        bool subsequentSubscriberRan = false;
        Action callbacks = () => throw new NullReferenceException("Simulated late native subscriber.");
        callbacks += () => subsequentSubscriberRan = true;
        var pinned = Publish(isolated, callbacks);

        var unrelated = Asset();
        var unrelatedRow = new TestRow { File = unrelated };
        CatalogTexturePatch.Attach(unrelatedRow, unrelated);
        var released = Publish(unrelated);
        Time.realtimeSinceStartup = 35;
        CatalogTexturePatch.Tick();
        if (!subsequentSubscriberRan || !CatalogTexturePatch.Active || pinned.Destroyed ||
            !released.Destroyed || CatalogTexturePatch.Pending != 0 ||
            CatalogTexturePatch.RefreshCallbackFailures != 1)
            throw new Exception("A late refresh callback affected another asset's lifecycle.");
        Console.WriteLine("PASS synthetic catalog lifetime, multi-row eviction, pinned consumers and cancelled preparation.");
    }

    private static void VerifyImportObservation()
    {
        var patch = typeof(CatalogTexturePatch);
        var flags = BindingFlags.Static | BindingFlags.NonPublic;
        patch.GetField("importKey", flags).SetValue(null, Enumerable.Repeat((byte)0x45, 64).ToArray());
        long started = CatalogTexturePatch.ImportsStarted, completed = CatalogTexturePatch.ImportsCompleted;
        long failed = CatalogTexturePatch.ImportsFailed;
        Action<int, string> success = null;
        Action<Exception> error = null;
        Action unavailable = null;
        CatalogTexturePatch.BeforeLoad<int, string>("missing.mp4", ref success, ref error, ref unavailable, out var missing);
        if (success != null || error != null || unavailable != null)
            throw new Exception("Native null callback semantics changed.");
        CatalogTexturePatch.ObserveNativeLoadExit(1);
        CatalogTexturePatch.AfterLoad(missing, null);
        string fingerprint = CatalogTexturePatch.ImportFailureFingerprint;
        if (CatalogTexturePatch.ImportsFailed != failed + 1 || CatalogTexturePatch.ImportsPending != 0 ||
            fingerprint == "unavailable" || CatalogTexturePatch.ImportFailureSummary != "missing-path:1")
            throw new Exception("Native no-callback return was not classified.");

        int seen = 0;
        success = (kind, file) => seen++;
        unavailable = () => seen++;
        CatalogTexturePatch.BeforeLoad<int, string>("excluded.ext", ref success, ref error, ref unavailable, out var excluded);
        unavailable();
        CatalogTexturePatch.ObserveNativeLoadExit(2);
        CatalogTexturePatch.AfterLoad(excluded, null);
        if (seen != 1 || CatalogTexturePatch.ImportFailureSummary != "excluded-extension:1,missing-path:1" ||
            fingerprint == CatalogTexturePatch.ImportFailureFingerprint)
            throw new Exception("Native branch reason or fingerprint was lost.");

        // Synchronous nested calls must restore their parent's state.
        success = (kind, file) => seen++;
        unavailable = null;
        CatalogTexturePatch.BeforeLoad<int, string>("outer.mp4", ref success, ref error, ref unavailable, out var outer);
        Action<int, string> innerSuccess = null;
        Action<Exception> innerError = null;
        Action innerUnavailable = null;
        CatalogTexturePatch.BeforeLoad<int, string>("", ref innerSuccess, ref innerError, ref innerUnavailable, out var inner);
        CatalogTexturePatch.ObserveNativeLoadExit(0);
        CatalogTexturePatch.AfterLoad(inner, null);
        CatalogTexturePatch.AfterLoad(outer, null);
        success(0, "loaded");
        success(0, "loaded-again");
        if (seen != 3 || CatalogTexturePatch.ImportsCompleted != completed + 1 ||
            CatalogTexturePatch.ImportsFailed != failed + 3 || CatalogTexturePatch.ImportsPending != 0)
            throw new Exception("Nested/asynchronous or repeated native callback accounting failed.");

        var expected = new InvalidOperationException("subscriber");
        success = (kind, file) => throw expected;
        CatalogTexturePatch.BeforeLoad<int, string>("subscriber.mp4", ref success, ref error, ref unavailable, out var subscriber);
        try { success(0, "loaded"); throw new Exception("Subscriber exception swallowed."); }
        catch (InvalidOperationException ex) { if (!ReferenceEquals(ex, expected)) throw; }
        CatalogTexturePatch.AfterLoad(subscriber, expected);
        if (CatalogTexturePatch.ImportsStarted != started + 5 || CatalogTexturePatch.ImportsFailed != failed + 4 ||
            CatalogTexturePatch.ImportsPending != 0 || !CatalogTexturePatch.ImportFailureSummary.Contains("subscriber-exception:1"))
            throw new Exception("Subscriber exception was duplicated or hidden.");
        Console.WriteLine("PASS native import observer: null callbacks, exact rejection branches, nested/async completion, duplicate notification and subscriber exception.");
    }

    // Same argument positions as the two verified internal native handlers.
    private static void HandleVideoLoading(string path, FileInfo file, DateTime time, string tag,
        bool cached, Action<int, string> completed, Action unavailable) { }

    private static void HandleAnimationLoading(string path, FileInfo file, DateTime time, string tag,
        bool cached, Action<int, string> completed, Action unavailable) { }

    private static void VerifyInternalDispatchObservation()
    {
        var flags = BindingFlags.Static | BindingFlags.NonPublic;
        var video = typeof(PatchFixture).GetMethod("HandleVideoLoading", flags);
        var animation = typeof(PatchFixture).GetMethod("HandleAnimationLoading", flags);
        long started = CatalogTexturePatch.ImportsStarted, completed = CatalogTexturePatch.ImportsCompleted;
        long failed = CatalogTexturePatch.ImportsFailed;
        Action<int, string> success = null;
        Action<Exception> error = null;
        Action unavailable = null;

        CatalogTexturePatch.BeforeLoad<int, string>("preload.webm", ref success, ref error, ref unavailable, out var preload);
        if (success != null || error != null || unavailable != null)
            throw new Exception("Public preload callbacks were changed.");
        CatalogTexturePatch.BeforeNativeDispatch(video, Path.GetFullPath("preload.webm"), ref success, ref unavailable);
        if (success == null || unavailable == null) throw new Exception("Internal preload outcome was not observed.");
        CatalogTexturePatch.AfterLoad(preload, null);
        success(0, "native asset");
        success(0, "same asset");
        if (CatalogTexturePatch.ImportsCompleted != completed + 1 || CatalogTexturePatch.ImportsPending != 0)
            throw new Exception("Native preload completion was lost or counted twice.");

        success = (kind, file) => { };
        unavailable = null;
        CatalogTexturePatch.BeforeLoad<int, string>("declined.webm", ref success, ref error, ref unavailable, out var rejected);
        var originalSuccess = success;
        CatalogTexturePatch.BeforeNativeDispatch(animation, Path.GetFullPath("declined.webm"), ref success, ref unavailable);
        var internalError = unavailable;
        CatalogTexturePatch.BeforeNativeDispatch(video, Path.GetFullPath("declined.webm"), ref success, ref unavailable);
        if (success != originalSuccess || unavailable != internalError)
            throw new Exception("Native forwarding replaced an existing callback.");
        CatalogTexturePatch.AfterLoad(rejected, null);
        unavailable();
        if (CatalogTexturePatch.ImportsFailed != failed + 1 || CatalogTexturePatch.ImportsPending != 0 ||
            !CatalogTexturePatch.ImportFailureSummary.Contains("native-declined-video:1"))
            throw new Exception("The asynchronous native failure was not observed at its final dispatch.");

        success = null;
        unavailable = null;
        CatalogTexturePatch.BeforeLoad<int, string>("synchronous.webm", ref success, ref error, ref unavailable, out var sync);
        CatalogTexturePatch.BeforeNativeDispatch(video, Path.GetFullPath("synchronous.webm"), ref success, ref unavailable);
        unavailable();
        CatalogTexturePatch.AfterLoad(sync, null);
        if (CatalogTexturePatch.ImportsStarted != started + 3 || CatalogTexturePatch.ImportsCompleted != completed + 1 ||
            CatalogTexturePatch.ImportsFailed != failed + 2 || CatalogTexturePatch.ImportsPending != 0)
            throw new Exception("Synchronous internal decline was not finalized.");
        Console.WriteLine("PASS internal load observation: native preload, forwarded dispatch, async/sync decline, unchanged public callbacks.");
    }

    private sealed class SpriteFixture
    {
        public bool Disposed;
        public string Path { get; set; }
        public Sprite MainAsset { get; set; }
        public DateTime LastModifiedTime { get; set; }
    }

    private sealed class SpriteCacheFixture
    {
        public readonly Dictionary<string, SpriteFixture> Cache = new Dictionary<string, SpriteFixture>();
    }

    private sealed class SpriteCompletionFixture
    {
        public Action Unable;
        public SpriteCacheFixture Handler;
        public FileInfo File;
    }

    private static void HandleSpriteLoading(string path, FileInfo file, DateTime time, string tag,
        bool cached, Action<int, string> completed, Action unavailable) { }

    private static void VerifySpriteDuplicateEvidence()
    {
        var flags = BindingFlags.Static | BindingFlags.NonPublic;
        var patch = typeof(CatalogTexturePatch);
        void Bind(string name, object member) => patch.GetField(name, flags).SetValue(null, member);
        Bind("spriteUnable", typeof(SpriteCompletionFixture).GetField("Unable"));
        Bind("spriteHandler", typeof(SpriteCompletionFixture).GetField("Handler"));
        Bind("spriteFileInfo", typeof(SpriteCompletionFixture).GetField("File"));
        Bind("spriteCache", typeof(SpriteCacheFixture).GetField("Cache"));
        Bind("spriteDisposed", typeof(SpriteFixture).GetField("Disposed"));
        Bind("spritePath", typeof(SpriteFixture).GetProperty("Path"));
        Bind("spriteContent", typeof(SpriteFixture).GetProperty("MainAsset"));
        Bind("spriteModified", typeof(SpriteFixture).GetProperty("LastModifiedTime"));
        string path = System.IO.Path.GetTempFileName();
        try
        {
            var cache = new SpriteCacheFixture();
            var asset = new SpriteFixture { Path = path, MainAsset = Sprite.Create(new Texture2D(8, 8), default, default),
                LastModifiedTime = DateTime.UtcNow.AddSeconds(5) };
            cache.Cache.Add(path, asset);
            var handler = typeof(PatchFixture).GetMethod("HandleSpriteLoading", flags);
            // Public caller may use a different spelling of the same file;
            // original Load normalizes it before calling HandleSpriteLoading.
            string alias = Path.Combine(Path.GetDirectoryName(path), ".", Path.GetFileName(path));
            if (alias == path || Path.GetFullPath(alias) != path)
                throw new Exception("Invalid path alias fixture.");
            foreach (bool valid in new[] { true, false })
            {
                Action<int, string> success = null;
                Action<Exception> error = null;
                Action unavailable = null;
                long failed = CatalogTexturePatch.ImportsFailed;
                CatalogTexturePatch.BeforeLoad<int, string>(alias, ref success, ref error, ref unavailable, out var state);
                CatalogTexturePatch.BeforeNativeDispatch(handler, path, ref success, ref unavailable);
                if (state.PathForClassification != path)
                    throw new Exception("Observer did not use the exact native cache key.");
                CatalogTexturePatch.AfterLoad(state, null);
                asset.Disposed = !valid;
                var closure = new SpriteCompletionFixture { Handler = cache, File = new FileInfo(path), Unable = unavailable };
                CatalogTexturePatch.ObserveSpriteResult(null, closure);
                unavailable();
                if (state.DuplicateCurrent != valid || CatalogTexturePatch.ImportsFailed != failed + 1 ||
                    CatalogTexturePatch.ImportsPending != 0)
                    throw new Exception("Duplicate-current sprite evidence changed native outcome or accepted a disposed sprite.");
            }
            if (!CatalogTexturePatch.ImportFailureSummary.Contains("sprite-duplicate-current:1") ||
                !CatalogTexturePatch.ImportFailureSummary.Contains("sprite-null-publication-unverified:1"))
                throw new Exception("Distinct native sprite outcomes were not retained.");
            // A real native request failure may occur even when the file is
            // independently cached; without the null-publication signal it
            // must NOT be called a duplicate.
            asset.Disposed = false;
            Action<int, string> loaded = null;
            Action<Exception> loadError = null;
            Action unable = null;
            long failedBefore = CatalogTexturePatch.ImportsFailed;
            CatalogTexturePatch.BeforeLoad<int, string>(alias, ref loaded, ref loadError, ref unable, out var genuine);
            CatalogTexturePatch.BeforeNativeDispatch(handler, path, ref loaded, ref unable);
            CatalogTexturePatch.AfterLoad(genuine, null);
            unable();
            if (genuine.DuplicateCurrent || CatalogTexturePatch.ImportsFailed != failedBefore + 1 ||
                CatalogTexturePatch.ImportsPending != 0 ||
                !CatalogTexturePatch.ImportFailureSummary.Contains("native-declined-sprite:1"))
                throw new Exception("Real request failure was concealed by a cache hit.");
            VerifyNativeTextureError(path, handler, Bind);
            Console.WriteLine("PASS sprite duplicate evidence: canonical cache key, disposed cache rejection, genuine request failure preserved.");
        }
        finally { File.Delete(path); }
    }

    private enum RequestResult { InProgress, Success, ConnectionError, ProtocolError, DataProcessingError }
    private sealed class RequestFixture
    {
        public RequestResult Result { get; set; }
    }
    private sealed class RequestIteratorFixture
    {
        public Action Unable;
        public RequestFixture Loader;
    }
    private static void VerifyNativeTextureError(string path, MethodBase handler, Action<string, object> bind)
    {
        bind("textureUnable", typeof(RequestIteratorFixture).GetField("Unable"));
        bind("textureLoader", typeof(RequestIteratorFixture).GetField("Loader"));
        bind("textureResult", typeof(RequestFixture).GetProperty("Result"));
        var cases = new[] {
            new { Result = RequestResult.ConnectionError, Reason = "sprite-request-connection" },
            new { Result = RequestResult.ProtocolError, Reason = "sprite-request-protocol" },
            new { Result = RequestResult.DataProcessingError, Reason = "sprite-request-decode" },
            new { Result = RequestResult.Success, Reason = "sprite-request-error" }
        };
        foreach (var item in cases)
        {
            Action<int, string> success = null;
            Action<Exception> error = null;
            Action unavailable = null;
            long failed = CatalogTexturePatch.ImportsFailed;
            CatalogTexturePatch.BeforeLoad<int, string>(path, ref success, ref error, ref unavailable, out var state);
            CatalogTexturePatch.BeforeNativeDispatch(handler, path, ref success, ref unavailable);
            CatalogTexturePatch.AfterLoad(state, null);
            var iterator = new RequestIteratorFixture { Unable = unavailable, Loader = new RequestFixture { Result = item.Result } };
            CatalogTexturePatch.ObserveTextureError("", iterator);
            if (state.SpriteRequestFailure != null) throw new Exception("Successful request was treated as failed.");
            CatalogTexturePatch.ObserveTextureError("synthetic private error", iterator);
            unavailable();
            if (state.DeclineReason != item.Reason || state.DuplicateCurrent || state.SpriteNullPublication ||
                CatalogTexturePatch.ImportsFailed != failed + 1 || CatalogTexturePatch.ImportsPending != 0)
                throw new Exception("Native request error classification or callback accounting failed.");
        }
        Console.WriteLine("PASS exact texture error branch: connection/protocol/decode/other, original failure count preserved.");
    }

    private static void VerifyWaitingLifetime()
    {
        var placeholder = Sprite.Create(new Texture2D(2, 2), default, default);
        TestVideo Asset() => new TestVideo { Default = placeholder, Current = placeholder };
        var first = Asset();
        var second = Asset();
        CatalogTexturePatch.BeforeGenerate(first);
        CatalogTexturePatch.BeforeGenerate(second);
        // Keep only a weak reference to the third queued owner.
        var queued = QueueUnreferenced(placeholder);
        GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect();
        if (!queued.IsAlive || CatalogTexturePatch.Waiting != 1 || CatalogTexturePatch.Pending != 3)
            throw new Exception("Queued owner was collected with an outstanding request.");
        CatalogTexturePatch.BeforeDispose(first, true); first.Disposed = true;
        var third = (TestVideo)queued.Target;
        Time.realtimeSinceStartup += 10;
        CatalogTexturePatch.Tick();
        if (CatalogTexturePatch.Waiting != 0 || third.Player == null || CatalogTexturePatch.Pending != 2)
            throw new Exception("A queued owner did not receive the released decoder slot.");
        CatalogTexturePatch.BeforeDispose(second, true); second.Disposed = true;
        CatalogTexturePatch.BeforeDispose(third, true); third.Disposed = true;
        if (CatalogTexturePatch.Pending != 0 || CatalogTexturePatch.Waiting != 0)
            throw new Exception("Queued/active disposal left outstanding work.");
        Console.WriteLine("PASS waiting lifetime: queued request survives GC, advances and releases its decoder.");
    }

    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    private static WeakReference QueueUnreferenced(Sprite placeholder)
    {
        var asset = new TestVideo { Default = placeholder, Current = placeholder };
        CatalogTexturePatch.BeforeGenerate(asset);
        return new WeakReference(asset);
    }

    private static void VerifyIlHashes(string report)
    {
        string[] lines = File.ReadAllLines(report);
        if (lines.Length == 0) throw new Exception("Synthetic method IL report is empty.");
        var module = typeof(Sprite).Assembly.ManifestModule;
        foreach (string line in lines)
        {
            string[] columns = line.Split(' ');
            byte[] il = module.ResolveMethod(int.Parse(columns[0])).GetMethodBody().GetILAsByteArray();
            if (Convert.ToHexString(SHA256.HashData(il)) != columns[1])
                throw new Exception("Fixture method IL hash differs from Reflection.");
        }
        Console.WriteLine("PASS local metadata: PE IL hashes match Reflection on synthetic methods.");
    }

    private static void Set(string name, object value)
    {
        typeof(ThumbnailPatch).GetField(name, BindingFlags.NonPublic | BindingFlags.Static).SetValue(null, value);
    }

    private static List<CodeInstruction> Frame(FieldInfo field, Label branch)
    {
        var entry = new CodeInstruction(OpCodes.Ldarg_0);
        entry.labels.Add(branch);
        return new List<CodeInstruction>
        {
            new CodeInstruction(OpCodes.Ldc_I4_0), new CodeInstruction(OpCodes.Brfalse_S, branch),
            entry, new CodeInstruction(OpCodes.Ldloc_0), new CodeInstruction(OpCodes.Ldloc_1),
            new CodeInstruction(OpCodes.Ldloc_2),
            new CodeInstruction(OpCodes.Call, typeof(Sprite).GetMethod("Create", new[] { typeof(Texture2D), typeof(Rect), typeof(Vector2) })),
            new CodeInstruction(OpCodes.Stfld, field), new CodeInstruction(OpCodes.Ret)
        };
    }

    private static void Reject(List<CodeInstruction> instructions)
    {
        try { ThumbnailPatch.Transpile(instructions).ToArray(); }
        catch (InvalidOperationException) { return; }
        throw new Exception("An invalid publication boundary was accepted.");
    }
}
