using System;
using System.Reflection;

namespace UnityEngine
{
    public struct Color
    {
        public float r, g, b, a;
        public Color(float r, float g, float b, float a) { this.r=r; this.g=g; this.b=b; this.a=a; }
        public static Color white { get { return new Color(1,1,1,1); } }
    }
    public struct Rect
    {
        public Rect(float x, float y, float width, float height) { }
    }
    public static class Screen
    {
        public static int width = 1920;
        public static int height = 1080;
    }
}

internal static class StatusUserTextFixture
{
    private static int Main()
    {
        try
        {
            var overlay = new StatusOverlay(false);
            FieldInfo text = typeof(StatusOverlay).GetField("text", BindingFlags.Instance | BindingFlags.NonPublic);
            if (text == null) throw new InvalidOperationException("text-field");

            const string expected = "DDOptimizer 0.2.5 — РАБОТАЕТ (5/5)";
            overlay.Set(OptimizerUserState.Active, expected, null);
            string active = text.GetValue(overlay) as string;
            if (!String.Equals(active, expected, StringComparison.Ordinal) ||
                active.IndexOf('\n') >= 0 || active.IndexOf('\r') >= 0)
                throw new InvalidOperationException("active-single-line");

            overlay.Set(OptimizerUserState.Partial, "DDOptimizer 0.2.5 — ЧАСТИЧНО (4/5)", "Одна оптимизация отключена.");
            string partial = text.GetValue(overlay) as string;
            if (String.IsNullOrEmpty(partial) || partial.IndexOf('\n') < 0)
                throw new InvalidOperationException("partial-detail");

            Console.WriteLine("STATUS_USER_TEXT_SYNTHETIC=PASS");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("STATUS_USER_TEXT_SYNTHETIC=FAIL " + ex.GetType().Name);
            return 1;
        }
    }
}
