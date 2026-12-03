// Compile-time fixture only. It models the Unity surface used by the plugin.
using System;

namespace UnityEngine
{
    public class Object
    {
        public bool Destroyed;
        public static void Destroy(Object value) { value.Destroyed = true; }
    }
    public class GameObject : Object
    {
        public bool activeSelf, activeInHierarchy;
        public Component AttachedComponent;
        public T GetComponent<T>() where T : Component { return AttachedComponent as T; }
    }
    public class Component : Object
    {
        public GameObject gameObject;
        public Transform transform;
        public T GetComponentInParent<T>() where T : Component { return null; }
    }
    public class Behaviour : Component { public bool isActiveAndEnabled; }
    public class Transform : Component { public Transform parent; public Vector3 InverseTransformPoint(Vector3 value) { return value; } }
    public class RectTransform : Transform { public Rect rect; public void GetWorldCorners(Vector3[] corners) { } }
    public class MonoBehaviour : Behaviour { }
    public class Texture : Object
    {
        public int width, height;
    }
    public class RenderTexture : Texture
    {
        public static RenderTexture active;
        public bool IsCreated() { return false; }
        public static RenderTexture GetTemporary(int w, int h, int depth, RenderTextureFormat format, RenderTextureReadWrite readWrite) { return null; }
        public static void ReleaseTemporary(RenderTexture value) { }
    }
    public class Texture2D : Texture
    {
        public bool isReadable = true;
        public bool FailApply;
        public Texture2D(int w, int h) { width = w; height = h; }
        public Texture2D(int w, int h, TextureFormat format, bool mipmaps) { width = w; height = h; }
        public void ReadPixels(Rect rect, int x, int y, bool mipmaps) { }
        public void Apply(bool mipmaps, bool unreadable)
        {
            if (FailApply) throw new InvalidOperationException("synthetic Apply failure");
            if (unreadable) isReadable = false;
        }
    }
    public class Sprite : Object
    {
        public Texture2D texture;
        public static Sprite Create(Texture2D texture, Rect rect, Vector2 pivot) { return new Sprite { texture = texture }; }
    }
    public struct Rect
    {
        public Rect(float x, float y, float w, float h) { }
        public bool Overlaps(Rect value) { return false; }
        public static Rect MinMaxRect(float x, float y, float xMax, float yMax) { return default(Rect); }
    }
    public struct Vector2
    {
        public float x, y;
        public Vector2(float x, float y) { this.x = x; this.y = y; }
        public static implicit operator Vector2(Vector3 value) { return default(Vector2); }
        public static Vector2 Min(Vector2 a, Vector2 b) { return a; }
        public static Vector2 Max(Vector2 a, Vector2 b) { return b; }
    }
    public struct Quaternion { }
    public struct Vector3 { }
    public enum RenderTextureFormat { ARGB32 }
    public enum RenderTextureReadWrite { Default }
    public enum TextureFormat { RGBA32 }
    public enum SpriteMeshType { FullRect }
    public static class Graphics { public static void Blit(Texture source, RenderTexture target) { } }
    public static class Application { public static int targetFrameRate; }
    public static class Time
    {
        public static float realtimeSinceStartup;
        public static int frameCount;
    }
    public static class QualitySettings { public static int vSyncCount; }
    public static class Mathf
    {
        public static int Clamp(int value, int min, int max) { return Math.Min(max, Math.Max(min, value)); }
        public static int RoundToInt(float value) { return (int)Math.Round(value); }
    }
}

namespace UnityEngine.Video
{
    public enum VideoRenderMode { APIOnly }
    public enum VideoSource { Url }
    public class VideoPlayer : UnityEngine.Behaviour
    {
        public VideoRenderMode renderMode;
        public VideoSource source;
        public bool sendFrameReadyEvents;
        public string url;
        public delegate void EventHandler(VideoPlayer player);
        public delegate void FrameReadyEventHandler(VideoPlayer player, long frame);
        public delegate void ErrorEventHandler(VideoPlayer player, string message);
        public event ErrorEventHandler errorReceived { add { } remove { } }
        public event EventHandler prepareCompleted { add { } remove { } }
        public event FrameReadyEventHandler frameReady { add { } remove { } }
        public int Stops;
        public void Stop() { Stops++; }
    }
}

namespace UnityEngine.EventSystems { public class PointerEventData { } }
namespace UnityEngine.UI
{
    public class Image : UnityEngine.Behaviour { public UnityEngine.Sprite sprite; }
    public class ScrollRect : UnityEngine.Behaviour { public UnityEngine.RectTransform viewport; }
    public static class LayoutRebuilder
    {
        public static void MarkLayoutForRebuild(UnityEngine.RectTransform rect) { }
        public static void ForceRebuildLayoutImmediate(UnityEngine.RectTransform rect) { }
    }
    public static class CanvasUpdateRegistry { public static bool IsRebuildingLayout() { return false; } }
}
