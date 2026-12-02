using System;
using System.IO;
using System.Linq;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class RealBinding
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
        using var game = AssemblyDefinition.ReadAssembly(args[0]);
        using var pe = new PEReader(File.OpenRead(args[0]));
        using var unity = AssemblyDefinition.ReadAssembly(args[1]);
        using var plugin = AssemblyDefinition.ReadAssembly(args[2]);
        var patch = plugin.MainModule.GetType("ThumbnailPatch");
        var type = game.MainModule.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl");
        var frame = type.Methods.Single(m => Signature(m, type.FullName, "ProcessFrame", "System.Void",
            "UnityEngine.Video.VideoPlayer", "System.Int64"));
        var code = frame.Body.Instructions.ToDictionary(i => i.Offset);
        var bytes = System.Reflection.Metadata.PEReaderExtensions.GetMethodBody(pe, frame.RVA).GetILBytes()!;
        string expectedHash = (string)patch.Fields.Single(f => f.Name == "FrameBodyHash").Constant;
        int expectedBytes = (int)patch.Fields.Single(f => f.Name == "FrameBodySize").Constant;
        Require(Convert.ToHexString(SHA256.HashData(bytes)) == expectedHash && bytes.Length == expectedBytes &&
            frame.Body.ExceptionHandlers.Count == 0, "ProcessFrame identity changed.");
        Require(code[0xa8].Operand is MethodReference create &&
            Signature(create, "UnityEngine.Sprite", "Create", "UnityEngine.Sprite", "UnityEngine.Texture2D", "UnityEngine.Rect", "UnityEngine.Vector2") &&
            code[0xad].OpCode.Code == Code.Stfld && ((FieldReference)code[0xad].Operand).Name == "thumbnail" &&
            code.Values.Count(i => i.OpCode.Code == Code.Stfld && i.Operand is FieldReference f && f.Name == "thumbnail") == 1,
            "The original publication boundary changed.");

        Require(CallName(code[0xbe]) == "RemoveObject" && CallName(code[0xd7]) == "remove_frameReady" &&
            CallName(code[0xe9]) == "remove_prepareCompleted" && code[0xee].OpCode.Code == Code.Ldarg_0 &&
            ((FieldReference)code[0xef].Operand).Name == "refreshed" &&
            !code.Values.Any(i => i.Operand is Instruction target && (target.Offset == 0xee || target.Offset == 0xad)),
            "Pooled decoder hook no longer follows event detachment.");

        var release = patch.Methods.Single(m => m.Name == "ReleaseCpuCopy");
        Require(Signature(release, "ThumbnailPatch", "ReleaseCpuCopy", "UnityEngine.Sprite", "UnityEngine.Sprite") &&
            Calls(release).Any(m => Signature(m, "UnityEngine.Texture2D", "Apply", "System.Void", "System.Boolean", "System.Boolean")),
            "Compiled CPU helper does not match the publication stack or Unity API.");
        var decoder = patch.Methods.Single(m => m.Name == "ReleaseDecoder");
        Require(Signature(decoder, "ThumbnailPatch", "ReleaseDecoder", "System.Void", "UnityEngine.Video.VideoPlayer") &&
            Calls(decoder).Any(m => m.DeclaringType.FullName == "ThumbnailPatch" && m.Name == "StopDecoder") &&
            Calls(patch.Methods.Single(m => m.Name == "StopDecoder")).Any(m => m.Name == "ClearDecoder") &&
            Calls(patch.Methods.Single(m => m.Name == "ClearDecoder")).Any(m => Signature(m, "UnityEngine.Video.VideoPlayer", "Stop", "System.Void")),
            "Compiled decoder hook does not match the Unity API.");
        var dispose = type.Methods.Single(m => Signature(m, type.FullName, "Dispose", "System.Void", "System.Boolean"));
        var disposeBytes = System.Reflection.Metadata.PEReaderExtensions.GetMethodBody(pe, dispose.RVA).GetILBytes()!;
        Require(disposeBytes.Length == 107 && Convert.ToHexString(SHA256.HashData(disposeBytes)) ==
            (string)patch.Fields.Single(f => f.Name == "DisposeBodyHash").Constant &&
            Calls(dispose).Any(m => m.Name == "RemoveObject") &&
            Calls(patch.Methods.Single(m => m.Name == "BeforeDispose")).Where(m => m.DeclaringType.FullName == "UnityEngine.Video.VideoPlayer")
                .Select(m => m.Name).SequenceEqual(new[] { "remove_frameReady", "remove_prepareCompleted" }),
            "The dispose hook no longer detaches both callbacks before returning the player.");
        var allocate = patch.Methods.Single(m => m.Name == "AllocateTexture");
        Require(Signature(allocate, "ThumbnailPatch", "AllocateTexture", "UnityEngine.Texture2D",
            "System.Int32", "System.Int32", "UnityEngine.RenderTexture") && code[0xb].OpCode.Code == Code.Stloc_0 &&
            CallName(code[0xe]) == ".ctor" && CallName(code[0x3d]) == "Reinitialize" && CallName(code[0x6f]) == "Apply",
            "Direct allocation requires the original RenderTexture local and Apply boundary.");
        var constructor = type.Methods.Single(m => m.IsConstructor && !m.IsStatic);
        var tail = constructor.Body.Instructions.Reverse().Take(5).Reverse().ToArray();
        Require(tail[1].OpCode.Code == Code.Brfalse_S && ReferenceEquals(tail[1].Operand, tail[4]) &&
            CallName(tail[3]) == "GenerateThumbnail", "Video thumbnail preference no longer guards eager generation.");
        var createVideo = type.Methods.Single(m => m.Name == "CreateVideoThumbnail").Body.Instructions.ToDictionary(i => i.Offset);
        Require(createVideo[0x73].OpCode.Code == Code.Ldnull && createVideo[0x74].OpCode.Code == Code.Stloc_0 &&
            CallName(createVideo[0x81]) == "RemoveObject" && CallName(createVideo[0x9a]) == "remove_frameReady" &&
            CallName(createVideo[0xac]) == "remove_prepareCompleted", "Preparation failure cleanup boundary changed.");
        var row = game.MainModule.GetType("DynamicDungeons.FileHandling.DragableLoadedFile");
        var refresh = row.Methods.Single(m => m.Name == "OnRefresh");
        Require(CallName(refresh.Body.Instructions[refresh.Body.Instructions.Count - 2]) == "ForceRebuildLayoutImmediate" &&
            refresh.Body.Instructions.Last().OpCode.Code == Code.Ret &&
            row.Methods.Any(m => m.Name == "OnBeginDrag") &&
            Calls(plugin.MainModule.GetType("CatalogLayoutPatch").Methods.Single(m => m.Name == "Schedule"))
                .Any(m => m.Name == "MarkLayoutForRebuild"),
            "The original layout boundary is no longer the final refresh operation.");
        var loadedFile = game.MainModule.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedFile");
        var getter = loadedFile.Methods.Single(m => m.Name == "get_Thumbnail");
        var consumers = game.MainModule.GetTypes().SelectMany(t => t.Methods).Where(m => m.HasBody)
            .SelectMany(m => Calls(m).Where(c => c.FullName == getter.FullName).Select(_ => m.DeclaringType.Name + "." + m.Name))
            .OrderBy(n => n).ToArray();
        Require(consumers.SequenceEqual(new[] { "BasePropInspector.Bind", "DragableLoadedFile.OnRefresh",
            "DragableLoadedFile.OnRefresh", "HoverMouseMenu.SetOverlay", "LoadedFilesVisualizer.CreateDragable",
            "LoadedFilesVisualizer.CreateDragable", "PropVideo.ShowFirstFramePlaceholder" }), "Video thumbnail consumers changed.");
        var prop = game.MainModule.GetType("DynamicDungeons.Props.PropVideo");
        Require(Calls(prop.Methods.Single(m => m.Name == "OnLoadedFileRefreshed")).Any(m => m.Name == "ShowFirstFramePlaceholder"),
            "The original scene callback must show the newly published placeholder.");
        var nativeGate = type.NestedTypes.Single(t => t.Name.StartsWith("<GenerateThumbnailSequentially>"));
        var gateOps = nativeGate.Methods.Single(m => m.Name == "MoveNext").Body.Instructions;
        Require(gateOps.Count(i => i.OpCode.Code == Code.Stsfld && i.Operand is FieldReference f &&
            f.Name == "thumbnailGenerationInProgress") == 2 &&
            gateOps.Any(i => CallName(i) == "CreateVideoThumbnail"), "Native coroutine gate or prepare call changed.");
        Require(unity.MainModule.GetType("UnityEngine.Texture2D").Methods.Any(m =>
            Signature(m, "UnityEngine.Texture2D", "Apply", "System.Void", "System.Boolean", "System.Boolean")),
            "Unity metadata is missing the texture API.");
    }

    private static System.Collections.Generic.IEnumerable<MethodReference> Calls(MethodDefinition method) =>
        method.Body.Instructions.Select(i => i.Operand).OfType<MethodReference>();

    private static string? CallName(Instruction instruction) => (instruction.Operand as MethodReference)?.Name;

    private static bool Signature(MethodReference method, string type, string name, string result, params string[] parameters)
    {
        return method.Name == name && method.DeclaringType.FullName == type && method.ReturnType.FullName == result &&
            method.Parameters.Select(p => p.ParameterType.FullName).SequenceEqual(parameters);
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidDataException(message);
    }
}
