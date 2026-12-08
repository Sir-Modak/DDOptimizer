using System;
using System.IO;
using System.Text.RegularExpressions;

internal sealed class CompatibilityResult
{
    internal bool Supported;
    internal bool SteamLayout;
    internal string SteamBuild;
    internal bool VerifiedBaseline;
    internal string Reason;
    internal string Detail;
}

internal static class CompatibilityGate
{
    internal const string GameSHA256 = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
    internal const string SteamBuild = "26266074";
    internal const string UnityVersion = "6000.3.6f1";
    internal const string CoreModuleSHA256 = "A2FCD98B8E1C9BE221D2B2F3A7089119669D14BA00512A746B27E663EB735467";
    internal const string VideoModuleSHA256 = "398FED7E2E7B2BBECC7D6CA9BAE8B6FEDF24F08C4B3D943B7C2426AFD09711BF";
    internal const string UnityUISHA256 = "F2AEB5EB14C464267EBE547CA1BA6D0164EB69DA8A656D4DAB949FDB300C459B";
    internal const string UIModuleSHA256 = "1B81F7BB86FC151302DFB106A05B2F20E6CE97CA3B0466286EADC078B702C7B3";
    internal const string BepInExSHA256 = "A64AC503266928D4A939821FBA912B0510BA4AF50A9649072F0C408146ABAD63";
    internal const string HarmonySHA256 = "1A21CC03424FC82C3DD1346905D16494536B9595AE4162228D99FB7C285C1031";

    internal static CompatibilityResult Evaluate(string gameHash, string unityVersion, string dataPath, string ownPluginPath,
        string coreHash, string videoHash, string unityUiHash, string uiModuleHash, string bepInExHash, string harmonyHash)
    {
        if (!String.Equals(bepInExHash, BepInExSHA256, StringComparison.Ordinal))
            return Reject("bepinex-hash", "BepInEx.dll отличается от поставляемой DDOptimizer версии.");
        if (!String.Equals(harmonyHash, HarmonySHA256, StringComparison.Ordinal))
            return Reject("harmony-hash", "0Harmony.dll отличается от поставляемой DDOptimizer версии.");

        string root = null;
        try
        {
            if (!String.IsNullOrWhiteSpace(dataPath))
            {
                DirectoryInfo data = new DirectoryInfo(Path.GetFullPath(dataPath));
                root = data.Parent == null ? null : data.Parent.FullName;
            }
        }
        catch { root = null; }
        if (String.IsNullOrEmpty(root))
            return Reject("game-root", "Не удалось определить корень Dynamic Dungeons Editor.");

        DirectoryInfo game = new DirectoryInfo(root);
        DirectoryInfo common = game.Parent;
        DirectoryInfo steamapps = common == null ? null : common.Parent;
        bool steamLayout = common != null && steamapps != null &&
            String.Equals(common.Name, "common", StringComparison.OrdinalIgnoreCase) &&
            String.Equals(steamapps.Name, "steamapps", StringComparison.OrdinalIgnoreCase);
        string build = null;
        if (steamLayout)
        {
            try
            {
                string manifest = Path.Combine(steamapps.FullName, "appmanifest_1694430.acf");
                if (File.Exists(manifest))
                {
                    string text = File.ReadAllText(manifest);
                    string appId = Match(text, "appid", @"\d+");
                    string folder = Match(text, "installdir", @"[^""\r\n]+");
                    string candidate = String.IsNullOrEmpty(folder) ? null : Path.GetFullPath(Path.Combine(common.FullName, folder));
                    if (appId == "1694430" && candidate != null &&
                        String.Equals(candidate.TrimEnd('\\'), game.FullName.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
                        build = Match(text, "buildid", @"\d+");
                }
            }
            catch { build = null; }
        }

        bool verified =
            String.Equals(gameHash, GameSHA256, StringComparison.Ordinal) &&
            String.Equals(unityVersion, UnityVersion, StringComparison.Ordinal) &&
            String.Equals(coreHash, CoreModuleSHA256, StringComparison.Ordinal) &&
            String.Equals(videoHash, VideoModuleSHA256, StringComparison.Ordinal) &&
            String.Equals(unityUiHash, UnityUISHA256, StringComparison.Ordinal) &&
            String.Equals(uiModuleHash, UIModuleSHA256, StringComparison.Ordinal) &&
            (!steamLayout || String.Equals(build, SteamBuild, StringComparison.Ordinal));

        return new CompatibilityResult
        {
            Supported = true,
            SteamLayout = steamLayout,
            SteamBuild = build,
            VerifiedBaseline = verified,
            Reason = verified ? "verified-baseline" : "structural-address-guarded",
            Detail = verified
                ? "Проверенная baseline-среда; адресные проверки патчей также обязательны."
                : "Сборка DD отличается от baseline или не имеет подтверждённого BuildID; каждый патч проверяется по своей фактической сигнатуре/IL."
        };
    }

    private static CompatibilityResult Reject(string reason, string detail)
    {
        return new CompatibilityResult { Supported = false, SteamLayout = false, VerifiedBaseline = false, Reason = reason, Detail = detail };
    }

    private static string Match(string text, string key, string valuePattern)
    {
        Match m = Regex.Match(text, @"(?m)^\s*""" + Regex.Escape(key) + @"""\s*""(" + valuePattern + @")""");
        return m.Success ? m.Groups[1].Value : null;
    }
}
