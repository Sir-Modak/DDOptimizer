using System;
using System.IO;
using System.Linq;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using DDResearch;
using Mono.Cecil;
using Mono.Cecil.Cil;
using Body = Mono.Cecil.Cil.MethodBody;

internal static class ResearchFixture
{
    private static int Main(string[] args)
    {
        try
        {
            Run(args);
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("Fixture failed: " + ex.GetType().Name);
            return 1;
        }
    }

    private static void Run(string[] args)
    {
        string directory = args[0];
        string path = Path.Combine(directory, "synthetic.dll");
        Create(path);
        string before = Hash(File.ReadAllBytes(path));
        Report report = Analyzer.ReadAssembly(path, SourceKind.Fixture);
        Require(before == Hash(File.ReadAllBytes(path)), "The input fixture changed.");
        Method frame = report.Methods.Single(m => m.Signature.Name == "ProcessFrame");
        Method dispose = report.Methods.Single(m => m.Signature.Name == "Dispose");
        Method caller = report.Methods.Single(m => m.Signature.Name == "ShowFirstFramePlaceholder");
        Require(frame.Stack == StackState.ProvedHeight && frame.ObservedMaxStack == 2, "Conditional frame stack.");
        Require(frame.Edges.Count(e => e.Kind == EdgeKind.Taken && e.Decision == Decision.FalseOrZero) == 1 &&
            frame.Edges.Count(e => e.Kind == EdgeKind.NotTaken) == 1, "Conditional edges missing.");
        Require(frame.Regions.Length == 3 && frame.Regions[0].WrittenLocalsLiveAfterExit.Contains(0) &&
            frame.Regions[0].WrittenLocalsLiveAfterExit.Contains(1), "Cross-boundary locals missing.");
        Require(frame.Regions[0].StackAtEnd == 2 && frame.Regions[1].StackIn == 2 &&
            frame.Regions[1].StackAtEnd == 0, "Store stack contract.");
        Require(frame.Regions[1].Entries.Single().Kind == EdgeKind.FallThrough, "Store entry missing.");
        Event read = frame.Events.Single(e => e.Effect == Effect.ActiveRenderRead);
        var writes = frame.Events.Where(e => e.Effect == Effect.ActiveRenderWrite).ToArray();
        Require(writes.Length == 2 && writes[0].Inputs!.Single().Kind == OriginKind.Unknown &&
            writes[1].Inputs!.Single() == new Origin(OriginKind.CallResult, read.At, null), "RenderTexture origin through local/merge.");
        Event spriteCreation = frame.Events.Single(e => e.Effect == Effect.CreateSprite);
        Event publish = frame.Events.Single(e => e.Effect == Effect.PublishThumbnail);
        Require(publish.Inputs![0].Kind == OriginKind.This && publish.Inputs[1].At == spriteCreation.At, "Publication origins.");
        Event field = dispose.Events.Single(e => e.Effect == Effect.ReadThumbnail);
        Require(dispose.Events.Single(e => e.Effect == Effect.DestroyUnityObject).Inputs!.Single().At == field.At,
            "Destroy must identify the value read from the field.");
        Require(frame.IncomingCount == 1 && frame.Incoming.Single().Caller.Name == caller.Signature.Name && frame.Incoming[0].Virtual && !frame.Incoming[0].FunctionReference, "Cross-reference missing.");
        Require(caller.Events.Any(e => e.Target?.Name == "ProcessFrame"), "Outgoing call missing.");
        Require(report.Selections.Single(s => s.Category == Category.AVPro).Found > 0, "AVPro selection missing.");
        Require(report.Selections.Single(s => s.Category == Category.StaticTexture).Found > 0, "Static texture selection missing.");
        Require(report.Selections.Single(s => s.Category == Category.Catalog).Found > 0, "Catalog selection missing.");
        Method switchMethod = report.Methods.Single(m => m.Signature.Name == "CatalogSwitch");
        Require(switchMethod.Edges.Count(e => e.Kind == EdgeKind.SwitchCase) == 2 &&
            switchMethod.Edges.Count(e => e.Kind == EdgeKind.SwitchDefault) == 1, "Switch edges missing.");
        Method handlerMethod = report.Methods.Single(m => m.Signature.Name == "HideFirstFramePlaceholder");
        Require(handlerMethod.Handlers.Single().Kind == "Finally" && handlerMethod.Stack == StackState.Partial &&
            handlerMethod.Edges.Any(e => e.Kind == EdgeKind.Leave), "Handler analysis falsely complete or lost.");
        CheckNegativeFlow();
        CheckRegionEdges();
        using (var file = File.OpenRead(path))
        using (var pe = new PEReader(file))
        using (var asm = AssemblyDefinition.ReadAssembly(path))
        {
            var definition = asm.MainModule.GetTypes().SelectMany(t => t.Methods).Single(m => m.Name == "ProcessFrame");
            Require(frame.BodySHA256 == Hash(System.Reflection.Metadata.PEReaderExtensions.GetMethodBody(pe, definition.RVA).GetILBytes()!),
                "Body hash mismatch.");
        }
        ReportFile.Write(directory, report);
        ReportFile.Verify(directory, SourceKind.Fixture);
        var json = File.ReadAllText(Path.Combine(directory, "research.json"));
        var markdown = File.ReadAllText(Path.Combine(directory, "research.md"));
        Require(!new[] { json, markdown }.Any(s => s.Contains("PRIVATE_FIXTURE_SECRET", StringComparison.Ordinal) ||
            s.Contains("C:\\Users", StringComparison.Ordinal) || s.Contains("PRIVATE_FIXTURE_NAME", StringComparison.Ordinal)),
            "A literal or unapproved symbol escaped.");
        Require(dispose.Events.Any(e => e.Target?.Name == Symbols.Redacted), "Private symbol redaction not exercised.");
        ReportFile.Read(Encoding.UTF8.GetBytes(json), SourceKind.Fixture);
        Reject(() => ReportFile.Read(Encoding.UTF8.GetBytes(json), SourceKind.Steam), "Fixture report accepted as Steam.");
        Reject(() => ReportFile.Read(Encoding.UTF8.GetBytes(json.Replace("\"Name\":\"ProcessFrame\"", "\"Name\":\"C:/Users/example\"", StringComparison.Ordinal)), SourceKind.Fixture),
            "Private member accepted by report validation.");
        Reject(() => ReportFile.Read(Encoding.UTF8.GetBytes(json.Insert(json.IndexOf('{') + 1, "\"privatePath\":\"C:/Users/example\",")), SourceKind.Fixture),
            "Unknown JSON property accepted.");
        Reject(() => ReportFile.Read(Encoding.UTF8.GetBytes(json.Insert(json.IndexOf('{') + 1, "\"Schema\":1,")), SourceKind.Fixture),
            "Duplicate JSON property accepted.");
        Reject(() => ReportFile.Read(new byte[ReportFile.MaximumBytes + 1], SourceKind.Fixture), "Oversized report accepted.");
        Reject(() => { Analyzer.ReadAssembly(path, SourceKind.Steam); }, "Unexpected binary accepted as the Steam assembly.");
        File.AppendAllText(Path.Combine(directory, "research.md"), "C:/Users/example");
        Reject(() => ReportFile.Verify(directory, SourceKind.Fixture), "Modified Markdown accepted.");
        ReportFile.Write(directory, report);
        Console.WriteLine("PASS R0 assembly, CFG/stack/liveness, origins, references, family selection, handler/switch edges, report sanitation and bounds.");
    }

    private static void CheckNegativeFlow()
    {
        using var module = ModuleDefinition.CreateModule("fixture.dll", ModuleKind.Dll);
        var t = Type(module, "DynamicDungeons.Fixture", "Synthetic");
        var m = Function(t, "InvalidMerge", module.TypeSystem.Void, true);
        var il = m.Body.GetILProcessor();
        var target = il.Create(OpCodes.Ret);
        il.Emit(OpCodes.Ldc_I4_0);
        il.Emit(OpCodes.Brfalse_S, target);
        il.Emit(OpCodes.Ldc_I4_1);
        il.Append(target);
        using var memory = new MemoryStream();
        module.Write(memory);
        memory.Position = 0;
        using var reopened = ModuleDefinition.ReadModule(memory);
        Body body = reopened.GetType("DynamicDungeons.Fixture.Synthetic").Methods.Single().Body;
        var flow = new ControlFlow(body, Array.Empty<int>());
        Require(flow.Stack == StackState.Conflict, "Different depths merged as valid.");
    }

    private static void CheckRegionEdges()
    {
        using var module = ModuleDefinition.CreateModule("fixture.dll", ModuleKind.Dll);
        var t = Type(module, "DynamicDungeons.Fixture", "Synthetic");
        var m = Function(t, "BoundaryFixture", module.TypeSystem.Void, true, module.TypeSystem.Boolean);
        var il = m.Body.GetILProcessor();
        var regionStart = il.Create(OpCodes.Ldarg_0);
        var outside = il.Create(OpCodes.Ret);
        il.Emit(OpCodes.Br_S, regionStart);
        il.Append(regionStart);
        il.Emit(OpCodes.Brtrue_S, outside);
        il.Emit(OpCodes.Br_S, regionStart);
        il.Append(outside);
        using var memory = new MemoryStream();
        module.Write(memory);
        memory.Position = 0;
        using var reopened = ModuleDefinition.ReadModule(memory);
        Body body = reopened.GetType("DynamicDungeons.Fixture.Synthetic").Methods.Single().Body;
        int from = body.Instructions[1].Offset, to = body.Instructions[^1].Offset;
        var flow = new ControlFlow(body, new[] { from, to });
        Region region = flow.Region("BeforeThumbnailStore", from, to, Array.Empty<Event>());
        Require(flow.Stack == StackState.ProvedHeight && region.Entries.Single().From == 0 &&
            region.Exits.Single().To == to && region.Exits[0].Kind == EdgeKind.Taken &&
            flow.Edges.Any(e => e.To == from && e.From >= from), "External edges were conflated with an internal loop.");
    }

    private static void Create(string path)
    {
        using var asm = AssemblyDefinition.CreateAssembly(new AssemblyNameDefinition("Assembly-CSharp", new Version(1, 0, 0, 0)),
            "Assembly-CSharp.dll", ModuleKind.Dll);
        var module = asm.MainModule;
        var v = module.TypeSystem.Void;
        var i64 = module.TypeSystem.Int64;
        var i32 = module.TypeSystem.Int32;
        var b = module.TypeSystem.Boolean;
        var unity = new AssemblyNameReference("UnityEngine.CoreModule", new Version(0, 0));
        var external = new AssemblyNameReference("PrivateScope", new Version(0, 0));
        var render = new TypeReference("UnityEngine", "RenderTexture", module, unity);
        var sprite = new TypeReference("UnityEngine", "Sprite", module, unity);
        var image = new TypeReference("UnityEngine.UI", "Image", module, unity);
        var texture = new TypeReference("UnityEngine", "Texture2D", module, unity);
        var unityObject = new TypeReference("UnityEngine", "Object", module, unity);
        var gameObject = new TypeReference("UnityEngine", "GameObject", module, unity);
        var videoPlayer = new TypeReference("UnityEngine.Video", "VideoPlayer", module, unity);
        var avpro = new TypeReference("RenderHeads.Media.AVProVideo", "MediaPlayer", module,
            new AssemblyNameReference("AVProVideo.Runtime", new Version(0, 0)));
        var privateType = new TypeReference("Private.Files", "PRIVATE_FIXTURE_NAME", module, external);

        var file = Type(module, "DynamicDungeons.FileHandling.LoadedFiles", "LoadedFile");
        var thumbnail = new FieldDefinition("thumbnail", FieldAttributes.Public, sprite);
        file.Fields.Add(thumbnail);
        var video = Type(module, "DynamicDungeons.FileHandling.LoadedFiles", "LoadedVideoUrl", file);
        var frame = Function(video, "ProcessFrame", v, false, videoPlayer, i64);
        frame.Body.InitLocals = true;
        var previous = new VariableDefinition(render);
        var current = new VariableDefinition(render);
        frame.Body.Variables.Add(previous);
        frame.Body.Variables.Add(current);
        var il = frame.Body.GetILProcessor();
        var alternative = il.Create(OpCodes.Ldarg_1);
        var merge = il.Create(OpCodes.Ldloc_1);
        il.Emit(OpCodes.Call, Ref(render, "get_active", render, false));
        il.Emit(OpCodes.Stloc_0);
        il.Emit(OpCodes.Ldarg_2);
        il.Emit(OpCodes.Brfalse_S, alternative);
        il.Emit(OpCodes.Ldarg_1);
        il.Emit(OpCodes.Callvirt, Ref(videoPlayer, "get_texture", render, true));
        il.Emit(OpCodes.Stloc_1);
        il.Emit(OpCodes.Br_S, merge);
        il.Append(alternative);
        il.Emit(OpCodes.Callvirt, Ref(videoPlayer, "GetFixtureBackup", render, true));
        il.Emit(OpCodes.Stloc_1);
        il.Append(merge);
        il.Emit(OpCodes.Call, Ref(render, "set_active", v, false, render));
        il.Emit(OpCodes.Ldarg_0);
        il.Emit(OpCodes.Ldloc_1);
        il.Emit(OpCodes.Call, Ref(sprite, "Create", sprite, false, render));
        il.Emit(OpCodes.Stfld, thumbnail);
        il.Emit(OpCodes.Ldloc_0);
        il.Emit(OpCodes.Call, Ref(render, "set_active", v, false, render));
        il.Emit(OpCodes.Ldloc_1);
        il.Emit(OpCodes.Call, Ref(render, "ReleaseTemporary", v, false, render));
        il.Emit(OpCodes.Ret);

        var dispose = Function(video, "Dispose", v, false, b).Body.GetILProcessor();
        dispose.Emit(OpCodes.Ldarg_0);
        dispose.Emit(OpCodes.Ldfld, thumbnail);
        dispose.Emit(OpCodes.Call, Ref(unityObject, "DestroyImmediate", v, false, unityObject));
        dispose.Emit(OpCodes.Ldstr, "C:\\Users\\PRIVATE_FIXTURE_SECRET");
        dispose.Emit(OpCodes.Call, Ref(privateType, "C:/Users/PRIVATE_FIXTURE_NAME", v, false, module.TypeSystem.String));
        dispose.Emit(OpCodes.Ret);

        var prop = Type(module, "DynamicDungeons.Fixture", "PropVideo");
        var show = Function(prop, "ShowFirstFramePlaceholder", v, true, video, videoPlayer, i64).Body.GetILProcessor();
        show.Emit(OpCodes.Ldarg_0);
        show.Emit(OpCodes.Ldarg_1);
        show.Emit(OpCodes.Ldarg_2);
        show.Emit(OpCodes.Callvirt, frame);
        show.Emit(OpCodes.Ret);
        var hide = Function(prop, "HideFirstFramePlaceholder", v, true, gameObject);
        var hideIl = hide.Body.GetILProcessor();
        var leaveTarget = hideIl.Create(OpCodes.Ret);
        var tryStart = hideIl.Create(OpCodes.Ldarg_0);
        hideIl.Append(tryStart);
        hideIl.Emit(OpCodes.Ldc_I4_0);
        hideIl.Emit(OpCodes.Callvirt, Ref(gameObject, "SetActive", v, true, b));
        hideIl.Emit(OpCodes.Leave_S, leaveTarget);
        var finallyStart = hideIl.Create(OpCodes.Endfinally);
        hideIl.Append(finallyStart);
        hideIl.Append(leaveTarget);
        hide.Body.ExceptionHandlers.Add(new ExceptionHandler(ExceptionHandlerType.Finally)
        {
            TryStart = tryStart, TryEnd = finallyStart, HandlerStart = finallyStart, HandlerEnd = leaveTarget
        });

        var catalog = Type(module, "DynamicDungeons.Fixture", "LoadedImage");
        var bind = Function(catalog, "CatalogSwitch", v, true, image, sprite, i32).Body.GetILProcessor();
        var common = bind.Create(OpCodes.Ldarg_0);
        var second = bind.Create(OpCodes.Nop);
        bind.Emit(OpCodes.Ldarg_2);
        bind.Emit(OpCodes.Switch, new[] { common, second });
        bind.Emit(OpCodes.Br_S, common);
        bind.Append(second);
        bind.Append(common);
        bind.Emit(OpCodes.Ldarg_1);
        bind.Emit(OpCodes.Callvirt, Ref(image, "set_sprite", v, true, sprite));
        bind.Emit(OpCodes.Newobj, Ref(texture, ".ctor", v, true));
        bind.Emit(OpCodes.Pop);
        bind.Emit(OpCodes.Ldnull);
        bind.Emit(OpCodes.Callvirt, Ref(avpro, "CloseMedia", v, true));
        bind.Emit(OpCodes.Ret);
        asm.Write(path);
    }

    private static TypeDefinition Type(ModuleDefinition module, string ns, string name, TypeReference? parent = null)
    {
        var t = new TypeDefinition(ns, name, TypeAttributes.Public | TypeAttributes.Class, parent ?? module.TypeSystem.Object);
        module.Types.Add(t);
        return t;
    }

    private static MethodDefinition Function(TypeDefinition type, string name, TypeReference result, bool isStatic, params TypeReference[] parameters)
    {
        var m = new MethodDefinition(name, MethodAttributes.Public | (isStatic ? MethodAttributes.Static : 0), result);
        foreach (var p in parameters) m.Parameters.Add(new ParameterDefinition(p));
        type.Methods.Add(m);
        return m;
    }

    private static MethodReference Ref(TypeReference type, string name, TypeReference result, bool instance, params TypeReference[] parameters)
    {
        var m = new MethodReference(name, result, type) { HasThis = instance };
        foreach (var p in parameters) m.Parameters.Add(new ParameterDefinition(p));
        return m;
    }

    private static string Hash(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes));
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    private static void Reject(Action action, string message)
    {
        try { action(); }
        catch (InvalidDataException) { return; }
        catch (JsonException) { return; }
        throw new InvalidOperationException(message);
    }
}
