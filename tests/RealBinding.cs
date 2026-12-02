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
            Calls(patch.Methods.Single(m => m.Name == "StopDecoder")).Any(m => Signature(m, "UnityEngine.Video.VideoPlayer", "Stop", "System.Void")),
            "Compiled decoder hook does not match the Unity API.");
        var dispose = type.Methods.Single(m => Signature(m, type.FullName, "Dispose", "System.Void", "System.Boolean"));
        var disposeBytes = System.Reflection.Metadata.PEReaderExtensions.GetMethodBody(pe, dispose.RVA).GetILBytes()!;
        Require(disposeBytes.Length == 107 && Convert.ToHexString(SHA256.HashData(disposeBytes)) ==
            (string)patch.Fields.Single(f => f.Name == "DisposeBodyHash").Constant &&
            Calls(dispose).Any(m => m.Name == "RemoveObject") &&
            Calls(patch.Methods.Single(m => m.Name == "BeforeDispose")).Where(m => m.DeclaringType.FullName == "UnityEngine.Video.VideoPlayer")
                .Select(m => m.Name).SequenceEqual(new[] { "remove_frameReady", "remove_prepareCompleted" }),
            "The dispose hook no longer detaches both callbacks before returning the player.");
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
