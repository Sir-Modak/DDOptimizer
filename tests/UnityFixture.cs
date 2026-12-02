// Compile-time fixture only. It models the Unity surface used by the plugin.
using System;

namespace UnityEngine
{
    public class Object
    {
        public static void Destroy(Object value) { }
    }
    public class GameObject : Object
    {
        public bool activeSelf;
        public T GetComponent<T>() where T : Component { return null; }
    }
    public class Component : Object { public GameObject gameObject; }
    public class Behaviour : Component { }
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
    public struct Rect { public Rect(float x, float y, float w, float h) { } }
    public struct Vector2 { public Vector2(float x, float y) { } }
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
        public event EventHandler prepareCompleted { add { } remove { } }
        public event FrameReadyEventHandler frameReady { add { } remove { } }
        public void Stop() { }
    }
}
