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

    private Func<Color> getBackgroundColor;
    private Action<Color> setBackgroundColor;
    private Func<Color> getContentColor;
    private Action<Color> setContentColor;
    private Func<int> getDepth;
    private Action<int> setDepth;
    private Action<Rect, string> drawBox;

    internal StatusOverlay(bool enabled)
    {
        this.enabled = enabled;
        if (enabled && !Bind())
        {
            enabled = false;
        }
    }

    internal bool Available { get { return enabled && drawBox != null; } }

    internal void Set(OptimizerUserState value, string title, string detail)
    {
        state = value;
        text = String.IsNullOrEmpty(detail) ? title : title + "\n" + detail;

        if (!Available && (value == OptimizerUserState.Unsupported || value == OptimizerUserState.Error))
            ShowFallback(text + "\n\nВнутриигровой индикатор недоступен; оптимизации не применены.");
    }

    internal void Disable()
    {
        enabled = false;
    }

    internal void Draw()
    {
        if (!Available || String.IsNullOrEmpty(text)) return;

        Color oldBackground = default(Color);
        Color oldContent = default(Color);
        int oldDepth = 0;
        bool captured = false;

        try
        {
            int width = Screen.width;
            int height = Screen.height;
            if (width < 240 || height < 80) return;

            float boxWidth = Math.Min(520f, width - 24f);
            float boxHeight = text.IndexOf('\n') >= 0 ? 48f : 28f;
            Rect rect = new Rect(width - boxWidth - 12f, 10f, boxWidth, boxHeight);

            oldBackground = getBackgroundColor();
            oldContent = getContentColor();
            oldDepth = getDepth();
            captured = true;

            setDepth(-10000);
            setBackgroundColor(Background(state));
            setContentColor(Color.white);
            drawBox(rect, text);
        }
        catch
        {
            enabled = false;
            ShowFallback((text ?? "DDOptimizer 0.2.1") +
                "\n\nDDOptimizer загрузился, но не смог отрисовать статус. Считайте состояние неподтверждённым до проверки.");
        }
        finally
        {
            if (captured)
            {
                try
                {
                    setBackgroundColor(oldBackground);
                    setContentColor(oldContent);
                    setDepth(oldDepth);
                }
                catch
                {
                    enabled = false;
                    ShowFallback((text ?? "DDOptimizer 0.2.1") +
                        "\n\nDDOptimizer не смог восстановить состояние интерфейса. Индикатор отключён.");
                }
            }
        }
    }

    private bool Bind()
    {
        try
        {
            Type gui = Type.GetType("UnityEngine.GUI, UnityEngine.IMGUIModule", false);
            if (gui == null) return false;

            PropertyInfo background = gui.GetProperty("backgroundColor", BindingFlags.Public | BindingFlags.Static);
            PropertyInfo content = gui.GetProperty("contentColor", BindingFlags.Public | BindingFlags.Static);
            PropertyInfo depth = gui.GetProperty("depth", BindingFlags.Public | BindingFlags.Static);
            MethodInfo box = gui.GetMethod("Box", BindingFlags.Public | BindingFlags.Static, null,
                new[] { typeof(Rect), typeof(string) }, null);

            if (background == null || content == null || depth == null || box == null) return false;
            MethodInfo getBackground = background.GetGetMethod();
            MethodInfo setBackground = background.GetSetMethod();
            MethodInfo getContent = content.GetGetMethod();
            MethodInfo setContent = content.GetSetMethod();
            MethodInfo getDepthMethod = depth.GetGetMethod();
            MethodInfo setDepthMethod = depth.GetSetMethod();
            if (getBackground == null || setBackground == null || getContent == null || setContent == null ||
                getDepthMethod == null || setDepthMethod == null) return false;

            getBackgroundColor = (Func<Color>)Delegate.CreateDelegate(typeof(Func<Color>), getBackground);
            setBackgroundColor = (Action<Color>)Delegate.CreateDelegate(typeof(Action<Color>), setBackground);
            getContentColor = (Func<Color>)Delegate.CreateDelegate(typeof(Func<Color>), getContent);
            setContentColor = (Action<Color>)Delegate.CreateDelegate(typeof(Action<Color>), setContent);
            getDepth = (Func<int>)Delegate.CreateDelegate(typeof(Func<int>), getDepthMethod);
            setDepth = (Action<int>)Delegate.CreateDelegate(typeof(Action<int>), setDepthMethod);
            drawBox = (Action<Rect, string>)Delegate.CreateDelegate(typeof(Action<Rect, string>), box);
            return true;
        }
        catch
        {
            getBackgroundColor = null;
            setBackgroundColor = null;
            getContentColor = null;
            setContentColor = null;
            getDepth = null;
            setDepth = null;
            drawBox = null;
            return false;
        }
    }

    private void ShowFallback(string message)
    {
        if (fallbackShown) return;
        fallbackShown = true;
        try { MessageBox(IntPtr.Zero, message, "DDOptimizer", 0x00000030u); }
        catch { }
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
