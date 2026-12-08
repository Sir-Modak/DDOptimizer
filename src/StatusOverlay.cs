using System;
using System.Reflection;
using System.Runtime.InteropServices;
using UnityEngine;

internal enum OptimizerUserState
{
    Active,
    Partial,
    Disabled,
    Unsupported,
    Error
}

internal sealed class StatusOverlay
{
    private bool enabled;
    private bool fallbackShown;
    private string text;
    private OptimizerUserState state;
    private bool reflectionReady;
    private Type guiType;
    private PropertyInfo backgroundColor, contentColor, depth;
    private MethodInfo box;

    internal StatusOverlay(bool enabled)
    {
        this.enabled = enabled;
        if (enabled) reflectionReady = Bind();
    }

    internal bool Available { get { return enabled && reflectionReady; } }

    internal void Set(OptimizerUserState value, string title, string detail)
    {
        state = value;
        text = String.IsNullOrEmpty(detail) ? title : title + "\n" + detail;
        if (enabled && !reflectionReady && !fallbackShown &&
            (value == OptimizerUserState.Unsupported || value == OptimizerUserState.Error))
        {
            fallbackShown = true;
            try { MessageBox(IntPtr.Zero, text, "DDOptimizer", 0x00000030u); }
            catch { }
        }
    }

    internal void Disable()
    {
        enabled = false;
    }

    internal void Draw()
    {
        if (!enabled || !reflectionReady || String.IsNullOrEmpty(text)) return;
        object oldBackground = null, oldContent = null, oldDepth = null;
        bool captured = false;
        try
        {
            int width = Screen.width;
            int height = Screen.height;
            if (width < 240 || height < 80) return;

            float boxWidth = Math.Min(520f, width - 24f);
            float boxHeight = text.IndexOf('\n') >= 0 ? 48f : 28f;
            Rect rect = new Rect(width - boxWidth - 12f, 10f, boxWidth, boxHeight);

            oldBackground = backgroundColor.GetValue(null, null);
            oldContent = contentColor.GetValue(null, null);
            oldDepth = depth.GetValue(null, null);
            captured = true;

            depth.SetValue(null, -10000, null);
            backgroundColor.SetValue(null, Background(state), null);
            contentColor.SetValue(null, Color.white, null);
            box.Invoke(null, new object[] { rect, text });
        }
        catch
        {
            enabled = false;
        }
        finally
        {
            if (captured)
            {
                try
                {
                    backgroundColor.SetValue(null, oldBackground, null);
                    contentColor.SetValue(null, oldContent, null);
                    depth.SetValue(null, oldDepth, null);
                }
                catch { enabled = false; }
            }
        }
    }

    private bool Bind()
    {
        try
        {
            guiType = Type.GetType("UnityEngine.GUI, UnityEngine.IMGUIModule", false);
            if (guiType == null) return false;
            backgroundColor = guiType.GetProperty("backgroundColor", BindingFlags.Public | BindingFlags.Static);
            contentColor = guiType.GetProperty("contentColor", BindingFlags.Public | BindingFlags.Static);
            depth = guiType.GetProperty("depth", BindingFlags.Public | BindingFlags.Static);
            box = guiType.GetMethod("Box", BindingFlags.Public | BindingFlags.Static, null,
                new[] { typeof(Rect), typeof(string) }, null);
            return backgroundColor != null && backgroundColor.CanRead && backgroundColor.CanWrite &&
                contentColor != null && contentColor.CanRead && contentColor.CanWrite &&
                depth != null && depth.CanRead && depth.CanWrite && box != null;
        }
        catch { return false; }
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = false)]
    private static extern int MessageBox(IntPtr hWnd, string text, string caption, uint type);

    private static Color Background(OptimizerUserState value)
    {
        switch (value)
        {
            case OptimizerUserState.Active: return new Color(0.10f, 0.42f, 0.18f, 0.94f);
            case OptimizerUserState.Partial: return new Color(0.62f, 0.40f, 0.05f, 0.96f);
            case OptimizerUserState.Disabled: return new Color(0.32f, 0.32f, 0.34f, 0.94f);
            default: return new Color(0.62f, 0.12f, 0.10f, 0.97f);
        }
    }
}
