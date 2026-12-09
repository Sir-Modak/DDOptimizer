using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

namespace DDOptimizerSetup
{
    internal sealed class UpdateManifest
    {
        internal string Version;
        internal Uri PackageUri;
        internal string PackageSHA256;
        internal string MinimumInstallerVersion;
        internal string RecommendedInstallerVersion;
        internal Uri ReleaseNotesUri;
    }

    internal interface IUpdateSource
    {
        string Kind { get; }
        Uri MetadataUri { get; }
        string ManifestAssetName { get; }
        bool RequiresExplicitRequest { get; }
        bool PrereleaseOptIn { get; }
    }

    internal sealed class GitHubReleaseUpdateSource : IUpdateSource
    {
        internal const string Repository = "Sir-Modak/DDOptimizer";
        internal const string DefaultManifestAsset = "ddoptimizer-update.json";
        private readonly bool prerelease;

        internal GitHubReleaseUpdateSource(bool prereleaseOptIn)
        {
            prerelease = prereleaseOptIn;
        }

        public string Kind { get { return "github-releases"; } }
        public Uri MetadataUri
        {
            get
            {
                return new Uri(prerelease
                    ? "https://api.github.com/repos/" + Repository + "/releases"
                    : "https://api.github.com/repos/" + Repository + "/releases/latest");
            }
        }
        public string ManifestAssetName { get { return DefaultManifestAsset; } }
        public bool RequiresExplicitRequest { get { return true; } }
        public bool PrereleaseOptIn { get { return prerelease; } }
    }

    internal sealed class DirectUrlUpdateSource : IUpdateSource
    {
        private readonly Uri manifestUri;

        internal DirectUrlUpdateSource(string manifestUrl)
        {
            manifestUri = UpdateManifestParser.RequireHttpsUri(manifestUrl, "manifest URL");
        }

        public string Kind { get { return "direct-url"; } }
        public Uri MetadataUri { get { return manifestUri; } }
        public string ManifestAssetName { get { return null; } }
        public bool RequiresExplicitRequest { get { return true; } }
        public bool PrereleaseOptIn { get { return false; } }
    }

    internal sealed class SemanticVersion : IComparable<SemanticVersion>
    {
        private static readonly Regex Pattern = new Regex(
            @"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?$",
            RegexOptions.CultureInvariant);

        internal readonly int Major;
        internal readonly int Minor;
        internal readonly int Patch;
        internal readonly string Prerelease;
        internal readonly string Metadata;

        private SemanticVersion(int major, int minor, int patch, string prerelease, string metadata)
        {
            Major = major;
            Minor = minor;
            Patch = patch;
            Prerelease = prerelease;
            Metadata = metadata;
        }

        internal bool IsPrerelease { get { return !String.IsNullOrEmpty(Prerelease); } }

        internal static SemanticVersion Parse(string value, string label)
        {
            Match match = Pattern.Match(value ?? "");
            int major, minor, patch;
            if (!match.Success ||
                !Int32.TryParse(match.Groups[1].Value, out major) ||
                !Int32.TryParse(match.Groups[2].Value, out minor) ||
                !Int32.TryParse(match.Groups[3].Value, out patch))
                throw new InvalidDataException(label + " is invalid.");
            return new SemanticVersion(
                major, minor, patch,
                match.Groups[4].Success ? match.Groups[4].Value : null,
                match.Groups[5].Success ? match.Groups[5].Value : null);
        }

        public int CompareTo(SemanticVersion other)
        {
            if (other == null) return 1;
            int value = Major.CompareTo(other.Major);
            if (value != 0) return value;
            value = Minor.CompareTo(other.Minor);
            if (value != 0) return value;
            value = Patch.CompareTo(other.Patch);
            if (value != 0) return value;
            if (IsPrerelease != other.IsPrerelease) return IsPrerelease ? -1 : 1;
            if (!IsPrerelease) return 0;
            return StringComparer.OrdinalIgnoreCase.Compare(Prerelease, other.Prerelease);
        }
    }

    internal static class UpdateManifestParser
    {
        private static readonly Regex HashPattern = new Regex(@"^[A-Fa-f0-9]{64}$", RegexOptions.CultureInvariant);

        internal static UpdateManifest Parse(string json)
        {
            if (String.IsNullOrWhiteSpace(json)) throw new InvalidDataException("Update manifest is empty.");
            object root;
            try { root = new JavaScriptSerializer().DeserializeObject(json); }
            catch (Exception ex) { throw new InvalidDataException("Update manifest JSON is invalid.", ex); }
            var map = root as Dictionary<string, object>;
            if (map == null) throw new InvalidDataException("Update manifest root must be an object.");

            string version = RequiredString(map, "version");
            SemanticVersion.Parse(version, "Update manifest version");
            string sha = RequiredString(map, "packageSHA256");
            if (!HashPattern.IsMatch(sha)) throw new InvalidDataException("Update package SHA256 is invalid.");

            var result = new UpdateManifest();
            result.Version = version;
            result.PackageUri = RequireHttpsUri(RequiredString(map, "packageUrl"), "package URL");
            result.PackageSHA256 = sha.ToUpperInvariant();
            result.MinimumInstallerVersion = OptionalVersion(map, "minimumInstallerVersion");
            result.RecommendedInstallerVersion = OptionalVersion(map, "recommendedInstallerVersion");
            string notes = OptionalString(map, "releaseNotes");
            result.ReleaseNotesUri = String.IsNullOrEmpty(notes) ? null : RequireHttpsUri(notes, "release notes URL");
            return result;
        }

        internal static bool VerifyPackageFile(string path, UpdateManifest manifest)
        {
            if (manifest == null || String.IsNullOrEmpty(path) || !File.Exists(path) || !HashPattern.IsMatch(manifest.PackageSHA256 ?? "")) return false;
            using (var stream = File.OpenRead(path))
            using (var sha = SHA256.Create())
            {
                string actual = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
                return String.Equals(actual, manifest.PackageSHA256, StringComparison.OrdinalIgnoreCase);
            }
        }

        internal static Uri RequireHttpsUri(string value, string label)
        {
            Uri uri;
            if (!Uri.TryCreate(value, UriKind.Absolute, out uri) ||
                !String.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase) ||
                String.IsNullOrEmpty(uri.Host) || !String.IsNullOrEmpty(uri.UserInfo))
                throw new InvalidDataException("Update " + label + " must be an absolute HTTPS URL.");
            return uri;
        }

        private static string RequiredString(Dictionary<string, object> map, string key)
        {
            string value = OptionalString(map, key);
            if (String.IsNullOrWhiteSpace(value)) throw new InvalidDataException("Update manifest field is missing: " + key + ".");
            return value.Trim();
        }

        private static string OptionalString(Dictionary<string, object> map, string key)
        {
            object value;
            if (!map.TryGetValue(key, out value) || value == null) return null;
            string text = value as string;
            if (text == null) throw new InvalidDataException("Update manifest field must be a string: " + key + ".");
            return text.Trim();
        }

        private static string OptionalVersion(Dictionary<string, object> map, string key)
        {
            string value = OptionalString(map, key);
            if (String.IsNullOrEmpty(value)) return null;
            SemanticVersion.Parse(value, "Update installer version " + key);
            return value;
        }

        internal static bool SelfTest()
        {
            const string sample = "{\"version\":\"0.2.2\",\"packageUrl\":\"https://example.invalid/DDOptimizer.zip\",\"packageSHA256\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\",\"minimumInstallerVersion\":\"0.2.1\",\"releaseNotes\":\"https://example.invalid/notes\"}";
            UpdateManifest m = Parse(sample);
            IUpdateSource github = new GitHubReleaseUpdateSource(false);
            IUpdateSource direct = new DirectUrlUpdateSource("https://example.invalid/manifest.json");
            return m.Version == "0.2.2" && m.PackageSHA256.Length == 64 &&
                github.RequiresExplicitRequest && direct.RequiresExplicitRequest &&
                !github.PrereleaseOptIn && !direct.PrereleaseOptIn &&
                github.MetadataUri.Host == "api.github.com" && direct.MetadataUri.Host == "example.invalid";
        }
    }

    internal static class GitHubReleaseParser
    {
        internal static Uri SelectManifestUri(string json, string expectedAssetName, bool prereleaseOptIn)
        {
            if (String.IsNullOrWhiteSpace(json)) throw new InvalidDataException("GitHub release metadata is empty.");
            object root;
            try { root = new JavaScriptSerializer().DeserializeObject(json); }
            catch (Exception ex) { throw new InvalidDataException("GitHub release metadata is invalid.", ex); }

            Dictionary<string, object> release = root as Dictionary<string, object>;
            if (release == null)
            {
                IEnumerable sequence = root as IEnumerable;
                if (sequence == null) throw new InvalidDataException("GitHub release metadata has unexpected shape.");
                foreach (object item in sequence)
                {
                    Dictionary<string, object> candidate = item as Dictionary<string, object>;
                    if (candidate == null) continue;
                    if (GetBool(candidate, "draft")) continue;
                    if (!prereleaseOptIn && GetBool(candidate, "prerelease")) continue;
                    release = candidate;
                    break;
                }
            }

            if (release == null) throw new InvalidDataException("No eligible GitHub release was found.");
            if (GetBool(release, "draft")) throw new InvalidDataException("Draft GitHub release is not eligible.");
            if (!prereleaseOptIn && GetBool(release, "prerelease")) throw new InvalidDataException("Prerelease GitHub release is not eligible.");

            object assetsObject;
            if (!release.TryGetValue("assets", out assetsObject)) throw new InvalidDataException("GitHub release has no assets.");
            IEnumerable assets = assetsObject as IEnumerable;
            if (assets == null) throw new InvalidDataException("GitHub release assets are invalid.");

            Uri selected = null;
            int count = 0;
            foreach (object item in assets)
            {
                Dictionary<string, object> asset = item as Dictionary<string, object>;
                if (asset == null) continue;
                string name = GetString(asset, "name");
                if (!String.Equals(name, expectedAssetName, StringComparison.Ordinal)) continue;
                string url = GetString(asset, "browser_download_url");
                selected = UpdateManifestParser.RequireHttpsUri(url, "GitHub manifest asset URL");
                count++;
            }
            if (count != 1) throw new InvalidDataException(count == 0
                ? "GitHub release manifest asset is missing."
                : "GitHub release contains duplicate manifest assets.");
            return selected;
        }

        private static bool GetBool(Dictionary<string, object> map, string key)
        {
            object value;
            return map.TryGetValue(key, out value) && value is bool && (bool)value;
        }

        private static string GetString(Dictionary<string, object> map, string key)
        {
            object value;
            if (!map.TryGetValue(key, out value) || !(value is string))
                throw new InvalidDataException("GitHub release field is missing or invalid: " + key + ".");
            return ((string)value).Trim();
        }
    }

    internal interface IUpdateTransport
    {
        string GetString(Uri uri);
        void Download(Uri uri, string targetPath);
    }

    internal sealed class HttpsUpdateTransport : IUpdateTransport
    {
        private const int TimeoutMilliseconds = 30000;
        private const long MaximumDownloadBytes = 536870912L;
        private const int MaximumTextBytes = 1048576;

        public string GetString(Uri uri)
        {
            UpdateManifestParser.RequireHttpsUri(uri == null ? null : uri.AbsoluteUri, "request URL");
            using (HttpWebResponse response = OpenHttps(uri))
            {
                EnsureHttpsResponse(response);
                if (response.ContentLength > MaximumTextBytes) throw new InvalidDataException("Update metadata is too large.");
                using (Stream input = response.GetResponseStream())
                using (MemoryStream buffer = new MemoryStream())
                {
                    CopyLimited(input, buffer, MaximumTextBytes);
                    return new UTF8Encoding(false, true).GetString(buffer.ToArray());
                }
            }
        }

        public void Download(Uri uri, string targetPath)
        {
            UpdateManifestParser.RequireHttpsUri(uri == null ? null : uri.AbsoluteUri, "package URL");
            if (String.IsNullOrWhiteSpace(targetPath)) throw new ArgumentException("Download target is missing.");
            string directory = Path.GetDirectoryName(targetPath);
            if (!String.IsNullOrEmpty(directory)) Directory.CreateDirectory(directory);
            try
            {
                using (HttpWebResponse response = OpenHttps(uri))
                {
                    EnsureHttpsResponse(response);
                    if (response.ContentLength > MaximumDownloadBytes) throw new InvalidDataException("Update package is too large.");
                    using (Stream input = response.GetResponseStream())
                    using (FileStream output = new FileStream(targetPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    {
                        CopyLimited(input, output, MaximumDownloadBytes);
                        output.Flush(true);
                    }
                }
            }
            catch
            {
                try { if (File.Exists(targetPath)) File.Delete(targetPath); } catch { }
                throw;
            }
        }

        private static HttpWebResponse OpenHttps(Uri initial)
        {
            // GitHub requires TLS 1.2+. .NET Framework may otherwise inherit an old
            // process default (for example TLS 1.0), which fails as SecureChannelFailure.
            // This process is only the installer/manager; the DDOptimizer runtime is unaffected.
            ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072; // TLS 1.2

            Uri current = UpdateManifestParser.RequireHttpsUri(initial == null ? null : initial.AbsoluteUri, "request URL");
            for (int redirect = 0; redirect <= 5; redirect++)
            {
                HttpWebRequest request = (HttpWebRequest)WebRequest.Create(current);
                request.Method = "GET";
                request.AllowAutoRedirect = false;
                request.Timeout = TimeoutMilliseconds;
                request.ReadWriteTimeout = TimeoutMilliseconds;
                request.UserAgent = "DDOptimizer-Manager/0.2.5";
                request.Accept = "application/vnd.github+json, application/json, application/octet-stream;q=0.8";
                request.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;

                HttpWebResponse response;
                try { response = (HttpWebResponse)request.GetResponse(); }
                catch (WebException ex)
                {
                    HttpWebResponse failed = ex.Response as HttpWebResponse;
                    if (failed != null)
                    {
                        int code = (int)failed.StatusCode;
                        failed.Close();
                        throw new InvalidOperationException(code == 403 || code == 429
                            ? "Сервис обновлений временно ограничил запросы. Повторите проверку позже."
                            : "Сервис обновлений вернул HTTP " + code + ".", ex);
                    }
                    throw new InvalidOperationException("Не удалось подключиться к сервису обновлений: " + ex.Status + ".", ex);
                }

                int status = (int)response.StatusCode;
                if (status >= 200 && status <= 299)
                {
                    if (response.ResponseUri == null ||
                        !String.Equals(response.ResponseUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
                    {
                        response.Close();
                        throw new InvalidDataException("Update response ended outside HTTPS.");
                    }
                    return response;
                }

                if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308)
                {
                    string location = response.Headers["Location"];
                    response.Close();
                    if (String.IsNullOrWhiteSpace(location)) throw new InvalidDataException("HTTPS redirect has no Location.");
                    Uri next;
                    if (!Uri.TryCreate(current, location, out next))
                        throw new InvalidDataException("HTTPS redirect URL is invalid.");
                    current = UpdateManifestParser.RequireHttpsUri(next.AbsoluteUri, "redirect URL");
                    continue;
                }

                response.Close();
                throw new InvalidOperationException("Сервис обновлений вернул HTTP " + status + ".");
            }
            throw new InvalidOperationException("Слишком много HTTPS redirects.");
        }

        private static void EnsureHttpsResponse(HttpWebResponse response)
        {
            if (response == null || response.ResponseUri == null ||
                !String.Equals(response.ResponseUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Update response ended outside HTTPS.");
        }

        private static void CopyLimited(Stream input, Stream output, long limit)
        {
            byte[] buffer = new byte[81920];
            long total = 0;
            while (true)
            {
                int read = input.Read(buffer, 0, buffer.Length);
                if (read <= 0) break;
                total += read;
                if (total > limit) throw new InvalidDataException("Update response exceeds the allowed size.");
                output.Write(buffer, 0, read);
            }
        }
    }

    internal enum UpdateCheckStatus
    {
        NoUpdate,
        Available,
        InstallerTooOld
    }

    internal enum UpdateCheckState
    {
        NoUpdate,
        Available,
        InstallerTooOld
    }

    internal sealed class UpdateCheckResult
    {
        private UpdateCheckState state;
        internal UpdateManifest Manifest;
        internal string Message;

        internal UpdateCheckState State
        {
            get { return state; }
            set { state = value; }
        }

        internal UpdateCheckStatus Status
        {
            get { return (UpdateCheckStatus)state; }
            set { state = (UpdateCheckState)value; }
        }
    }

    internal sealed class PreparedUpdate
    {
        internal UpdateManifest Manifest;
        internal string TempDirectory;
        internal string PackagePath;
        internal string SetupPath;
    }

    internal sealed class UpdateClient
    {
        private readonly IUpdateTransport transport;

        internal UpdateClient(IUpdateTransport updateTransport)
        {
            if (updateTransport == null) throw new ArgumentNullException("updateTransport");
            transport = updateTransport;
        }

        internal static UpdateCheckResult Check(IUpdateSource source, IUpdateTransport transport, string currentVersion, string installerVersion)
        {
            return new UpdateClient(transport).Check(source, currentVersion, installerVersion);
        }

        internal static string DownloadVerified(UpdateManifest manifest, IUpdateTransport transport, string directory)
        {
            if (manifest == null) throw new ArgumentNullException("manifest");
            if (transport == null) throw new ArgumentNullException("transport");
            if (String.IsNullOrWhiteSpace(directory)) throw new ArgumentException("Download directory is missing.");
            Directory.CreateDirectory(directory);
            string package = Path.Combine(directory, "DDOptimizer-update.zip");
            try
            {
                transport.Download(manifest.PackageUri, package);
                if (!UpdateManifestParser.VerifyPackageFile(package, manifest))
                    throw new InvalidDataException("Скачанный пакет не прошёл проверку целостности.");
                return package;
            }
            catch
            {
                try { if (File.Exists(package)) File.Delete(package); } catch { }
                throw;
            }
        }

        internal UpdateCheckResult Check(IUpdateSource source, string currentVersion, string installerVersion)
        {
            if (source == null || !source.RequiresExplicitRequest) throw new InvalidOperationException("Update source requires an explicit request.");
            SemanticVersion current = SemanticVersion.Parse(currentVersion, "Installed version");
            SemanticVersion manager = SemanticVersion.Parse(installerVersion, "Installer version");

            Uri manifestUri;
            if (String.Equals(source.Kind, "github-releases", StringComparison.Ordinal))
            {
                string releaseJson = transport.GetString(source.MetadataUri);
                manifestUri = GitHubReleaseParser.SelectManifestUri(releaseJson, source.ManifestAssetName, source.PrereleaseOptIn);
            }
            else
            {
                manifestUri = source.MetadataUri;
            }

            UpdateManifest manifest = UpdateManifestParser.Parse(transport.GetString(manifestUri));
            SemanticVersion remote = SemanticVersion.Parse(manifest.Version, "Remote version");
            if (remote.IsPrerelease && !source.PrereleaseOptIn)
                return new UpdateCheckResult { Status = UpdateCheckStatus.NoUpdate, Manifest = manifest, Message = "Предварительная версия не предлагается как стабильное обновление." };
            if (remote.CompareTo(current) <= 0)
                return new UpdateCheckResult { Status = UpdateCheckStatus.NoUpdate, Manifest = manifest, Message = "Установлена актуальная версия DDOptimizer." };

            if (!String.IsNullOrEmpty(manifest.MinimumInstallerVersion))
            {
                SemanticVersion minimum = SemanticVersion.Parse(manifest.MinimumInstallerVersion, "Minimum installer version");
                if (manager.CompareTo(minimum) < 0)
                    return new UpdateCheckResult
                    {
                        Status = UpdateCheckStatus.InstallerTooOld,
                        Manifest = manifest,
                        Message = "Для безопасной установки DDOptimizer " + manifest.Version +
                            " требуется менеджер не ниже " + manifest.MinimumInstallerVersion + "."
                    };
            }

            return new UpdateCheckResult
            {
                Status = UpdateCheckStatus.Available,
                Manifest = manifest,
                Message = "Доступно обновление DDOptimizer " + manifest.Version + "."
            };
        }

        internal PreparedUpdate DownloadAndPrepare(UpdateCheckResult check)
        {
            if (check == null || check.Status != UpdateCheckStatus.Available || check.Manifest == null)
                throw new InvalidOperationException("No installable update is selected.");

            string temp = Path.Combine(Path.GetTempPath(), "DDOptimizer-Update-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temp);
            string package = Path.Combine(temp, "package.zip");
            try
            {
                transport.Download(check.Manifest.PackageUri, package);
                if (!UpdateManifestParser.VerifyPackageFile(package, check.Manifest))
                    throw new InvalidDataException("Скачанный пакет не прошёл проверку целостности.");
                string setup = UpdatePackage.ExtractVerifiedPackage(package, temp);
                return new PreparedUpdate
                {
                    Manifest = check.Manifest,
                    TempDirectory = temp,
                    PackagePath = package,
                    SetupPath = setup
                };
            }
            catch
            {
                UpdatePackage.TryDeleteTree(temp);
                throw;
            }
        }


    }
    internal static class UpdatePackage
    {
        internal static string ExtractVerifiedPackage(string packagePath, string tempRoot)
        {
            if (!File.Exists(packagePath)) throw new InvalidDataException("Update package is missing.");
            string payload = Path.Combine(tempRoot, "payload");
            Directory.CreateDirectory(payload);
            string payloadPrefix = Path.GetFullPath(payload).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            string setup = null;
            HashSet<string> names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                using (ZipArchive archive = ZipFile.OpenRead(packagePath))
                {
                    if (archive.Entries.Count == 0) throw new InvalidDataException("Update package is empty.");
                    foreach (ZipArchiveEntry entry in archive.Entries)
                    {
                        string relative = (entry.FullName ?? "").Replace('/', Path.DirectorySeparatorChar);
                        if (String.IsNullOrWhiteSpace(relative)) continue;
                        string target = Path.GetFullPath(Path.Combine(payload, relative));
                        if (!target.StartsWith(payloadPrefix, StringComparison.OrdinalIgnoreCase))
                            throw new InvalidDataException("Update package contains an unsafe path.");
                        if (!names.Add(target)) throw new InvalidDataException("Update package contains duplicate paths.");

                        if (relative.EndsWith(Path.DirectorySeparatorChar.ToString(), StringComparison.Ordinal))
                        {
                            Directory.CreateDirectory(target);
                            continue;
                        }

                        Directory.CreateDirectory(Path.GetDirectoryName(target));
                        using (Stream input = entry.Open())
                        using (FileStream output = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                        {
                            input.CopyTo(output);
                            output.Flush(true);
                        }

                        if (String.Equals(relative, "DDOptimizer-Setup.exe", StringComparison.OrdinalIgnoreCase))
                        {
                            if (setup != null) throw new InvalidDataException("Update package contains duplicate setup executables.");
                            setup = target;
                        }
                    }
                }
                if (setup == null || !File.Exists(setup)) throw new InvalidDataException("Update package does not contain DDOptimizer-Setup.exe.");
                return setup;
            }
            catch
            {
                TryDeleteTree(payload);
                throw;
            }
        }

        internal static void TryDeleteTree(string root)
        {
            if (String.IsNullOrEmpty(root)) return;
            try
            {
                if (!Directory.Exists(root)) return;
                DirectoryInfo dir = new DirectoryInfo(root);
                if ((dir.Attributes & FileAttributes.ReparsePoint) != 0) return;
                foreach (FileSystemInfo item in dir.GetFileSystemInfos())
                    if ((item.Attributes & FileAttributes.ReparsePoint) != 0) return;
                Directory.Delete(root, true);
            }
            catch { }
        }
    }

    internal static class UpdateHandoff
    {
        internal static string BuildArguments(string gameRoot, int managerPid, string tempRoot)
        {
            if (String.IsNullOrWhiteSpace(gameRoot)) throw new ArgumentException("Game root is missing.");
            if (managerPid <= 0) throw new ArgumentOutOfRangeException("managerPid");
            if (String.IsNullOrWhiteSpace(tempRoot)) throw new ArgumentException("Update temp root is missing.");
            return "/apply-update " + Quote(gameRoot) +
                " /wait-manager-pid " + managerPid.ToString(System.Globalization.CultureInfo.InvariantCulture) +
                " /update-temp " + Quote(tempRoot);
        }

        internal static Process Start(PreparedUpdate update, string gameRoot, int managerPid)
        {
            if (update == null || String.IsNullOrWhiteSpace(update.SetupPath) || !File.Exists(update.SetupPath))
                throw new InvalidOperationException("Downloaded setup is missing.");
            ProcessStartInfo info = new ProcessStartInfo();
            info.FileName = update.SetupPath;
            info.Arguments = BuildArguments(gameRoot, managerPid, update.TempDirectory);
            info.WorkingDirectory = Path.GetDirectoryName(update.SetupPath);
            info.UseShellExecute = true;
            Process process = Process.Start(info);
            if (process == null) throw new InvalidOperationException("Не удалось запустить новый DDOptimizer Setup.");
            return process;
        }

        private static string Quote(string value)
        {
            if (value == null) return "\"\"";
            StringBuilder sb = new StringBuilder();
            sb.Append('"');
            int slashes = 0;
            foreach (char ch in value)
            {
                if (ch == '\\') { slashes++; continue; }
                if (ch == '"')
                {
                    sb.Append('\\', slashes * 2 + 1);
                    sb.Append('"');
                    slashes = 0;
                    continue;
                }
                if (slashes > 0) { sb.Append('\\', slashes); slashes = 0; }
                sb.Append(ch);
            }
            if (slashes > 0) sb.Append('\\', slashes * 2);
            sb.Append('"');
            return sb.ToString();
        }
    }



}
