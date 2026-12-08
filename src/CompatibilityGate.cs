using System;
using System.IO;
using System.Text.RegularExpressions;

internal sealed class CompatibilityResult
{
    internal bool Supported;
    internal bool SteamLayout;
    internal string SteamBuild;
    internal string Reason;
    internal string Detail;
}

internal static class CompatibilityGate
{
    internal const string GameSHA256 = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
    internal const string SteamBuild = "26266074";
    internal const string UnityVersion = "6000.3.6f1";

    internal static CompatibilityResult Evaluate(string gameHash, string unityVersion, string dataPath)
    {
        if (!String.Equals(gameHash, GameSHA256, StringComparison.Ordinal))
            return Reject("game-hash", "Версия DD не поддерживается. Assembly-CSharp.dll изменён.");

        if (!String.Equals(unityVersion, UnityVersion, StringComparison.Ordinal))
            return Reject("unity-version", "Версия Unity не поддерживается: " + Safe(unityVersion) + ".");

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
            return Reject("game-root", "Не удалось подтвердить расположение Dynamic Dungeons Editor.");

        DirectoryInfo game = new DirectoryInfo(root);
        DirectoryInfo common = game.Parent;
        DirectoryInfo steamapps = common == null ? null : common.Parent;
        bool steamLayout = common != null && steamapps != null &&
            String.Equals(common.Name, "common", StringComparison.OrdinalIgnoreCase) &&
            String.Equals(steamapps.Name, "steamapps", StringComparison.OrdinalIgnoreCase);

        if (!steamLayout)
            return new CompatibilityResult {
                Supported = true, SteamLayout = false, SteamBuild = null,
                Reason = "portable-exact-hash", Detail = "Совместимость подтверждена по SHA256 и версии Unity."
            };

        string manifest = Path.Combine(steamapps.FullName, "appmanifest_1694430.acf");
        if (!File.Exists(manifest))
            return RejectSteam("steam-manifest-missing", null, "Steam build не подтверждён: appmanifest_1694430.acf отсутствует.");

        try
        {
            string text = File.ReadAllText(manifest);
            string appId = Match(text, "appid", @"\d+");
            string build = Match(text, "buildid", @"\d+");
            string folder = Match(text, "installdir", @"[^""\r\n]+");
            string candidate = String.IsNullOrEmpty(folder) ? null : Path.GetFullPath(Path.Combine(common.FullName, folder));
            if (appId != "1694430" || candidate == null ||
                !String.Equals(candidate.TrimEnd('\\'), game.FullName.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
                return RejectSteam("steam-manifest-mismatch", build, "Steam manifest не соответствует этой папке DD.");
            if (!String.Equals(build, SteamBuild, StringComparison.Ordinal))
                return RejectSteam("steam-build", build, "Steam build " + Safe(build) + " ещё не проверен.");

            return new CompatibilityResult {
                Supported = true, SteamLayout = true, SteamBuild = build,
                Reason = "steam-pinned", Detail = "Steam build и игровые файлы подтверждены."
            };
        }
        catch
        {
            return RejectSteam("steam-manifest-unreadable", null, "Не удалось прочитать Steam manifest. Оптимизации отключены.");
        }
    }

    private static CompatibilityResult Reject(string reason, string detail)
    {
        return new CompatibilityResult { Supported = false, SteamLayout = false, Reason = reason, Detail = detail };
    }

    private static CompatibilityResult RejectSteam(string reason, string build, string detail)
    {
        return new CompatibilityResult {
            Supported = false, SteamLayout = true, SteamBuild = build, Reason = reason, Detail = detail
        };
    }

    private static string Match(string text, string key, string valuePattern)
    {
        Match m = Regex.Match(text, @"(?m)^\s*""" + Regex.Escape(key) + @"""\s*""(" + valuePattern + @")""");
        return m.Success ? m.Groups[1].Value : null;
    }

    private static string Safe(string value)
    {
        if (String.IsNullOrEmpty(value)) return "неизвестен";
        return Regex.IsMatch(value, @"^[A-Za-z0-9._-]{1,64}$") ? value : "неизвестен";
    }
}
