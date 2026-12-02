using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Security.Cryptography;
using System.Threading;
using HarmonyLib;
using UnityEngine;
using UnityEngine.Video;

internal static class ThumbnailPatch
{
    internal const string FrameBodyHash = "1C461F4C826B6B9B36F02F03E9DF2ED36C5ACDD71A29551A0DA3BEF50BF16020";
    internal const int FrameBodySize = 255;

    private static readonly MethodInfo CreateSprite = typeof(Sprite).GetMethod("Create", BindingFlags.Public | BindingFlags.Static,
        null, new[] { typeof(Texture2D), typeof(Rect), typeof(Vector2) }, null);
    private static readonly MethodInfo Release = typeof(ThumbnailPatch).GetMethod(nameof(ReleaseCpuCopy), BindingFlags.Public | BindingFlags.Static);
    private static FieldInfo thumbnail;
    private static int mainThread, minimumEdge;
    private static volatile bool enabled;

    internal static bool IsEnabled { get { return enabled; } }
    internal static long Released { get; private set; }

    internal static void Install(Harmony harmony, Assembly game, int edge, int thread)
    {
        const BindingFlags members = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
        Type owner = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl", true);
        Type baseType = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedFile", true);
        FieldInfo field = baseType.GetField("thumbnail", members);
        MethodInfo frame = owner.GetMethod("ProcessFrame", members, null, new[] { typeof(VideoPlayer), typeof(long) }, null);
        if (!baseType.IsAssignableFrom(owner) || field == null || field.IsInitOnly || field.FieldType != typeof(Sprite) ||
            CreateSprite == null || frame == null || frame.ReturnType != typeof(void) || Harmony.GetPatchInfo(frame) != null)
            throw new InvalidOperationException("Unexpected thumbnail method or existing patch.");

        MethodBody body = frame.GetMethodBody();
        byte[] code = body == null ? null : body.GetILAsByteArray();
        if (code == null || code.Length != FrameBodySize || body.ExceptionHandlingClauses.Count != 0)
            throw new InvalidOperationException("Unexpected ProcessFrame method body.");
        using (var sha = SHA256.Create())
        {
            string actual = BitConverter.ToString(sha.ComputeHash(code)).Replace("-", "");
            if (!String.Equals(actual, FrameBodyHash, StringComparison.Ordinal))
                throw new InvalidOperationException("Unsupported ProcessFrame body.");
        }

        thumbnail = field;
        minimumEdge = edge;
        mainThread = thread;
        harmony.Patch(frame, transpiler: new HarmonyMethod(typeof(ThumbnailPatch), nameof(Transpile)));
        enabled = true;
    }

    internal static void Disable() { enabled = false; }

    public static IEnumerable<CodeInstruction> Transpile(IEnumerable<CodeInstruction> instructions)
    {
        var list = instructions.ToList();
        var stores = Enumerable.Range(0, list.Count)
            .Where(i => list[i].opcode == OpCodes.Stfld && Equals(list[i].operand, thumbnail)).ToArray();
        if (stores.Length != 1 || stores[0] == 0 || list.Any(i => i.blocks.Count != 0))
            throw new InvalidOperationException("Unexpected thumbnail store.");
        int store = stores[0];
        CodeInstruction creation = list[store - 1];
        if (creation.opcode != OpCodes.Call || !Equals(creation.operand, CreateSprite) ||
            list[store].labels.Count != 0 || list.Count(i => i.opcode == OpCodes.Call && Equals(i.operand, CreateSprite)) != 1)
            throw new InvalidOperationException("Unexpected sprite creation or external entry at thumbnail store.");

        // On this verified method the stack here is [owner, sprite]. The call consumes and returns
        // the same Sprite. All original branches, render state, publication and video cleanup execute.
        list.Insert(store, new CodeInstruction(OpCodes.Call, Release));
        return list;
    }

    public static Sprite ReleaseCpuCopy(Sprite sprite)
    {
        if (!enabled || Thread.CurrentThread.ManagedThreadId != mainThread) return sprite;
        try
        {
            if (sprite == null) return sprite;
            Texture2D texture = sprite.texture;
            if (texture == null || !texture.isReadable || Math.Max(texture.width, texture.height) < minimumEdge) return sprite;
            // Keep the original texture, geometry and mip levels. The editor owns the published sprite,
            // so this module never destroys it or the texture. Readability changes only when opted in.
            texture.Apply(false, true);
            if (!texture.isReadable) Released++;
        }
        catch (Exception)
        {
            Disable();
        }
        return sprite;
    }
}
