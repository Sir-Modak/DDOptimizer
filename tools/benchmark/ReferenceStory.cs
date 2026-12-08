using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using DynamicDungeons.Campaigns;
using DynamicDungeons.FileHandling;
using DynamicDungeons.FileHandling.LoadedFiles;
using DynamicDungeons.Props;
using DynamicDungeons.SaveLoadSystem;
using DynamicDungeons.SaveLoadSystem.SceneHandling;
using DynamicDungeons.Stories;
using DynamicDungeons.StoryBackground;
using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;
using UIMisc;

internal sealed partial class EditorScenario
{
    private sealed class ReferenceAsset
    {
        public string Id, Role, Source, Path, SHA256;
        public long Bytes;
        public int Width, Height;
        public float X, Y, Fraction;
    }

    // Native serialization can rewrite a selected media path. Keep the identity
    // of each prop in the owned story, and validate content after native reload.
    private sealed class ReferenceSnapshot
    {
        public readonly Dictionary<string, int> PropIds = new Dictionary<string, int>();
    }

    private readonly Dictionary<string, ReferenceSnapshot> referenceSnapshots =
        new Dictionary<string, ReferenceSnapshot>(StringComparer.Ordinal);

    private ReferenceAsset[] ReadReferencePlan()
    {
        var entries = File.ReadAllLines(Path.Combine(root, "reference-plan"), Encoding.UTF8).Select(line =>
        {
            string[] a = line.Split('\t');
            if (a.Length != 11) throw new InvalidDataException("reference-plan-columns");
            return new ReferenceAsset
            {
                Id = a[0], Role = a[1], Source = a[2],
                Path = Encoding.UTF8.GetString(Convert.FromBase64String(a[3])),
                Width = int.Parse(a[4], CultureInfo.InvariantCulture), Height = int.Parse(a[5], CultureInfo.InvariantCulture),
                X = float.Parse(a[6], CultureInfo.InvariantCulture), Y = float.Parse(a[7], CultureInfo.InvariantCulture),
                Fraction = float.Parse(a[8], CultureInfo.InvariantCulture),
                Bytes = long.Parse(a[9], CultureInfo.InvariantCulture), SHA256 = a[10]
            };
        }).ToArray();
        if (entries.Length != 13 || entries.Select(x => x.Id).Distinct().Count() != 13 ||
            entries.Any(x => !File.Exists(x.Path) || x.Width < 1 || x.Height < 1 || x.Bytes <= 0 ||
                new FileInfo(x.Path).Length != x.Bytes || x.SHA256.Length != 64 ||
                x.SHA256.Any(c => !Uri.IsHexDigit(c))))
            throw new InvalidDataException("reference-plan-invalid");
        return entries;
    }

    private static bool SameAsset(LoadedFile asset, ReferenceAsset expected)
    {
        if (asset == null || string.IsNullOrEmpty(asset.Path)) return false;
        try { return string.Equals(Path.GetFullPath(asset.Path), expected.Path, StringComparison.OrdinalIgnoreCase); }
        catch (ArgumentException) { return false; }
    }

    private static Prop[] MatchingProps(ReferenceAsset asset) =>
        Find<Prop>().Where(p => p != null && SameAsset(p.MainAsset, asset)).ToArray();

    private void VerifyReferenceContent(Prop prop, ReferenceAsset expected, string phase)
    {
        stage = "reference-" + phase + "-content-" + expected.Id;
        var asset = prop.MainAsset;
        if (asset == null || string.IsNullOrEmpty(asset.Path))
            throw new InvalidOperationException("reference-unbound-asset");
        bool video = expected.Role == "video-prop" || expected.Role == "weather-add" || expected.Id == "background";
        if (video ? !(asset is LoadedVideoUrl) : !(asset is LoadedSprite))
        {
            stage += "-type";
            throw new InvalidOperationException("reference-content-type");
        }
        // Only read the resource bound to an expected prop in our own campaign.
        // Do not inspect unrelated files, follow network paths or export paths.
        string path = Path.GetFullPath(asset.Path);
        if (!Path.IsPathRooted(asset.Path) || path.StartsWith(@"\\", StringComparison.Ordinal))
        {
            stage += "-path";
            throw new InvalidOperationException("reference-content-path");
        }
        var file = new FileInfo(path);
        if (!file.Exists || file.Length != expected.Bytes)
        {
            stage += "-length";
            throw new InvalidOperationException("reference-content-length");
        }
        using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
        using (var sha = SHA256.Create())
        {
            string hash = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
            if (!string.Equals(hash, expected.SHA256, StringComparison.OrdinalIgnoreCase))
            {
                stage += "-hash";
                throw new InvalidOperationException("reference-content-hash");
            }
        }
        ReferenceEvidence(phase + "-" + expected.Id + "-content",
            SameAsset(asset, expected) ? "original-path-sha256-verified" : "native-resolved-path-sha256-verified");
    }

    private void ReferenceEvidence(string key, string value)
    {
        // Only fixed asset IDs, stages and non-personal status codes.
        File.AppendAllText(Path.Combine(root, "reference-evidence"), key + "=" + value + "\n", Encoding.UTF8);
    }

    private void VerifyStoredReference(SaveFileStorage storage, string uid, ReferenceAsset[] assets)
    {
        string scene = assets.Single(a => a.Role == "background").Id;
        stage = "reference-readback-" + scene;
        if (!OwnsCampaign(storage) || !referenceSnapshots.TryGetValue(scene, out var snapshot))
            throw new InvalidOperationException("reference-readback-ownership");
        // Use the native deserializer, including its asset reference resolution.
        // No hand-written archive format, no changes to the saved story.
        StoryData data = storage.LoadStoryData(uid);
        if (data == null || data.UID != uid || data.backgroundProp == null ||
            data.backgroundProp.propData == null || data.props == null || data.props.Length != assets.Length - 1)
        {
            stage += "-structure";
            throw new InvalidOperationException("reference-readback-structure");
        }
        foreach (var a in assets)
        {
            stage = "reference-readback-" + scene + "-" + a.Id;
            PropData[] matches = a.Role == "background" ? new[] { data.backgroundProp.propData } :
                data.props.Where(x => x != null && x.propId == snapshot.PropIds[a.Id]).ToArray();
            if (matches.Length != 1 || matches[0].propId != snapshot.PropIds[a.Id])
            {
                stage += "-id";
                throw new InvalidOperationException("reference-readback-id");
            }
            var item = matches[0];
            bool video = a.Role == "video-prop" || a.Role == "weather-add" || a.Id == "background";
            if (video)
            {
                var v = item as PropVideoData;
                if (v == null || string.IsNullOrEmpty(v.pathToVideo) || !v.autoPlay || !v.loop || !v.mute)
                {
                    stage += "-video";
                    throw new InvalidOperationException("reference-readback-video");
                }
            }
            else
            {
                var image = item as PropSpriteData;
                if (image == null || string.IsNullOrEmpty(image.pathToImage))
                {
                    stage += "-image";
                    throw new InvalidOperationException("reference-readback-image");
                }
            }
            if (a.Role == "weather-add" && !item.isOverlay)
            {
                stage += "-overlay";
                throw new InvalidOperationException("reference-readback-overlay");
            }
        }
        ReferenceEvidence("readback-" + scene, "native-structure-and-ids-verified");
    }

    private static object Property(object target, string name) =>
        target.GetType().GetProperty(name, Members)?.GetValue(target, null) ??
        throw new MissingMemberException(target.GetType().Name, name);

    private static void SetReactive(object target, string name, object value)
    {
        object reactive = Property(target, name);
        var setter = reactive.GetType().GetProperty("Value", Members);
        if (setter == null || !setter.CanWrite) throw new MissingMemberException(name);
        setter.SetValue(reactive, value, null);
    }

    private static bool VideoReadyFor(Prop p, ReferenceAsset a)
    {
        if (p == null) return false;
        object resolution = Property(p, "Resolution");
        return resolution is Vector2Int size && size.x == a.Width && size.y == a.Height &&
            Convert.ToDouble(Property(p, "PlaybackLength"), CultureInfo.InvariantCulture) > 0;
    }

    private static double Playback(Prop p) => Convert.ToDouble(Property(p, "PlaybackTime"), CultureInfo.InvariantCulture);

    private static void NativeCreateProp(LoadedFile asset, Vector3 position)
    {
        // Original LoadedFile.CreateProp dispatch, without reading the user's hotkey state.
        Assembly game = typeof(Prop).Assembly;
        Type command = game.GetType("DynamicDungeons.Props.Commands.CreatePropCommand", true);
        Type processor = game.GetType("DynamicDungeons.Command.CommandProcessor", true);
        Type commandInterface = game.GetType("DynamicDungeons.Command.ICommand", true);
        var ctor = command.GetConstructor(Members, null, new[] { typeof(LoadedFile), typeof(Vector3) }, null);
        var instance = processor.GetMethod("get_Instance", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
        var execute = processor.GetMethod("ExecuteCommand", Members, null, new[] { commandInterface }, null);
        if (ctor == null || instance == null || execute == null) throw new MissingMethodException("native-create-prop");
        execute.Invoke(instance.Invoke(null, null), new[] { ctor.Invoke(new object[] { asset, position }) });
    }

    private static void NativeAdditiveOverlay(Prop prop)
    {
        // Native DelayOverlay sets BehindGrid and the overlay reactive state. Do not
        // select hierarchy child zero (the UI handler is asynchronous and ambiguous).
        SetReactive(prop, "BehindGrid", true);
        prop.IsOverlay.Value = true;
        object effects = Property(prop, "ImageEffectSprite");
        Type type = effects.GetType();
        var material = type.GetField("material", Members)?.GetValue(effects) as Material;
        const BindingFlags fields = BindingFlags.Static | BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
        var src = type.GetField("ID_BLEND_SRC_MODE", fields);
        var dst = type.GetField("ID_BLEND_DST_MODE", fields);
        if (material == null || src == null || dst == null) throw new MissingMemberException("native-blend-material");
        int sourceId = (int)src.GetValue(effects), destId = (int)dst.GetValue(effects);
        if (!material.HasProperty(sourceId) || !material.HasProperty(destId)) throw new InvalidOperationException("native-blend-shader");
        Func<bool> additive = () =>
            material.GetInt(destId) == (int)UnityEngine.Rendering.BlendMode.One &&
            (material.GetInt(sourceId) == (int)UnityEngine.Rendering.BlendMode.One ||
             material.GetInt(sourceId) == (int)UnityEngine.Rendering.BlendMode.SrcAlpha);
        if (additive()) return;
        // Discover the native blend selection only on this owned temporary weather prop,
        // verify the actual shader factors rather than assuming a dropdown index.
        object mode = Property(effects, "BlendMode");
        int previous = (int)Property(mode, "Value");
        for (int candidate = 0; candidate < 4; candidate++)
        {
            SetReactive(effects, "BlendMode", candidate);
            if (additive()) return;
        }
        SetReactive(effects, "BlendMode", previous);
        throw new InvalidOperationException("native-additive-mode-not-confirmed");
    }

    private IEnumerable ReferenceHeader(SaveFileStorage storage, int index, string savedUid = null, ReferenceAsset[] savedAssets = null)
    {
        foreach (var frame in Wait("reference-campaign", () => OwnsCampaign(storage) &&
            Find<DDSceneManager>().Any(x => x.IsCurrentSceneCampaign) && Find<StoryHeaderUI>().Length >= 2 &&
            EventSystem.current != null, 90f)) yield return frame;
        var headers = Find<StoryHeaderUI>().OrderBy(x => x.IdInStoryMatrix.y).ThenBy(x => x.IdInStoryMatrix.x).ToArray();
        if (headers.Length < 2 || headers[0].IdInStoryMatrix == headers[1].IdInStoryMatrix)
            throw new InvalidOperationException("reference-header-matrix");
        if (savedUid != null) VerifyStoredReference(storage, savedUid, savedAssets);
        stage = "reference-header-click-" + index;
        headers[index].OnPointerClick(new PointerEventData(EventSystem.current) { pointerId = -1 });
        foreach (var frame in Wait("reference-story", () => OwnsCampaign(storage) &&
            Find<DDSceneManager>().Any(x => x.IsCurrentSceneStory && !x.IsTransitioningToStory) &&
            Find<Story>().Length == 1 && Find<StoryMainUI>().Length == 1 &&
            Find<OpenFileHandler>().Length == 1 && Find<StoryBackgroundManager>().Length == 1 && Camera.main != null, 90f))
            yield return frame;
    }

    private IEnumerable ReturnReference(SaveFileStorage storage)
    {
        if (!OwnsCampaign(storage)) throw new InvalidOperationException("reference-foreign-campaign");
        Find<DDSceneManager>().Single().ReturnFromStoryToCampaign();
        foreach (var frame in Wait("reference-return", () => OwnsCampaign(storage) &&
            Find<DDSceneManager>().Any(x => x.IsCurrentSceneCampaign) &&
            Find<Campaign>().Length == 1 && Find<StoryHeaderUI>().Length >= 2, 90f)) yield return frame;
    }

    private IEnumerable PopulateReference(SaveFileStorage storage, ReferenceAsset[] assets, string title)
    {
        if (!OwnsCampaign(storage)) throw new InvalidOperationException("reference-foreign-campaign");
        var loader = Find<OpenFileHandler>().Single();
        var loaded = new Dictionary<string, LoadedFile>();
        foreach (var a in assets)
        {
            stage = "reference-load-" + a.Id;
            LoadedFile value = loader.LoadAllFromCache().Select(x => x.LoadedFile).FirstOrDefault(x => SameAsset(x, a));
            if (value == null)
            {
                bool ended = false, failed = false;
                loader.Load(a.Path, (kind, file) => { value = file; ended = true; }, true,
                    exception => { failed = true; ended = true; }, () => { failed = true; ended = true; });
                foreach (var frame in Wait(stage, () => ended, 60f)) yield return frame;
                if (failed || !SameAsset(value, a)) throw new InvalidOperationException("reference-load-failed");
            }
            if (!SameAsset(value, a)) throw new InvalidOperationException("reference-asset-mismatch");
            if (a.Source == "Assets") storage.AddToLoadedAssets(value.Path);
            loaded.Add(a.Id, value);
        }
        var mapAsset = assets.Single(x => x.Role == "background");
        var background = Find<StoryBackgroundManager>().Single();
        stage = "reference-background-" + mapAsset.Id;
        if (loaded[mapAsset.Id] is LoadedVideoUrl video) background.SetBackground(video);
        else if (loaded[mapAsset.Id] is LoadedSprite image) background.SetBackground(image);
        else throw new InvalidOperationException("reference-background-type");
        foreach (var frame in Wait(stage, () => background.HasBackground && SameAsset(background.BackgroundProp.MainAsset, mapAsset) &&
            background.PropBounds.HasValue && background.PropBounds.Value.size.x > 0f &&
            (mapAsset.Id != "background" || VideoReadyFor(background.BackgroundProp, mapAsset)), 90f)) yield return frame;
        background.FitBackgroundToStoryView();
        yield return null;
        Bounds map = background.PropBounds.Value;
        if (map.size.x <= 0f || map.size.y <= 0f) throw new InvalidOperationException("reference-background-bounds");
        foreach (var a in assets.Where(x => x.Role != "background"))
        {
            stage = "reference-place-" + a.Id;
            if (MatchingProps(a).Length != 0) throw new InvalidOperationException("reference-duplicate-prop");
            Vector3 position = new Vector3(map.min.x + map.size.x * a.X, map.min.y + map.size.y * a.Y, 0f);
            NativeCreateProp(loaded[a.Id], position);
            foreach (var frame in Wait(stage, () => MatchingProps(a).Length == 1, 45f)) yield return frame;
            Prop prop = MatchingProps(a).Single();
            if (a.Role == "video-prop" || a.Role == "weather-add")
                foreach (var frame in Wait(stage, () => VideoReadyFor(prop, a), 90f)) yield return frame;
            if (a.Role == "weather-add")
            {
                NativeAdditiveOverlay(prop);
                yield return null;
                if (!prop.IsOverlay.Value) throw new InvalidOperationException("reference-overlay-not-enabled");
            }
            else
            {
                Vector3 old = prop.WorldSize.Value;
                float width = map.size.x * a.Fraction;
                prop.WorldSize.Value = new Vector3(width, width * a.Height / a.Width, old.z);
                Vector3 oldPosition = prop.Position.Value;
                prop.Position.Value = new Vector3(position.x, position.y, oldPosition.z);
                yield return null;
                if (Mathf.Abs(prop.Bounds.size.x - width) > Mathf.Max(.01f, width * .02f))
                    throw new InvalidOperationException("reference-prop-scale");
            }
        }
        foreach (var frame in ConfirmReference(storage, assets, true)) yield return frame;
        stage = "reference-save-identity";
        var story = Find<Story>().Single();
        story.Title.Value = title;
        // A newly opened header must have a nonempty UID before SaveFile2.SaveStory.
        // Establish it in the owned campaign and the live story, never in another save.
        int sceneIndex = mapAsset.Id == "background" ? 0 : 1;
        var campaignData = storage.LoadCampaignData();
        var matrix = campaignData.StoryMatrix;
        if (matrix.GetLength(0) != 2 || matrix.GetLength(1) != 1)
            throw new InvalidOperationException("reference-save-matrix");
        var header = matrix[sceneIndex, 0];
        if (header == null) throw new InvalidOperationException("reference-save-header");
        if (string.IsNullOrEmpty(story.UID))
        {
            story.UID = string.IsNullOrEmpty(header.UID) ? Guid.NewGuid().ToString("N") : header.UID;
        }
        if (!string.IsNullOrEmpty(header.UID) && header.UID != story.UID)
            throw new InvalidOperationException("reference-save-uid-conflict");
        header.UID = story.UID;
        header.title = title;
        matrix[sceneIndex, 0] = header;
        campaignData.StoryMatrix = matrix;
        if (!storage.SaveCampaignData(campaignData)) throw new InvalidOperationException("reference-save-header-failed");

        stage = "reference-serialize";
        StoryData data = story.ToDataClass();
        if (data == null || string.IsNullOrEmpty(data.UID) || data.UID != story.UID)
        {
            stage = "reference-save-uid";
            throw new InvalidOperationException("reference-save-uid");
        }
        if (data.backgroundProp == null || data.backgroundProp.propData == null ||
            data.backgroundProp.propData.propId != background.BackgroundProp.PropId)
        {
            stage = "reference-save-background";
            throw new InvalidOperationException("reference-save-background");
        }
        // Validate the exact native serialized prop IDs, not just live hierarchy counts.
        var expectedIds = new HashSet<int>(assets.Where(x => x.Role != "background")
            .Select(x => MatchingProps(x).Single().PropId));
        var serializedIds = data.props == null ? new int[0] :
            data.props.Where(x => x != null).Select(x => x.propId).ToArray();
        if (expectedIds.Count != assets.Length - 1 || data.props == null ||
            serializedIds.Length != data.props.Length || serializedIds.Distinct().Count() != serializedIds.Length ||
            !expectedIds.SetEquals(serializedIds))
        {
            stage = "reference-save-props-expected-" + expectedIds.Count + "-actual-" + serializedIds.Length +
                "-missing-" + expectedIds.Except(serializedIds).Count() +
                "-extra-" + serializedIds.Except(expectedIds).Count();
            throw new InvalidOperationException("reference-save-props");
        }
        // Index image is cosmetic; save the native scene first, then let the ordinary
        // transition and close paths update campaign metadata. Reopening remains mandatory.
        // Capture live-to-serialized IDs before SaveStoryData rewrites paths.
        var snapshot = new ReferenceSnapshot();
        foreach (var a in assets)
            snapshot.PropIds.Add(a.Id, MatchingProps(a).Single().PropId);
        if (assets.Where(x => x.Role != "background").Select(x => snapshot.PropIds[x.Id]).Distinct().Count() != assets.Length - 1)
            throw new InvalidOperationException("reference-snapshot-duplicate-id");
        stage = "reference-native-save";
        if (!storage.SaveStoryData(data, false)) throw new InvalidOperationException("reference-native-save-failed");
        referenceSnapshots.Add(mapAsset.Id, snapshot);
        ReferenceEvidence("save-" + mapAsset.Id, "native-save-verified");
    }

    private IEnumerable ConfirmReference(SaveFileStorage storage, ReferenceAsset[] assets, bool configure)
    {
        var background = Find<StoryBackgroundManager>().Single();
        var mapAsset = assets.Single(x => x.Role == "background");
        string phase = (configure ? "create-" : "reopen-") + mapAsset.Id;
        stage = "reference-" + phase + "-ownership";
        if (!OwnsCampaign(storage))
            throw new InvalidOperationException("reference-foreign-campaign");

        // Native Story.FromDataClass builds the background and calls LoadAsset.
        // DDSceneManager's transition flag is not an asset-completion barrier.
        // Separate structural readiness, resource binding and verified content.
        foreach (var frame in Wait("reference-" + phase + "-background-object",
            () => background != null && background.HasBackground && background.BackgroundProp != null, 60f))
            yield return frame;
        Prop map = background.BackgroundProp;
        foreach (var frame in Wait("reference-" + phase + "-background-binding",
            () => map != null && map.MainAsset != null && !string.IsNullOrEmpty(map.MainAsset.Path), 60f))
            yield return frame;
        if (!configure && map.PropId != referenceSnapshots[mapAsset.Id].PropIds[mapAsset.Id])
        {
            stage = "reference-" + phase + "-background-id";
            throw new InvalidOperationException("reference-background-id");
        }
        if (configure && !SameAsset(map.MainAsset, mapAsset))
        {
            stage = "reference-" + phase + "-background-source";
            throw new InvalidOperationException("reference-background-source");
        }

        var videos = new Dictionary<Prop, double>();
        foreach (var a in assets)
        {
            Prop prop;
            if (a.Role == "background") prop = map;
            else if (configure)
            {
                foreach (var frame in Wait("reference-" + phase + "-prop-" + a.Id,
                    () => MatchingProps(a).Length == 1, 60f)) yield return frame;
                prop = MatchingProps(a).Single();
            }
            else
            {
                int propId = referenceSnapshots[mapAsset.Id].PropIds[a.Id];
                Func<Prop[]> find = () => Find<Prop>().Where(p => p != null && p != map && p.PropId == propId).ToArray();
                foreach (var frame in Wait("reference-" + phase + "-prop-object-" + a.Id,
                    () => find().Length == 1, 60f)) yield return frame;
                prop = find().Single();
            }
            foreach (var frame in Wait("reference-" + phase + "-asset-binding-" + a.Id,
                () => prop != null && prop.MainAsset != null && !string.IsNullOrEmpty(prop.MainAsset.Path), 60f))
                yield return frame;
            if (!OwnsCampaign(storage)) throw new InvalidOperationException("reference-foreign-campaign");
            VerifyReferenceContent(prop, a, phase);
            stage = "reference-" + phase + "-properties-" + a.Id;
            if (a.Role == "weather-add" && !prop.IsOverlay.Value) throw new InvalidOperationException("reference-overlay-unverified");
            bool isVideo = a.Role == "video-prop" || a.Role == "weather-add" || a.Id == "background";
            if (!isVideo)
            {
                // A bound LoadedSprite alone does not establish a rendered image.
                foreach (var frame in Wait("reference-" + phase + "-sprite-" + a.Id,
                    () => prop is PropSprite sprite && sprite.Sprite != null && sprite.Sprite.texture != null &&
                        sprite.Sprite.texture.width > 0 && sprite.Sprite.texture.height > 0, 60f)) yield return frame;
                continue;
            }
            foreach (var frame in Wait("reference-" + phase + "-video-" + a.Id,
                () => VideoReadyFor(prop, a), 90f)) yield return frame;
            if (configure)
            {
                SetReactive(prop, "Autoplay", true);
                SetReactive(prop, "Loop", true);
                SetReactive(prop, "Mute", true);
                SetReactive(prop, "IsPlaying", true);
            }
            videos.Add(prop, Playback(prop));
        }
        // Confirm every selected video actually advances while all are present.
        var advanced = new HashSet<Prop>();
        foreach (var frame in Wait("reference-playback", () =>
        {
            foreach (var pair in videos)
                if (Math.Abs(Playback(pair.Key) - pair.Value) > .02) advanced.Add(pair.Key);
            return advanced.Count == videos.Count;
        }, 12f)) yield return frame;
        if (videos.Count != (mapAsset.Id == "background" ? 8 : 0)) throw new InvalidOperationException("reference-video-count");
        ReferenceEvidence(phase, "verified-videos-" + videos.Count + "-assets-" + assets.Length);
    }

    private IEnumerable ObserveReferenceScene(SaveFileStorage storage, int index, ReferenceAsset[] assets)
    {
        foreach (var frame in ReferenceHeader(storage, index)) yield return frame;
        string map = assets.Single(a => a.Role == "background").Id;
        if (!referenceSnapshots.ContainsKey(map))
        {
            var snapshot = new ReferenceSnapshot();
            foreach (var asset in assets)
            {
                foreach (var frame in Wait("benchmark-binding-" + asset.Id, () => MatchingProps(asset).Length == 1, 60f))
                    yield return frame;
                snapshot.PropIds.Add(asset.Id, MatchingProps(asset).Single().PropId);
            }
            referenceSnapshots.Add(map, snapshot);
        }
        foreach (var frame in ConfirmReference(storage, assets, false)) yield return frame;
    }


    private bool CpuProfile => cpuProfile;
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();
    private sealed class CpuUnityWindow : IDisposable
    {
        private readonly EditorScenario owner;
        private readonly string phase;
        private readonly System.Collections.Generic.List<Unity.Profiling.ProfilerRecorder> recorders =
            new System.Collections.Generic.List<Unity.Profiling.ProfilerRecorder>();
        private readonly System.Collections.Generic.List<string> names=new System.Collections.Generic.List<string>();
        private readonly double begin;
        private bool done;
        public CpuUnityWindow(EditorScenario owner,string phase)
        {
            this.owner=owner;this.phase=phase;
            begin=Time.realtimeSinceStartupAsDouble;
            var sw=System.Diagnostics.Stopwatch.StartNew();
            var available=new System.Collections.Generic.List<Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle>();
            var labels=new System.Collections.Generic.List<string>();
            try{
                Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle.GetAvailable(available);
                // Only relevant built-in/managed markers; no new callbacks or
                // patches. Inclusive durations are never added to OS CPU time.
                // Prefer exact presentation/decoder markers over general frame
                // timing; selection does not depend on unspecified enumeration order.
                foreach(var h in available.OrderBy(h=>{
                    string n=Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle.GetDescription(h).Name??"";
                    if(System.Text.RegularExpressions.Regex.IsMatch(n,@"PropVideo|AVPro|CatalogTexturePatch|Video.*(Decode|Update|Frame|Texture)",System.Text.RegularExpressions.RegexOptions.IgnoreCase))return 0;
                    if(System.Text.RegularExpressions.Regex.IsMatch(n,@"Video|Texture.*(Upload|Copy|Update)|Blit|Canvas|Layout",System.Text.RegularExpressions.RegexOptions.IgnoreCase))return 1;
                    return 2;
                }).ThenBy(h=>Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle.GetDescription(h).Name,StringComparer.Ordinal)){
                    var d=Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle.GetDescription(h);
                    string n=d.Name;
                    if(n==null || !System.Text.RegularExpressions.Regex.IsMatch(n,@"^[A-Za-z0-9_.: +()-]{1,100}$"))continue;
                    if(!System.Text.RegularExpressions.Regex.IsMatch(n,@"Video|AVPro|PropVideo|Texture.*(Upload|Copy|Update)|Blit|Canvas|Layout|CatalogTexturePatch|Main Thread|Render Thread",System.Text.RegularExpressions.RegexOptions.IgnoreCase))continue;
                    string unit=d.UnitType.ToString();
                    labels.Add(n+" | "+unit);
                    if(recorders.Count>=8 || unit!="TimeNanoseconds" || names.Contains(n))continue;
                    try{
                        var r=new Unity.Profiling.ProfilerRecorder(h,32768,
                            Unity.Profiling.ProfilerRecorderOptions.SumAllSamplesInFrame|Unity.Profiling.ProfilerRecorderOptions.StartImmediately);
                        if(!r.Valid){r.Dispose();continue;}
                        recorders.Add(r);names.Add(n);
                    }catch{}
                }
                owner.Write("cpu-available-"+phase,string.Join("\n",labels.Take(150)));
            }catch{owner.Write("cpu-available-"+phase,"unavailable");}
            owner.Write("cpu-recorder-start-"+phase,FormattableString.Invariant($"{recorders.Count} {sw.Elapsed.TotalMilliseconds:F3}"));
        }
        public void Dispose()
        {
            if(done)return;done=true;
            var sw=System.Diagnostics.Stopwatch.StartNew();
            var rows=new System.Collections.Generic.List<string>();
            for(int i=0;i<recorders.Count;i++){
                var r=recorders[i];
                try{
                    r.Stop();var samples=r.ToArray();
                    rows.Add(FormattableString.Invariant($"{names[i]} | {r.UnitType} | {samples.Length} | {samples.Sum(x=>(double)x.Count):F0} | {samples.Sum(x=>(double)x.Value):F0} | {(r.WrappedAround||samples.Length>=32768?1:0)}"));
                }catch{rows.Add(names[i]+" | unavailable");}
                finally{r.Dispose();}
            }
            owner.Write("cpu-markers-"+phase,string.Join("\n",rows));
            owner.Write("cpu-recorder-end-"+phase,FormattableString.Invariant($"{Time.realtimeSinceStartupAsDouble-begin:F3} {sw.Elapsed.TotalMilliseconds:F3}"));
        }
    }
    private static string CpuSafeValue(object value)
    {
        if(value==null)return "unavailable";
        // Never stringify arbitrary objects or path-bearing properties.
        if(!(value is Enum)&&!(value is bool)&&!(value is string)&&!(value is int)&&!(value is uint)&&!(value is long)&&!(value is float)&&!(value is double))return "unavailable";
        string text=Convert.ToString(value,CultureInfo.InvariantCulture);
        return System.Text.RegularExpressions.Regex.IsMatch(text??"",@"^[A-Za-z0-9_.+-]{1,80}$")?text:"unavailable";
    }
    private static object CpuMember(object o,string name)
    {
        if(o==null)return null;
        try{
            var prop=o.GetType().GetProperty(name,Members);
            if(prop!=null&&prop.GetIndexParameters().Length==0)return prop.GetValue(o,null);
            return RField(o.GetType(),name)?.GetValue(o);
        }catch{return null;}
    }
    private void CpuVideoSnapshot(string phase)
    {
        var rows=new System.Collections.Generic.List<string>();
        foreach(var p in SmokeProps("animated").Where(x=>x.MainAsset is LoadedVideoUrl)){
            var player=RValue(p,"videoPlayer") as Component;
            var vp=player as UnityEngine.Video.VideoPlayer;
            if(vp!=null){
                rows.Add(FormattableString.Invariant($"unity | {p.PropId} | {vp.isPlaying} | {vp.isPrepared} | {vp.width} | {vp.height} | {vp.frameRate:F3} | {vp.frame} | {vp.playbackSpeed:F3} | {vp.isLooping} | {vp.skipOnDrop} | {vp.renderMode}"));
            }else if(player!=null&&player.GetType().FullName=="RenderHeads.Media.AVProVideo.MediaPlayer"){
                var opt=CpuMember(player,"PlatformOptionsWindows")??CpuMember(player,"_optionsWindows")??CpuMember(player,"OptionsWindows");
                var control=CpuMember(player,"Control");
                var settings=new[]{"videoApi","VideoApi","useHardwareDecoding","UseHardwareDecoding","useTextureMips","UseTextureMips"}
                    .Select(n=>n+"="+CpuSafeValue(CpuMember(opt,n)));
                // These fields are present on the installed AVPro WindowsMediaPlayer
                // (C1 prepare metadata); enabled hardware option is not actual decode.
                var info=CpuMember(player,"Info");
                var tex=RAvTexture(player);
                rows.Add("avpro | "+p.PropId+" | "+string.Join(" | ",settings)+" | control="+(control==null?"unavailable":CpuSafeValue(control.GetType().Name))+
                    " | effective-api="+CpuSafeValue(CpuMember(control,"_videoApi"))+
                    " | effective-hardware-option="+CpuSafeValue(CpuMember(control,"_useHardwareDecoding"))+
                    " | info="+(info==null?"unavailable":CpuSafeValue(info.GetType().Name))+
                    " | texture-width="+(tex==null?"unavailable":tex.width.ToString(CultureInfo.InvariantCulture))+
                    " | texture-height="+(tex==null?"unavailable":tex.height.ToString(CultureInfo.InvariantCulture)));
            }else rows.Add("unavailable | "+p.PropId);
        }
        Write("cpu-video-"+phase,string.Join("\n",rows));
    }


    // C1.1 uses only the existing exact owned scene and read-only native APIs.
    // No new product patch, callback instrumentation, quality or timeline seek.
    private static object C11Call(object o,string method,Type[] types,object[] args)
    {
        if(o==null)return null;
        try{
            var m=o.GetType().GetMethod(method,Members,null,types,null);
            return m?.Invoke(o,args);
        }catch{return null;}
    }
    private static object C11Call(object o,string method)=>C11Call(o,method,Type.EmptyTypes,null);
    private static string C11Text(object v)
    {
        if(v==null)return "unavailable";
        if(!(v is Enum)&&!(v is bool)&&!(v is string)&&!(v is int)&&!(v is uint)&&!(v is long)&&!(v is ulong)&&!(v is float)&&!(v is double)&&!(v is ushort))return "unavailable";
        string t=Convert.ToString(v,CultureInfo.InvariantCulture);
        return System.Text.RegularExpressions.Regex.IsMatch(t??"",@"^[A-Za-z0-9 ._()+:-]{1,120}$")?t:"unavailable";
    }
    private static Component C11Player(Prop p)=>RValue(p,"videoPlayer") as Component;
    private static bool C11Playing(Prop p)
    {
        var player=C11Player(p);
        if(player is UnityEngine.Video.VideoPlayer vp)return vp.isPlaying;
        return C11Call(CpuMember(player,"Control"),"IsPlaying") is bool b&&b;
    }
    private static bool C11AudioAbsent(Prop p)
    {
        var player=C11Player(p);
        if(player is UnityEngine.Video.VideoPlayer vp)return vp.audioTrackCount==0;
        return C11Call(CpuMember(player,"Info"),"HasAudio") is bool b&&!b;
    }
    private static void C11SetPlaying(Prop p,bool play)
    {
        if(C11Playing(p)==play)return;
        var player=C11Player(p);
        if(player is UnityEngine.Video.VideoPlayer vp){if(play)vp.Play();else vp.Pause();return;}
        if(player==null||player.GetType().FullName!="RenderHeads.Media.AVProVideo.MediaPlayer")throw new InvalidOperationException("c11-player");
        var m=player.GetType().GetMethod(play?"Play":"Pause",Members,null,Type.EmptyTypes,null);
        if(m==null)throw new MissingMethodException("c11-play-pause");
        m.Invoke(player,null);
    }
    private static string C11SavedFlags(Prop[] props)
    {
        return string.Join("\n",props.OrderBy(p=>p.PropId).Select(p=>{
            var d=p.ToDataClass();
            return p.PropId+" "+string.Join(" ",new[]{"autoPlay","loop","volume","mute"}.Select(n=>C11Text(CpuMember(d,n))));
        }));
    }
    private string C11Topology()
    {
        return string.Join("\n",Camera.allCameras.OrderBy(c=>c.GetInstanceID()).Select(c=>
            FormattableString.Invariant($"camera {c.GetInstanceID()} {c.targetDisplay} {c.isActiveAndEnabled} {c.cullingMask} {c.pixelWidth} {c.pixelHeight} {c.targetTexture!=null}"))
            .Concat(Display.displays.Select((d,i)=>FormattableString.Invariant($"display {i} {d.active} {d.renderingWidth} {d.renderingHeight}"))));
    }
    private string C11PlayerStats(Prop[] videos,bool descriptors)
    {
        var rows=new List<string>();
        foreach(var p in videos.OrderBy(x=>x.PropId)){
            var pl=C11Player(p);
            if(pl is UnityEngine.Video.VideoPlayer vp){
                var rt=vp.targetTexture;
                rows.Add(FormattableString.Invariant($"unity {p.PropId} {vp.GetInstanceID()} playing={vp.isPlaying} prepared={vp.isPrepared} frame={vp.frame} time={vp.time:F4} frames={vp.frameCount} fps={vp.frameRate:F3} speed={vp.playbackSpeed:F3} loop={vp.isLooping} skip={vp.skipOnDrop} frameReady={vp.sendFrameReadyEvents} audioTracks={vp.audioTrackCount}"));
                if(descriptors&&rt!=null){
                    rows.Add(FormattableString.Invariant($"rt {p.PropId} {rt.GetInstanceID()} {rt.width} {rt.height} depth={rt.depth} depthFormat={rt.depthStencilFormat} format={rt.graphicsFormat} msaa={rt.antiAliasing} mipmap={rt.useMipMap} autoMips={rt.autoGenerateMips} wrap={rt.wrapMode} filter={rt.filterMode} aniso={rt.anisoLevel}"));
                }
            }else if(pl!=null&&pl.GetType().FullName=="RenderHeads.Media.AVProVideo.MediaPlayer"){
                object info=CpuMember(pl,"Info"),control=CpuMember(pl,"Control"),producer=CpuMember(pl,"TextureProducer");
                object[] args={0,0,0};var byref=typeof(int).MakeByRefType();
                bool decoder=C11Call(info,"GetDecoderPerformance",new[]{byref,byref,byref},args) is bool yes&&yes;
                bool frameCount=C11Call(producer,"SupportsTextureFrameCount") is bool fc&&fc;
                rows.Add("avpro "+p.PropId+" "+pl.GetInstanceID()+" playing="+C11Playing(p)+" description="+C11Text(C11Call(info,"GetPlayerDescription"))+
                    " time="+C11Text(C11Call(control,"GetCurrentTime"))+" displayRate="+C11Text(C11Call(info,"GetVideoDisplayRate"))+
                    " decoderStats="+decoder+" threads="+(decoder?C11Text(args[0]):"unavailable")+" decoded="+(decoder?C11Text(args[1]):"unavailable")+" dropped="+(decoder?C11Text(args[2]):"unavailable")+
                    " textureFrames="+(frameCount?C11Text(C11Call(producer,"GetTextureFrameCount")):"unavailable")+" stalled="+C11Text(C11Call(info,"IsPlaybackStalled"))+
                    " audio="+C11Text(C11Call(info,"HasAudio")));
                if(descriptors){
                    var opt=CpuMember(pl,"PlatformOptionsWindows")??CpuMember(pl,"_optionsWindows");
                    var options=new[]{"useHardwareDecoding","useLowLatency","useStereoDetection","useHapNotchLC","useTextTrackSupport","useFacebookAudio360Support","useTextureMips","useRendererSync","useCustomMovParser"};
                    rows.Add("options "+p.PropId+" "+string.Join(" ",options.Select(n=>n+"="+C11Text(CpuMember(opt,n))+" effective-"+n+"="+C11Text(CpuMember(control,"_"+n))))+
                        " resampler="+C11Text(CpuMember(pl,"_useResampler"))+" resolved="+(CpuMember(control,"_resolvedTexture") is RenderTexture rt2&&rt2!=null)+
                        " stereoHint="+C11Text(CpuMember(CpuMember(pl,"_fallbackMediaHints"),"stereoPacking"))+" eventMask="+C11Text(CpuMember(pl,"_eventMask")));
                }
            }else throw new InvalidOperationException("c11-player-backend");
            if(descriptors){
                Texture tex=pl is UnityEngine.Video.VideoPlayer v?v.targetTexture:RAvTexture(pl);
                int renderers=0,raw=0;
                if(tex!=null){
                    foreach(var renderer in Find<Renderer>().Where(x=>x.enabled&&x.gameObject.activeInHierarchy)){
                        if(renderer.sharedMaterials.Any(m=>m!=null&&m.GetTexturePropertyNames().Any(n=>m.GetTexture(n)==tex)))renderers++;
                    }
                    raw=Find<RawImage>().Count(x=>x.isActiveAndEnabled&&x.texture==tex);
                }
                rows.Add(FormattableString.Invariant($"consumers {p.PropId} {renderers} {raw}"));
            }
        }
        if(descriptors){
            int unity=Find<UnityEngine.Video.VideoPlayer>().Count(x=>x.isPlaying);
            var avtype=videos.Select(C11Player).First(x=>x.GetType().FullName=="RenderHeads.Media.AVProVideo.MediaPlayer").GetType();
            int av=UnityEngine.Object.FindObjectsByType(avtype,FindObjectsInactive.Exclude,FindObjectsSortMode.None).OfType<Component>().Count(x=>C11Call(CpuMember(x,"Control"),"IsPlaying") is bool b&&b);
            rows.Add(FormattableString.Invariant($"active-playing {unity} {av}"));
        }
        return string.Join("\n",rows);
    }
    private IEnumerable C11Counters()
    {
        var handles=new List<Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle>();
        var counters=new List<Unity.Profiling.ProfilerRecorder>();var names=new List<string>();var lines=new List<string>();
        try{
            Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle.GetAvailable(handles);
            foreach(var h in handles){
                var d=Unity.Profiling.LowLevel.Unsafe.ProfilerRecorderHandle.GetDescription(h);
                if(d.Name==null||!System.Text.RegularExpressions.Regex.IsMatch(d.Name,@"video",System.Text.RegularExpressions.RegexOptions.IgnoreCase))continue;
                if(!System.Text.RegularExpressions.Regex.IsMatch(d.Name,@"^[A-Za-z0-9_.: +()-]{1,100}$"))continue;
                lines.Add(d.Name+" | "+d.UnitType);
                if(counters.Count>=12||d.UnitType.ToString()=="TimeNanoseconds")continue;
                try{
                    var r=new Unity.Profiling.ProfilerRecorder(h,1,Unity.Profiling.ProfilerRecorderOptions.StartImmediately);
                    if(!r.Valid){r.Dispose();continue;}
                    counters.Add(r);names.Add(d.Name);
                }catch{}
            }
            Write("c11-counter-available",string.Join("\n",lines.Take(80)));
            double until=Time.realtimeSinceStartupAsDouble+1.0;
            while(Time.realtimeSinceStartupAsDouble<until)yield return null;
            Write("c11-counter-values",string.Join("\n",counters.Select((r,i)=>names[i]+" | "+r.UnitType+" | "+r.Count+" | "+(r.Count>0?r.LastValue.ToString(CultureInfo.InvariantCulture):"unavailable"))));
        }finally{foreach(var r in counters)r.Dispose();}
    }
    private bool C6AvReady(Prop[] av)
    {
        return av.All(p=>{
            var info=CpuMember(C11Player(p),"Info");
            return C11Text(C11Call(info,"GetPlayerDescription"))=="MF-MediaEngine-Hardware"&&
                C11Call(info,"IsPlaybackStalled") is bool b&&!b&&C11Playing(p);
        });
    }
    private void VerifyC6Native(Prop[] av,string stageName)
    {
        string mask=File.ReadAllText(Path.Combine(root,"c6-mask"));
        var lines=File.ReadAllLines(Path.Combine(root,"c6-native"));
        var expected=new List<string>();
        foreach(int asset in new[]{1,2}){
            expected.Add("DDOPTAVPRO open asset="+asset+" original=1 forwarded="+(mask[0]=='1'?"0":"1")+" begin=nonzero");
            expected.Add("DDOPTAVPRO hap asset="+asset+" original=1 forwarded="+(mask[2]=='1'?"0":"1"));
        }
        if(!expected.All(x=>lines.Contains(x))||lines.Any(x=>x.StartsWith("DDOPTAVPRO open ",StringComparison.Ordinal)||x.StartsWith("DDOPTAVPRO hap ",StringComparison.Ordinal)?!expected.Contains(x):x!="DDOPTAVPRO armed configured="+(mask[0]=='1'?"1":"0")))
        { Write(stageName,"rejected-forwarding"); throw new InvalidOperationException("c6-forwarding"); }
        if(!C6AvReady(av))
        { Write(stageName,"rejected-stall-or-backend"); throw new InvalidOperationException("c6-avpro-stall-or-backend"); }
        Write(stageName,"verified-"+mask);
    }
    private IEnumerable C11VideoProbe(SaveFileStorage storage)
    {
        if(!OwnsCampaign(storage))throw new InvalidOperationException("c11-foreign");
        var props=SmokeProps("animated");
        var videos=props.Where(p=>p.MainAsset is LoadedVideoUrl).ToArray();
        var unity=videos.Where(p=>C11Player(p) is UnityEngine.Video.VideoPlayer).ToArray();
        var av=videos.Except(unity).ToArray();
        if(props.Length!=11||unity.Length!=6||av.Length!=2||videos.Select(C11Player).Distinct().Count()!=8||
           videos.Any(p=>!C11Playing(p)))throw new InvalidOperationException("c11-eight-players");
        string flags=C11SavedFlags(videos);
        bool c6=File.Exists(Path.Combine(root,"c6-mask"));
        bool safe=!c6&&flags.IndexOf("unavailable",StringComparison.Ordinal)<0&&videos.All(C11AudioAbsent);
        Write("c11-main-tid",GetCurrentThreadId().ToString(CultureInfo.InvariantCulture));
        Write("c11-topology-initial",C11Topology());
        Write("c11-players",C11PlayerStats(videos,true));
        Write("c11-flags-initial",flags);
        if(!c6)foreach(var frame in C11Counters())yield return frame;
        if(!safe)Write("c11-ablation-skipped",c6?"c6-no-ablation":"audio-or-serialized-state-unverified");
        string[] windows=safe?new[]{"c11-a1","c11-b","c11-a2","c11-c","c11-a3"}:new[]{"c11-a1"};
        try{
            foreach(string window in windows){
                if(!OwnsCampaign(storage))throw new InvalidOperationException("c11-foreign");
                var stopped=new HashSet<int>((window=="c11-b"?unity:window=="c11-c"?av:Array.Empty<Prop>()).Select(x=>x.PropId));
                foreach(var p in videos)C11SetPlaying(p,!stopped.Contains(p.PropId));
                foreach(var frame in Wait(window+"-state",()=>videos.All(p=>C11Playing(p)!=stopped.Contains(p.PropId)),12f))yield return frame;
                double until=Time.realtimeSinceStartupAsDouble+8.0;
                while(Time.realtimeSinceStartupAsDouble<until)yield return null;
                if(!OwnsCampaign(storage)||C11SavedFlags(videos)!=flags)throw new InvalidOperationException("c11-saved-flags");
                if(c6){
                    // Fixed startup settle can land in a transient AVPro stall.
                    // Require three continuous seconds of ready playback within
                    // a bounded 35-second extension, without touching players.
                    double deadline=Time.realtimeSinceStartupAsDouble+35.0;
                    double since=-1,next=0;
                    while(Time.realtimeSinceStartupAsDouble<deadline){
                        double now=Time.realtimeSinceStartupAsDouble;
                        if(now>=next){
                            next=now+0.25;
                            if(!OwnsCampaign(storage)||C11SavedFlags(videos)!=flags)throw new InvalidOperationException("c11-saved-flags");
                            if(C6AvReady(av)&&videos.All(C11Playing)){
                                if(since<0)since=now;
                                if(now-since>=3.0)break;
                            }else since=-1;
                        }
                        yield return null;
                    }
                    if(since<0||Time.realtimeSinceStartupAsDouble-since<3.0){
                        Write("c6-gate-before","rejected-settle-timeout");
                        throw new InvalidOperationException("c6-settle-timeout");
                    }
                    VerifyC6Native(av,"c6-gate-before");
                }
                Write(window+"-before",C11PlayerStats(videos,false));
                Write(window+"-topology-before",C11Topology());
                using(var watch=p4Watch=new ReferenceWindowWatch(this,window,stopped)){
                    Step(window+"-ready");
                    foreach(var frame in Wait(window+"-sampler",()=>File.Exists(Path.Combine(root,window+"-done")),85f))yield return frame;
                    watch.Complete();
                    Step(window+"-end");
                }
                if(c6)VerifyC6Native(av,"c6-gate-after");
                Write(window+"-after",C11PlayerStats(videos,false));
                Write(window+"-topology-after",C11Topology());
            }
        }finally{
            if(OwnsCampaign(storage))foreach(var p in videos)C11SetPlaying(p,true);
        }
        foreach(var frame in Wait("c11-restored",()=>videos.All(C11Playing),12f))yield return frame;
        if(!OwnsCampaign(storage)||C11SavedFlags(videos)!=flags)throw new InvalidOperationException("c11-restoration");
        Write("c11-flags-final",C11SavedFlags(videos));
        Write("c11-restored","all-playing-flags-unchanged");
        Step("steady-ready");
    }


    private IEnumerable MeasureReferenceWindow(string name)
    {
        if (p4Measure)
        {
            double settled = Time.realtimeSinceStartupAsDouble + 12.0;
            while (Time.realtimeSinceStartupAsDouble < settled) yield return null;
            if(CpuProfile&&name=="animated")CpuVideoSnapshot("before");
            using (var cpu=CpuProfile?new CpuUnityWindow(this,name):null)
            using (var watch = BeginP4Window(name))
            {
                Step(name + "-ready");
                foreach (var frame in Wait(name + "-sampler", () => File.Exists(Path.Combine(root, name + "-done")), 150f)) yield return frame;
                watch.Complete();
                Step(name + "-end");
            }
            if(CpuProfile&&name=="animated")CpuVideoSnapshot("after");
            yield break;
        }
        Step(name + "-ready");
        if (File.Exists(Path.Combine(root, "smoke")))
        {
            foreach (var frame in VerifySmokeRender(name)) yield return frame;
        }
        else
            foreach (var frame in Wait(name + "-sampler", () => File.Exists(Path.Combine(root, name + "-done")), 150f))
                yield return frame;
        Step(name + "-end");
    }

    private IEnumerable ReferenceFocusGate()
    {
        string requestedPath = Path.Combine(root, "requested-focus");
        string requested = File.Exists(requestedPath) ? File.ReadAllText(requestedPath) : null;
        if (requested != null && requested != "0" && requested != "1")
            throw new InvalidDataException("reference-focus-request");
        stage = "reference-focus-gate";
        float deadline = Time.realtimeSinceStartup + 8f;
        float since = -1f;
        int epoch = focusEpoch;
        while (Time.realtimeSinceStartup < deadline)
        {
            bool focused = Application.isFocused;
            if (epoch != focusEpoch || !NativeFocusAgrees() ||
                (requested != null && requested != (focused ? "1" : "0")))
            {
                since = -1f;
                epoch = focusEpoch;
            }
            else
            {
                if (since < 0f) since = Time.realtimeSinceStartup;
                if (Time.realtimeSinceStartup - since >= 1f)
                {
                    Write("focus-gate", "1 " + (focused ? "1" : "0"));
                    yield break;
                }
            }
            yield return null;
        }
        // Preserve functional evidence even if comparable conditions are absent.
        Write("focus-gate", "0 " + (Application.isFocused ? "1" : "0"));
    }

    private Prop[] SmokeProps(string name)
    {
        string key = name == "animated" ? "background" : "static-background";
        var snapshot = referenceSnapshots[key];
        var map = Find<StoryBackgroundManager>().Single().BackgroundProp;
        return snapshot.PropIds.OrderBy(pair => pair.Key, StringComparer.Ordinal).Select(pair =>
            pair.Key == key ? map : Find<Prop>().Single(prop => prop != map && prop.PropId == pair.Value)).ToArray();
    }

    private string SmokeView(Camera camera, Prop[] props)
    {
        if (camera == null || Camera.main != camera || !camera.isActiveAndEnabled ||
            Screen.width <= 0 || Screen.height <= 0 || Display.displays.Length <= 0) return null;
        var planes = GeometryUtility.CalculateFrustumPlanes(camera);
        var values = new StringBuilder();
        values.Append(FormattableString.Invariant($"{Screen.width} {Screen.height} {Display.displays.Length} {QualitySettings.vSyncCount} {Application.targetFrameRate} "));
        Matrix4x4 view = camera.worldToCameraMatrix, projection = camera.projectionMatrix;
        for (int i = 0; i < 16; i++)
            values.Append(FormattableString.Invariant($"{view[i]:F4} {projection[i]:F4} "));
        values.Append(FormattableString.Invariant($"{camera.rect.x:F4} {camera.rect.y:F4} {camera.rect.width:F4} {camera.rect.height:F4} {camera.cullingMask} "));
        foreach (var prop in props)
        {
            if (prop == null || !prop.gameObject.activeInHierarchy ||
                !prop.GetComponentsInChildren<Renderer>(false).Any(renderer =>
                    renderer.enabled && renderer.isVisible &&
                    (camera.cullingMask & (1 << renderer.gameObject.layer)) != 0 &&
                    GeometryUtility.TestPlanesAABB(planes, renderer.bounds))) return null;
            var pos = prop.Position.Value;
            var size = prop.WorldSize.Value;
            values.Append(FormattableString.Invariant($"{prop.PropId} {pos.x:F4} {pos.y:F4} {pos.z:F4} {size.x:F4} {size.y:F4} {size.z:F4} "));
        }
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(values.ToString()))).Replace("-", "");
    }

    private IEnumerable VerifySmokeRender(string name)
    {
        // Preserve the completed startup probe contract unchanged.
        if (name != "probe")
        {
            foreach (var frame in VerifyReferenceSmokeWindow(name)) yield return frame;
            yield break;
        }
        int before = Time.renderedFrameCount;
        int epoch = focusEpoch;
        bool focused = Application.isFocused;
        foreach (var frame in Wait(name + "-render", () => Time.renderedFrameCount - before >= 3, 10f))
            yield return frame;
        Write("smoke-render-" + name, (epoch == focusEpoch && focused == Application.isFocused ? "1" : "0") +
            " " + (focused ? "1" : "0"));
    }

    private IEnumerable VerifyReferenceSmokeWindow(string name)
    {
        var camera = Camera.main;
        var props = SmokeProps(name);
        if (props.Length != (name == "animated" ? 11 : 3))
            throw new InvalidOperationException("reference-smoke-prop-count");
        var videos = props.Where(prop => prop.MainAsset is LoadedVideoUrl).ToDictionary(prop => prop, Playback);
        if (videos.Count != (name == "animated" ? 8 : 0))
            throw new InvalidOperationException("reference-smoke-video-count");
        var advanced = new HashSet<Prop>();
        var frames = new HashSet<int>();
        int epoch = focusEpoch;
        bool focused = Application.isFocused;
        bool nativeAgreement = NativeFocusAgrees();
        string initial = null, last = null;
        bool changed = false;
        Camera.CameraCallback rendered = observed =>
        {
            if (observed == camera) frames.Add(Time.frameCount);
        };
        Action<UnityEngine.Rendering.ScriptableRenderContext, Camera> srpRendered = (context, observed) => rendered(observed);
        Camera.onPostRender += rendered;
        UnityEngine.Rendering.RenderPipelineManager.endCameraRendering += srpRendered;
        try
        {
            foreach (var frame in Wait(name + "-camera-render-playback", () =>
            {
                nativeAgreement &= NativeFocusAgrees();
                if (frames.Count == 0) return false;
                last = SmokeView(camera, props);
                if (last == null)
                {
                    if (initial != null) changed = true;
                    return false;
                }
                if (initial == null) initial = last;
                else if (initial != last) changed = true;
                foreach (var pair in videos)
                    if (Math.Abs(Playback(pair.Key) - pair.Value) > .02) advanced.Add(pair.Key);
                return frames.Count >= 3 && advanced.Count == videos.Count;
            }, 10f)) yield return frame;
        }
        finally
        {
            Camera.onPostRender -= rendered;
            UnityEngine.Rendering.RenderPipelineManager.endCameraRendering -= srpRendered;
        }
        Write("smoke-render-" + name, (nativeAgreement && epoch == focusEpoch && focused == Application.isFocused ? "1" : "0") +
            " " + (focused ? "1" : "0"));
        Write("smoke-view-" + name, FormattableString.Invariant($"{(!changed && initial == last ? 1 : 0)} {last} {props.Length} {videos.Count} {Screen.width} {Screen.height} {Display.displays.Length} {QualitySettings.vSyncCount} {Application.targetFrameRate}"));
    }


    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hwnd);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hwnd);

    private ReferenceWindowWatch BeginP4Window(string name)
    {
        if (p4Watch != null) throw new InvalidOperationException("p4-overlapping-window");
        return p4Watch = new ReferenceWindowWatch(this, name);
    }

    // Same observer in both arms. Per-frame callback counts unique main-camera
    // frames; fingerprint and video checks at one-second cadence, not screenshots.
    private sealed class ReferenceWindowWatch : IDisposable
    {
        private readonly EditorScenario owner;
        private readonly string name;
        private readonly Camera camera;
        private readonly Prop[] props, videos;
        private readonly HashSet<int> paused;
        private readonly double[] previous, lastMove;
        private readonly double started;
        private readonly int epoch;
        private readonly bool focused;
        private readonly Camera.CameraCallback callback;
        private readonly Action<UnityEngine.Rendering.ScriptableRenderContext, Camera> srp;
        private readonly List<string> fps = new List<string>();
        private bool agreement = true, visible = true, viewStable = true, playback = true, disposed;
        private string view;
        private int frameCount, lastFrame = -1, previousCount, checks;
        private double lastRender, maxGap, lastCheck;
        public ReferenceWindowWatch(EditorScenario owner, string name, HashSet<int> paused=null)
        {
            this.owner = owner; this.name = name; this.paused=paused;
            camera = Camera.main;
            string scene=paused!=null?"animated":name;
            props = owner.SmokeProps(scene);
            videos = props.Where(p => p.MainAsset is LoadedVideoUrl).ToArray();
            if (props.Length != (scene == "animated" ? 11 : 3) || videos.Length != (scene == "animated" ? 8 : 0))
                throw new InvalidOperationException("p4-scene-count");
            previous = videos.Select(Playback).ToArray();
            started = lastRender = lastCheck = Time.realtimeSinceStartupAsDouble;
            lastMove = videos.Select(p => started).ToArray();
            epoch = owner.focusEpoch; focused = Application.isFocused;
            callback = Rendered; srp = (context, c) => Rendered(c);
            Camera.onPostRender += callback;
            UnityEngine.Rendering.RenderPipelineManager.endCameraRendering += srp;
        }
        private void Rendered(Camera c)
        {
            if (c != camera || lastFrame == Time.frameCount) return;
            lastFrame = Time.frameCount; frameCount++;
            double now = Time.realtimeSinceStartupAsDouble;
            maxGap = Math.Max(maxGap, now - lastRender); lastRender = now;
        }
        public void Tick()
        {
            agreement &= owner.NativeFocusAgrees() && epoch == owner.focusEpoch && focused == Application.isFocused;
            double now = Time.realtimeSinceStartupAsDouble;
            if (now - lastCheck < 1.0) return;
            checks++;
            using (var process = System.Diagnostics.Process.GetCurrentProcess())
            {
                IntPtr hwnd = process.MainWindowHandle;
                visible &= hwnd != IntPtr.Zero && IsWindowVisible(hwnd) && !IsIconic(hwnd);
            }
            string current = owner.SmokeView(camera, props);
            if (current == null) viewStable = false;
            else if (view == null) view = current;
            else if (view != current) viewStable = false;
            for (int i = 0; i < videos.Length; i++)
            {
                double position = Playback(videos[i]);
                bool stopped=paused!=null && paused.Contains(videos[i].PropId);
                if(paused!=null && C11Playing(videos[i])==stopped)playback=false;
                if(stopped){
                    if(Math.Abs(position-previous[i])>.05)playback=false;
                }else{
                    if (Math.Abs(position - previous[i]) > .02) lastMove[i] = now;
                    if (now - lastMove[i] > 4.0) playback = false;
                }
                previous[i] = position;
            }
            fps.Add(FormattableString.Invariant($"{(frameCount - previousCount) / (now - lastCheck):F3}"));
            previousCount = frameCount; lastCheck = now;
        }
        public void Complete()
        {
            Tick();
            double now = Time.realtimeSinceStartupAsDouble;
            maxGap = Math.Max(maxGap, now - lastRender);
            bool rendered = frameCount >= 3 && maxGap <= 3.0 && checks > 0;
            playback &= lastMove.Select((x,i)=>paused!=null&&paused.Contains(videos[i].PropId) || (x>started&&now-x<=4.0)).All(x=>x);
            string final = owner.SmokeView(camera, props);
            viewStable &= view != null && final == view;
            owner.Write("smoke-render-" + name, (agreement ? "1" : "0") + " " + (focused ? "1" : "0"));
            owner.Write("smoke-view-" + name, FormattableString.Invariant($"{(viewStable ? 1 : 0)} {final ?? new string('0',64)} {props.Length} {videos.Length} {Screen.width} {Screen.height} {Display.displays.Length} {QualitySettings.vSyncCount} {Application.targetFrameRate}"));
            owner.Write("p4-window-" + name, FormattableString.Invariant($"{(agreement ? 1 : 0)} {(focused ? 1 : 0)} {(visible ? 1 : 0)} {(rendered ? 1 : 0)} {(playback ? 1 : 0)} {(viewStable ? 1 : 0)} {now-started:F3} {frameCount} {maxGap:F3} {checks} {epoch} {owner.focusEpoch}"));
            owner.Write("p4-fps-" + name, string.Join(" ", fps));
            // Preserve all windows when focus/minimization interrupts rendering.
        }
        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            Camera.onPostRender -= callback;
            UnityEngine.Rendering.RenderPipelineManager.endCameraRendering -= srp;
            if (owner.p4Watch == this) owner.p4Watch = null;
        }
    }

    // Ordinary-mode validation is not a timing comparison. The native catalog
    // can change its row geometry since P4; use the actual viewport and verify
    // full offscreen bounds rather than assuming fixed target separation.
    private static bool OrdinaryOverlaps(DragableLoadedFile row, ScrollRect viewport)
    {
        if (row == null || !row.isActiveAndEnabled || viewport == null) return false;
        var view = Viewport(viewport);
        var corners = new Vector3[4];
        ((RectTransform)row.transform).GetWorldCorners(corners);
        var local = corners.Select(c => (Vector2)view.InverseTransformPoint(c)).ToArray();
        return view.rect.Overlaps(Rect.MinMaxRect(local.Min(c => c.x), local.Min(c => c.y),
            local.Max(c => c.x), local.Max(c => c.y)));
    }

    private static bool OrdinaryAssetOffscreen(DragableLoadedFile first)
    {
        if (first == null || first.LoadedFile == null) return false;
        return !Find<DragableLoadedFile>().Any(row => row.isActiveAndEnabled &&
            ReferenceEquals(row.LoadedFile, first.LoadedFile) &&
            (row.GetComponentInParent<ScrollRect>() == null ||
             OrdinaryOverlaps(row, row.GetComponentInParent<ScrollRect>())));
    }

    private static DragableLoadedFile OrdinaryVisibleVideo(DragableLoadedFile first, ScrollRect viewport)
    {
        return Find<DragableLoadedFile>().Where(row => row.isActiveAndEnabled &&
            row.LoadedFile is LoadedVideoUrl && !ReferenceEquals(row.LoadedFile, first.LoadedFile) &&
            row.GetComponentInParent<ScrollRect>() == viewport && Visible(row, viewport))
            .OrderBy(row => Math.Abs(RowY(row, viewport) - Viewport(viewport).rect.center.y)).FirstOrDefault();
    }

    private IEnumerable OrdinaryScrollAway(SaveFileStorage storage, DragableLoadedFile first,
        DragableLoadedFile target, ScrollRect viewport, int cycle)
    {
        // Preserve the fixed target when it really separates the two rows.
        // Otherwise use a normal endpoint of the same scroll list, not a
        // synthetic asset, an internal cache hook, or an artificial visibility flag.
        float original = viewport.verticalNormalizedPosition;
        DragableLoadedFile away = null;
        for (int attempt = 0; attempt < 4; attempt++)
        {
            if (!OwnsCampaign(storage) || !CatalogViewport(viewport))
                throw new InvalidOperationException("ordinary-scroll-ownership");
            if (attempt < 2) ScrollTo(target, viewport);
            else
            {
                viewport.StopMovement();
                float opposite = original >= 0.5f ? 0f : 1f;
                viewport.verticalNormalizedPosition = attempt == 2 ? opposite : 1f - opposite;
                Canvas.ForceUpdateCanvases();
            }
            float settle = Time.realtimeSinceStartup + 0.75f;
            while (Time.realtimeSinceStartup < settle) yield return null;
            bool offscreen = OrdinaryAssetOffscreen(first);
            bool targetVisible = Visible(target, viewport);
            away = attempt < 2 ? (targetVisible ? target : null) : OrdinaryVisibleVideo(first, viewport);
            Write("ordinary-scroll-" + cycle + "-" + attempt, FormattableString.Invariant(
                $"{(offscreen ? 1 : 0)} {(targetVisible ? 1 : 0)} {(Generated(target) ? 1 : 0)} {(away != null ? 1 : 0)} {original:F4} {viewport.verticalNormalizedPosition:F4}"));
            if (offscreen && away != null) break;
            away = null;
        }
        if (away == null) throw new InvalidOperationException("ordinary-scroll-separation");
        foreach (var frame in Wait("ordinary-away-generated-" + cycle, () =>
            OwnsCampaign(storage) && OrdinaryAssetOffscreen(first) && Visible(away, viewport) &&
            Generated(away), 65f)) yield return frame;
    }

    private IEnumerable OrdinaryScrollReturn(SaveFileStorage storage, DragableLoadedFile first,
        ScrollRect viewport, int cycle)
    {
        for (int attempt = 0; attempt < 4; attempt++)
        {
            if (!OwnsCampaign(storage) || !CatalogViewport(viewport))
                throw new InvalidOperationException("ordinary-scroll-return-ownership");
            ScrollTo(first, viewport);
            float settle = Time.realtimeSinceStartup + 0.75f;
            while (Time.realtimeSinceStartup < settle) yield return null;
            Write("ordinary-return-" + cycle + "-" + attempt, FormattableString.Invariant(
                $"{(Visible(first, viewport) ? 1 : 0)} {(Generated(first) ? 1 : 0)} {viewport.verticalNormalizedPosition:F4}"));
            if (Visible(first, viewport)) break;
        }
        foreach (var frame in Wait("ordinary-return-generated-" + cycle, () =>
            OwnsCampaign(storage) && Visible(first, viewport) && Generated(first), 65f)) yield return frame;
    }


    private MethodInfo c3Disarm;
    private void ArmC3Latency(SaveFileStorage storage,ReferenceAsset[] entries)
    {
        bool c6=File.Exists(Path.Combine(root,"c6-mask"));
        if(!c6&&!File.Exists(Path.Combine(root,"c3-standard-latency")))return;
        if(c6&&File.Exists(Path.Combine(root,"c3-standard-latency")))throw new InvalidOperationException("c6-marker-conflict");
        if(storage.IsSaveFileOpen||HashFile(CampaignPath)!="50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702")
            throw new InvalidOperationException("c3-owned-reference");
        var chosen=new[]{entries.Single(x=>x.Id=="background"),entries.Single(x=>x.Id=="weather")};
        var stamp=chosen.Select(x=>{var f=new FileInfo(x.Path);return new{f.Length,f.LastWriteTimeUtc};}).ToArray();
        if(chosen.Any(x=>HashFile(x.Path)!=x.SHA256))throw new InvalidOperationException("c3-asset-identity");
        var optimizer=AppDomain.CurrentDomain.GetAssemblies().Single(x=>x.GetName().Name=="DDOptimizer");
        Type type;
#if DD_C6_QA
        if(c6){
            string mask=File.ReadAllText(Path.Combine(root,"c6-mask"));
            if(mask!="0000"&&mask!="1000"&&mask!="0010"&&mask!="1010")throw new InvalidOperationException("c6-mask");
            type=typeof(C6VideoFactors);
            C6VideoFactors.Configure(typeof(PropVideo).Assembly,mask[0]=='1',m=>File.AppendAllText(Path.Combine(root,"c6-native"),m+"\n"));
            C6VideoFactors.ConfigureQaHap(mask[2]=='1');
        }else
#endif
        {
            if(c6)throw new InvalidOperationException("c6-adapter-required");
            type=optimizer.GetType("AvProStandardLatency",true);
        }
        var arm=type.GetMethod("ArmQaScope",BindingFlags.Static|BindingFlags.NonPublic);
        c3Disarm=type.GetMethod("Disarm",BindingFlags.Static|BindingFlags.NonPublic);
        Func<object,string,int> eligible=(owner,path)=>{
            if(!(owner is PropVideo prop)||!OwnsCampaign(storage)||!File.Exists(Path.Combine(root,"permit")))return 0;
            for(int i=0;i<chosen.Length;i++){
                var a=chosen[i];
                if(!string.Equals(path,a.Path,StringComparison.OrdinalIgnoreCase)||!SameAsset(prop.MainAsset,a))continue;
                var file=new FileInfo(path);
                if(file.Exists&&file.Length==stamp[i].Length&&file.LastWriteTimeUtc==stamp[i].LastWriteTimeUtc&&HashFile(path)==a.SHA256)return i+1;
            }
            return 0;
        };
        if(arm==null||c3Disarm==null||!(bool)arm.Invoke(null,new object[]{eligible}))
            throw new InvalidOperationException("c3-arm-rejected");
        Write(c6?"c6-scope":"c3-scope","two-fixed-h264-owned-copy");
    }
    private void DisarmC3Latency()
    {
        if(c3Disarm==null)return;
        try{c3Disarm.Invoke(null,null);}finally{c3Disarm=null;}
    }

    private IEnumerator RunReferenceBenchmark()
    {
        bool oldBackground = Application.runInBackground;
        Application.runInBackground = true;
        try
        {
            bool ordinary = File.Exists(Path.Combine(root, "user-preset")) && File.Exists(Path.Combine(root, "smoke"));
            if (ResidualEnabled) { if (!ordinary) throw new InvalidOperationException("residual-requires-ordinary"); ResidualBegin(); }
            var entries = ReadReferencePlan();
            var animated = entries.Where(x => x.Id != "static-background" && x.Id != "webp").ToArray();
            var still = entries.Where(x => x.Id == "static-background" || x.Id == "ship" || x.Id == "leviathan").ToArray();
            foreach (var frame in Wait("benchmark-storage", () => Find<SaveFileStorage>().Length == 1, 90f)) yield return frame;
            var storage = Find<SaveFileStorage>().Single();
            stage = "benchmark-open-copy";
            if (storage.IsSaveFileOpen || !File.Exists(CampaignPath)) throw new InvalidOperationException("benchmark-copy-not-owned");
            ArmC3Latency(storage,entries);
            storage.OpenSaveFile(CampaignPath, null, null);
            if(videoProbe){
                foreach(var frame in ObserveReferenceScene(storage,0,animated))yield return frame;
                foreach(var frame in C11VideoProbe(storage))yield return frame;
                while(true)yield return null;
            }
            foreach (var frame in ObserveReferenceScene(storage, 1, still)) yield return frame;

            if (expectedFocus != Application.isFocused) RecordFocus(Application.isFocused);
            Write("display", FormattableString.Invariant($"{Screen.width} {Screen.height} {Display.displays.Length}"));
            Write("settings", FormattableString.Invariant($"{QualitySettings.vSyncCount} {Application.targetFrameRate} {(expectedFocus ? 1 : 0)}"));
            Step("startup-end");
            if (File.Exists(Path.Combine(root,"monitor-smoke")))
            {
                foreach(var frame in VerifySmokeRender("static"))yield return frame;
                foreach(var frame in ReturnReference(storage))yield return frame;
                foreach(var frame in ObserveReferenceScene(storage,0,animated))yield return frame;
                foreach(var frame in VerifySmokeRender("animated"))yield return frame;
                Step("monitor-ready");
                // No catalog repeat, no measurement comparison. Wait for the
                // ordinary built-in monitor to collect several real samples.
                while(true)yield return null;
            }
            foreach (var frame in Wait("start-catalog", () => File.Exists(Path.Combine(root, "catalog")), 60f)) yield return frame;
            var targets = new[] { "lightning", "dragon-purple", "crows" }
                .Select(id => entries.Single(a => a.Id == id)).ToArray();
            var loader = Find<OpenFileHandler>().Single();
            foreach (var frame in Wait("benchmark-registered-dlc", () => targets.All(asset =>
                loader.LoadAllFromCache().Any(entry => SameAsset(entry.LoadedFile, asset))), 90f)) yield return frame;
            if (File.Exists(Path.Combine(root, "import-probe")))
            {
                var optimizer = AppDomain.CurrentDomain.GetAssemblies().Single(a => a.GetName().Name == "DDOptimizer");
                var evidenceMethod = optimizer.GetType("CatalogTexturePatch").GetMethod("ImportOutcomeEvidence", BindingFlags.Static | BindingFlags.NonPublic);
                string evidence = null;
                foreach (var frame in Wait("import-probe-outcomes", () =>
                {
                    evidence = (string)evidenceMethod.Invoke(null, null);
                    return evidence != "unavailable" && !string.IsNullOrEmpty(evidence);
                }, 12f)) yield return frame;
                Write("import-outcomes", evidence);
                Write("probe-manifest", Manifest(storage));
                foreach (var frame in VerifySmokeRender("probe")) yield return frame;
                Step("probe-ready");
                while (true) yield return null;
            }
            if (File.Exists(Path.Combine(root, "smoke")))
            {
                // No focus wait or focus target in functional smoke. Snapshot only.
                Write("focus-gate", "0 " + (Application.isFocused ? "1" : "0"));
            }
            else
                foreach (var frame in ReferenceFocusGate()) yield return frame;
            int catalogFocusEpoch = focusEpoch;
            bool catalogFocused = Application.isFocused;
            bool catalogNativeAgreement = NativeFocusAgrees();
            if(CpuProfile)Write("cpu-main-tid",GetCurrentThreadId().ToString(CultureInfo.InvariantCulture));
            using (var cpu=CpuProfile?new CpuUnityWindow(this,"catalog"):null)
            using (var catalogWatch = p4Measure ? BeginP4Window("catalog") : null)
            {
            Step("catalog-start");
            var ui = Find<StoryMainUI>().Single();
            ui.OpenLibrary();
            var rows = new DragableLoadedFile[targets.Length];
            foreach (var frame in Wait("benchmark-catalog-rows", () =>
            {
                for (int i = 0; i < targets.Length; i++) rows[i] = Row(targets[i].Path);
                return rows.All(row => row != null && CatalogViewport(row.GetComponentInParent<ScrollRect>(true)));
            })) yield return frame;
            var viewport = rows[0].GetComponentInParent<ScrollRect>();
            if (rows.Any(row => row.GetComponentInParent<ScrollRect>() != viewport))
                throw new InvalidOperationException("benchmark-catalog-different-panels");
            float position = viewport.verticalNormalizedPosition;
            try
            {
                ScrollTo(rows[0], viewport);
                foreach (var frame in Wait("benchmark-catalog-first", () => Visible(rows[0], viewport) && Generated(rows[0]), 90f))
                    yield return frame;
                string manifest = Manifest(storage);
                Write("catalog-manifest", manifest);
                Write("catalog-scope", "catalog-scroll");
                using (var sha = SHA256.Create())
                {
                    string id = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(string.Join(",", targets.Select(x => x.Id))))).Replace("-", "");
                    Write("catalog-viewport", FormattableString.Invariant($"{id} {rows.Length}"));
                }
                Step("catalog-ready");
                foreach(var frame in ResidualSnapshot(storage,"catalog-before","static"))yield return frame;
                for (int i = 1; i < rows.Length; i++)
                {
                    var away = rows[i];
                    Step("scroll-away-" + i);
                    if (ordinary)
                    {
                        foreach (var frame in OrdinaryScrollAway(storage, rows[0], away, viewport, i)) yield return frame;
                    }
                    else
                    {
                        ScrollTo(away, viewport);
                        foreach (var frame in Wait("benchmark-scroll-away-" + i, () => Visible(away, viewport) &&
                            !Visible(rows[0], viewport) && Generated(away), 65f)) yield return frame;
                    }
                    float hold = Time.realtimeSinceStartup + 10f;
                    while (Time.realtimeSinceStartup < hold) yield return null;
                    if (!OwnsCampaign(storage) || (ordinary ? !OrdinaryAssetOffscreen(rows[0]) : Visible(rows[0], viewport)))
                        throw new InvalidOperationException("benchmark-scroll-visibility");
                    bool released = !Generated(rows[0]);
                    Step("offscreen-" + i);
                    if (ordinary)
                    {
                        foreach (var frame in OrdinaryScrollReturn(storage, rows[0], viewport, i)) yield return frame;
                    }
                    else
                    {
                        ScrollTo(rows[0], viewport);
                        foreach (var frame in Wait("benchmark-scroll-return-" + i, () => Visible(rows[0], viewport) &&
                            Generated(rows[0]), 65f)) yield return frame;
                    }
                    Write("cycle-" + i, released ? "1 1 1" : "1 0 1");
                    Step("scroll-return-" + i);
                }
                foreach(var frame in ResidualSnapshot(storage,"catalog-after","static"))yield return frame;
                string afterCatalog=Manifest(storage);
                if (manifest != afterCatalog) throw new InvalidOperationException("benchmark-catalog-changed");
                if(CpuProfile)Write("cpu-catalog-after",afterCatalog);
            }
            finally
            {
                if (viewport != null && OwnsCampaign(storage))
                {
                    viewport.StopMovement();
                    viewport.verticalNormalizedPosition = position;
                }
            }

            // The P4 observer writes these same catalog render/view signals.
            // When ordinary smoke and timed P4 windows are combined, only one producer may write them.
            if (!p4Measure && File.Exists(Path.Combine(root, "smoke")))
                foreach (var frame in VerifySmokeRender("catalog")) yield return frame;
            Write("catalog-focus", (catalogNativeAgreement && NativeFocusAgrees() &&
                focusEpoch == catalogFocusEpoch && catalogFocused == Application.isFocused ? "1" : "0") +
                " " + (catalogFocused ? "1" : "0"));
            if (p4Measure) { catalogWatch.Complete(); Step("catalog-end"); }
            }
            foreach (var frame in MeasureReferenceWindow("static")) yield return frame;
            foreach(var frame in ResidualSnapshot(storage,"static-initial","static"))yield return frame;
            for (int i = 1; i <= 2; i++)
            {
                Step("animated-transition-" + i);
                foreach (var frame in ReturnReference(storage)) yield return frame;
                foreach (var frame in ObserveReferenceScene(storage, 0, animated)) yield return frame;
                Step("animated-verified-" + i);
                if (i == 1)
                    foreach (var frame in MeasureReferenceWindow("animated")) yield return frame;
                if(CpuProfile){
                    Write("smoke-manifest",Manifest(storage));
                    Step("steady-ready");
                    // No second transition or recovery benchmark on C1.
                    while(true)yield return null;
                }
                foreach(var frame in ResidualSnapshot(storage,"animated-"+i,"animated"))yield return frame;
                Step("static-transition-" + i);
                foreach (var frame in ReturnReference(storage)) yield return frame;
                foreach (var frame in ObserveReferenceScene(storage, 1, still)) yield return frame;
                Step("static-verified-" + i);
                foreach(var frame in ResidualSnapshot(storage,"static-return-"+i,"static"))yield return frame;
            }
            if (p4Measure)
                foreach (var frame in MeasureReferenceWindow("recovery")) yield return frame;
            if (p4Measure || File.Exists(Path.Combine(root, "smoke")))
            {
                if (!p4Measure) foreach (var frame in VerifySmokeRender("recovery")) yield return frame;
                foreach(var frame in ResidualSnapshot(storage,"static-terminal","static"))yield return frame;
                if (!ordinary)
                {
                var optimizer = AppDomain.CurrentDomain.GetAssemblies().Single(a => a.GetName().Name == "DDOptimizer");
                var evidenceMethod = optimizer.GetType("CatalogTexturePatch").GetMethod("ImportOutcomeEvidence", BindingFlags.Static | BindingFlags.NonPublic);
                string evidence = null;
                foreach (var frame in Wait("smoke-import-outcomes", () =>
                {
                    evidence = (string)evidenceMethod.Invoke(null, null);
                    return evidence != "unavailable" && !string.IsNullOrEmpty(evidence);
                }, 12f)) yield return frame;
                Write("import-outcomes", evidence);
                }
                Write("smoke-manifest", Manifest(storage));
            }
            Step("steady-ready");
            while (true) yield return null;
        }
        finally { DisarmC3Latency(); ResidualEnd(); Application.runInBackground = oldBackground; }
    }


    // P6: edit only the already verified copy of the reference. No new import,
    // cache refresh, external registration, profile reset or trial/control.
    private sealed class EditPropState
    {
        public int Id;
        public ReferenceAsset Asset;
        public Vector3 Position, Size;
    }

    private static EditPropState EditState(Prop p, ReferenceAsset a)
    {
        return new EditPropState { Id=p.PropId, Asset=a, Position=p.Position.Value, Size=p.WorldSize.Value };
    }

    private static bool EditNear(Vector3 a, Vector3 b) =>
        Vector3.Distance(a,b) <= Mathf.Max(.001f, b.magnitude*.001f);

    private static string EditNumbers(EditPropState p) => FormattableString.Invariant(
        $"{p.Id} {p.Position.x:F5} {p.Position.y:F5} {p.Position.z:F5} {p.Size.x:F5} {p.Size.y:F5} {p.Size.z:F5}");

    private static string EditLabel(EditPropState state) => state.Asset.Id+"-"+state.Id.ToString(CultureInfo.InvariantCulture);

    // Use the native scene's background owner and Story.GetProps independently
    // of Unity's active-only enumeration. No remap or substitute object.
    private static Prop[] EditNativeProps(Story story)
    {
        var getter=typeof(Story).GetMethod("GetProps",Members,null,Type.EmptyTypes,null);
        var values=getter?.Invoke(story,null) as IEnumerable<Prop>;
        if(values==null)throw new MissingMethodException("edit-native-props");
        return values.Where(p=>p!=null).ToArray();
    }

    private void EditSceneEvidence(SaveFileStorage storage, EditPropState[] states, string phase)
    {
        if(!OwnsCampaign(storage))return;
        var story=Find<Story>().Single();
        var manager=Find<StoryBackgroundManager>().Single();
        var native=EditNativeProps(story);
        var active=Find<Prop>();
        var all=UnityEngine.Object.FindObjectsByType<Prop>(FindObjectsInactive.Include,FindObjectsSortMode.None);
        // Only numeric IDs/counts/flags, never names, paths, or raw object data.
        Write("edit-live-"+phase,FormattableString.Invariant(
            $"native {native.Length} active {active.Length} all {all.Length} background {(manager.BackgroundProp!=null?manager.BackgroundProp.PropId:-1)}"));
        foreach(var st in states){
            var candidates=st.Asset.Role=="background" ?
                (manager.BackgroundProp!=null?new[]{manager.BackgroundProp}:Array.Empty<Prop>()) :
                native.Where(x=>x.PropId==st.Id).ToArray();
            int bound=candidates.Count(x=>x.MainAsset!=null&&!string.IsNullOrEmpty(x.MainAsset.Path));
            int sprites=candidates.Count(x=>x is PropSprite sp&&sp.Sprite!=null&&sp.Sprite.texture!=null);
            int matching=candidates.Count(x=>SameAsset(x.MainAsset,st.Asset));
            int missing=candidates.Count(x=>x is PropSprite sp&&sp.IsMissingAsset);
            int dimensions=candidates.Count(x=>x is PropSprite sp&&sp.Sprite!=null&&
                Mathf.Abs(sp.Sprite.rect.width-st.Asset.Width)<.1f&&Mathf.Abs(sp.Sprite.rect.height-st.Asset.Height)<.1f);
            Write("edit-live-"+phase+"-"+EditLabel(st),FormattableString.Invariant(
                $"expected {st.Id} native {candidates.Length} active {active.Count(x=>x.PropId==st.Id)} all {all.Count(x=>x.PropId==st.Id)} bound {bound} sprite {sprites} missing {missing} source-dimensions {dimensions} original-path {matching} other-same-asset {native.Count(x=>x.PropId!=st.Id&&SameAsset(x.MainAsset,st.Asset))}"));
        }
        Write("edit-native-ids-"+phase,string.Join(" ",native.Select(x=>x.PropId).OrderBy(x=>x)));
    }

    private IEnumerable EditCheckProps(SaveFileStorage storage, EditPropState[] states, string phase)
    {
        if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-foreign");
        bool complete=false;
        try{
            var manager=Find<StoryBackgroundManager>().Single();
            var mapState=states.Single(x=>x.Asset.Role=="background");
            foreach(var frame in Wait("edit-"+phase+"-background-object",
                ()=>manager!=null&&manager.HasBackground&&manager.BackgroundProp!=null,60f))yield return frame;
            var map=manager.BackgroundProp;
            if(map.PropId!=mapState.Id)throw new InvalidOperationException("edit-background-id");
            var story=Find<Story>().Single();
            foreach(var state in states.OrderBy(x=>x.Asset.Role=="background"?0:1)){
                string label=EditLabel(state);
                Prop prop;
                if(state.Asset.Role=="background")prop=map;
                else{
                    Func<Prop[]> find=()=>EditNativeProps(story).Where(x=>x!=map&&x.PropId==state.Id).ToArray();
                    foreach(var frame in Wait("edit-"+phase+"-object-"+label,()=>find().Length==1,60f))yield return frame;
                    prop=find().Single();
                }
                foreach(var frame in Wait("edit-"+phase+"-binding-"+label,
                    ()=>prop!=null&&prop.MainAsset!=null&&!string.IsNullOrEmpty(prop.MainAsset.Path),60f))yield return frame;
                if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-foreign");
                VerifyReferenceContent(prop,state.Asset,phase+"-"+state.Id);
                foreach(var frame in Wait("edit-"+phase+"-sprite-"+label,
                    ()=>prop is PropSprite sp&&sp.Sprite!=null&&sp.Sprite.texture!=null&&
                        sp.Sprite.texture.width>0&&sp.Sprite.texture.height>0,60f))yield return frame;
                stage="edit-"+phase+"-geometry-"+label;
                if(!EditNear(prop.Position.Value,state.Position)||!EditNear(prop.WorldSize.Value,state.Size))
                    throw new InvalidOperationException("edit-persisted-geometry");
                Write("edit-verified-"+phase+"-"+label,EditNumbers(EditState(prop,state.Asset)));
            }
            stage="edit-"+phase+"-native-structure";
            var native=EditNativeProps(story);
            var expected=new HashSet<int>(states.Where(x=>x.Asset.Role!="background").Select(x=>x.Id));
            var actual=native.Where(x=>x!=map).ToArray();
            if(actual.Length!=expected.Count||!expected.SetEquals(actual.Select(x=>x.PropId)))
                throw new InvalidOperationException("edit-native-structure");
            complete=true;
        }finally{
            try{EditSceneEvidence(storage,states,phase+(complete?"-ok":"-failed"));}catch{}
        }
    }

    private sealed class EditSerializedState
    {
        public string Geometry, Path;
    }

    // Only native PropData fields whose names explicitly identify geometry.
    // Refuse an unknown schema instead of treating metadata as verified.
    private static string EditGeometryStamp(PropData data)
    {
        var fields=data.GetType().GetFields(BindingFlags.Instance|BindingFlags.Public)
            .Where(f=>System.Text.RegularExpressions.Regex.IsMatch(f.Name,"position|size|scale|rotation",System.Text.RegularExpressions.RegexOptions.IgnoreCase))
            .OrderBy(f=>f.Name,StringComparer.Ordinal).ToArray();
        if(!fields.Any(f=>f.Name.IndexOf("position",StringComparison.OrdinalIgnoreCase)>=0)||
            !fields.Any(f=>f.Name.IndexOf("size",StringComparison.OrdinalIgnoreCase)>=0||f.Name.IndexOf("scale",StringComparison.OrdinalIgnoreCase)>=0))
            throw new InvalidOperationException("edit-serialized-geometry-schema");
        var values=new List<string>();
        foreach(var field in fields){
            object v=field.GetValue(data);
            string value;
            if(v is Vector2 a)value=FormattableString.Invariant($"{a.x:R} {a.y:R}");
            else if(v is Vector3 b)value=FormattableString.Invariant($"{b.x:R} {b.y:R} {b.z:R}");
            else if(v is Quaternion q)value=FormattableString.Invariant($"{q.x:R} {q.y:R} {q.z:R} {q.w:R}");
            else if(v is Vector4 c)value=FormattableString.Invariant($"{c.x:R} {c.y:R} {c.z:R} {c.w:R}");
            else if(v is float f)value=f.ToString("R",CultureInfo.InvariantCulture);
            else if(v is int i)value=i.ToString(CultureInfo.InvariantCulture);
            else if(v is bool flag)value=flag?"1":"0";
            else throw new InvalidOperationException("edit-serialized-geometry-type");
            values.Add(field.Name+" "+value);
        }
        return string.Join(" | ",values);
    }

    private Dictionary<int,EditSerializedState> EditStored(StoryData data, EditPropState[] states,string phase,
        Dictionary<int,EditSerializedState> before=null)
    {
        if(data==null||data.props==null||data.backgroundProp==null||data.backgroundProp.propData==null||
            data.props.Length!=states.Length-1||
            !new HashSet<int>(states.Where(x=>x.Asset.Role!="background").Select(x=>x.Id)).SetEquals(data.props.Select(x=>x.propId)))
            throw new InvalidOperationException("edit-serialized-structure");
        var result=new Dictionary<int,EditSerializedState>();
        foreach(var state in states){
            var d=state.Asset.Role=="background"?data.backgroundProp.propData:data.props.Single(x=>x.propId==state.Id);
            if(!(d is PropSpriteData image)||d.propId!=state.Id||string.IsNullOrEmpty(image.pathToImage))
                throw new InvalidOperationException("edit-serialized-reference");
            var geometry=EditGeometryStamp(d);
            string kind=Path.IsPathRooted(image.pathToImage)?
                (EqualPath(image.pathToImage,state.Asset.Path)?"original":"native-resolved"):"relative";
            if(before!=null&&before[state.Id].Geometry!=geometry)
                throw new InvalidOperationException("edit-serialized-geometry-changed");
            // Native archive extraction can rewrite references. Report relation;
            // actual content is independently hashed from each live binding.
            string relation=before==null?"first":(before[state.Id].Path==image.pathToImage?"same":"rewritten");
            Write("edit-serialized-"+phase+"-"+EditLabel(state),FormattableString.Invariant(
                $"{d.propId} {d.GetType().Name} {kind} {relation} {geometry}"));
            result.Add(state.Id,new EditSerializedState{Geometry=geometry,Path=image.pathToImage});
        }
        return result;
    }

    private IEnumerable EditRender(SaveFileStorage storage, EditPropState[] states,string phase="")
    {
        if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-render-foreign");
        var cam=Camera.main;
        var manager=Find<StoryBackgroundManager>().Single();
        var story=Find<Story>().Single();
        var props=states.Select(x=>x.Asset.Role=="background"?manager.BackgroundProp:
            EditNativeProps(story).Single(p=>p.PropId==x.Id)).ToArray();
        var frames=new HashSet<int>();
        Camera.CameraCallback callback=c=>{if(c==cam)frames.Add(Time.frameCount);};
        Action<UnityEngine.Rendering.ScriptableRenderContext,Camera> srp=(ctx,c)=>callback(c);
        Camera.onPostRender+=callback;
        UnityEngine.Rendering.RenderPipelineManager.endCameraRendering+=srp;
        string view=null;
        try{
            foreach(var frame in Wait("edit-reopen-render",()=>frames.Count>=3&&(view=SmokeView(cam,props))!=null,12f))yield return frame;
        }finally{Camera.onPostRender-=callback;UnityEngine.Rendering.RenderPipelineManager.endCameraRendering-=srp;}
        Write("edit-render"+(phase==""?"":"-"+phase),FormattableString.Invariant($"{frames.Count} {props.Length} {view}"));
    }

    private static GridData EditReadGrid(object manager)
    {
        var getter=manager.GetType().GetMethod("ToDataClass",Members,null,Type.EmptyTypes,null);
        if(getter==null)throw new MissingMethodException("edit-grid-getter");
        return (GridData)getter.Invoke(manager,null);
    }

    private static void EditApplyGrid(object manager, GridData data)
    {
        var setter=manager.GetType().GetMethod("FromDataClass",Members,null,new[]{typeof(GridData),typeof(bool)},null);
        if(setter==null)throw new MissingMethodException("edit-grid-setter");
        setter.Invoke(manager,new object[]{data,false});
    }

    // Native FromDataClass accepts type 0 as no grid; an empty scene need not
    // have a GridData instance. Use the actual registered grid implementations,
    // never infer an enum number from an English label.
    private GridData EditSelectGrid(object manager, float size)
    {
        var field=manager.GetType().GetField("grids",BindingFlags.Static|BindingFlags.Public|BindingFlags.NonPublic);
        var native=field?.GetValue(null) as IDictionary;
        if(native==null)throw new MissingMemberException("edit-native-grid-registry");
        var candidates=native.Keys.Cast<object>().Where(k=>Convert.ToInt32(k,CultureInfo.InvariantCulture)!=0 &&
            native[k]!=null && Enum.IsDefined(typeof(DynamicDungeons.Grid.GridType),k)).OrderBy(k=>Convert.ToInt32(k,CultureInfo.InvariantCulture)).ToArray();
        if(candidates.Length==0)throw new InvalidOperationException("edit-no-native-grid");
        Write("edit-grid-types",string.Join(" ",candidates.Select(k=>k.ToString())));
        var square=candidates.Where(k=>k.ToString().IndexOf("square",StringComparison.OrdinalIgnoreCase)>=0 ||
            k.ToString().IndexOf("rect",StringComparison.OrdinalIgnoreCase)>=0).ToArray();
        var key=square.Length==1?square[0]:candidates[0];
        return new GridData {type=(DynamicDungeons.Grid.GridType)key,color=Color.white,offset=Vector2.zero,size=size,isFixed=false};
    }

    private static string EditGridStamp(GridData grid) => FormattableString.Invariant(
        $"{grid.type} {grid.size:F5} {grid.offset.x:F5} {grid.offset.y:F5} {grid.color.r:F3} {grid.color.g:F3} {grid.color.b:F3} {grid.color.a:F3} {(grid.isFixed?1:0)}");

    private IEnumerable EditGridRender(SaveFileStorage storage, Prop p)
    {
        if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-grid-ownership");
        var manager=Find<DynamicDungeons.Grid.GridManager>().Single();
        var original=EditReadGrid(manager);
        var cam=Camera.main;
        var rect=ImportRect(cam,p);
        try{
            using(var frames=new ImportCameraFrames(cam)){
                Color32[] off=null,on=null;
                frames.Color(Color.black);
                EditApplyGrid(manager,new GridData {type=original.type,color=new Color(original.color.r,original.color.g,original.color.b,0),offset=original.offset,size=original.size,isFixed=original.isFixed});
                foreach(var f in ReadImportFrame(frames,x=>off=x))yield return f;
                EditApplyGrid(manager,original);
                foreach(var f in ReadImportFrame(frames,x=>on=x))yield return f;
                Write("edit-grid-pixels",GridPixels(off,on,frames.Width,frames.Height,rect,Vector4.zero));
            }
        }finally{if(OwnsCampaign(storage))EditApplyGrid(manager,original);}
    }


    private EditPropState ProbeState(ReferenceAsset asset,int id,Vector3 position,Vector3 size)
        =>new EditPropState{Id=id,Asset=asset,Position=position,Size=size};

    private IEnumerator RunP6EditProbe()
    {
        bool old=Application.runInBackground;
        Application.runInBackground=true;
        try{
            var plan=ReadReferencePlan();
            var states=new[]{
                ProbeState(plan.Single(x=>x.Id=="static-background"),11,new Vector3(0,0,0),new Vector3(142.22220f,80,1)),
                ProbeState(plan.Single(x=>x.Id=="ship"),12,new Vector3(-54.04445f,0,-.001f),new Vector3(22.75556f,52.33778f,.4f)),
                ProbeState(plan.Single(x=>x.Id=="leviathan"),13,new Vector3(54.04445f,0,-.002f),new Vector3(22.75556f,33.17110f,.4f)),
                ProbeState(plan.Single(x=>x.Id=="leviathan"),17,new Vector3(0,-5.59985f,-.003f),new Vector3(19.04643f,27.76425f,.12f))
            };
            const string hash="8E0FA21C9DF35007811AA9458FA994202D83409E6101F19C7EBFAD06C5020A97";
            var immutable=Path.Combine(root,"probe-source.ddstory");
            if(HashFile(immutable)!=hash||HashFile(CampaignPath)!=hash)throw new InvalidOperationException("probe-archive-hash");
            // Compare the exact existing control switch (observer still enabled),
            // not a reinstalled or modified production DLL.
            bool control=Environment.GetCommandLineArgs().Contains("-ddoptimizer-control");
            var owners=HarmonyLib.Harmony.GetAllPatchedMethods().SelectMany(m=>HarmonyLib.Harmony.GetPatchInfo(m).Owners).Distinct().ToArray();
            int hooks=owners.Count(x=>x=="org.ddoptimizer.core"||x=="org.ddoptimizer.core.lazy"||x=="org.ddoptimizer.core.layout");
            bool observer=owners.Contains("org.ddoptimizer.core.imports");
            Write("probe-mode",FormattableString.Invariant($"{(control?1:0)} {hooks} {(observer?1:0)}"));
            if(control?hooks!=0:hooks!=3)throw new InvalidOperationException("probe-patch-identity");
            foreach(var frame in Wait("probe-storage",()=>Find<SaveFileStorage>().Length==1,90f))yield return frame;
            var storage=Find<SaveFileStorage>().Single();
            if(storage.IsSaveFileOpen||Find<StoryMainUI>().Length!=0)throw new InvalidOperationException("probe-foreign");
            Dictionary<int,EditSerializedState> serialized=null;
            string expectedGrid="QuadThick 11.33716 0.00000 0.00000 1.000 1.000 1.000 1.000 0";
            bool coldOnly=File.Exists(Path.Combine(root,"probe-cold-only"));
            if(coldOnly&&control)throw new InvalidOperationException("probe-cold-only-control");
            foreach(string phase in coldOnly?new[]{"cold"}:new[]{"cold","warm"}){
                stage="probe-open-"+phase;
                if(storage.IsSaveFileOpen||HashFile(CampaignPath)!=hash)throw new InvalidOperationException("probe-owned-source");
                storage.OpenSaveFile(CampaignPath,null,null);
                foreach(var frame in ReferenceHeader(storage,1))yield return frame;
                if(!OwnsCampaign(storage))throw new InvalidOperationException("probe-foreign");
                var story=Find<Story>().Single();
                var saved=storage.LoadStoryData(story.UID);
                if(saved==null||saved.UID!=story.UID)throw new InvalidOperationException("probe-uid");
                serialized=EditStored(saved,states,phase,serialized);
                // All four resources are checked even if one fails; preserve
                // exact failure stage and the native missing-resource indicator.
                bool bound=true;
                var checks=EditCheckProps(storage,states,phase).GetEnumerator();
                try{
                    while(true){
                        bool more;
                        try{more=checks.MoveNext();}
                        catch(Exception ex){Write("probe-"+phase+"-error",stage+"-"+ex.GetType().Name);bound=false;break;}
                        if(!more)break;
                        yield return checks.Current;
                    }
                }finally{(checks as IDisposable)?.Dispose();}
                Write("probe-"+phase+"-binding",bound?"passed":"failed");
                if(bound){
                    var render=EditRender(storage,states,phase).GetEnumerator();
                    bool rendered=true;
                    try{
                        while(true){
                            bool more;
                            try{more=render.MoveNext();}
                            catch(Exception ex){Write("probe-"+phase+"-render-error",ex.GetType().Name);rendered=false;break;}
                            if(!more)break;
                            yield return render.Current;
                        }
                    }finally{(render as IDisposable)?.Dispose();}
                    Write("probe-"+phase+"-render",rendered?"passed":"failed");
                    if((phase=="warm"||coldOnly)&&!control&&rendered){
                        var manager=Find<DynamicDungeons.Grid.GridManager>().Single();
                        var grid=EditReadGrid(manager);
                        if(grid!=null){
                            string stamp=EditGridStamp(grid);
                            Write("probe-grid-stamp",stamp);
                            if(stamp==expectedGrid){
                                var added=EditNativeProps(story).Single(x=>x.PropId==17);
                                var pixels=EditGridRender(storage,added).GetEnumerator();
                                try{
                                    while(true){
                                        bool more;
                                        try{more=pixels.MoveNext();}
                                        catch(Exception ex){Write("edit-grid-error",ex.GetType().Name);break;}
                                        if(!more)break;
                                        yield return pixels.Current;
                                    }
                                }finally{(pixels as IDisposable)?.Dispose();}
                            }
                        }
                    }
                }
                if(!OwnsCampaign(storage))throw new InvalidOperationException("probe-foreign");
                foreach(var frame in ReturnReference(storage))yield return frame;
                storage.CloseCurrentSaveFile(null,null);
                if(storage.IsSaveFileOpen||!File.Exists(CampaignPath))throw new InvalidOperationException("probe-close");
                if(phase=="cold"&&!coldOnly){
                    // Native close can save the owned copy. Reset ONLY this
                    // scratch file to the exact immutable archive, never profile.
                    File.Copy(immutable,CampaignPath,true);
                    if(HashFile(CampaignPath)!=hash)throw new InvalidOperationException("probe-reset-copy");
                }
            }
            if(HashFile(immutable)!=hash)throw new InvalidOperationException("probe-source-changed");
            Write("edit-ready","binding-comparison-complete");
            while(true)yield return null;
        }finally{Application.runInBackground=old;}
    }

    private IEnumerator RunP6Edit()
    {
        bool old=Application.runInBackground;
        Application.runInBackground=true;
        try{
            var plan=ReadReferencePlan();
            var still=plan.Where(a=>a.Id=="static-background"||a.Id=="ship"||a.Id=="leviathan").ToArray();
            foreach(var frame in Wait("edit-storage",()=>Find<SaveFileStorage>().Length==1,90f))yield return frame;
            var storage=Find<SaveFileStorage>().Single();
            stage="edit-open-owned-copy";
            if(storage.IsSaveFileOpen||!File.Exists(CampaignPath)||Find<StoryMainUI>().Length!=0)
                throw new InvalidOperationException("edit-copy-not-owned");
            storage.OpenSaveFile(CampaignPath,null,null);
            foreach(var frame in ReferenceHeader(storage,1))yield return frame;
            var story=Find<Story>().Single();
            var uid=story.UID;
            if(string.IsNullOrEmpty(uid))throw new InvalidOperationException("edit-story-id");
            var original=new List<EditPropState>();
            foreach(var asset in still){
                foreach(var frame in Wait("edit-existing-binding-"+asset.Id,()=>MatchingProps(asset).Length==1 &&
                    MatchingProps(asset)[0] is PropSprite sp && sp.Sprite!=null,60f))yield return frame;
                var prop=MatchingProps(asset).Single();
                VerifyReferenceContent(prop,asset,"edit-original");
                original.Add(EditState(prop,asset));
            }
            if(original.Select(x=>x.Id).Distinct().Count()!=3)throw new InvalidOperationException("edit-original-id");
            Step("startup-end");
            var loader=Find<OpenFileHandler>().Single();
            var assetToPlace=still.Single(a=>a.Id=="leviathan");
            var assetLoaded=loader.LoadAllFromCache().Select(x=>x.LoadedFile).FirstOrDefault(a=>SameAsset(a,assetToPlace));
            if(!(assetLoaded is LoadedSprite))throw new InvalidOperationException("edit-registered-asset-missing");
            if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-foreign");
            // Native catalog drag path. Only an already registered fixed resource;
            // PointerEventData is delivered to its own UI handlers, never OS input.
            var ui=Find<StoryMainUI>().Single();
            ui.OpenLibrary();
            DragableLoadedFile row=null;
            foreach(var frame in Wait("edit-native-row",()=> (row=Row(assetToPlace.Path))!=null &&
                row.isActiveAndEnabled && ReferenceEquals(row.LoadedFile,assetLoaded),45f))yield return frame;
            var viewport=row.GetComponentInParent<ScrollRect>(true);
            if(viewport==null||!CatalogViewport(viewport))throw new InvalidOperationException("edit-drag-viewport");
            ScrollTo(row,viewport);
            foreach(var frame in Wait("edit-row-visible",()=>Visible(row,viewport),12f))yield return frame;
            var ids=new HashSet<int>(original.Select(x=>x.Id));
            var pointer=new PointerEventData(EventSystem.current){pointerId=-1,position=new Vector2(Screen.width*.50f,Screen.height*.55f),delta=new Vector2(16,0)};
            stage="edit-native-drag";
            if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-foreign");
            row.OnBeginDrag(pointer);row.OnDrag(pointer);row.OnEndDrag(pointer);
            foreach(var frame in Wait("edit-native-placement",()=>MatchingProps(assetToPlace).Count(x=>!ids.Contains(x.PropId))==1,45f))yield return frame;
            var added=MatchingProps(assetToPlace).Single(x=>!ids.Contains(x.PropId));
            foreach(var frame in Wait("edit-placed-sprite",()=>added is PropSprite sp && sp.Sprite!=null,45f))yield return frame;
            var cam=Camera.main;
            var placed=cam.WorldToViewportPoint(added.Position.Value);
            if(Mathf.Abs(placed.x-.50f)>.12f||Mathf.Abs(placed.y-.55f)>.12f)throw new InvalidOperationException("edit-drag-position");
            Write("edit-drag","native-catalog-registered-resource");
            var before=EditState(added,assetToPlace);
            Write("edit-before",EditNumbers(before));
            stage="edit-transform";
            var map=Find<StoryBackgroundManager>().Single();
            if(!map.PropBounds.HasValue)throw new InvalidOperationException("edit-map-bounds");
            var z=cam.WorldToViewportPoint(added.Position.Value).z;
            if(z<=0)throw new InvalidOperationException("edit-depth");
            var center=cam.ViewportToWorldPoint(new Vector3(.50f,.43f,z));
            var l=cam.ViewportToWorldPoint(new Vector3(.43f,.43f,z));
            var q=cam.ViewportToWorldPoint(new Vector3(.57f,.43f,z));
            float width=Vector3.Distance(l,q);
            if(width<=0)throw new InvalidOperationException("edit-width");
            added.Position.Value=new Vector3(center.x,center.y,before.Position.z);
            added.WorldSize.Value=new Vector3(width,width*assetToPlace.Height/assetToPlace.Width,before.Size.z);
            yield return null;
            var after=EditState(added,assetToPlace);
            if(EditNear(after.Position,before.Position)||EditNear(after.Size,before.Size) ||
                Mathf.Abs(added.Bounds.size.x-width)>Mathf.Max(.01f,width*.02f))
                throw new InvalidOperationException("edit-transform-not-applied");
            Write("edit-after",EditNumbers(after));
            Write("edit-geometry-initial",ImportGeometry(cam,added,assetToPlace));
            var states=original.Concat(new[]{after}).ToArray();
            foreach(var frame in EditCheckProps(storage,states,"before"))yield return frame;
            stage="edit-grid-config";
            var manager=Find<DynamicDungeons.Grid.GridManager>().Single();
            string expectedGrid=null;
            try{
                float gridSize=Vector3.Distance(cam.ViewportToWorldPoint(new Vector3(0,.5f,z)),
                    cam.ViewportToWorldPoint(new Vector3(1,.5f,z)))/12f;
                var configured=EditSelectGrid(manager,gridSize);
                EditApplyGrid(manager,configured);
                var actual=EditReadGrid(manager);
                if(actual==null||actual.type!=configured.type||actual.size<=0||actual.color.a<.9f||actual.isFixed)
                    throw new InvalidOperationException("edit-grid-native-configuration");
                expectedGrid=EditGridStamp(actual);
                Write("edit-grid-initial",expectedGrid);
            }catch(Exception ex){Write("edit-grid-config-error",ex.GetType().Name);}
            stage="edit-native-save";
            if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-foreign");
            var data=story.ToDataClass();
            var expectedIds=new HashSet<int>(states.Where(x=>x.Asset.Id!="static-background").Select(x=>x.Id));
            if(data==null||data.UID!=uid||data.props==null||data.props.Length!=3||
                !expectedIds.SetEquals(data.props.Select(x=>x.propId))||
                data.backgroundProp==null||data.backgroundProp.propData==null||
                data.backgroundProp.propData.propId!=original.Single(x=>x.Asset.Id=="static-background").Id)
                throw new InvalidOperationException("edit-story-save-structure");
            var serializedBefore=EditStored(data,states,"before");
            if(!storage.SaveStoryData(data,false))throw new InvalidOperationException("edit-story-save");
            var savedBefore=storage.LoadStoryData(uid);
            if(savedBefore==null||savedBefore.UID!=uid)throw new InvalidOperationException("edit-preclose-uid");
            var serializedSaved=EditStored(savedBefore,states,"saved",serializedBefore);
            Write("edit-story-saved","native");
            foreach(var frame in ReturnReference(storage))yield return frame;
            if(!OwnsCampaign(storage)||!storage.SaveCampaignData(Find<Campaign>().Single().ToDataClass()))
                throw new InvalidOperationException("edit-campaign-save");
            storage.CloseCurrentSaveFile(null,null);
            if(storage.IsSaveFileOpen||!File.Exists(CampaignPath))throw new InvalidOperationException("edit-close-copy");
            string archiveHash=HashFile(CampaignPath);
            Write("edit-archive-sha256",archiveHash);
            // Closed archive copy owned by this test; retain locally on failure.
            string evidenceArchive=Path.Combine(root,"saved-edit.ddstory");
            File.Copy(CampaignPath,evidenceArchive,false);
            if(HashFile(evidenceArchive)!=archiveHash)throw new InvalidOperationException("edit-archive-copy");
            Write("edit-campaign-saved","native-closed");
            stage="edit-reopen-modified-copy";
            storage.OpenSaveFile(CampaignPath,null,null);
            foreach(var frame in ReferenceHeader(storage,1))yield return frame;
            if(Find<Story>().Single().UID!=uid||!OwnsCampaign(storage))throw new InvalidOperationException("edit-reopen-id");
            var saved=storage.LoadStoryData(uid);
            if(saved==null||saved.UID!=uid||saved.props==null||saved.props.Length!=3||!expectedIds.SetEquals(saved.props.Select(x=>x.propId)))
                throw new InvalidOperationException("edit-reopened-ids");
            EditStored(saved,states,"reopened",serializedSaved);
            foreach(var frame in EditCheckProps(storage,states,"reopened"))yield return frame;
            added=EditNativeProps(Find<Story>().Single()).Single(x=>x.PropId==after.Id);
            foreach(var frame in EditRender(storage,states))yield return frame;
            Write("edit-reopened",EditNumbers(EditState(added,assetToPlace)));
            Write("edit-geometry-reopened",ImportGeometry(Camera.main,added,assetToPlace));
            Write("edit-persisted","ids-content-geometry-verified");
            // Grid persistence and actual pixel output are separate criteria.
            // A grid-specific failure must not erase the proven save/reopen.
            bool gridPersisted=false;
            if(expectedGrid!=null){
                try{
                    manager=Find<DynamicDungeons.Grid.GridManager>().Single();
                    var actual=EditReadGrid(manager);
                    if(actual==null||EditGridStamp(actual)!=expectedGrid)throw new InvalidOperationException("edit-grid-persistence");
                    Write("edit-grid-reopened",expectedGrid);
                    gridPersisted=true;
                }catch(Exception ex){Write("edit-grid-persistence-error",ex.GetType().Name);}
            }
            if(gridPersisted){
                stage="edit-grid-pixel-render";
                var pixels=EditGridRender(storage,added).GetEnumerator();
                try{
                    while(true){
                        bool more;
                        try{more=pixels.MoveNext();}
                        catch(Exception ex){Write("edit-grid-error",ex.GetType().Name);break;}
                        if(!more)break;
                        yield return pixels.Current;
                    }
                }finally{(pixels as IDisposable)?.Dispose();}
            }
            foreach(var frame in ReturnReference(storage))yield return frame;
            if(!OwnsCampaign(storage))throw new InvalidOperationException("edit-foreign");
            storage.CloseCurrentSaveFile(null,null);
            if(storage.IsSaveFileOpen||!File.Exists(CampaignPath))throw new InvalidOperationException("edit-final-close");
            Write("edit-ready","native-edit-save-reopen-complete");
            while(true)yield return null;
        }finally{Application.runInBackground=old;}
    }

    private IEnumerator RunReference()
    {
        bool oldBackground = Application.runInBackground;
        Application.runInBackground = true;
        try
        {
            var entries = ReadReferencePlan();
            var animated = entries.Where(x => x.Id != "static-background" && x.Id != "webp").ToArray();
            var still = entries.Where(x => x.Id == "static-background" || x.Id == "ship" || x.Id == "leviathan").ToArray();
            foreach (var frame in Wait("reference-startup", () => Find<SaveFileStorage>().Length == 1, 90f)) yield return frame;
            var storage = Find<SaveFileStorage>().Single();
            stage = "reference-create-campaign";
            if (storage.IsSaveFileOpen || Find<StoryMainUI>().Length != 0 || File.Exists(CampaignPath))
                throw new InvalidOperationException("reference-unexpected-open-scene");
            var campaign = new CampaignData
            {
                name = "DDOptimizer reference",
                splashScreenData = CampaignData.DefaultCampaignData.splashScreenData,
                // A blank native header uses an empty UID, not null: TransitionToStory
                // forwards it to LoadStoryData and Path.Combine before creating a new story.
                StoryMatrix = new StoryHeaderData[2,1] {
                    { new StoryHeaderData { UID = string.Empty } },
                    { new StoryHeaderData { UID = string.Empty } }
                }
            };
            storage.CreateSaveFileThenOpen(CampaignPath, campaign);
            foreach (var frame in ReferenceHeader(storage, 0)) yield return frame;
            foreach (var frame in PopulateReference(storage, animated, "01 - Animated")) yield return frame;
            string first = Find<Story>().Single().UID;
            foreach (var frame in ReturnReference(storage)) yield return frame;
            foreach (var frame in ReferenceHeader(storage, 1)) yield return frame;
            foreach (var frame in PopulateReference(storage, still, "02 - Static")) yield return frame;
            string second = Find<Story>().Single().UID;
            if (string.IsNullOrEmpty(first) || string.IsNullOrEmpty(second) || first == second)
                throw new InvalidOperationException("reference-story-identity");
            foreach (var frame in ReturnReference(storage)) yield return frame;
            stage = "reference-save-campaign";
            if (!storage.SaveCampaignData(Find<Campaign>().Single().ToDataClass()))
                throw new InvalidOperationException("reference-campaign-save");
            storage.CloseCurrentSaveFile(null, null);
            if (storage.IsSaveFileOpen || !File.Exists(CampaignPath)) throw new InvalidOperationException("reference-close-failed");
            stage = "reference-reopen";
            storage.OpenSaveFile(CampaignPath, null, null);
            foreach (var frame in ReferenceHeader(storage, 0, first, animated)) yield return frame;
            if (Find<Story>().Single().UID != first) throw new InvalidOperationException("reference-animated-uid");
            foreach (var frame in ConfirmReference(storage, animated, false)) yield return frame;
            foreach (var frame in ReturnReference(storage)) yield return frame;
            foreach (var frame in ReferenceHeader(storage, 1, second, still)) yield return frame;
            if (Find<Story>().Single().UID != second) throw new InvalidOperationException("reference-static-uid");
            foreach (var frame in ConfirmReference(storage, still, false)) yield return frame;
            foreach (var frame in ReturnReference(storage)) yield return frame;
            stage = "reference-final-close";
            storage.CloseCurrentSaveFile(null, null);
            if (storage.IsSaveFileOpen || !File.Exists(CampaignPath)) throw new InvalidOperationException("reference-close-failed");
            Write("reference-ready", "native-saved-reopened;animated-videos=8;animated-props=10;static-props=2");
        }
        finally { Application.runInBackground = oldBackground; }
    }
}
