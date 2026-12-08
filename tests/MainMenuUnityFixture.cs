using System;

namespace UnityEngine
{
    public class Object
    {
        internal static Object[] Found = new Object[0];
        public static Object[] FindObjectsOfType(Type type) { return Found; }
    }

    public class GameObject : Object
    {
        public bool activeInHierarchy;
    }

    public class Component : Object
    {
        public GameObject gameObject;
    }

    public class Behaviour : Component
    {
        public bool isActiveAndEnabled;
    }

    public class MonoBehaviour : Behaviour { }
}

namespace DynamicDungeons.MainMenu
{
    internal sealed class CampaignLoader : UnityEngine.MonoBehaviour
    {
        private void Start() { }
        internal void LoadRecents() { }
    }
}
