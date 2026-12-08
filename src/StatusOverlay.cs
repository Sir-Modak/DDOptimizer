using System;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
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
    private const string WindowMarker = " — DDOptimizer ";
    private bool enabled;
    private bool fallbackShown;
    private string text;
    private string titleText;
    private OptimizerUserState state;
    private IntPtr mainWindowHandle;

    private Func<Color> getBackgroundColor;
    private Action<Color> setBackgroundColor;
    private Func<Color> getContentColor;
    private Action<Color> setContentColor;
    private Func<int> getDepth;
    private Action<int> setDepth;
    private Action<Rect, string> drawBox;

    // Kept reflective so DDOptimizer has no hard assembly reference to IMGUIModule.
    // The filter is mandatory: Unity otherwise calls OnGUI for every available display.
    private PropertyInfo currentEvent;
    private PropertyInfo eventDisplayIndex;
    private PropertyInfo eventType;
    private object repaintEventType;

    internal StatusOverlay(bool enabled)
    {
        this.enabled = enabled;
        if (enabled && !Bind())
            this.enabled = false;
    }

    internal bool Available { get { return enabled && drawBox != null && currentEvent != null; } }

    internal void Set(OptimizerUserState value, string title, string detail)
    {
        state = value;
        titleText = title;
        text = String.IsNullOrEmpty(detail) ? title : title + "\n" + detail;
        TrySetMainWindowTitle();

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
        if (!IsPrimaryDisplayRepaint()) return;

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
                "\n\nDDOptimizer загрузился, но не смог отрисовать статус. Состояние также указано в заголовке главного окна.");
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
            Type evt = Type.GetType("UnityEngine.Event, UnityEngine.IMGUIModule", false);
            if (gui == null || evt == null) return false;

            PropertyInfo background = gui.GetProperty("backgroundColor", BindingFlags.Public | BindingFlags.Static);
            PropertyInfo content = gui.GetProperty("contentColor", BindingFlags.Public | BindingFlags.Static);
            PropertyInfo depth = gui.GetProperty("depth", BindingFlags.Public | BindingFlags.Static);
            MethodInfo box = gui.GetMethod("Box", BindingFlags.Public | BindingFlags.Static, null,
                new[] { typeof(Rect), typeof(string) }, null);

            currentEvent = evt.GetProperty("current", BindingFlags.Public | BindingFlags.Static);
            eventDisplayIndex = evt.GetProperty("displayIndex", BindingFlags.Public | BindingFlags.Instance);
            eventType = evt.GetProperty("type", BindingFlags.Public | BindingFlags.Instance);
            if (currentEvent == null || eventDisplayIndex == null || eventType == null ||
                !eventType.PropertyType.IsEnum) return false;
            repaintEventType = Enum.Parse(eventType.PropertyType, "Repaint");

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
            currentEvent = null;
            eventDisplayIndex = null;
            eventType = null;
            repaintEventType = null;
            return false;
        }
    }

    private bool IsPrimaryDisplayRepaint()
    {
        try
        {
            EnsureMainWindow();
            if (mainWindowHandle == IntPtr.Zero || GetForegroundWindow() != mainWindowHandle) return false;

            object evt = currentEvent.GetValue(null, null);
            if (evt == null) return false;
            int display = Convert.ToInt32(eventDisplayIndex.GetValue(evt, null));
            if (display != 0) return false;
            object type = eventType.GetValue(evt, null);
            return type != null && type.Equals(repaintEventType);
        }
        catch
        {
            enabled = false;
            return false;
        }
    }

    private void EnsureMainWindow()
    {
        if (mainWindowHandle != IntPtr.Zero) return;
        try
        {
            using (Process process = Process.GetCurrentProcess())
                mainWindowHandle = process.MainWindowHandle;
        }
        catch { mainWindowHandle = IntPtr.Zero; }
    }

    private void TrySetMainWindowTitle()
    {
        if (String.IsNullOrEmpty(titleText)) return;
        try
        {
            EnsureMainWindow();
            IntPtr handle = mainWindowHandle;
            if (handle == IntPtr.Zero) return;

            StringBuilder buffer = new StringBuilder(1024);
            int length = GetWindowText(handle, buffer, buffer.Capacity);
            string current = length > 0 ? buffer.ToString() : "Dynamic Dungeons Editor";
            int marker = current.IndexOf(WindowMarker, StringComparison.Ordinal);
            string baseTitle = marker >= 0 ? current.Substring(0, marker) : current;
            if (String.IsNullOrWhiteSpace(baseTitle)) baseTitle = "Dynamic Dungeons Editor";

            string compact = titleText;
            const string prefix = "DDOptimizer 0.2.1 — ";
            if (compact.StartsWith(prefix, StringComparison.Ordinal))
                compact = compact.Substring(prefix.Length);

            string desired = baseTitle + WindowMarker + "0.2.1: " + compact;
            if (!String.Equals(current, desired, StringComparison.Ordinal))
                SetWindowText(handle, desired);
        }
        catch { }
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

    [DllImport("user32.dll", SetLastError = false)]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = false)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int maxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = false)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowText(IntPtr hWnd, string text);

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
