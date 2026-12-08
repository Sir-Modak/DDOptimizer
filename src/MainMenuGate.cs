using System;
using System.Linq;
using System.Reflection;
using UnityEngine;

internal sealed class MainMenuGate
{
    private readonly Type controllerType;
    private readonly MethodInfo findObjects;
    private bool available;

    internal MainMenuGate(Assembly game)
    {
        try
        {
            controllerType = game == null ? null : game.GetType("DynamicDungeons.MainMenu.CampaignLoader", false);
            if (controllerType == null || !typeof(MonoBehaviour).IsAssignableFrom(controllerType)) return;
            MethodInfo start = controllerType.GetMethod("Start", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic,
                null, Type.EmptyTypes, null);
            if (start == null || start.ReturnType != typeof(void)) return;

            findObjects = typeof(UnityEngine.Object).GetMethod("FindObjectsOfType",
                BindingFlags.Public | BindingFlags.Static, null, new[] { typeof(Type) }, null);
            if (findObjects == null || findObjects.ReturnType != typeof(UnityEngine.Object[])) return;
            available = true;
        }
        catch { available = false; }
    }

    internal bool Available { get { return available; } }

    internal bool IsMainMenu()
    {
        if (!available) return false;
        try
        {
            var objects = (UnityEngine.Object[])findObjects.Invoke(null, new object[] { controllerType });
            if (objects == null || objects.Length != 1) return false;
            var behaviour = objects[0] as MonoBehaviour;
            return behaviour != null && behaviour.isActiveAndEnabled &&
                behaviour.gameObject != null && behaviour.gameObject.activeInHierarchy;
        }
        catch
        {
            available = false;
            return false;
        }
    }

    internal static bool EvaluateCountForTest(int activeCount)
    {
        return activeCount == 1;
    }
}
