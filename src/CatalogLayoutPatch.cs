using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.CompilerServices;
using HarmonyLib;
using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;

internal static class CatalogLayoutPatch
{
    internal const string RefreshBodyHash = "B5E0E40C8C6193E98895EFA3F693AC1160C24D76EB79E93603275D3AF7F3CA28";
    internal const string RefreshBodyHash13 = "D01743981F31B2D41A1B47B3289886651513B9D9F91840C5EC7AB853B57A9FF6";

    private sealed class Dirty { public RectTransform Root; public int Frame; }
    private static readonly ConditionalWeakTable<Component, Dirty> Pending = new ConditionalWeakTable<Component, Dirty>();
    private static readonly MethodInfo Force = typeof(LayoutRebuilder).GetMethod("ForceRebuildLayoutImmediate");
    internal static bool Active { get; private set; }
    internal static long Queued { get; private set; }
    internal static long Calls { get; private set; }
    internal static long Forced => Calls - Queued;
    internal static string LastForce { get; private set; } = "none";

    internal static void Install(Harmony harmony, Type type)
    {
        var refresh = type.GetMethod("OnRefresh", Type.EmptyTypes);
        var drag = type.GetMethod("OnBeginDrag", new[] { typeof(PointerEventData) });
        if (refresh == null || refresh.ReturnType != typeof(void) || drag == null || drag.ReturnType != typeof(void) ||
            Harmony.GetPatchInfo(refresh) != null || Harmony.GetPatchInfo(drag) != null)
            throw new InvalidOperationException("Unexpected catalog layout methods.");
        ThumbnailPatch.VerifyBody(refresh, 56, RefreshBodyHash, RefreshBodyHash13);
        harmony.Patch(refresh, transpiler: new HarmonyMethod(typeof(CatalogLayoutPatch), nameof(Transpile)));
        harmony.Patch(drag, prefix: new HarmonyMethod(typeof(CatalogLayoutPatch), nameof(Flush)));
        Active = true;
    }

    internal static void Disable() { Active = false; }

    public static IEnumerable<CodeInstruction> Transpile(IEnumerable<CodeInstruction> instructions)
    {
        var code = instructions.ToList();
        if (code.Count < 2 || code[code.Count - 1].opcode != OpCodes.Ret ||
            !Equals(code[code.Count - 2].operand, Force) || code[code.Count - 2].opcode != OpCodes.Call ||
            code[code.Count - 2].labels.Count != 0 || code[code.Count - 2].blocks.Count != 0)
            throw new InvalidOperationException("Catalog layout is no longer the final call.");
        code[code.Count - 2] = new CodeInstruction(OpCodes.Ldarg_0);
        code.Insert(code.Count - 1, new CodeInstruction(OpCodes.Call, typeof(CatalogLayoutPatch).GetMethod(nameof(Schedule))));
        return code;
    }

    public static void Schedule(RectTransform root, Component item)
    {
        Calls++;
        try
        {
            if (!Active) LastForce = "disabled";
            else if (root == null || item == null) LastForce = "missing-root";
            else if (item.transform.parent != root) LastForce = "parent-mismatch";
            else if (!root.gameObject.activeInHierarchy) LastForce = "inactive-root";
            else if (CanvasUpdateRegistry.IsRebuildingLayout()) LastForce = "rebuilding";
            else
            {
                LayoutRebuilder.MarkLayoutForRebuild(root);
                var dirty = Pending.GetValue(item, key => new Dirty());
                dirty.Root = root;
                dirty.Frame = Time.frameCount;
                Queued++;
                return;
            }
        }
        catch (Exception)
        {
            LastForce = "exception";
            Disable();
        }
        LayoutRebuilder.ForceRebuildLayoutImmediate(root);
    }

    public static void Flush(Component __instance)
    {
        Dirty dirty;
        if (!Pending.TryGetValue(__instance, out dirty)) return;
        Pending.Remove(__instance);
        if (dirty.Root != null && Time.frameCount - dirty.Frame <= 1)
            LayoutRebuilder.ForceRebuildLayoutImmediate(dirty.Root);
    }
}
