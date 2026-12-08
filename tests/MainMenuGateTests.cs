using System;
using System.Reflection;
using UnityEngine;
using DynamicDungeons.MainMenu;

internal static class MainMenuGateTests
{
    private static void Need(bool condition, string name)
    {
        if (!condition) throw new Exception(name);
    }

    private static CampaignLoader Controller(bool enabled, bool active)
    {
        return new CampaignLoader
        {
            isActiveAndEnabled = enabled,
            gameObject = new GameObject { activeInHierarchy = active }
        };
    }

    public static int Main()
    {
        try
        {
            var gate = new MainMenuGate(Assembly.GetExecutingAssembly());
            Need(gate.Available, "binding");

            UnityEngine.Object.Found = new UnityEngine.Object[0];
            Need(!gate.IsMainMenu(), "unknown-hidden");

            var menu = Controller(true, true);
            UnityEngine.Object.Found = new UnityEngine.Object[] { menu };
            Need(gate.IsMainMenu(), "menu-visible");

            menu.gameObject.activeInHierarchy = false;
            Need(!gate.IsMainMenu(), "transition-hidden");

            menu.gameObject.activeInHierarchy = true;
            menu.isActiveAndEnabled = false;
            Need(!gate.IsMainMenu(), "editor-hidden");

            menu.isActiveAndEnabled = true;
            UnityEngine.Object.Found = new UnityEngine.Object[] { menu, Controller(true, true) };
            Need(!gate.IsMainMenu(), "ambiguous-hidden");

            UnityEngine.Object.Found = new UnityEngine.Object[] { menu };
            Need(gate.IsMainMenu(), "return-menu-visible");

            Need(MainMenuGate.EvaluateCountForTest(1) &&
                !MainMenuGate.EvaluateCountForTest(0) &&
                !MainMenuGate.EvaluateCountForTest(2), "count-policy");

            Console.WriteLine("PASS main-menu lifecycle fail-closed policy");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.Message);
            return 1;
        }
    }
}
