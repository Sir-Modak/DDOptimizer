using System;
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
    private string text;
    private OptimizerUserState state;

    internal StatusOverlay(bool enabled)
    {
        this.enabled = enabled;
    }

    internal void Set(OptimizerUserState value, string title, string detail)
    {
        state = value;
        text = String.IsNullOrEmpty(detail) ? title : title + "\n" + detail;
    }

    internal void Disable()
    {
        enabled = false;
    }

    internal void Draw()
    {
        if (!enabled || String.IsNullOrEmpty(text)) return;
        try
        {
            int width = Screen.width;
            int height = Screen.height;
            if (width < 240 || height < 80) return;

            float boxWidth = Math.Min(520f, width - 24f);
            float boxHeight = text.IndexOf('\n') >= 0 ? 48f : 28f;
            Rect rect = new Rect(width - boxWidth - 12f, 10f, boxWidth, boxHeight);

            Color oldBackground = GUI.backgroundColor;
            Color oldContent = GUI.contentColor;
            int oldDepth = GUI.depth;
            GUI.depth = -10000;
            GUI.backgroundColor = Background(state);
            GUI.contentColor = Color.white;
            GUI.Box(rect, text);
            GUI.backgroundColor = oldBackground;
            GUI.contentColor = oldContent;
            GUI.depth = oldDepth;
        }
        catch
        {
            enabled = false;
        }
    }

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
