using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using Mono.Cecil;
using Mono.Cecil.Cil;
using Body = Mono.Cecil.Cil.MethodBody;

namespace DDResearch;

internal static class Analyzer
{
    internal const int MaxMethods = 35, CandidateLimit = 12, MaxBody = 2048, MaxBlocks = 80, MaxEdges = 180, MaxEvents = 72, MaxIncoming = 16;
    private const int ScanLimit = 30000;
    private const string LoadedVideo = "DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl";
    private const string LoadedFile = "DynamicDungeons.FileHandling.LoadedFiles.LoadedFile";
    private static readonly (string Type, string Name, Category Category)[] Requested =
    {
        ("LoadedVideoUrl", "ProcessFrame", Category.VideoPreview), ("LoadedVideoUrl", "Dispose", Category.Lifetime),
        ("LoadedFile", "get_Thumbnail", Category.Lifetime), ("PropVideo", "ShowFirstFramePlaceholder", Category.Lifetime),
        ("PropVideo", "HideFirstFramePlaceholder", Category.Lifetime), ("PropVideo", "FitFirstFrameToVideoQuad", Category.Lifetime),
        ("PropVideo", "ApplySpawnAspect", Category.Lifetime), ("HoverMouseMenu", "SetOverlay", Category.Lifetime),
        ("BasePropInspector", "Bind", Category.Catalog), ("DragableLoadedFile", "OnRefresh", Category.Catalog),
        ("LoadedFilesVisualizer", "CreateDragable", Category.Catalog),
        ("LoadedVideoUrl", "OnPrepareCompleted", Category.VideoPreview),
        ("LoadedFilesVisualizer", "OnLoadedFileCreated", Category.Catalog),
        ("LoadedFilesVisualizer", "SetupDragable", Category.Catalog),
        ("LoadedFilesPanel", "AddDragable", Category.Catalog),
        ("DragableLoadedFile", "set_LoadedFile", Category.Catalog),
        ("DragableLoadedFile", "OnDestroy", Category.Catalog),
        ("FileHandler", "DownscaleTexture", Category.StaticTexture),
        ("OpenFileHandler", "HandleImageLoading", Category.StaticTexture),
        ("PropVideo", "BeginOpenMedia", Category.AVPro),
        ("PropVideo", "OnVideoReady", Category.AVPro),
        ("PropVideo", "OnDestroy", Category.AVPro)
    };

    internal static Report ReadAssembly(string path, SourceKind kind)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (file.Length == 0 || file.Length > 96 * 1024 * 1024) throw new InvalidDataException("assembly-size");
        string hash = Convert.ToHexString(SHA256.HashData(file));
        int steamBuild = 0;
        if (kind == SourceKind.Steam && !ResearchProgram.TryGetSteamBuild(hash, out steamBuild))
            throw new InvalidDataException("unsupported-assembly");
        file.Position = 0;
        using var pe = new PEReader(file, PEStreamOptions.LeaveOpen);
        file.Position = 0;
        // Deferred Cecil; no resolver, no load into the CLR, no symbols or dependency probing.
        using var assembly = AssemblyDefinition.ReadAssembly(file, new ReaderParameters { ReadSymbols = false });
        ModuleDefinition module = assembly.MainModule;
        var source = new Source(kind, 1694430, kind == SourceKind.Steam ? steamBuild : 26266074, "6000.3.6f1",
            kind == SourceKind.Steam ? "AMD64" : "unavailable", kind == SourceKind.Steam ? "Mono" : "fixture",
            hash, module.Mvid.ToString("D"), assembly.Name.Version.ToString());
        var methods = module.GetTypes().SelectMany(t => t.Methods).Where(m => m.HasBody).Take(ScanLimit + 1).ToArray();
        if (methods.Length > ScanLimit) throw new InvalidDataException("assembly-scan-limit");
        var selectedTargets = new List<(string Type, string Name, MethodDefinition[] Matches)>();
        var detail = new Dictionary<MethodDefinition, Category>();
        var ranks = Enum.GetValues<Category>().ToDictionary(c => c, _ => new List<(MethodDefinition Method, int Rank)>());
        var definitionsBySignature = methods.GroupBy(m => m.FullName).ToDictionary(g => g.Key, g => g.First(), StringComparer.Ordinal);
        var incoming = new Dictionary<string, (int Total, List<CallsFrom> Callers)>(StringComparer.Ordinal);
        long instructionCount = 0;
        foreach (var method in methods)
        {
            var score = new int[ranks.Count];
            int nameBonus = method.DeclaringType.Name.Contains("LoadedImage", StringComparison.OrdinalIgnoreCase) ? 5 : 0;
            foreach (var i in method.Body.Instructions)
            {
                if (++instructionCount > 3000000) throw new InvalidDataException("instruction-scan-limit");
                if (i.Operand is MethodReference call && call.DeclaringType.Scope == module)
                {
                    if (!incoming.TryGetValue(call.FullName, out var references)) references = (0, new List<CallsFrom>());
                    references.Total++;
                    if (references.Callers.Count < MaxIncoming && i.Offset < 65536)
                    {
                        Symbol caller = Symbols.Method(method);
                        if (caller.Type != Symbols.Redacted)
                            references.Callers.Add(new CallsFrom(caller, i.Offset, IsVirtual(i), IsFunctionPointer(i)));
                    }
                    incoming[call.FullName] = references;
                }
                switch (Classify(i))
                {
                    case Effect.CreateSprite:
                    case Effect.CreateTexture:
                    case Effect.ReadPixels:
                    case Effect.DecodeImage:
                    case Effect.ReadCpuTexture:
                    case Effect.LoadUnityResource:
                    case Effect.UnloadUnityResource: score[(int)Category.StaticTexture] += 3 + nameBonus; break;
                    case Effect.PublishThumbnail:
                    case Effect.ReadThumbnail: score[(int)Category.Lifetime] += 5; break;
                    case Effect.BindSprite:
                    case Effect.ConfigureAlphaHitTest:
                    case Effect.CatalogLayout: score[(int)Category.Catalog] += 4; break;
                    case Effect.VideoControl:
                    case Effect.VideoEvent:
                    case Effect.VideoTexture: score[(int)Category.VideoPreview] += 4; break;
                    case Effect.AVProOperation: score[(int)Category.AVPro] += 5; break;
                    case Effect.UseProfileStorage: score[(int)Category.ProfileStorage] += 4; break;
                    case Effect.ReadCommandLine: score[(int)Category.ProfileStorage] += 10; break;
                }

            }
            if (Symbols.Method(method).Type == Symbols.Redacted) continue;
            foreach (var category in ranks.Keys)
                if (score[(int)category] > 0) ranks[category].Add((method, score[(int)category]));
        }

        var analyzed = new List<(MethodDefinition Definition, Method Detail)>();
        foreach (var (type, name, category) in Requested)
        {
            MethodDefinition[] matches = methods.Where(m => Matches(m, type, name)).ToArray();
            foreach (var match in matches.Take(2)) AddMethod(match, category);
            selectedTargets.Add((type, name, matches));
        }
        // A bounded one-hop expansion can expose local cleanup/UI helpers called from the two core methods.
        foreach (var item in analyzed.Where(m => m.Definition.DeclaringType.FullName == LoadedVideo).ToArray())
        {
            var callees = item.Definition.Body.Instructions.Where(i => i.OpCode.Code is Code.Call or Code.Callvirt)
                .Select(i => i.Operand).OfType<MethodReference>()
                .Where(m => m.DeclaringType.Scope == module && definitionsBySignature.ContainsKey(m.FullName))
                .Select(m => definitionsBySignature[m.FullName]).Distinct().Where(m => !detail.ContainsKey(m) &&
                    m.DeclaringType.FullName.StartsWith("DynamicDungeons.", StringComparison.Ordinal) && Symbols.Method(m).Type != Symbols.Redacted);
            foreach (var callee in callees.Take(2)) AddMethod(callee, item.Detail.Category);
        }
        var selections = new List<Selection>();
        foreach (var list in ranks)
        {
            var candidates = list.Value.OrderByDescending(c => c.Rank).ThenBy(c => c.Method.MetadataToken.ToInt32())
                .Take(CandidateLimit).Select(c => c.Method).ToArray();
            selections.Add(new Selection(list.Key, list.Value.Count, candidates.Select(Symbols.Method).ToArray(), list.Value.Count > candidates.Length));
            foreach (var candidate in candidates.Where(c => !detail.ContainsKey(c)).Take(2))
                AddMethod(candidate, list.Key);
        }

        int omitted = 0;
        var report = Result();
        while (ReportFile.EncodedSize(report) > ReportFile.MaximumBytes && analyzed.Count > 0)
        {
            // Fixed named targets, including the frame and disposal methods, have priority.
            analyzed.RemoveAt(analyzed.Count - 1);
            omitted++;
            report = Result();
        }
        return report;

        Report Result()
        {
            var definitions = analyzed.Select(m => m.Definition).ToHashSet();
            var named = selectedTargets.Select(t => new NamedTarget(t.Type, t.Name, t.Matches.Length,
                t.Matches.Count(definitions.Contains))).ToArray();
            return new Report(1, source, named, selections.ToArray(), analyzed.Select(m => m.Detail).ToArray(), omitted);
        }

        void AddMethod(MethodDefinition method, Category category)
        {
            if (analyzed.Count >= MaxMethods || !detail.TryAdd(method, category)) return;
            incoming.TryGetValue(method.FullName, out var callers);
            Method? item = Describe(pe, method, category, callers.Callers?.ToArray() ?? Array.Empty<CallsFrom>(), callers.Total);
            if (item != null) analyzed.Add((method, item));
        }
    }

    private static bool Matches(MethodDefinition m, string type, string name)
    {
        if (m.DeclaringType.Name != type || m.Name != name ||
            !(m.DeclaringType.FullName.StartsWith("DynamicDungeons.", StringComparison.Ordinal) ||
                Symbols.IsNamedGlobalType(m.DeclaringType.FullName))) return false;
        if (type != "LoadedVideoUrl") return true;
        if (m.DeclaringType.FullName != LoadedVideo || m.IsStatic || m.ReturnType.MetadataType != MetadataType.Void) return false;
        var types = m.Parameters.Select(p => p.ParameterType.FullName);
        return name switch
        {
            "ProcessFrame" => types.SequenceEqual(new[] { "UnityEngine.Video.VideoPlayer", "System.Int64" }),
            "Dispose" => types.SequenceEqual(new[] { "System.Boolean" }),
            "OnPrepareCompleted" => types.SequenceEqual(new[] { "UnityEngine.Video.VideoPlayer" }),
            _ => false
        };
    }

    private static Method? Describe(PEReader pe, MethodDefinition method, Category category, CallsFrom[] callers, int incomingCount)
    {
        Body body = method.Body;
        if (body.CodeSize <= 0 || body.CodeSize > MaxBody || body.Variables.Count > 256 || body.ExceptionHandlers.Count > 32) return null;
        var publication = body.Instructions.Where(i => i.OpCode.Code == Code.Stfld && i.Operand is FieldReference f && IsThumbnail(f)).ToArray();
        Instruction? store = publication.Length == 1 ? publication[0] : null;
        int[] boundaries = store == null ? Array.Empty<int>() : new[] { store.Offset, store.Next?.Offset ?? body.CodeSize };
        var flow = new ControlFlow(body, boundaries);
        Block[] blocks = flow.Blocks;
        if (blocks.Length == 0 || blocks.Length > MaxBlocks || flow.Edges.Length > MaxEdges) return null;

        var events = new List<Event>();
        foreach (var i in body.Instructions)
        {
            if (Classify(i) is not Effect effect) continue;
            var (before, after) = flow.Heights(i.Offset);
            Symbol? target = i.Operand switch
            {
                MethodReference call => Symbols.Method(call),
                FieldReference field => Symbols.Field(field),
                _ => null
            };
            events.Add(new Event(i.Offset, effect, target, IsVirtual(i), before, after, flow.Inputs(i.Offset)));
        }
        // Keep resource and mutation evidence first when the per-method bound is reached.
        Event[] published = events.OrderBy(e => e.Effect is Effect.ManagedCall or Effect.ExternalCall or Effect.FieldRead)
            .Take(MaxEvents).OrderBy(e => e.At).ToArray();
        var regions = new List<Region>();
        if (store != null)
        {
            int after = store.Next?.Offset ?? body.CodeSize;
            if (store.Offset > 0) regions.Add(flow.Region("BeforeThumbnailStore", 0, store.Offset, events.ToArray()));
            regions.Add(flow.Region("ThumbnailStore", store.Offset, after, events.ToArray()));
            if (after < body.CodeSize) regions.Add(flow.Region("AfterThumbnailStore", after, body.CodeSize, events.ToArray()));
        }
        byte[] code = System.Reflection.Metadata.PEReaderExtensions.GetMethodBody(pe, method.RVA).GetILBytes() ?? Array.Empty<byte>();
        if (code.Length != body.CodeSize) throw new InvalidDataException("il-size");
        return new Method(Symbols.Method(method), category, Convert.ToHexString(SHA256.HashData(code)), body.CodeSize, body.InitLocals,
            body.MaxStackSize, flow.Peak, flow.Stack, body.Variables.Count, flow.UnknownTransitions, blocks, flow.Edges,
            flow.Handlers, published, callers, incomingCount, regions.ToArray(), published.Length < events.Count, publication.Length);
    }

    private static bool IsThumbnail(FieldReference f) => f.Name == "thumbnail" && f.DeclaringType.FullName == LoadedFile;
    private static bool IsFunctionPointer(Instruction i) => i.OpCode.Code is Code.Ldftn or Code.Ldvirtftn;
    private static bool IsVirtual(Instruction i) => i.OpCode.Code is Code.Callvirt or Code.Ldvirtftn;

    private static Effect? Classify(Instruction i)
    {
        Effect? result = null;
        if (i.Operand is FieldReference f)
        {
            bool write = i.OpCode.Code is Code.Stfld or Code.Stsfld;
            result = i.OpCode.Code is Code.Ldflda or Code.Ldsflda ? Effect.AddressEscape :
                IsThumbnail(f) ? (write ? Effect.PublishThumbnail : Effect.ReadThumbnail) : (write ? Effect.FieldWrite : Effect.FieldRead);
        }
        else if (i.Operand is MethodReference m)
        {
            string type = m.DeclaringType.FullName, name = m.Name;
            result = IsFunctionPointer(i) || i.OpCode.Code == Code.Jmp ? Effect.IndirectCall :
                (type, name) switch
                {
                    ("UnityEngine.Sprite", "Create") => Effect.CreateSprite,
                    ("UnityEngine.Texture2D", ".ctor") => Effect.CreateTexture,
                    ("UnityEngine.Texture2D", "ReadPixels") => Effect.ReadPixels,
                    ("UnityEngine.Texture2D", "Apply") => Effect.TextureApply,
                    ("UnityEngine.Texture2D", "GetPixel" or "GetPixelBilinear" or "GetPixels" or "GetPixels32" or "GetRawTextureData" or "GetPixelData") => Effect.ReadCpuTexture,
                    ("UnityEngine.UI.Image", "set_alphaHitTestMinimumThreshold") => Effect.ConfigureAlphaHitTest,
                    ("UnityEngine.RenderTexture", "GetTemporary") => Effect.AcquireRenderTexture,
                    ("UnityEngine.RenderTexture", "ReleaseTemporary") => Effect.ReleaseRenderTexture,
                    ("UnityEngine.RenderTexture", "get_active") => Effect.ActiveRenderRead,
                    ("UnityEngine.RenderTexture", "set_active") => Effect.ActiveRenderWrite,
                    ("UnityEngine.Graphics", "Blit") => Effect.GraphicsCopy,
                    ("UnityEngine.Sprite", "get_texture") => Effect.ReadSpriteTexture,
                    ("UnityEngine.Object", "Destroy" or "DestroyImmediate") => Effect.DestroyUnityObject,
                    ("UnityEngine.Object", "Instantiate") => Effect.AllocateUnityObject,
                    ("UnityEngine.GameObject", ".ctor") => Effect.AllocateUnityObject,
                    ("UnityEngine.ImageConversion", "LoadImage") => Effect.DecodeImage,
                    ("UnityEngine.Texture2D", "LoadImage") => Effect.DecodeImage,
                    ("UnityEngine.Resources", "UnloadAsset" or "UnloadUnusedAssets") => Effect.UnloadUnityResource,
                    ("UnityEngine.Resources", "Load" or "LoadAll" or "LoadAsync") => Effect.LoadUnityResource,
                    ("System.Environment", "GetCommandLineArgs" or "get_CommandLine") => Effect.ReadCommandLine,
                    ("System.Environment", "GetFolderPath") => Effect.UseProfileStorage,
                    ("UnityEngine.Application", "get_persistentDataPath") => Effect.UseProfileStorage,
                    ("UnityEngine.PlayerPrefs", _) => Effect.UseProfileStorage,
                    ("UnityEngine.AssetBundle", "Unload" or "UnloadAsync") => Effect.UnloadUnityResource,
                    ("UnityEngine.AssetBundle", "LoadAsset" or "LoadAssetAsync" or "LoadFromFile" or "LoadFromFileAsync") => Effect.LoadUnityResource,
                    ("UnityEngine.UI.ScrollRect" or "UnityEngine.UI.LayoutRebuilder" or "UnityEngine.UI.LayoutGroup" or "UnityEngine.UI.GridLayoutGroup", _) => Effect.CatalogLayout,
                    ("UnityEngine.GameObject", "SetActive") => Effect.HideOrShowObject,
                    ("UnityEngine.SpriteRenderer" or "UnityEngine.UI.Image", "set_sprite" or "set_overrideSprite") => Effect.BindSprite,
                    ("UnityEngine.Video.VideoPlayer", "get_texture" or "set_targetTexture") => Effect.VideoTexture,
                    ("UnityEngine.Video.VideoPlayer", _) when name.StartsWith("add_", StringComparison.Ordinal) || name.StartsWith("remove_", StringComparison.Ordinal) => Effect.VideoEvent,
                    ("UnityEngine.Video.VideoPlayer", _) => Effect.VideoControl,
                    (LoadedFile, "get_Thumbnail") => Effect.ReadThumbnail,
                    _ when type.StartsWith("RenderHeads.", StringComparison.Ordinal) || type.StartsWith("AVPro.", StringComparison.Ordinal) => Effect.AVProOperation,
                    _ when i.OpCode.Code == Code.Newobj => Effect.ManagedAllocation,
                    _ when m.DeclaringType.Scope is ModuleDefinition => Effect.ManagedCall,
                    _ => Effect.ExternalCall
                };
        }
        else if (i.OpCode.Code == Code.Calli) result = Effect.IndirectCall;
        else if (i.OpCode.Code is Code.Ldloca or Code.Ldloca_S or Code.Ldarga or Code.Ldarga_S or Code.Ldelema)
            result = Effect.AddressEscape;
        else if (i.OpCode.Code.ToString().StartsWith("Stind", StringComparison.Ordinal) ||
            i.OpCode.Code.ToString().StartsWith("Stelem", StringComparison.Ordinal) ||
            i.OpCode.Code is Code.Stobj or Code.Cpobj or Code.Initobj or Code.Cpblk or Code.Initblk or Code.Starg or Code.Starg_S)
            result = Effect.MemoryWrite;
        return result;
    }
}
