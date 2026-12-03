using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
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
using UIMisc;

internal sealed partial class EditorScenario
{
    private sealed class ReferenceAsset
    {
        public string Id, Role, Source, Path;
        public int Width, Height;
        public float X, Y, Fraction;
    }

    private ReferenceAsset[] ReadReferencePlan()
    {
        var entries = File.ReadAllLines(Path.Combine(root, "reference-plan"), Encoding.UTF8).Select(line =>
        {
            string[] a = line.Split('\t');
            if (a.Length != 9) throw new InvalidDataException("reference-plan-columns");
            return new ReferenceAsset
            {
                Id = a[0], Role = a[1], Source = a[2],
                Path = Encoding.UTF8.GetString(Convert.FromBase64String(a[3])),
                Width = int.Parse(a[4], CultureInfo.InvariantCulture), Height = int.Parse(a[5], CultureInfo.InvariantCulture),
                X = float.Parse(a[6], CultureInfo.InvariantCulture), Y = float.Parse(a[7], CultureInfo.InvariantCulture),
                Fraction = float.Parse(a[8], CultureInfo.InvariantCulture)
            };
        }).ToArray();
        if (entries.Length != 13 || entries.Select(x => x.Id).Distinct().Count() != 13 ||
            entries.Any(x => !File.Exists(x.Path) || x.Width < 1 || x.Height < 1))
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

    private IEnumerable ReferenceHeader(SaveFileStorage storage, int index)
    {
        foreach (var frame in Wait("reference-campaign", () => OwnsCampaign(storage) &&
            Find<DDSceneManager>().Any(x => x.IsCurrentSceneCampaign) && Find<StoryHeaderUI>().Length >= 2 &&
            EventSystem.current != null, 90f)) yield return frame;
        var headers = Find<StoryHeaderUI>().OrderBy(x => x.IdInStoryMatrix.y).ThenBy(x => x.IdInStoryMatrix.x).ToArray();
        if (headers.Length < 2 || headers[0].IdInStoryMatrix == headers[1].IdInStoryMatrix)
            throw new InvalidOperationException("reference-header-matrix");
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
        stage = "reference-native-save";
        if (!storage.SaveStoryData(data, false)) throw new InvalidOperationException("reference-native-save-failed");
    }

    private IEnumerable ConfirmReference(SaveFileStorage storage, ReferenceAsset[] assets, bool configure)
    {
        var background = Find<StoryBackgroundManager>().Single();
        var mapAsset = assets.Single(x => x.Role == "background");
        if (!OwnsCampaign(storage) || !background.HasBackground || !SameAsset(background.BackgroundProp.MainAsset, mapAsset))
            throw new InvalidOperationException("reference-background-unverified");
        var videos = new Dictionary<Prop, double>();
        foreach (var a in assets)
        {
            stage = "reference-confirm-" + a.Id;
            foreach (var frame in Wait(stage, () => MatchingProps(a).Length == 1, 60f)) yield return frame;
            var prop = MatchingProps(a).Single();
            if (a.Role == "weather-add" && !prop.IsOverlay.Value) throw new InvalidOperationException("reference-overlay-unverified");
            bool isVideo = a.Role == "video-prop" || a.Role == "weather-add" || a.Id == "background";
            if (!isVideo) continue;
            foreach (var frame in Wait(stage, () => VideoReadyFor(prop, a), 90f)) yield return frame;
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
            foreach (var frame in ReferenceHeader(storage, 0)) yield return frame;
            if (Find<Story>().Single().UID != first) throw new InvalidOperationException("reference-animated-uid");
            foreach (var frame in ConfirmReference(storage, animated, false)) yield return frame;
            foreach (var frame in ReturnReference(storage)) yield return frame;
            foreach (var frame in ReferenceHeader(storage, 1)) yield return frame;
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
