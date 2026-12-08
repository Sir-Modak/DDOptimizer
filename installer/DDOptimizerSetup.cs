using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("DDOptimizer Setup")]
[assembly: AssemblyProduct("DDOptimizer")]
[assembly: AssemblyCompany("DDOptimizer")]
[assembly: AssemblyVersion("0.2.1.0")]
[assembly: AssemblyFileVersion("0.2.1.0")]

namespace DDOptimizerSetup
{
    internal static class Constants
    {
        internal const string Version = "0.2.1";
        internal const string AppId = "1694430";
        internal const string BuildId = "26266074";
        internal const string GameHash = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
        internal const string PluginHash = "B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289";
        internal const string PreviousPluginHash = "00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36";
        internal const string Legacy021PluginHash = "7ACC140845D4C52BA750E5ADFAA8A1590445780D175A4086D29CE5219A75B811";
        internal static bool IsPreviousPluginHash(string hash)
        {
            return String.Equals(hash, PreviousPluginHash, StringComparison.OrdinalIgnoreCase) ||
                   String.Equals(hash, Legacy021PluginHash, StringComparison.OrdinalIgnoreCase);
        }
        internal const string BepInExName = "BepInEx_win_x64_5.4.23.4.zip";
        internal const string BepInExHash = "F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7";
        internal const string JournalName = "DDOptimizer-0.2-install.json";
        internal const string PluginRelative = @"BepInEx\plugins\DDOptimizer.dll";
        internal const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\DDOptimizer";
    }

    internal sealed class PayloadItem
    {
        internal readonly string Resource;
        internal readonly string Relative;
        internal PayloadItem(string resource, string relative)
        {
            Resource = resource;
            Relative = relative;
        }
    }

    internal static class HashUtil
    {
        internal static string Sha256(string path)
        {
            using (FileStream stream = File.OpenRead(path))
            using (SHA256 sha = SHA256.Create())
            {
                return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
            }
        }
    }

    internal static class Payload
    {
        private static readonly PayloadItem[] Items = new PayloadItem[]
        {
            new PayloadItem("DDOptimizer.Payload.DDOptimizer.dll", @"build\DDOptimizer.dll"),
            new PayloadItem("DDOptimizer.Payload.build.json", @"build\build.json"),
            new PayloadItem("DDOptimizer.Payload.Common.ps1", @"scripts\Common.ps1"),
            new PayloadItem("DDOptimizer.Payload.Dependencies.psd1", @"scripts\Dependencies.psd1"),
            new PayloadItem("DDOptimizer.Payload.LoaderFiles.json", @"scripts\LoaderFiles.json"),
            new PayloadItem("DDOptimizer.Payload.Deployment.ps1", @"scripts\Deployment.ps1"),
            new PayloadItem("DDOptimizer.Payload.UserPreset.ps1", @"scripts\UserPreset.ps1"),
            new PayloadItem("DDOptimizer.Payload.TestPresetParser.ps1", @"scripts\Test-PresetParser.ps1"),
            new PayloadItem("DDOptimizer.Payload.InstallUserPreset.ps1", @"scripts\Install-UserPreset.ps1"),
            new PayloadItem("DDOptimizer.Payload.UpdateUserPreset.ps1", @"scripts\Update-UserPreset.ps1"),
            new PayloadItem("DDOptimizer.Payload.RestoreUserPreset.ps1", @"scripts\Restore-UserPreset.ps1"),
            new PayloadItem("DDOptimizer.Payload.Uninstall.ps1", @"scripts\Uninstall.ps1"),
            new PayloadItem("DDOptimizer.Payload.BepInEx.zip", @"dependencies\BepInEx_win_x64_5.4.23.4.zip")
        };

        internal static string Extract()
        {
            string root = Path.Combine(Path.GetTempPath(), "DDOptimizer-GUI-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            Assembly assembly = Assembly.GetExecutingAssembly();
            try
            {
                foreach (PayloadItem item in Items)
                {
                    string target = Path.Combine(root, item.Relative);
                    Directory.CreateDirectory(Path.GetDirectoryName(target));
                    using (Stream input = assembly.GetManifestResourceStream(item.Resource))
                    {
                        if (input == null) throw new InvalidDataException("В установщике отсутствует ресурс: " + item.Resource);
                        using (FileStream output = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                        {
                            input.CopyTo(output);
                            output.Flush(true);
                        }
                    }
                }
                string plugin = Path.Combine(root, @"build\DDOptimizer.dll");
                if (!String.Equals(HashUtil.Sha256(plugin), Constants.PluginHash, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Встроенная DDOptimizer.dll не совпадает с DDOptimizer 0.2.1.");
                string bepInEx = Path.Combine(root, @"dependencies\BepInEx_win_x64_5.4.23.4.zip");
                if (!String.Equals(HashUtil.Sha256(bepInEx), Constants.BepInExHash, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Встроенный BepInEx 5.4.23.4 не прошёл проверку SHA256.");
                string preset = File.ReadAllText(Path.Combine(root, @"scripts\UserPreset.ps1"), Encoding.UTF8);
                if (preset.IndexOf("SessionMonitor=[ordered]@{Enabled='false'}", StringComparison.Ordinal) < 0)
                    throw new InvalidDataException("Встроенный пользовательский preset не отключает мониторинг.");
                if (preset.IndexOf("$script:DDPresetJournal='DDOptimizer-0.2-gui-preset'", StringComparison.Ordinal) < 0)
                    throw new InvalidDataException("Встроенный preset использует неверный журнал конфигурации.");
                return root;
            }
            catch
            {
                TryDelete(root);
                throw;
            }
        }

        internal static void TryDelete(string root)
        {
            if (String.IsNullOrEmpty(root)) return;
            try { if (Directory.Exists(root)) Directory.Delete(root, true); } catch { }
        }
    }

    internal sealed class GameInstallation
    {
        internal string Root;
        internal string BuildId;
        internal string GameHash;
        internal bool Supported;
        internal bool VerifiedBaseline;
        internal bool Installed;
        internal bool PreviousInstalled;
        internal bool HasJournal;
        internal bool EnvironmentHealthy;
        internal string Problem;
        internal string EnvironmentProblem;

        public override string ToString()
        {
            string state = Supported ? (VerifiedBaseline ? "verified baseline" : "структурно распознана") : "НЕ РАСПОЗНАНА";
            if (Installed) state += ", DDOptimizer 0.2.1 установлен";
            else if (PreviousInstalled) state += ", совместимая предыдущая версия DDOptimizer установлена";
            if (HasJournal && !EnvironmentHealthy) state += ", УСТАНОВКА ПОВРЕЖДЕНА/КОНФЛИКТ";
            string identity = String.IsNullOrEmpty(BuildId) ? "manual/portable" : ("Steam build " + BuildId);
            return Root + "  —  " + identity + "  —  " + state;
        }
    }

    internal static class SteamLocator
    {
        private static string ReadRegistry(RegistryHive hive, string subkey, string name, RegistryView view)
        {
            try
            {
                using (RegistryKey baseKey = RegistryKey.OpenBaseKey(hive, view))
                using (RegistryKey key = baseKey.OpenSubKey(subkey))
                {
                    object value = key == null ? null : key.GetValue(name);
                    return value as string;
                }
            }
            catch { return null; }
        }

        internal static List<GameInstallation> Find()
        {
            HashSet<string> libraries = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            AddSteamRoot(libraries, ReadRegistry(RegistryHive.CurrentUser, @"Software\Valve\Steam", "SteamPath", RegistryView.Registry64));
            AddSteamRoot(libraries, ReadRegistry(RegistryHive.LocalMachine, @"SOFTWARE\WOW6432Node\Valve\Steam", "InstallPath", RegistryView.Registry64));
            AddSteamRoot(libraries, ReadRegistry(RegistryHive.LocalMachine, @"SOFTWARE\Valve\Steam", "InstallPath", RegistryView.Registry64));

            List<GameInstallation> found = new List<GameInstallation>();
            foreach (string library in libraries)
            {
                string manifest = Path.Combine(library, @"steamapps\appmanifest_" + Constants.AppId + ".acf");
                if (!File.Exists(manifest)) continue;
                try
                {
                    string text = File.ReadAllText(manifest);
                    string appid = Match(text, "appid", @"\d+");
                    string build = Match(text, "buildid", @"\d+");
                    string folder = Match(text, "installdir", @"[^""\r\n]+");
                    if (appid != Constants.AppId || String.IsNullOrEmpty(folder)) continue;
                    string root = Path.GetFullPath(Path.Combine(library, @"steamapps\common", folder));
                    GameInstallation item = Validate(root, build);
                    if (item != null && !ContainsRoot(found, item.Root)) found.Add(item);
                }
                catch { }
            }

            string registered = RegistryIntegration.ReadInstallLocation();
            if (!String.IsNullOrEmpty(registered) && Directory.Exists(registered) && !ContainsRoot(found, registered))
            {
                GameInstallation item = Validate(registered, ReadBuildIdFromRoot(registered));
                if (item != null) found.Insert(0, item);
            }

            found.Sort(delegate(GameInstallation a, GameInstallation b)
            {
                if (a.Installed != b.Installed) return a.Installed ? -1 : 1;
                if (a.Supported != b.Supported) return a.Supported ? -1 : 1;
                return StringComparer.OrdinalIgnoreCase.Compare(a.Root, b.Root);
            });
            return found;
        }

        private static bool ContainsRoot(List<GameInstallation> list, string root)
        {
            foreach (GameInstallation item in list)
                if (String.Equals(item.Root, root, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }

        private static void AddSteamRoot(HashSet<string> libraries, string steam)
        {
            if (String.IsNullOrWhiteSpace(steam)) return;
            string root;
            try { root = Path.GetFullPath(steam.Replace('/', '\\')); } catch { return; }
            if (!Directory.Exists(root)) return;
            libraries.Add(root);
            string vdf = Path.Combine(root, @"steamapps\libraryfolders.vdf");
            if (!File.Exists(vdf)) return;
            try
            {
                string text = File.ReadAllText(vdf);
                MatchCollection matches = Regex.Matches(text, @"(?m)^\s*""(?:path|\d+)""\s*""([^""\r\n]+)""");
                foreach (Match match in matches)
                {
                    string value = match.Groups[1].Value.Replace(@"\\", @"\");
                    if (Path.IsPathRooted(value) && Directory.Exists(value)) libraries.Add(Path.GetFullPath(value));
                }
            }
            catch { }
        }

        private static string Match(string text, string key, string valuePattern)
        {
            Match m = Regex.Match(text, @"(?m)^\s*""" + Regex.Escape(key) + @"""\s*""(" + valuePattern + @")""");
            return m.Success ? m.Groups[1].Value : null;
        }

        private static string ReadBuildIdFromRoot(string root)
        {
            try
            {
                DirectoryInfo common = Directory.GetParent(root);
                DirectoryInfo steamapps = common == null ? null : common.Parent;
                if (common == null || steamapps == null || !String.Equals(common.Name, "common", StringComparison.OrdinalIgnoreCase)) return null;
                string manifest = Path.Combine(steamapps.FullName, "appmanifest_" + Constants.AppId + ".acf");
                if (!File.Exists(manifest)) return null;
                return Match(File.ReadAllText(manifest), "buildid", @"\d+");
            }
            catch { return null; }
        }

        private static string CheckRuntimeEnvironment(string root, string ownPlugin)
        {
            string[,] critical = new string[,]
            {
                { "winhttp.dll", "C8D4F45CA81979ACDA889AAA1B4334E010B70E4C3960B15D323D2829AB424257" },
                { @"BepInEx\core\BepInEx.dll", "A64AC503266928D4A939821FBA912B0510BA4AF50A9649072F0C408146ABAD63" },
                { @"BepInEx\core\0Harmony.dll", "1A21CC03424FC82C3DD1346905D16494536B9595AE4162228D99FB7C285C1031" },
                { @"BepInEx\core\BepInEx.Preloader.dll", "24EA4F141EB34631FD3A978ABBA1C6B4519A4C257B5F0716E09241DDF48A8628" },
                { "doorstop_config.ini", "4D5C6DFA0F771C6A5B1B0C559ACA0BD0ECE7D08B08FFF894708DC3B73CE73CFC" }
            };
            for (int i = 0; i < critical.GetLength(0); i++)
            {
                string check = Path.Combine(root, critical[i, 0]);
                try
                {
                    if (!File.Exists(check) || !String.Equals(HashUtil.Sha256(check), critical[i, 1], StringComparison.OrdinalIgnoreCase))
                        return "BepInEx/Doorstop отсутствует или изменён: " + critical[i, 0] + ".";
                }
                catch { return "Не удалось проверить BepInEx/Doorstop: " + critical[i, 0] + "."; }
            }

            // Other BepInEx plugins/patchers are not a global incompatibility.
            // Exact hook conflicts are rejected later by each Harmony/address guard.
            return null;
        }

        private static bool HasManagedAssembly(string root, string file, string identity)
        {
            string path = Path.Combine(root, @"Dynamic Dungeons Editor_Data\Managed", file);
            if (!File.Exists(path)) return false;
            try { return String.Equals(AssemblyName.GetAssemblyName(path).Name, identity, StringComparison.Ordinal); }
            catch { return false; }
        }

        internal static GameInstallation Validate(string root, string buildId)
        {
            try
            {
                if (String.IsNullOrWhiteSpace(root)) return null;
                root = Path.GetFullPath(root.TrimEnd('\\', '/'));
                string exe = Path.Combine(root, "Dynamic Dungeons Editor.exe");
                string assembly = Path.Combine(root, @"Dynamic Dungeons Editor_Data\Managed\Assembly-CSharp.dll");
                if (!File.Exists(exe) ||
                    !HasManagedAssembly(root, "Assembly-CSharp.dll", "Assembly-CSharp") ||
                    !HasManagedAssembly(root, "UnityEngine.dll", "UnityEngine") ||
                    !HasManagedAssembly(root, "UnityEngine.CoreModule.dll", "UnityEngine.CoreModule") ||
                    !HasManagedAssembly(root, "UnityEngine.VideoModule.dll", "UnityEngine.VideoModule") ||
                    !HasManagedAssembly(root, "UnityEngine.UI.dll", "UnityEngine.UI") ||
                    !HasManagedAssembly(root, "UnityEngine.UIModule.dll", "UnityEngine.UIModule"))
                    return null;

                string hash = HashUtil.Sha256(assembly);
                string journal = Path.Combine(root, Constants.JournalName);
                string plugin = Path.Combine(root, Constants.PluginRelative);
                bool hasJournal = File.Exists(journal);
                string pluginHash = File.Exists(plugin) ? HashUtil.Sha256(plugin) : null;
                bool currentPlugin = String.Equals(pluginHash, Constants.PluginHash, StringComparison.OrdinalIgnoreCase);
                bool previousPlugin = Constants.IsPreviousPluginHash(pluginHash);
                bool installed = hasJournal && currentPlugin;
                bool previousInstalled = hasJournal && previousPlugin;
                string environmentProblem = null;
                bool environmentHealthy = true;
                if (hasJournal || currentPlugin || previousPlugin)
                {
                    if (!hasJournal) { environmentHealthy = false; environmentProblem = "Отсутствует install-journal."; }
                    else if (!currentPlugin && !previousPlugin) { environmentHealthy = false; environmentProblem = "DDOptimizer.dll отсутствует или изменена."; }
                    else
                    {
                        environmentProblem = CheckRuntimeEnvironment(root, plugin);
                        environmentHealthy = environmentProblem == null;
                    }
                }

                GameInstallation result = new GameInstallation();
                result.Root = root;
                result.BuildId = buildId;
                result.GameHash = hash;
                result.Supported = true;
                result.VerifiedBaseline = String.Equals(hash, Constants.GameHash, StringComparison.OrdinalIgnoreCase) &&
                    (String.IsNullOrEmpty(buildId) || String.Equals(buildId, Constants.BuildId, StringComparison.Ordinal));
                result.Installed = installed;
                result.PreviousInstalled = previousInstalled;
                result.HasJournal = hasJournal;
                result.EnvironmentHealthy = environmentHealthy;
                result.EnvironmentProblem = environmentProblem;
                return result;
            }
            catch { return null; }
        }

        internal static GameInstallation ValidateBrowsedRoot(string root)
        {
            return Validate(root, ReadBuildIdFromRoot(root));
        }
    }

    internal sealed class ProcessResult
    {
        internal int ExitCode;
        internal string Output;
        internal bool TimedOut;
    }

    internal static class PowerShellRunner
    {
        private static string Quote(string value)
        {
            if (value == null) return "\"\"";
            StringBuilder sb = new StringBuilder();
            sb.Append('"');
            int slashes = 0;
            foreach (char c in value)
            {
                if (c == '\\') { slashes++; continue; }
                if (c == '"')
                {
                    sb.Append('\\', slashes * 2 + 1);
                    sb.Append('"');
                    slashes = 0;
                    continue;
                }
                if (slashes > 0) { sb.Append('\\', slashes); slashes = 0; }
                sb.Append(c);
            }
            if (slashes > 0) sb.Append('\\', slashes * 2);
            sb.Append('"');
            return sb.ToString();
        }

        internal static ProcessResult Run(string script, string gameRoot, string buildDirectory, string bepInExZip, string choice)
        {
            string powershell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(powershell)) powershell = "powershell.exe";

            StringBuilder args = new StringBuilder();
            args.Append("-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ");
            args.Append(Quote(script));
            args.Append(" -GameRoot ").Append(Quote(gameRoot));
            if (!String.IsNullOrEmpty(buildDirectory)) args.Append(" -BuildDirectory ").Append(Quote(buildDirectory));
            if (!String.IsNullOrEmpty(bepInExZip)) args.Append(" -BepInExZip ").Append(Quote(bepInExZip));
            if (!String.IsNullOrEmpty(choice)) args.Append(" -Choice ").Append(choice);

            ProcessStartInfo info = new ProcessStartInfo();
            info.FileName = powershell;
            info.Arguments = args.ToString();
            info.WorkingDirectory = Path.GetDirectoryName(script);
            info.UseShellExecute = false;
            info.CreateNoWindow = true;
            info.WindowStyle = ProcessWindowStyle.Hidden;
            info.RedirectStandardOutput = true;
            info.RedirectStandardError = true;
            info.StandardOutputEncoding = Encoding.UTF8;
            info.StandardErrorEncoding = Encoding.UTF8;

            StringBuilder output = new StringBuilder();
            object gate = new object();
            using (Process process = new Process())
            {
                process.StartInfo = info;
                process.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e)
                {
                    if (e.Data == null) return;
                    lock (gate) output.AppendLine(e.Data);
                };
                process.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e)
                {
                    if (e.Data == null) return;
                    lock (gate) output.AppendLine(e.Data);
                };
                process.Start();
                process.BeginOutputReadLine();
                process.BeginErrorReadLine();
                bool exited = process.WaitForExit(300000);
                if (!exited)
                {
                    try { process.Kill(); } catch { }
                    return new ProcessResult { ExitCode = -1, Output = output.ToString(), TimedOut = true };
                }
                process.WaitForExit();
                return new ProcessResult { ExitCode = process.ExitCode, Output = output.ToString(), TimedOut = false };
            }
        }
    }

    internal static class RegistryIntegration
    {
        internal static string ReadInstallLocation()
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(Constants.UninstallKey))
                {
                    return key == null ? null : key.GetValue("InstallLocation") as string;
                }
            }
            catch { return null; }
        }

        internal static string ManagerPath
        {
            get
            {
                return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "DDOptimizer", "DDOptimizer-Manager.exe");
            }
        }

        internal static string Register(string gameRoot)
        {
            return RegisterCore(gameRoot, ManagerPath, Constants.UninstallKey);
        }

        private static string RegisterCore(string gameRoot, string manager, string keyPath)
        {
            string dir = Path.GetDirectoryName(manager);
            Directory.CreateDirectory(dir);
            if (!String.Equals(Path.GetFullPath(Application.ExecutablePath), Path.GetFullPath(manager), StringComparison.OrdinalIgnoreCase))
                File.Copy(Application.ExecutablePath, manager, true);

            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(keyPath))
            {
                key.SetValue("DisplayName", "DDOptimizer 0.2.1");
                key.SetValue("DisplayVersion", Constants.Version);
                key.SetValue("Publisher", "DDOptimizer");
                key.SetValue("InstallLocation", gameRoot);
                key.SetValue("DisplayIcon", manager);
                key.SetValue("UninstallString", "\"" + manager + "\" /uninstall");
                key.SetValue("ModifyPath", "\"" + manager + "\"");
                key.SetValue("NoModify", 0, RegistryValueKind.DWord);
                key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
            }
            return manager;
        }

        internal static void Unregister()
        {
            UnregisterCore(ManagerPath, Constants.UninstallKey);
        }

        private static void UnregisterCore(string manager, string keyPath)
        {
            try { Registry.CurrentUser.DeleteSubKeyTree(keyPath, false); } catch { }
            try
            {
                if (!File.Exists(manager)) return;
                if (!String.Equals(Path.GetFullPath(manager), Path.GetFullPath(Application.ExecutablePath), StringComparison.OrdinalIgnoreCase))
                    File.Delete(manager);
                else MoveFileEx(manager, null, 4);
            }
            catch { }
        }

        internal static bool SelfTest()
        {
            string token = Guid.NewGuid().ToString("N");
            string keyPath = @"Software\DDOptimizer-SelfTest-" + token;
            string directory = Path.Combine(Path.GetTempPath(), "DDOptimizer-Manager-SelfTest-" + token);
            string manager = Path.Combine(directory, "DDOptimizer-Manager.exe");
            string root = Path.Combine(Path.GetTempPath(), "DD Root " + token);
            try
            {
                RegisterCore(root, manager, keyPath);
                if (!File.Exists(manager)) return false;
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(keyPath))
                {
                    if (key == null) return false;
                    if (!String.Equals(key.GetValue("InstallLocation") as string, root, StringComparison.Ordinal)) return false;
                    if (!String.Equals(key.GetValue("ModifyPath") as string, "\"" + manager + "\"", StringComparison.Ordinal)) return false;
                    object noModify = key.GetValue("NoModify");
                    if (!(noModify is int) || (int)noModify != 0) return false;
                }
                UnregisterCore(manager, keyPath);
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(keyPath))
                    if (key != null) return false;
                return !File.Exists(manager);
            }
            finally
            {
                try { Registry.CurrentUser.DeleteSubKeyTree(keyPath, false); } catch { }
                try { if (Directory.Exists(directory)) Directory.Delete(directory, true); } catch { }
            }
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool MoveFileEx(string existing, string replacement, int flags);
    }

    internal sealed class OperationRequest
    {
        internal bool Install;
        internal string Root;
        internal bool RestoreConfig;
        internal bool IgnoreUnrelatedEditorProcesses;
        internal bool SuppressRegistration;
    }

    internal sealed class OperationResult
    {
        internal bool Success;
        internal string Summary;
        internal string Details;
    }

    internal static class InstallerEngine
    {
        internal static OperationResult Execute(OperationRequest request)
        {
            string payload = null;
            try
            {
                if (!request.IgnoreUnrelatedEditorProcesses && Process.GetProcessesByName("Dynamic Dungeons Editor").Length > 0)
                    return Fail("Закройте Dynamic Dungeons Editor перед изменением установки.", null);

                payload = Payload.Extract();
                string scripts = Path.Combine(payload, "scripts");
                if (request.Install)
                {
                    string archive = Path.Combine(payload, @"dependencies\BepInEx_win_x64_5.4.23.4.zip");
                    if (!File.Exists(archive) || !String.Equals(HashUtil.Sha256(archive), Constants.BepInExHash, StringComparison.OrdinalIgnoreCase))
                        return Fail("Встроенный BepInEx 5.4.23.4 повреждён или отсутствует.", null);

                    string installedPlugin = Path.Combine(request.Root, Constants.PluginRelative);
                    bool upgradeFromKnownPredecessor = File.Exists(installedPlugin) &&
                        Constants.IsPreviousPluginHash(HashUtil.Sha256(installedPlugin)) &&
                        File.Exists(Path.Combine(request.Root, Constants.JournalName));

                    ProcessResult result = PowerShellRunner.Run(
                        Path.Combine(scripts, upgradeFromKnownPredecessor ? "Update-UserPreset.ps1" : "Install-UserPreset.ps1"),
                        request.Root,
                        Path.Combine(payload, "build"),
                        archive,
                        "Apply");

                    if (result.TimedOut) return Fail((upgradeFromKnownPredecessor ? "Обновление" : "Установка") + " превысило допустимое время. Не запускайте редактор; откройте менеджер и проверьте состояние.", result.Output);
                    if (result.ExitCode != 0) return Fail(FriendlyFailure(result.Output, true), result.Output);

                    string managerWarning = null;
                    if (!request.SuppressRegistration)
                    {
                        try { RegistryIntegration.Register(request.Root); }
                        catch (Exception ex) { managerWarning = " Мод установлен, но запись удаления Windows создать не удалось: " + ex.Message; }
                    }

                    return new OperationResult
                    {
                        Success = true,
                        Summary = (upgradeFromKnownPredecessor ? "DDOptimizer обновлён до 0.2.1." : "DDOptimizer 0.2.1 установлен.") + " Мониторинг и диагностика отключены; status badge показывается только в главном меню." + (managerWarning ?? ""),
                        Details = result.Output
                    };
                }
                else
                {
                    StringBuilder details = new StringBuilder();
                    if (request.RestoreConfig)
                    {
                        ProcessResult restore = PowerShellRunner.Run(
                            Path.Combine(scripts, "Restore-UserPreset.ps1"),
                            request.Root, null, null, null);
                        details.AppendLine(restore.Output);
                        if (restore.TimedOut || restore.ExitCode != 0)
                            return Fail("Не удалось безопасно восстановить конфигурацию. Удаление остановлено; снимите флажок восстановления только если хотите оставить текущий cfg.", details.ToString());
                    }

                    ProcessResult uninstall = PowerShellRunner.Run(
                        Path.Combine(scripts, "Uninstall.ps1"),
                        request.Root, null, null, null);
                    details.AppendLine(uninstall.Output);
                    if (uninstall.TimedOut) return Fail("Удаление превысило допустимое время. Проверьте состояние перед запуском редактора.", details.ToString());
                    if (uninstall.ExitCode != 0) return Fail(FriendlyFailure(uninstall.Output, false), details.ToString());

                    if (!request.SuppressRegistration) RegistryIntegration.Unregister();
                    return new OperationResult
                    {
                        Success = true,
                        Summary = "DDOptimizer удалён. Чужие/изменённые файлы BepInEx не удалялись.",
                        Details = details.ToString()
                    };
                }
            }
            catch (Exception ex)
            {
                return Fail("Операция не завершена.", ex.GetType().Name + ": " + ex.Message);
            }
            finally
            {
                Payload.TryDelete(payload);
            }
        }

        private static OperationResult Fail(string summary, string details)
        {
            return new OperationResult { Success = false, Summary = summary, Details = details ?? "" };
        }

        private static string FriendlyFailure(string output, bool install)
        {
            string text = output ?? "";
            if (text.IndexOf("Unsupported Steam build or Assembly-CSharp hash", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Эта версия Dynamic Dungeons Editor не поддерживается.";
            if (text.IndexOf("Close Dynamic Dungeons Editor", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("preset-editor-active", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Закройте Dynamic Dungeons Editor и повторите операцию.";
            if (text.IndexOf("Existing loader is incomplete or modified", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Обнаружена изменённая или неполная установка BepInEx. Файлы не заменены.";
            if (text.IndexOf("Another DDOptimizer plugin was found", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Обнаружена другая копия DDOptimizer. Сначала удалите её соответствующим установщиком.";
            if (text.IndexOf("preset-existing-config-changed", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Конфигурация DDOptimizer была изменена после предыдущей операции. Автоматическая замена остановлена.";
            if (text.IndexOf("preset-journal-invalid", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Обнаружен несовместимый журнал конфигурации DDOptimizer. Он сохранён, установка не продолжена.";
            if (text.IndexOf("preset-restore-conflict", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Конфигурация изменена вручную; безопасное восстановление остановлено.";
            return install ? "Установка остановлена защитной проверкой. Изменённые или неизвестные файлы не должны заменяться."
                           : "Удаление остановлено защитной проверкой. Неизвестные/изменённые файлы сохранены.";
        }
    }

    internal sealed class PreparedUpdate
    {
        internal string Directory;
        internal string SetupPath;
    }

    internal static class UpdatePackage
    {
        internal static PreparedUpdate Prepare(string packagePath)
        {
            if (String.IsNullOrWhiteSpace(packagePath) || !File.Exists(packagePath))
                throw new InvalidDataException("Скачанный пакет обновления отсутствует.");

            string directory = Path.Combine(Path.GetTempPath(), "DDOptimizer-Update-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                string setup = null;
                string dependency = null;
                using (ZipArchive archive = ZipFile.OpenRead(packagePath))
                {
                    if (archive.Entries.Count == 0) throw new InvalidDataException("Пакет обновления пуст.");
                    foreach (ZipArchiveEntry entry in archive.Entries)
                    {
                        if (String.IsNullOrEmpty(entry.Name) || entry.FullName.IndexOf('/') >= 0 || entry.FullName.IndexOf('\\') >= 0)
                            throw new InvalidDataException("Пакет обновления содержит неподдерживаемую структуру.");
                        string target = Path.Combine(directory, entry.Name);
                        string full = Path.GetFullPath(target);
                        if (!String.Equals(Path.GetDirectoryName(full), Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase))
                            throw new InvalidDataException("Пакет обновления содержит небезопасный путь.");
                        using (Stream input = entry.Open())
                        using (FileStream output = new FileStream(full, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                        {
                            input.CopyTo(output);
                            output.Flush(true);
                        }
                        if (String.Equals(entry.Name, "DDOptimizer-Setup.exe", StringComparison.OrdinalIgnoreCase)) setup = full;
                        if (String.Equals(entry.Name, Constants.BepInExName, StringComparison.OrdinalIgnoreCase)) dependency = full;
                    }
                }
                if (setup == null || dependency == null)
                    throw new InvalidDataException("Пакет обновления не содержит Setup или offline dependency.");
                if (!String.Equals(HashUtil.Sha256(dependency), Constants.BepInExHash, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("BepInEx в пакете обновления не прошёл проверку целостности.");
                return new PreparedUpdate { Directory = directory, SetupPath = setup };
            }
            catch
            {
                TryCleanup(directory);
                throw;
            }
        }

        internal static bool SelfTest(string dependencyPath)
        {
            string root = Path.Combine(Path.GetTempPath(), "DDOptimizer-Update-SelfTest-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            string package = Path.Combine(root, "fixture.zip");
            PreparedUpdate prepared = null;
            try
            {
                using (ZipArchive archive = ZipFile.Open(package, ZipArchiveMode.Create))
                {
                    archive.CreateEntryFromFile(Application.ExecutablePath, "DDOptimizer-Setup.exe", CompressionLevel.NoCompression);
                    archive.CreateEntryFromFile(dependencyPath, Constants.BepInExName, CompressionLevel.NoCompression);
                    ZipArchiveEntry readme = archive.CreateEntry("README.txt", CompressionLevel.NoCompression);
                    using (StreamWriter writer = new StreamWriter(readme.Open())) writer.Write("fixture");
                }
                prepared = Prepare(package);
                if (!File.Exists(prepared.SetupPath) || !File.Exists(Path.Combine(prepared.Directory, Constants.BepInExName))) return false;
                TryCleanup(prepared.Directory);
                prepared = null;

                string bad = Path.Combine(root, "bad.zip");
                using (ZipArchive archive = ZipFile.Open(bad, ZipArchiveMode.Create))
                {
                    ZipArchiveEntry entry = archive.CreateEntry("README.txt", CompressionLevel.NoCompression);
                    using (StreamWriter writer = new StreamWriter(entry.Open())) writer.Write("missing setup");
                }
                try { Prepare(bad); return false; }
                catch (InvalidDataException) { }
                return true;
            }
            finally
            {
                if (prepared != null) TryCleanup(prepared.Directory);
                try { if (Directory.Exists(root)) Directory.Delete(root, true); } catch { }
            }
        }

        internal static Process Launch(PreparedUpdate update, string gameRoot)
        {
            if (update == null || String.IsNullOrEmpty(update.SetupPath) || !File.Exists(update.SetupPath))
                throw new InvalidOperationException("Подготовленный Setup отсутствует.");
            GameInstallation target = SteamLocator.ValidateBrowsedRoot(gameRoot);
            if (target == null || !target.Supported) throw new InvalidOperationException("Текущая папка DD больше не проходит структурную проверку.");

            ProcessStartInfo info = new ProcessStartInfo();
            info.FileName = update.SetupPath;
            info.Arguments = "/apply-update /update-root \"" + EscapeArgument(target.Root) + "\" /update-cleanup \"" + EscapeArgument(update.Directory) +
                "\" /update-parent-pid " + Process.GetCurrentProcess().Id.ToString();
            info.WorkingDirectory = update.Directory;
            info.UseShellExecute = false;
            Process process = Process.Start(info);
            if (process == null) throw new InvalidOperationException("Новый Setup не был запущен.");
            return process;
        }

        internal static void TryCleanup(string directory)
        {
            if (String.IsNullOrEmpty(directory)) return;
            try
            {
                string full = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar);
                string temp = Path.GetFullPath(Path.GetTempPath()).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
                if (!full.StartsWith(temp, StringComparison.OrdinalIgnoreCase) ||
                    !Path.GetFileName(full).StartsWith("DDOptimizer-Update-", StringComparison.Ordinal))
                    return;

                string self = Path.GetFullPath(Application.ExecutablePath);
                foreach (string file in Directory.GetFiles(full))
                {
                    string item = Path.GetFullPath(file);
                    if (String.Equals(item, self, StringComparison.OrdinalIgnoreCase))
                        MoveFileEx(item, null, 4);
                    else
                        File.Delete(item);
                }
                try { Directory.Delete(full, false); }
                catch { MoveFileEx(full, null, 4); }
            }
            catch { }
        }

        private static string EscapeArgument(string value)
        {
            return (value ?? "").Replace("\"", "\\\"");
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool MoveFileEx(string existing, string replacement, int flags);
    }

    internal sealed class CommandLineOptions
    {
        internal bool Uninstall;
        internal bool ApplyUpdate;
        internal string UpdateRoot;
        internal string UpdateCleanup;
        internal int UpdateParentPid;

        internal static CommandLineOptions Parse(string[] args)
        {
            CommandLineOptions result = new CommandLineOptions();
            for (int i = 0; i < (args == null ? 0 : args.Length); i++)
            {
                string arg = args[i];
                if (String.Equals(arg, "/uninstall", StringComparison.OrdinalIgnoreCase)) result.Uninstall = true;
                else if (String.Equals(arg, "/apply-update", StringComparison.OrdinalIgnoreCase)) result.ApplyUpdate = true;
                else if (String.Equals(arg, "/update-root", StringComparison.OrdinalIgnoreCase))
                {
                    if (++i >= args.Length || String.IsNullOrWhiteSpace(args[i])) throw new ArgumentException("Missing /update-root value.");
                    result.UpdateRoot = Path.GetFullPath(args[i]);
                }
                else if (String.Equals(arg, "/update-cleanup", StringComparison.OrdinalIgnoreCase))
                {
                    if (++i >= args.Length || String.IsNullOrWhiteSpace(args[i])) throw new ArgumentException("Missing /update-cleanup value.");
                    result.UpdateCleanup = Path.GetFullPath(args[i]);
                }
                else if (String.Equals(arg, "/update-parent-pid", StringComparison.OrdinalIgnoreCase))
                {
                    int pid;
                    if (++i >= args.Length || !Int32.TryParse(args[i], out pid) || pid <= 0) throw new ArgumentException("Invalid /update-parent-pid value.");
                    result.UpdateParentPid = pid;
                }
            }
            if (result.ApplyUpdate && String.IsNullOrEmpty(result.UpdateRoot))
                throw new ArgumentException("/apply-update requires /update-root.");
            return result;
        }

        internal static bool SelfTest()
        {
            string root = Path.Combine(Path.GetTempPath(), "DD Root");
            CommandLineOptions value = Parse(new string[] { "/apply-update", "/update-root", root, "/update-cleanup", Path.GetTempPath(), "/update-parent-pid", "42" });
            return value.ApplyUpdate && !value.Uninstall && value.UpdateParentPid == 42 &&
                String.Equals(value.UpdateRoot, Path.GetFullPath(root), StringComparison.OrdinalIgnoreCase);
        }
    }

    internal sealed class UpdateCheckRequest
    {
        internal string DirectManifestUrl;
    }

    internal sealed class UpdateDownloadRequest
    {
        internal UpdateManifest Manifest;
        internal string GameRoot;
    }

    internal sealed class UpdateDownloadResult
    {
        internal PreparedUpdate Prepared;
        internal string GameRoot;
    }

    internal sealed class MainForm : Form
    {
        private readonly ComboBox installations = new ComboBox();
        private readonly Label status = new Label();
        private readonly TextBox log = new TextBox();
        private readonly Button install = new Button();
        private readonly Button uninstall = new Button();
        private readonly Button browse = new Button();
        private readonly Button refresh = new Button();
        private readonly CheckBox restoreConfig = new CheckBox();
        private readonly ProgressBar progress = new ProgressBar();
        private readonly BackgroundWorker worker = new BackgroundWorker();
        private readonly BackgroundWorker updateWorker = new BackgroundWorker();
        private readonly Button checkUpdates = new Button();
        private readonly Button downloadUpdate = new Button();
        private readonly TextBox directManifest = new TextBox();
        private readonly Label updateStatus = new Label();
        private readonly LinkLabel releaseNotes = new LinkLabel();
        private readonly bool uninstallRequested;
        private readonly string preferredGameRoot;
        private readonly bool applyUpdateOnShown;
        private readonly string cleanupAfterExit;
        private UpdateCheckResult checkedUpdate;

        private readonly int updateParentPid;

        internal MainForm(bool uninstallMode, string preferredRoot, bool autoApplyUpdate, string cleanupDirectory, int parentPid)
        {
            uninstallRequested = uninstallMode;
            preferredGameRoot = preferredRoot;
            applyUpdateOnShown = autoApplyUpdate;
            cleanupAfterExit = cleanupDirectory;
            updateParentPid = parentPid;
            Text = uninstallMode ? "DDOptimizer 0.2.1 — удаление" : "DDOptimizer 0.2.1 — установка";
            Font = new Font("Segoe UI", 9F);
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = new Size(720, 535);
            Size = new Size(780, 585);
            MaximizeBox = false;

            TableLayoutPanel root = new TableLayoutPanel();
            root.Dock = DockStyle.Fill;
            root.Padding = new Padding(18);
            root.ColumnCount = 1;
            root.RowCount = 11;
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100F));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(root);

            Label title = new Label();
            title.Text = "DDOptimizer 0.2.1";
            title.Font = new Font(Font.FontFamily, 18F, FontStyle.Bold);
            title.AutoSize = true;
            title.Margin = new Padding(0, 0, 0, 4);
            root.Controls.Add(title);

            Label intro = new Label();
            intro.Text = "DDOptimizer 0.2.1. Steam-поиск используется только для удобства; можно выбрать любую структурно корректную папку Dynamic Dungeons Editor вручную. " +
                "BuildID и SHA256 файлов DD служат диагностикой, а совместимость оптимизаций проверяется адресно при запуске. " +
                "Статусный badge виден только в главном меню; в редакторе и player display он скрыт. Инструменты разработки, SessionMonitor и Diagnostics отключены. Пакет полностью автономный.";
            intro.AutoSize = true;
            intro.MaximumSize = new Size(720, 0);
            intro.Margin = new Padding(0, 0, 0, 14);
            root.Controls.Add(intro);

            TableLayoutPanel gameRow = new TableLayoutPanel();
            gameRow.Dock = DockStyle.Top;
            gameRow.AutoSize = true;
            gameRow.ColumnCount = 4;
            gameRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            gameRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100F));
            gameRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            gameRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            gameRow.Controls.Add(new Label { Text = "Dynamic Dungeons Editor:", AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(0, 6, 8, 0) }, 0, 0);
            installations.DropDownStyle = ComboBoxStyle.DropDownList;
            installations.Dock = DockStyle.Fill;
            installations.SelectedIndexChanged += delegate { UpdateStatus(); };
            gameRow.Controls.Add(installations, 1, 0);
            browse.Text = "Выбрать папку…";
            browse.AutoSize = true;
            browse.Click += BrowseGame;
            gameRow.Controls.Add(browse, 2, 0);
            refresh.Text = "Обновить";
            refresh.AutoSize = true;
            refresh.Click += delegate { LoadInstallations(); };
            gameRow.Controls.Add(refresh, 3, 0);
            root.Controls.Add(gameRow);

            status.AutoSize = true;
            status.MaximumSize = new Size(720, 0);
            status.Margin = new Padding(0, 8, 0, 12);
            root.Controls.Add(status);

            Label dependency = new Label();
            dependency.Text = "Автономный пакет: BepInEx 5.4.23.4 и все необходимые файлы установки встроены. Интернет не требуется.";
            dependency.AutoSize = true;
            dependency.MaximumSize = new Size(720, 0);
            dependency.ForeColor = Color.DarkGreen;
            dependency.Margin = new Padding(0, 0, 0, 10);
            root.Controls.Add(dependency);

            GroupBox updateBox = new GroupBox();
            updateBox.Text = "Обновления";
            updateBox.Dock = DockStyle.Top;
            updateBox.AutoSize = true;
            updateBox.Padding = new Padding(10);
            updateBox.Margin = new Padding(0, 4, 0, 8);
            TableLayoutPanel updateLayout = new TableLayoutPanel();
            updateLayout.Dock = DockStyle.Fill;
            updateLayout.AutoSize = true;
            updateLayout.ColumnCount = 3;
            updateLayout.RowCount = 4;
            updateLayout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            updateLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100F));
            updateLayout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            updateLayout.Controls.Add(new Label { Text = "Текущая версия:", AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(0, 6, 8, 0) }, 0, 0);
            updateLayout.Controls.Add(new Label { Text = Constants.Version, AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(0, 6, 0, 0) }, 1, 0);
            updateLayout.SetColumnSpan(updateLayout.GetControlFromPosition(1, 0), 2);
            updateLayout.Controls.Add(new Label { Text = "Direct HTTPS manifest (необязательно):", AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(0, 8, 8, 0) }, 0, 1);
            directManifest.Dock = DockStyle.Fill;
            directManifest.Margin = new Padding(0, 4, 8, 0);
            updateLayout.Controls.Add(directManifest, 1, 1);
            checkUpdates.Text = "Проверить обновления";
            checkUpdates.AutoSize = true;
            checkUpdates.Margin = new Padding(0, 2, 0, 0);
            checkUpdates.Click += BeginUpdateCheck;
            updateLayout.Controls.Add(checkUpdates, 2, 1);
            updateStatus.Text = "Проверка выполняется только по вашему нажатию. По умолчанию используется latest stable GitHub Release.";
            updateStatus.AutoSize = true;
            updateStatus.MaximumSize = new Size(690, 0);
            updateStatus.Margin = new Padding(0, 8, 0, 0);
            updateLayout.Controls.Add(updateStatus, 0, 2);
            updateLayout.SetColumnSpan(updateStatus, 3);
            FlowLayoutPanel updateActions = new FlowLayoutPanel();
            updateActions.AutoSize = true;
            updateActions.FlowDirection = FlowDirection.LeftToRight;
            downloadUpdate.Text = "Скачать и установить";
            downloadUpdate.AutoSize = true;
            downloadUpdate.Enabled = false;
            downloadUpdate.Click += BeginUpdateDownload;
            updateActions.Controls.Add(downloadUpdate);
            releaseNotes.Text = "Release notes";
            releaseNotes.AutoSize = true;
            releaseNotes.Visible = false;
            releaseNotes.Margin = new Padding(12, 8, 0, 0);
            releaseNotes.LinkClicked += OpenReleaseNotes;
            updateActions.Controls.Add(releaseNotes);
            updateLayout.Controls.Add(updateActions, 0, 3);
            updateLayout.SetColumnSpan(updateActions, 3);
            updateBox.Controls.Add(updateLayout);
            root.Controls.Add(updateBox);

            restoreConfig.Text = "При удалении восстановить конфигурацию, сохранённую установщиком";
            restoreConfig.Checked = true;
            restoreConfig.AutoSize = true;
            restoreConfig.Margin = new Padding(0, 12, 0, 10);
            root.Controls.Add(restoreConfig);

            FlowLayoutPanel buttons = new FlowLayoutPanel();
            buttons.AutoSize = true;
            buttons.Dock = DockStyle.Top;
            buttons.FlowDirection = FlowDirection.LeftToRight;
            install.Text = "Установить";
            install.AutoSize = true;
            install.Padding = new Padding(12, 4, 12, 4);
            install.Click += delegate { BeginOperation(true); };
            buttons.Controls.Add(install);
            uninstall.Text = "Удалить";
            uninstall.AutoSize = true;
            uninstall.Padding = new Padding(12, 4, 12, 4);
            uninstall.Click += delegate { BeginOperation(false); };
            buttons.Controls.Add(uninstall);
            Button close = new Button();
            close.Text = "Закрыть";
            close.AutoSize = true;
            close.Padding = new Padding(12, 4, 12, 4);
            close.Click += delegate { Close(); };
            buttons.Controls.Add(close);
            root.Controls.Add(buttons);

            progress.Dock = DockStyle.Top;
            progress.Style = ProgressBarStyle.Marquee;
            progress.MarqueeAnimationSpeed = 30;
            progress.Visible = false;
            progress.Margin = new Padding(0, 8, 0, 8);
            root.Controls.Add(progress);

            log.Dock = DockStyle.Fill;
            log.Multiline = true;
            log.ScrollBars = ScrollBars.Vertical;
            log.ReadOnly = true;
            log.BackColor = SystemColors.Window;
            log.Font = new Font("Consolas", 8.5F);
            root.Controls.Add(log);

            Label footer = new Label();
            footer.Text = "DDOptimizer 0.2.1: целостность runtime проверяется установщиком. Badge отображается только в подтверждённом главном меню; в остальных режимах он намеренно скрыт.";
            footer.AutoSize = true;
            footer.MaximumSize = new Size(720, 0);
            footer.Margin = new Padding(0, 10, 0, 0);
            root.Controls.Add(footer);

            worker.DoWork += WorkerDoWork;
            worker.RunWorkerCompleted += WorkerCompleted;
            updateWorker.DoWork += UpdateWorkerDoWork;
            updateWorker.RunWorkerCompleted += UpdateWorkerCompleted;

            FormClosed += delegate { UpdatePackage.TryCleanup(cleanupAfterExit); };
            Shown += delegate
            {
                LoadInstallations(preferredGameRoot);
                if (uninstallRequested) uninstall.Focus();
                else if (applyUpdateOnShown)
                {
                    if (!WaitForUpdateParent()) { Close(); return; }
                    BeginOperation(true);
                }
            };
        }

        private GameInstallation Selected
        {
            get { return installations.SelectedItem as GameInstallation; }
        }

        private bool WaitForUpdateParent()
        {
            if (updateParentPid <= 0) return true;
            try
            {
                using (Process parent = Process.GetProcessById(updateParentPid))
                {
                    if (!parent.WaitForExit(15000))
                    {
                        MessageBox.Show(this, "Предыдущий DDOptimizer Manager не завершился. Обновление не запускалось.", "DDOptimizer", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return false;
                    }
                }
            }
            catch (ArgumentException) { }
            return true;
        }

        private void LoadInstallations(string preferredRootOverride = null)
        {
            string previous = !String.IsNullOrEmpty(preferredRootOverride) ? preferredRootOverride : (Selected == null ? null : Selected.Root);
            installations.Items.Clear();
            List<GameInstallation> list = SteamLocator.Find();
            if (!String.IsNullOrEmpty(preferredRootOverride))
            {
                GameInstallation preferred = SteamLocator.ValidateBrowsedRoot(preferredRootOverride);
                if (preferred != null)
                {
                    bool exists = false;
                    foreach (GameInstallation existing in list)
                        if (String.Equals(existing.Root, preferred.Root, StringComparison.OrdinalIgnoreCase)) { exists = true; break; }
                    if (!exists) list.Insert(0, preferred);
                }
            }
            foreach (GameInstallation item in list) installations.Items.Add(item);
            if (installations.Items.Count > 0)
            {
                int select = 0;
                for (int i = 0; i < installations.Items.Count; i++)
                {
                    GameInstallation item = (GameInstallation)installations.Items[i];
                    if ((!String.IsNullOrEmpty(previous) && String.Equals(item.Root, previous, StringComparison.OrdinalIgnoreCase)) ||
                        (uninstallRequested && item.Installed)) { select = i; break; }
                }
                installations.SelectedIndex = select;
            }
            UpdateStatus();
        }

        private void BrowseGame(object sender, EventArgs e)
        {
            using (FolderBrowserDialog dialog = new FolderBrowserDialog())
            {
                dialog.Description = "Выберите папку Dynamic Dungeons Editor";
                dialog.ShowNewFolderButton = false;
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                GameInstallation item = SteamLocator.ValidateBrowsedRoot(dialog.SelectedPath);
                if (item == null)
                {
                    MessageBox.Show(this, "В выбранной папке не найдена корректная установка Dynamic Dungeons Editor.", "DDOptimizer", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                for (int i = 0; i < installations.Items.Count; i++)
                {
                    GameInstallation existing = (GameInstallation)installations.Items[i];
                    if (String.Equals(existing.Root, item.Root, StringComparison.OrdinalIgnoreCase))
                    { installations.SelectedIndex = i; return; }
                }
                installations.Items.Insert(0, item);
                installations.SelectedIndex = 0;
            }
        }

        private void UpdateStatus()
        {
            GameInstallation item = Selected;
            if (item == null)
            {
                status.Text = "Steam-установка Dynamic Dungeons Editor не найдена автоматически. Выберите папку вручную.";
                status.ForeColor = Color.DarkOrange;
                install.Enabled = uninstall.Enabled = false;
                return;
            }
            if (!item.Supported)
            {
                status.Text = "Выбранная папка не прошла структурную проверку Dynamic Dungeons Editor. Установка недоступна; удаление уже установленного DDOptimizer остаётся доступным.";
                status.ForeColor = Color.DarkRed;
                install.Enabled = false;
                uninstall.Enabled = item.HasJournal || File.Exists(Path.Combine(item.Root, Constants.JournalName));
                return;
            }
            if (item.HasJournal && !item.EnvironmentHealthy)
            {
                status.Text = "DDOptimizer установлен, но окружение повреждено или конфликтует: " + item.EnvironmentProblem +
                    " Наши патчи следует считать неработающими. Удаление остаётся доступным.";
                status.ForeColor = Color.DarkRed;
                install.Enabled = false;
                uninstall.Enabled = true;
                return;
            }

            string recognition = item.VerifiedBaseline
                ? "Известная verified baseline сборка."
                : "DD структурно распознан; сборка отличается от baseline, адресные guards будут проверены при запуске.";
            status.Text = item.Installed
                ? recognition + " DDOptimizer 0.2.1 установлен; окончательный статус смотрите в главном меню DD."
                : item.PreviousInstalled
                    ? recognition + " Найдена DDOptimizer 0.2.0. Можно безопасно обновить до 0.2.1."
                    : recognition + " Можно установить DDOptimizer 0.2.1.";
            status.ForeColor = item.PreviousInstalled ? Color.DarkOrange : Color.DarkGreen;
            install.Enabled = true;
            uninstall.Enabled = item.HasJournal || File.Exists(Path.Combine(item.Root, Constants.JournalName));
        }

        private void BeginOperation(bool installing)
        {
            if (worker.IsBusy) return;
            GameInstallation item = Selected;
            if (item == null) return;
            if (installing && !item.Supported)
            {
                MessageBox.Show(this, "Выбранная папка не распознана как полная установка Dynamic Dungeons Editor.", "DDOptimizer", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (!installing)
            {
                DialogResult answer = MessageBox.Show(this,
                    "Удалить DDOptimizer из выбранной установки?\n\nЧужие или изменённые файлы BepInEx будут сохранены.",
                    "DDOptimizer — удаление", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (answer != DialogResult.Yes) return;
            }

            SetBusy(true);
            log.Clear();
            log.AppendText(installing ? "Установка запущена…\r\n" : "Удаление запущено…\r\n");
            OperationRequest request = new OperationRequest
            {
                Install = installing,
                Root = item.Root,
                RestoreConfig = restoreConfig.Checked
            };
            worker.RunWorkerAsync(request);
        }

        private void SetBusy(bool busy)
        {
            install.Enabled = uninstall.Enabled = browse.Enabled = refresh.Enabled = installations.Enabled = !busy;
            restoreConfig.Enabled = !busy;
            checkUpdates.Enabled = !busy;
            directManifest.Enabled = !busy;
            downloadUpdate.Enabled = !busy && checkedUpdate != null && checkedUpdate.State == UpdateCheckState.Available;
            progress.Visible = busy;
        }

        private void BeginUpdateCheck(object sender, EventArgs e)
        {
            if (worker.IsBusy || updateWorker.IsBusy) return;
            checkedUpdate = null;
            releaseNotes.Visible = false;
            downloadUpdate.Enabled = false;
            updateStatus.ForeColor = SystemColors.ControlText;
            updateStatus.Text = "Проверяю обновления…";
            SetBusy(true);
            updateWorker.RunWorkerAsync(new UpdateCheckRequest { DirectManifestUrl = directManifest.Text.Trim() });
        }

        private void BeginUpdateDownload(object sender, EventArgs e)
        {
            if (worker.IsBusy || updateWorker.IsBusy || checkedUpdate == null || checkedUpdate.State != UpdateCheckState.Available) return;
            GameInstallation item = Selected;
            if (item == null || !item.Supported || !item.HasJournal)
            {
                MessageBox.Show(this, "Для обновления выберите текущую установленную DDOptimizer.", "DDOptimizer", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            DialogResult answer = MessageBox.Show(this,
                "Скачать DDOptimizer " + checkedUpdate.Manifest.Version + ", проверить SHA256 и передать установку новому Setup?\n\nDynamic Dungeons Editor должен быть закрыт.",
                "DDOptimizer — обновление", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (answer != DialogResult.Yes) return;

            SetBusy(true);
            updateStatus.ForeColor = SystemColors.ControlText;
            updateStatus.Text = "Скачиваю и проверяю пакет…";
            updateWorker.RunWorkerAsync(new UpdateDownloadRequest { Manifest = checkedUpdate.Manifest, GameRoot = item.Root });
        }

        private void OpenReleaseNotes(object sender, LinkLabelLinkClickedEventArgs e)
        {
            if (checkedUpdate == null || checkedUpdate.Manifest == null || checkedUpdate.Manifest.ReleaseNotesUri == null) return;
            try
            {
                Process.Start(new ProcessStartInfo { FileName = checkedUpdate.Manifest.ReleaseNotesUri.AbsoluteUri, UseShellExecute = true });
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Не удалось открыть release notes: " + ex.Message, "DDOptimizer", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void UpdateWorkerDoWork(object sender, DoWorkEventArgs e)
        {
            UpdateCheckRequest check = e.Argument as UpdateCheckRequest;
            if (check != null)
            {
                IUpdateSource source = String.IsNullOrWhiteSpace(check.DirectManifestUrl)
                    ? (IUpdateSource)new GitHubReleaseUpdateSource(false)
                    : new DirectUrlUpdateSource(check.DirectManifestUrl);
                e.Result = UpdateClient.Check(source, new HttpsUpdateTransport(), Constants.Version, Constants.Version);
                return;
            }

            UpdateDownloadRequest download = e.Argument as UpdateDownloadRequest;
            if (download == null) throw new InvalidOperationException("Unknown update operation.");
            string temporary = Path.Combine(Path.GetTempPath(), "DDOptimizer-Update-Download-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temporary);
            try
            {
                string package = UpdateClient.DownloadVerified(download.Manifest, new HttpsUpdateTransport(), temporary);
                PreparedUpdate prepared = UpdatePackage.Prepare(package);
                e.Result = new UpdateDownloadResult { Prepared = prepared, GameRoot = download.GameRoot };
            }
            finally
            {
                try { Directory.Delete(temporary, true); } catch { }
            }
        }

        private void UpdateWorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            SetBusy(false);
            if (e.Error != null)
            {
                updateStatus.ForeColor = Color.DarkRed;
                updateStatus.Text = "Обновление не применялось: " + e.Error.Message;
                log.AppendText("\r\nUpdater: " + e.Error.ToString() + "\r\n");
                return;
            }

            UpdateCheckResult check = e.Result as UpdateCheckResult;
            if (check != null)
            {
                checkedUpdate = check;
                updateStatus.Text = check.Message;
                updateStatus.ForeColor = check.State == UpdateCheckState.Available ? Color.DarkGreen :
                    (check.State == UpdateCheckState.InstallerTooOld ? Color.DarkOrange : SystemColors.ControlText);
                downloadUpdate.Enabled = check.State == UpdateCheckState.Available;
                releaseNotes.Visible = check.Manifest != null && check.Manifest.ReleaseNotesUri != null;
                return;
            }

            UpdateDownloadResult download = e.Result as UpdateDownloadResult;
            if (download == null) return;
            try
            {
                using (Process process = UpdatePackage.Launch(download.Prepared, download.GameRoot))
                {
                    updateStatus.ForeColor = Color.DarkGreen;
                    updateStatus.Text = "Проверенный Setup запущен. Передаю ему обновление…";
                }
                Close();
            }
            catch (Exception ex)
            {
                UpdatePackage.TryCleanup(download.Prepared == null ? null : download.Prepared.Directory);
                updateStatus.ForeColor = Color.DarkRed;
                updateStatus.Text = "Новый Setup не запущен; текущая версия не изменена: " + ex.Message;
            }
        }

        private void WorkerDoWork(object sender, DoWorkEventArgs e)
        {
            e.Result = InstallerEngine.Execute((OperationRequest)e.Argument);
        }

        private void WorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            SetBusy(false);
            OperationResult result = e.Error != null
                ? new OperationResult { Success = false, Summary = "Операция завершилась внутренней ошибкой.", Details = e.Error.ToString() }
                : (OperationResult)e.Result;

            log.AppendText("\r\n" + result.Summary + "\r\n");
            if (!String.IsNullOrWhiteSpace(result.Details))
            {
                log.AppendText("\r\nТехнические сведения:\r\n");
                log.AppendText(result.Details.Trim() + "\r\n");
            }
            MessageBox.Show(this, result.Summary, "DDOptimizer", MessageBoxButtons.OK,
                result.Success ? MessageBoxIcon.Information : MessageBoxIcon.Error);
            LoadInstallations();
        }
    }

    internal static class OfflineE2E
    {
        private static void Receipt(string text)
        {
            string path = Environment.GetEnvironmentVariable("DDOPTIMIZER_E2E_LOG");
            if (String.IsNullOrWhiteSpace(path)) return;
            try { File.AppendAllText(path, text + Environment.NewLine, Encoding.UTF8); } catch { }
        }

        private static string HashOrAbsent(string path)
        {
            return File.Exists(path) ? HashUtil.Sha256(path) : "absent";
        }

        internal static int RunSingleOperation(bool install)
        {
            string root = Environment.GetEnvironmentVariable("DDOPTIMIZER_E2E_ROOT");
            if (String.IsNullOrWhiteSpace(root)) return 60;
            GameInstallation target = SteamLocator.ValidateBrowsedRoot(root);
            if (target == null || (install && !target.Supported)) return 61;
            OperationResult result = InstallerEngine.Execute(new OperationRequest
            {
                Install = install,
                Root = target.Root,
                RestoreConfig = true,
                IgnoreUnrelatedEditorProcesses = true,
                SuppressRegistration = true
            });
            Receipt((install ? "SINGLE_INSTALL: " : "SINGLE_UNINSTALL: ") + result.Summary);
            Receipt(result.Details ?? "");
            return result.Success ? 0 : 62;
        }

        internal static int Run()
        {
            GameInstallation target = null;
            string fixtureRoot = Environment.GetEnvironmentVariable("DDOPTIMIZER_E2E_ROOT");
            if (!String.IsNullOrWhiteSpace(fixtureRoot))
            {
                target = SteamLocator.ValidateBrowsedRoot(fixtureRoot);
                if (target == null || !target.Supported) return 40;
            }
            else
            {
                foreach (GameInstallation item in SteamLocator.Find())
                {
                    if (item.Supported) { target = item; break; }
                }
                if (target == null) return 40;
                if (Process.GetProcessesByName("Dynamic Dungeons Editor").Length > 0) return 41;
            }

            string cfg = Path.Combine(target.Root, @"BepInEx\config\org.ddoptimizer.core.cfg");
            string plugin = Path.Combine(target.Root, Constants.PluginRelative);
            string journal = Path.Combine(target.Root, Constants.JournalName);
            string winhttp = Path.Combine(target.Root, "winhttp.dll");
            string bepCore = Path.Combine(target.Root, @"BepInEx\core\BepInEx.dll");

            string beforeCfg = HashOrAbsent(cfg);
            string beforeWinhttpHash = HashOrAbsent(winhttp);
            string beforeCoreHash = HashOrAbsent(bepCore);
            bool beforePlugin = File.Exists(plugin);
            bool beforeJournal = File.Exists(journal);
            bool beforeWinhttp = File.Exists(winhttp);
            bool beforeCore = File.Exists(bepCore);
            bool expectFailure = String.Equals(Environment.GetEnvironmentVariable("DDOPTIMIZER_E2E_EXPECT_FAILURE"), "1", StringComparison.Ordinal);
            bool allowExistingLoader = String.Equals(Environment.GetEnvironmentVariable("DDOPTIMIZER_E2E_ALLOW_EXISTING_LOADER"), "1", StringComparison.Ordinal);

            if (!expectFailure && (beforePlugin || beforeJournal || (!allowExistingLoader && (beforeWinhttp || beforeCore)))) return 42;

            OperationResult install = InstallerEngine.Execute(new OperationRequest
            {
                Install = true,
                Root = target.Root,
                RestoreConfig = true,
                IgnoreUnrelatedEditorProcesses = !String.IsNullOrWhiteSpace(fixtureRoot),
                SuppressRegistration = true
            });
            if (expectFailure)
            {
                if (install.Success)
                {
                    Receipt("UNEXPECTED_INSTALL_SUCCESS");
                    try
                    {
                        InstallerEngine.Execute(new OperationRequest
                        {
                            Install = false,
                            Root = target.Root,
                            RestoreConfig = true,
                            IgnoreUnrelatedEditorProcesses = !String.IsNullOrWhiteSpace(fixtureRoot),
                            SuppressRegistration = true
                        });
                    }
                    catch { }
                    return 51;
                }
                Receipt("EXPECTED_INSTALL_REJECT: " + install.Summary);
                Receipt(install.Details ?? "");
                return 0;
            }
            if (!install.Success)
            {
                Receipt("INSTALL_FAIL: " + install.Summary);
                Receipt(install.Details ?? "");
                return 43;
            }
            Receipt("INSTALL_PASS: " + install.Summary);

            if (String.Equals(Environment.GetEnvironmentVariable("DDOPTIMIZER_E2E_REPEAT_INSTALL"), "1", StringComparison.Ordinal))
            {
                OperationResult second = InstallerEngine.Execute(new OperationRequest
                {
                    Install = true,
                    Root = target.Root,
                    RestoreConfig = true,
                    IgnoreUnrelatedEditorProcesses = !String.IsNullOrWhiteSpace(fixtureRoot),
                    SuppressRegistration = true
                });
                if (!second.Success)
                {
                    Receipt("REINSTALL_FAIL: " + second.Summary);
                    Receipt(second.Details ?? "");
                    return 52;
                }
                Receipt("REINSTALL_PASS");
            }

            int verificationCode = 0;
            bool uninstallFailed = false;
            try
            {
                if (!File.Exists(plugin) || !String.Equals(HashUtil.Sha256(plugin), Constants.PluginHash, StringComparison.OrdinalIgnoreCase)) verificationCode = 44;
                else if (!File.Exists(journal) || !File.Exists(winhttp) || !File.Exists(bepCore)) verificationCode = 45;
                else
                {
                    string config = File.Exists(cfg) ? File.ReadAllText(cfg) : "";
                    if (!Regex.IsMatch(config, @"(?mi)^\s*\[SessionMonitor\]\s*$[\s\S]*?^\s*Enabled\s*=\s*false\s*$")) verificationCode = 46;
                    else if (!Regex.IsMatch(config, @"(?mi)^\s*\[Diagnostics\]\s*$[\s\S]*?^\s*Enabled\s*=\s*false\s*$")) verificationCode = 47;
                }
            }
            finally
            {
                OperationResult uninstall = InstallerEngine.Execute(new OperationRequest
                {
                    Install = false,
                    Root = target.Root,
                    RestoreConfig = true,
                    IgnoreUnrelatedEditorProcesses = !String.IsNullOrWhiteSpace(fixtureRoot),
                    SuppressRegistration = true
                });
                uninstallFailed = !uninstall.Success;
            }

            if (uninstallFailed) { Receipt("UNINSTALL_FAIL"); return 48; }
            Receipt("UNINSTALL_PASS");
            if (verificationCode != 0) return verificationCode;
            if (!String.Equals(HashOrAbsent(cfg), beforeCfg, StringComparison.OrdinalIgnoreCase)) { Receipt("ROLLBACK_CFG_MISMATCH"); return 49; }
            if (File.Exists(plugin) || File.Exists(journal)) { Receipt("ROLLBACK_PRODUCT_PAYLOAD_REMAINS"); return 50; }
            if (!String.Equals(HashOrAbsent(winhttp), beforeWinhttpHash, StringComparison.OrdinalIgnoreCase) ||
                !String.Equals(HashOrAbsent(bepCore), beforeCoreHash, StringComparison.OrdinalIgnoreCase))
            {
                Receipt("ROLLBACK_LOADER_STATE_MISMATCH");
                return 53;
            }
            Receipt("OFFLINE_E2E_PASS");
            return 0;
        }
    }

    internal static class SelfTest
    {
        internal static int Run()
        {
            string root = null;
            try
            {
                root = Payload.Extract();
                string[] forbidden = new string[]
                {
                    @"scripts\Collect-Logs.ps1",
                    @"scripts\MonitorPackage.psd1",
                    @"tools\benchmark",
                    @"DDScenario.dll"
                };
                foreach (string relative in forbidden)
                    if (File.Exists(Path.Combine(root, relative)) || Directory.Exists(Path.Combine(root, relative))) return 10;
                if (!File.Exists(Path.Combine(root, @"scripts\Install-UserPreset.ps1"))) return 11;
                if (!File.Exists(Path.Combine(root, @"scripts\Uninstall.ps1"))) return 12;
                if (!File.Exists(Path.Combine(root, @"scripts\Restore-UserPreset.ps1"))) return 13;
                if (!File.Exists(Path.Combine(root, @"scripts\Update-UserPreset.ps1"))) return 15;
                string dependency = Path.Combine(root, @"dependencies\BepInEx_win_x64_5.4.23.4.zip");
                if (!File.Exists(dependency) || !String.Equals(HashUtil.Sha256(dependency), Constants.BepInExHash, StringComparison.OrdinalIgnoreCase)) return 14;
                if (!UpdateManifestParser.SelfTest()) return 16;
                if (!CommandLineOptions.SelfTest()) return 17;
                if (!RegistryIntegration.SelfTest()) return 18;
                if (!UpdatePackage.SelfTest(dependency)) return 19;
                return 0;
            }
            catch { return 20; }
            finally { Payload.TryDelete(root); }
        }
    }

    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            if (!Environment.Is64BitOperatingSystem) return 30;
            foreach (string arg in args)
                if (String.Equals(arg, "/selftest", StringComparison.OrdinalIgnoreCase)) return SelfTest.Run();
            foreach (string arg in args)
                if (String.Equals(arg, "/offline-e2e", StringComparison.OrdinalIgnoreCase)) return OfflineE2E.Run();
            foreach (string arg in args)
                if (String.Equals(arg, "/install-only-e2e", StringComparison.OrdinalIgnoreCase)) return OfflineE2E.RunSingleOperation(true);
            foreach (string arg in args)
                if (String.Equals(arg, "/uninstall-only-e2e", StringComparison.OrdinalIgnoreCase)) return OfflineE2E.RunSingleOperation(false);

            bool uninstall = false;
            CommandLineOptions options;
            try { options = CommandLineOptions.Parse(args); }
            catch { return 31; }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm(options.Uninstall, options.UpdateRoot, options.ApplyUpdate, options.UpdateCleanup, options.UpdateParentPid));
            return 0;
        }
    }
}
