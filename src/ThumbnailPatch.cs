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
    internal const string FrameBodyHash13 = "8FC8692FACDF0CBE31155299453746C966365D7E3860F02819815FB740897797";
    internal const int FrameBodySize = 255;
    internal const string DisposeBodyHash = "792A034FC9243C2CC55C67C44C4D211973ACFCA09F382EC49459B24EA16EC10C";
    internal const string DisposeBodyHash13 = "A0E74FC1F6AC5EFF1D5CF5D7E7AB0B593C304AA2C8D8A048AEE41BC4140E96AC";

    private static readonly MethodInfo CreateSprite = typeof(Sprite).GetMethod("Create", BindingFlags.Public | BindingFlags.Static,
        null, new[] { typeof(Texture2D), typeof(Rect), typeof(Vector2) }, null);
    private static readonly MethodInfo Release = typeof(ThumbnailPatch).GetMethod(nameof(ReleaseCpuCopy), BindingFlags.Public | BindingFlags.Static);
    private static FieldInfo thumbnail, playerObject, disposed;
    private static MethodInfo frameHandler, prepareHandler;
    private static int mainThread, minimumEdge;
    private static bool installCpuCopy, installDecoderRelease, directAllocation, trackLeases;
    internal static long DirectAllocations { get; private set; }
    private static volatile bool enabled, decoderEnabled;

    internal static bool IsEnabled { get { return enabled; } }
    internal static long Released { get; private set; }
    internal static long DecodersReleased { get; private set; }
    internal static bool DecoderEnabled { get { return decoderEnabled; } }

    internal static void Install(Harmony harmony, Assembly game, int edge, int thread, bool releaseCpuCopy, bool releaseDecoder, bool allocateDirectly, bool trackThumbnails)
    {
        const BindingFlags members = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
        Type owner = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl", true);
        Type baseType = game.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedFile", true);
        FieldInfo field = baseType.GetField("thumbnail", members);
        MethodInfo frame = owner.GetMethod("ProcessFrame", members, null, new[] { typeof(VideoPlayer), typeof(long) }, null);
        if (!baseType.IsAssignableFrom(owner) || field == null || field.IsInitOnly || field.FieldType != typeof(Sprite) ||
            CreateSprite == null || frame == null || frame.ReturnType != typeof(void) || Harmony.GetPatchInfo(frame) != null)
            throw new InvalidOperationException("Unexpected thumbnail method or existing patch.");

        VerifyBody(frame, FrameBodySize, FrameBodyHash, FrameBodyHash13);

        directAllocation = allocateDirectly;
        trackLeases = trackThumbnails;
        if (releaseDecoder)
        {
            MethodInfo dispose = owner.GetMethod("Dispose", members, null, new[] { typeof(bool) }, null);
            prepareHandler = owner.GetMethod("OnPrepareCompleted", members, null, new[] { typeof(VideoPlayer) }, null);
            playerObject = owner.GetField("videoPlayerPrefab", members);
            disposed = baseType.GetField("disposed", members);
            if (dispose == null || dispose.ReturnType != typeof(void) || Harmony.GetPatchInfo(dispose) != null ||
                prepareHandler == null || prepareHandler.ReturnType != typeof(void) ||
                playerObject == null || playerObject.FieldType != typeof(GameObject) ||
                disposed == null || disposed.FieldType != typeof(bool))
                throw new InvalidOperationException("Unexpected thumbnail disposal method or existing patch.");
            VerifyBody(dispose, 107, DisposeBodyHash, DisposeBodyHash13);
            frameHandler = frame;
            harmony.Patch(dispose, prefix: new HarmonyMethod(typeof(ThumbnailPatch), nameof(BeforeDispose)));
        }

        thumbnail = field;
        minimumEdge = edge;
        mainThread = thread;
        installCpuCopy = releaseCpuCopy;
        installDecoderRelease = releaseDecoder;
        harmony.Patch(frame, transpiler: new HarmonyMethod(typeof(ThumbnailPatch), nameof(Transpile)));
        enabled = releaseCpuCopy;
        decoderEnabled = releaseDecoder;
    }

    internal static void VerifyBody(MethodInfo method, int length, params string[] checksums)
    {
        MethodBody body = method.GetMethodBody();
        byte[] code = body == null ? null : body.GetILAsByteArray();
        if (code == null || code.Length != length || body.ExceptionHandlingClauses.Count != 0)
            throw new InvalidOperationException("Unexpected video thumbnail method body.");
        using (var sha = SHA256.Create())
        {
            string actual = BitConverter.ToString(sha.ComputeHash(code)).Replace("-", "");
            if (!checksums.Any(checksum => String.Equals(actual, checksum, StringComparison.Ordinal)))
                throw new InvalidOperationException("Unsupported video thumbnail method body.");
        }
    }

    internal static void Disable() { enabled = decoderEnabled = directAllocation = false; }
    internal static bool DirectEnabled { get { return directAllocation; } }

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
        if (installDecoderRelease || trackLeases)
        {
            MethodInfo removePrepare = typeof(VideoPlayer).GetEvent("prepareCompleted").GetRemoveMethod();
            MethodInfo removeFrame = typeof(VideoPlayer).GetEvent("frameReady").GetRemoveMethod();
            int detach = list.FindIndex(i => i.opcode == OpCodes.Callvirt && Equals(i.operand, removePrepare));
            if (detach < store || detach + 1 >= list.Count || list[detach + 1].opcode != OpCodes.Ldarg_0 ||
                list[detach + 1].labels.Count != 0 ||
                list.Count(i => i.opcode == OpCodes.Callvirt && Equals(i.operand, removePrepare)) != 1 ||
                !list.Skip(store + 1).Take(detach - store - 1).Any(i => i.opcode == OpCodes.Callvirt && Equals(i.operand, removeFrame)))
                throw new InvalidOperationException("Unexpected thumbnail player detach boundary.");

            if (trackLeases)
            {
                var invoke = typeof(Action).GetMethod(nameof(Action.Invoke));
                var callbacks = list.Skip(detach + 1).Where(i => i.opcode == OpCodes.Callvirt && Equals(i.operand, invoke)).ToArray();
                if (callbacks.Length != 1)
                    throw new InvalidOperationException("Unexpected thumbnail refresh dispatch.");
                callbacks[0].opcode = OpCodes.Call;
                callbacks[0].operand = typeof(CatalogTexturePatch).GetMethod(nameof(CatalogTexturePatch.NotifyRefresh));
            }

            // This is after return to the dedicated pool and both unsubscriptions, before refreshed
            // can synchronously lease the same player again.
            int after = detach + 1;
            if (trackLeases)
            {
                list.Insert(after++, new CodeInstruction(OpCodes.Ldarg_1));
                list.Insert(after++, new CodeInstruction(OpCodes.Call, typeof(CatalogTexturePatch).GetMethod(nameof(CatalogTexturePatch.TakenFrame))));
            }
            if (installDecoderRelease)
            {
                list.Insert(after++, new CodeInstruction(OpCodes.Ldarg_1));
                list.Insert(after, new CodeInstruction(OpCodes.Call, typeof(ThumbnailPatch).GetMethod(nameof(ReleaseDecoder))));
            }
        }
        if (installCpuCopy) list.Insert(store, new CodeInstruction(OpCodes.Call, Release));
        if (directAllocation || trackLeases)
        {
            var constructor = typeof(Texture2D).GetConstructor(new[] { typeof(int), typeof(int) });
            int create = list.FindIndex(i => i.opcode == OpCodes.Newobj && Equals(i.operand, constructor));
            if (create < 2 || create >= store || list[create].labels.Count != 0 ||
                list[0].opcode != OpCodes.Ldarg_1 || list[3].opcode != OpCodes.Stloc_0)
            {
                if (trackLeases) throw new InvalidOperationException("Thumbnail allocation boundary changed.");
                directAllocation = false;
                return list;
            }
            if (directAllocation)
            {
                list[create] = new CodeInstruction(OpCodes.Ldloc_0);
                list.Insert(++create, new CodeInstruction(OpCodes.Call, typeof(ThumbnailPatch).GetMethod(nameof(AllocateTexture))));
            }
            if (trackLeases)
                list.Insert(create + 1, new CodeInstruction(OpCodes.Call, typeof(CatalogTexturePatch).GetMethod(nameof(CatalogTexturePatch.RecordTexture))));
        }
        return list;
    }

    public static Texture2D AllocateTexture(int initialWidth, int initialHeight, RenderTexture source)
    {
        if (directAllocation && Thread.CurrentThread.ManagedThreadId == mainThread && source != null)
        {
            try
            {
                int width = source.width, height = source.height;
                if (width > 0 && height > 0 && (width != initialWidth || height != initialHeight))
                {
                    var texture = new Texture2D(width, height);
                    DirectAllocations++;
                    return texture;
                }
            }
            catch (Exception) { directAllocation = false; }
        }
        return new Texture2D(initialWidth, initialHeight);
    }

    public static void BeforeDispose(object __instance, bool __0)
    {
        if (!__0 || !decoderEnabled || Thread.CurrentThread.ManagedThreadId != mainThread) return;
        try
        {
            if ((bool)disposed.GetValue(__instance)) return;
            var instance = (GameObject)playerObject.GetValue(__instance);
            if (instance == null) return;
            VideoPlayer player = instance.GetComponent<VideoPlayer>();
            if (!IsThumbnailPlayer(player)) return;
            var frame = (VideoPlayer.FrameReadyEventHandler)Delegate.CreateDelegate(
                typeof(VideoPlayer.FrameReadyEventHandler), __instance, frameHandler);
            var prepare = (VideoPlayer.EventHandler)Delegate.CreateDelegate(
                typeof(VideoPlayer.EventHandler), __instance, prepareHandler);

            // Dispose is the last owner of this lease. Detach it before the original queues
            // the object, so a later import cannot call back into the disposed asset.
            player.frameReady -= frame;
            player.prepareCompleted -= prepare;
            StopDecoder(player);
        }
        catch (Exception)
        {
            decoderEnabled = false;
        }
    }

    public static void ReleaseDecoder(VideoPlayer player)
    {
        if (!decoderEnabled || Thread.CurrentThread.ManagedThreadId != mainThread) return;
        try
        {
            if (IsThumbnailPlayer(player) && !player.gameObject.activeSelf) StopDecoder(player);
        }
        catch (Exception)
        {
            decoderEnabled = false;
        }
    }

    private static bool IsThumbnailPlayer(VideoPlayer player)
    {
        return player != null && player.renderMode == VideoRenderMode.APIOnly && player.source == VideoSource.Url;
    }

    internal static void StopCancelledDecoder(VideoPlayer player)
    {
        if (decoderEnabled && IsThumbnailPlayer(player)) StopDecoder(player);
        else ClearDecoder(player);
    }

    private static void StopDecoder(VideoPlayer player)
    {
        ClearDecoder(player);
        DecodersReleased++;
    }

    private static void ClearDecoder(VideoPlayer player)
    {
        player.sendFrameReadyEvents = false;
        player.Stop();
        player.url = String.Empty;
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
            enabled = false;
        }
        return sprite;
    }
}
