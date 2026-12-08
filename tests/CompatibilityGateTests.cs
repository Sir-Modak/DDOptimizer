using System;
using System.IO;

internal static class CompatibilityGateTests
{
    private const string Hash = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
    private const string Unity = "6000.3.6f1";
    private const string Core = "A2FCD98B8E1C9BE221D2B2F3A7089119669D14BA00512A746B27E663EB735467";
    private const string Video = "398FED7E2E7B2BBECC7D6CA9BAE8B6FEDF24F08C4B3D943B7C2426AFD09711BF";
    private const string UnityUI = "F2AEB5EB14C464267EBE547CA1BA6D0164EB69DA8A656D4DAB949FDB300C459B";
    private const string UIModule = "1B81F7BB86FC151302DFB106A05B2F20E6CE97CA3B0466286EADC078B702C7B3";
    private const string BepInEx = "A64AC503266928D4A939821FBA912B0510BA4AF50A9649072F0C408146ABAD63";
    private const string Harmony = "1A21CC03424FC82C3DD1346905D16494536B9595AE4162228D99FB7C285C1031";

    private static int Main()
    {
        string root = Path.Combine(Path.GetTempPath(), "ddoptimizer-compat-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(root);
            Portable(root);
            RejectWrongHash(root);
            RejectWrongUnity(root);
            RejectWrongRuntimeModule(root);
            RejectForeignExtension(root);
            SteamSupported(root);
            SteamWrongBuild(root);
            SteamMissingManifest(root);
            SteamWrongFolder(root);
            Console.WriteLine("PASS compatibility gate matrix");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("Compatibility gate fixture failed: " + ex.Message);
            return 1;
        }
        finally
        {
            try { if (Directory.Exists(root)) Directory.Delete(root, true); } catch { }
        }
    }

    private static void Portable(string root)
    {
        string game = Path.Combine(root, "portable", "Dynamic Dungeons Editor");
        string data = Path.Combine(game, "Dynamic Dungeons Editor_Data");
        Directory.CreateDirectory(data);
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, data, null, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(r.Supported && !r.SteamLayout && r.Reason == "portable-exact-hash", "portable exact hash");
    }

    private static void RejectWrongHash(string root)
    {
        string data = Path.Combine(root, "portable", "Dynamic Dungeons Editor", "Dynamic Dungeons Editor_Data");
        CompatibilityResult r = CompatibilityGate.Evaluate("00", Unity, data, null, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(!r.Supported && r.Reason == "game-hash", "wrong game hash");
    }

    private static void RejectWrongUnity(string root)
    {
        string data = Path.Combine(root, "portable", "Dynamic Dungeons Editor", "Dynamic Dungeons Editor_Data");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, "9999.0.0f1", data, null, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(!r.Supported && r.Reason == "unity-version", "wrong unity");
    }

    private static void RejectWrongRuntimeModule(string root)
    {
        string data = Path.Combine(root, "portable", "Dynamic Dungeons Editor", "Dynamic Dungeons Editor_Data");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, data, null, "00", Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(!r.Supported && r.Reason == "unity-core-hash", "wrong runtime module");
    }

    private static void RejectForeignExtension(string root)
    {
        string game = Path.Combine(root, "foreign-extension", "Dynamic Dungeons Editor");
        string data = Path.Combine(game, "Dynamic Dungeons Editor_Data");
        string plugins = Path.Combine(game, "BepInEx", "plugins");
        Directory.CreateDirectory(data);
        Directory.CreateDirectory(plugins);
        string own = Path.Combine(plugins, "DDOptimizer.dll");
        File.WriteAllText(own, "own");
        File.WriteAllText(Path.Combine(plugins, "Other.dll"), "other");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, data, own, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(!r.Supported && r.Reason == "foreign-extension", "foreign extension");
    }

    private static string SteamRoot(string root, string name)
    {
        string game = Path.Combine(root, name, "steamapps", "common", "Dynamic Dungeons Editor");
        Directory.CreateDirectory(Path.Combine(game, "Dynamic Dungeons Editor_Data"));
        return game;
    }

    private static void WriteManifest(string game, string build, string folder)
    {
        string steamapps = Directory.GetParent(Directory.GetParent(game).FullName).FullName;
        string manifest =
            "\"AppState\"\r\n{\r\n" +
            "\"appid\" \"1694430\"\r\n" +
            "\"installdir\" \"" + folder + "\"\r\n" +
            "\"buildid\" \"" + build + "\"\r\n" +
            "}\r\n";
        File.WriteAllText(Path.Combine(steamapps, "appmanifest_1694430.acf"), manifest);
    }

    private static void SteamSupported(string root)
    {
        string game = SteamRoot(root, "steam-good");
        WriteManifest(game, "26266074", "Dynamic Dungeons Editor");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"), null, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(r.Supported && r.SteamLayout && r.SteamBuild == "26266074", "supported steam");
    }

    private static void SteamWrongBuild(string root)
    {
        string game = SteamRoot(root, "steam-wrong-build");
        WriteManifest(game, "99999999", "Dynamic Dungeons Editor");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"), null, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(!r.Supported && r.Reason == "steam-build", "wrong steam build");
    }

    private static void SteamMissingManifest(string root)
    {
        string game = SteamRoot(root, "steam-no-manifest");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"), null, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(!r.Supported && r.Reason == "steam-manifest-missing", "missing steam manifest");
    }

    private static void SteamWrongFolder(string root)
    {
        string game = SteamRoot(root, "steam-wrong-folder");
        WriteManifest(game, "26266074", "Another Folder");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"), null, Core, Video, UnityUI, UIModule, BepInEx, Harmony);
        Require(!r.Supported && r.Reason == "steam-manifest-mismatch", "manifest folder mismatch");
    }

    private static void Require(bool value, string name)
    {
        if (!value) throw new Exception(name);
    }
}
