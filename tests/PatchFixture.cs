using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Security.Cryptography;
using System.Threading;
using HarmonyLib;
using UnityEngine;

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
            Console.Error.WriteLine("Fixture failed: " + ex.GetType().Name);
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
