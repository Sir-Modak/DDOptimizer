using System;
using System.IO;

internal static class CompatibilityGateTests
{
    private const string Hash = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
    private const string Unity = "6000.3.6f1";

    private static int Main()
    {
        string root = Path.Combine(Path.GetTempPath(), "ddoptimizer-compat-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(root);
            Portable(root);
            RejectWrongHash(root);
            RejectWrongUnity(root);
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
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, data);
        Require(r.Supported && !r.SteamLayout && r.Reason == "portable-exact-hash", "portable exact hash");
    }

    private static void RejectWrongHash(string root)
    {
        string data = Path.Combine(root, "portable", "Dynamic Dungeons Editor", "Dynamic Dungeons Editor_Data");
        CompatibilityResult r = CompatibilityGate.Evaluate("00", Unity, data);
        Require(!r.Supported && r.Reason == "game-hash", "wrong game hash");
    }

    private static void RejectWrongUnity(string root)
    {
        string data = Path.Combine(root, "portable", "Dynamic Dungeons Editor", "Dynamic Dungeons Editor_Data");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, "9999.0.0f1", data);
        Require(!r.Supported && r.Reason == "unity-version", "wrong unity");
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
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"));
        Require(r.Supported && r.SteamLayout && r.SteamBuild == "26266074", "supported steam");
    }

    private static void SteamWrongBuild(string root)
    {
        string game = SteamRoot(root, "steam-wrong-build");
        WriteManifest(game, "99999999", "Dynamic Dungeons Editor");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"));
        Require(!r.Supported && r.Reason == "steam-build", "wrong steam build");
    }

    private static void SteamMissingManifest(string root)
    {
        string game = SteamRoot(root, "steam-no-manifest");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"));
        Require(!r.Supported && r.Reason == "steam-manifest-missing", "missing steam manifest");
    }

    private static void SteamWrongFolder(string root)
    {
        string game = SteamRoot(root, "steam-wrong-folder");
        WriteManifest(game, "26266074", "Another Folder");
        CompatibilityResult r = CompatibilityGate.Evaluate(Hash, Unity, Path.Combine(game, "Dynamic Dungeons Editor_Data"));
        Require(!r.Supported && r.Reason == "steam-manifest-mismatch", "manifest folder mismatch");
    }

    private static void Require(bool value, string name)
    {
        if (!value) throw new Exception(name);
    }
}
