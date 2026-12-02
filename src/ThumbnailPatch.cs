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
    private static FieldInfo thumbnail, disposed;
    private static int maxEdge, mainThread;
    private static volatile bool enabled;

    internal static bool IsEnabled { get { return enabled; } }
    internal static long Committed { get; private set; }
    internal static long SourceBytes { get; private set; }
    internal static long PreviewBytes { get; private set; }

    internal static void Install(Harmony harmony, Assembly game, string approvedHash, int edge, int thread)
    {
        const BindingFlags members = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
        Type owner = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl", true);
        Type baseType = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedFile", true);
        thumbnail = baseType.GetField("thumbnail", members);
        disposed = baseType.GetField("disposed", members);
        MethodInfo frame = owner.GetMethod("ProcessFrame", members, null, new[] { typeof(VideoPlayer), typeof(long) }, null);
        MethodInfo dispose = owner.GetMethod("Dispose", members, null, new[] { typeof(bool) }, null);
        if (!baseType.IsAssignableFrom(owner) || thumbnail == null || thumbnail.IsInitOnly || thumbnail.FieldType != typeof(Sprite) ||
            disposed == null || disposed.FieldType != typeof(bool) || frame == null || frame.ReturnType != typeof(void) ||
            dispose == null || dispose.ReturnType != typeof(void))
            throw new InvalidOperationException("Unexpected thumbnail members.");

        MethodBody body = frame.GetMethodBody();
        byte[] code = body == null ? null : body.GetILAsByteArray();
        MethodBody disposeBody = dispose.GetMethodBody();
        if (code == null || code.Length != 255 || body.ExceptionHandlingClauses.Count != 0 ||
            disposeBody == null || disposeBody.GetILAsByteArray().Length != 107 ||
            Harmony.GetPatchInfo(frame) != null || Harmony.GetPatchInfo(dispose) != null)
            throw new InvalidOperationException("Unexpected thumbnail method body or existing patch.");
        using (var sha = SHA256.Create())
        {
            string actual = BitConverter.ToString(sha.ComputeHash(code)).Replace("-", "");
            if (!String.Equals(actual, approvedHash, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("ProcessFrame IL has not been approved.");
        }

        maxEdge = edge;
        mainThread = thread;
        harmony.Patch(frame, transpiler: new HarmonyMethod(typeof(ThumbnailPatch), nameof(Transpile)));
        enabled = true;
    }

    internal static void Disable() { enabled = false; }

    public static IEnumerable<CodeInstruction> Transpile(IEnumerable<CodeInstruction> instructions, ILGenerator generator)
    {
        var list = instructions.ToList();
        var stores = Enumerable.Range(0, list.Count)
            .Where(i => list[i].opcode == OpCodes.Stfld && Equals(list[i].operand, thumbnail)).ToArray();
        if (stores.Length != 1 || stores[0] <= 0 || list[0].opcode != OpCodes.Ldarg_1 || list.Any(x => x.blocks.Count != 0))
            throw new InvalidOperationException("Unexpected thumbnail assignment.");
        int store = stores[0];
        // The entire skipped prefix must be straight-line code with no external entry.
        if (list.Take(store + 1).Any(x => x.labels.Count != 0 ||
            x.opcode.FlowControl == FlowControl.Branch || x.opcode.FlowControl == FlowControl.Cond_Branch ||
            x.opcode.FlowControl == FlowControl.Return || x.opcode.FlowControl == FlowControl.Throw))
            throw new InvalidOperationException("Thumbnail prefix has control-flow edges.");
        // Locals written only by the original prefix cannot feed the remaining original code.
        for (int i = 0; i < store; i++)
        {
            int local = LocalWrite(list[i]);
            if (local >= 0 && list.Skip(store + 1).Any(x => LocalUse(x) == local))
                throw new InvalidOperationException("Thumbnail prefix initializes a local used by cleanup.");
        }

        Label original = generator.DefineLabel();
        Label assign = generator.DefineLabel();
        LocalBuilder preview = generator.DeclareLocal(typeof(Sprite));
        list[0].labels.Add(original);
        list[store].labels.Add(assign);
        var prologue = new List<CodeInstruction>
        {
            new CodeInstruction(OpCodes.Ldarg_0), new CodeInstruction(OpCodes.Ldarg_1),
            new CodeInstruction(OpCodes.Ldloca, preview),
            new CodeInstruction(OpCodes.Call, typeof(ThumbnailPatch).GetMethod(nameof(TryCreate), BindingFlags.Public | BindingFlags.Static)),
            new CodeInstruction(OpCodes.Brfalse, original), new CodeInstruction(OpCodes.Ldarg_0),
            new CodeInstruction(OpCodes.Ldloc, preview), new CodeInstruction(OpCodes.Br, assign)
        };
        prologue.AddRange(list);
        return prologue;
    }

    private static int LocalWrite(CodeInstruction instruction)
    {
        OpCode op = instruction.opcode;
        if (op == OpCodes.Stloc_0) return 0;
        if (op == OpCodes.Stloc_1) return 1;
        if (op == OpCodes.Stloc_2) return 2;
        if (op == OpCodes.Stloc_3) return 3;
        if (op == OpCodes.Stloc || op == OpCodes.Stloc_S || op == OpCodes.Ldloca || op == OpCodes.Ldloca_S)
            return LocalOperand(instruction);
        return -1;
    }

    private static int LocalUse(CodeInstruction instruction)
    {
        OpCode op = instruction.opcode;
        if (op == OpCodes.Ldloc_0) return 0;
        if (op == OpCodes.Ldloc_1) return 1;
        if (op == OpCodes.Ldloc_2) return 2;
        if (op == OpCodes.Ldloc_3) return 3;
        if (op == OpCodes.Ldloc || op == OpCodes.Ldloc_S) return LocalOperand(instruction);
        return LocalWrite(instruction);
    }

    private static int LocalOperand(CodeInstruction instruction)
    {
        var local = instruction.operand as LocalBuilder;
        return local != null ? local.LocalIndex : Convert.ToInt32(instruction.operand);
    }

    public static bool TryCreate(object owner, VideoPlayer player, out Sprite preview)
    {
        preview = null;
        if (!enabled || Thread.CurrentThread.ManagedThreadId != mainThread) return false;

        Texture2D texture = null;
        Sprite sprite = null;
        bool published = false;
        try
        {
            if (owner == null || (bool)disposed.GetValue(owner) || player == null) return false;
            var source = player.texture as RenderTexture;
            if (source == null || !source.IsCreated() || source.width < 1 || source.height < 1) return false;
            int width = source.width, height = source.height;
            if (Math.Max(width, height) <= maxEdge) return false;
            float scale = (float)maxEdge / Math.Max(width, height);
            int w = Math.Max(1, Mathf.RoundToInt(width * scale)), h = Math.Max(1, Mathf.RoundToInt(height * scale));

            RenderTexture previous = RenderTexture.active;
            RenderTexture temporary = null;
            try
            {
                temporary = RenderTexture.GetTemporary(w, h, 0, RenderTextureFormat.ARGB32, RenderTextureReadWrite.Default);
                Graphics.Blit(source, temporary);
                RenderTexture.active = temporary;
                texture = new Texture2D(w, h, TextureFormat.RGBA32, false);
                texture.ReadPixels(new Rect(0, 0, w, h), 0, 0, false);
                texture.Apply(false, false);
                sprite = Sprite.Create(texture, new Rect(0, 0, w, h), new Vector2(.5f, .5f), 100f, 0, SpriteMeshType.FullRect);
                if (sprite == null) throw new InvalidOperationException("Sprite creation failed.");
                texture.Apply(false, true);
            }
            finally
            {
                try { RenderTexture.active = previous; }
                finally { if (temporary != null) RenderTexture.ReleaseTemporary(temporary); }
            }

            // The original stfld publishes the preview. From then on its lifetime is the
            // editor's responsibility. The module never destroys previews referenced by the UI.
            preview = sprite;
            published = true;
            Committed++;
            SourceBytes += 4L * width * height;
            PreviewBytes += 4L * w * h;
            return true;
        }
        catch (Exception)
        {
            Disable();
            return false;
        }
        finally
        {
            if (!published)
            {
                try { if (sprite != null) UnityEngine.Object.Destroy(sprite); }
                catch (Exception) { Disable(); }
                try { if (texture != null) UnityEngine.Object.Destroy(texture); }
                catch (Exception) { Disable(); }
            }
        }
    }
}
