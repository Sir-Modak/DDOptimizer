using System;
using System.IO;
using System.Linq;
using DDResearch;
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
        Report evidence = Analyzer.ReadAssembly(args[0], SourceKind.Steam);
        Method frame = evidence.Methods.Single(m => m.Signature.Name == "ProcessFrame");
        using var unity = AssemblyDefinition.ReadAssembly(args[1]);
        using var plugin = AssemblyDefinition.ReadAssembly(args[2]);
        var patch = plugin.MainModule.GetType("ThumbnailPatch");
        string expectedHash = (string)patch.Fields.Single(f => f.Name == "FrameBodyHash").Constant;
        int expectedBytes = (int)patch.Fields.Single(f => f.Name == "FrameBodySize").Constant;
        Require(frame.BodySHA256 == expectedHash && frame.Bytes == expectedBytes && frame.Stack == StackState.ProvedHeight &&
            frame.Handlers.Length == 0 && frame.ThumbnailStoreCount == 1, "Real frame hash, CFG or publication invalid.");

        Event create = frame.Events.Single(e => e.Effect == Effect.CreateSprite);
        Event publish = frame.Events.Single(e => e.Effect == Effect.PublishThumbnail);
        Region store = frame.Regions.Single(r => r.Name == "ThumbnailStore");
        Require(create.At == 0xa8 && publish.At == 0xad && publish.Inputs != null &&
            publish.Inputs.Length == 2 && publish.Inputs[0].Kind == OriginKind.This && publish.Inputs[1].At == create.At &&
            store.StackIn == 2 && store.StackAtEnd == 0 && store.Entries.Single().Kind == EdgeKind.FallThrough &&
            store.Exits.Single().To == 0xb2, "Publication is no longer the verified stack boundary.");
        Require(frame.Edges.Any(e => e.At == 0x20 && e.To == 0x30 && e.Kind == EdgeKind.Taken) &&
            frame.Edges.Any(e => e.At == 0x2e && e.To == 0x43 && e.Kind == EdgeKind.Taken),
            "Expected interior branches not found.");

        var release = patch.Methods.Single(m => m.Name == "ReleaseCpuCopy");
        Require(release.IsStatic && release.Parameters.Count == 1 &&
            release.Parameters[0].ParameterType.FullName == "UnityEngine.Sprite" && release.ReturnType.FullName == "UnityEngine.Sprite",
            "Injected call would change the stack contract.");
        Require(release.Body.Instructions.Where(i => i.OpCode.Code is Code.Call or Code.Callvirt).Select(i => i.Operand)
            .OfType<MethodReference>().Any(m => Signature(m, "UnityEngine.Texture2D", "Apply", "System.Void", "System.Boolean", "System.Boolean")),
            "Compiled helper does not call the expected Unity API.");
        Require(unity.MainModule.GetType("UnityEngine.Texture2D").Methods.Any(m =>
            Signature(m, "UnityEngine.Texture2D", "Apply", "System.Void", "System.Boolean", "System.Boolean")) &&
            unity.MainModule.GetType("UnityEngine.Sprite").Methods.Any(m =>
            Signature(m, "UnityEngine.Sprite", "Create", "UnityEngine.Sprite", "UnityEngine.Texture2D", "UnityEngine.Rect", "UnityEngine.Vector2")),
            "Unity metadata is missing the required APIs.");
        Console.WriteLine("QA Windows passed: real ProcessFrame CFG, publication contract, and Unity binding.");
    }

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
