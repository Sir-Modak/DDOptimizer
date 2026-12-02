using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using HarmonyLib;
using UnityEngine;

internal sealed class PatchFixture
{
    // A real FieldInfo gives the fixture the same metadata shape as the transpiler.
    public Sprite Thumbnail = null;

    private static void Main()
    {
        FieldInfo target = typeof(PatchFixture).GetField(nameof(Thumbnail));
        typeof(ThumbnailPatch).GetField("thumbnail", BindingFlags.NonPublic | BindingFlags.Static).SetValue(null, target);

        var valid = Frame(target);
        var output = ThumbnailPatch.Transpile(valid, Generator()).ToArray();
        if (output.Length != valid.Count + 8 || output[4].opcode != OpCodes.Brfalse ||
            !output[8].labels.Contains((Label)output[4].operand) ||
            !output[10].labels.Contains((Label)output[7].operand) || output[11].opcode != OpCodes.Ret)
            throw new Exception("Original fallback or assignment jump was not retained.");

        var branch = Frame(target);
        branch.Insert(1, new CodeInstruction(OpCodes.Br, Generator().DefineLabel()));
        MustReject(branch);
        var reusedLocal = Frame(target);
        reusedLocal.Insert(1, new CodeInstruction(OpCodes.Stloc_0));
        reusedLocal.Insert(4, new CodeInstruction(OpCodes.Ldloc_0));
        MustReject(reusedLocal);
        var duplicate = Frame(target);
        duplicate.Insert(3, new CodeInstruction(OpCodes.Stfld, target));
        MustReject(duplicate);

        ThumbnailPatch.Disable();
        Sprite sprite;
        if (ThumbnailPatch.TryCreate(new PatchFixture(), null, out sprite) || sprite != null)
            throw new Exception("Disabled patch did not use the fallback.");
        Console.WriteLine("PASS synthetic IL guards and disabled fallback.");
    }

    private static ILGenerator Generator()
    {
        return new DynamicMethod("process_frame_fixture", typeof(void), Type.EmptyTypes).GetILGenerator();
    }

    private static List<CodeInstruction> Frame(FieldInfo field)
    {
        return new List<CodeInstruction>
        {
            new CodeInstruction(OpCodes.Ldarg_1), new CodeInstruction(OpCodes.Ldnull),
            new CodeInstruction(OpCodes.Stfld, field), new CodeInstruction(OpCodes.Ret)
        };
    }

    private static void MustReject(List<CodeInstruction> instructions)
    {
        try { ThumbnailPatch.Transpile(instructions, Generator()).ToArray(); }
        catch (InvalidOperationException) { return; }
        throw new Exception("A bad IL shape was accepted.");
    }
}
