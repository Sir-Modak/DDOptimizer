using System;
using System.Collections.Generic;
using System.IO;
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
    }

    internal sealed class GitHubReleaseUpdateSource : IUpdateSource
    {
        internal const string Repository = "Sir-Modak/DDOptimizer";
        internal const string DefaultManifestAsset = "ddoptimizer-update.json";
        internal readonly bool PrereleaseOptIn;

        internal GitHubReleaseUpdateSource(bool prereleaseOptIn)
        {
            PrereleaseOptIn = prereleaseOptIn;
        }

        public string Kind { get { return "github-releases"; } }
        public Uri MetadataUri
        {
            get
            {
                return new Uri(PrereleaseOptIn
                    ? "https://api.github.com/repos/" + Repository + "/releases"
                    : "https://api.github.com/repos/" + Repository + "/releases/latest");
            }
        }
        public string ManifestAssetName { get { return DefaultManifestAsset; } }
        public bool RequiresExplicitRequest { get { return true; } }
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

        private SemanticVersion(int major, int minor, int patch, string prerelease)
        {
            Major = major;
            Minor = minor;
            Patch = patch;
            Prerelease = prerelease;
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
            return new SemanticVersion(major, minor, patch,
                match.Groups[4].Success ? match.Groups[4].Value : null);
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
            if (String.IsNullOrEmpty(Prerelease) && String.IsNullOrEmpty(other.Prerelease)) return 0;
            if (String.IsNullOrEmpty(Prerelease)) return 1;
            if (String.IsNullOrEmpty(other.Prerelease)) return -1;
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
            const string sample = "{\"version\":\"0.2.2\",\"packageUrl\":\"https://example.invalid/DDOptimizer.zip\",\"packageSHA256\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\",\"minimumInstallerVersion\":\"0.2.1\",\"releaseNotes\":\"https://example.invalid/notes\",\"futureField\":123}";
            UpdateManifest m = Parse(sample);
            IUpdateSource github = new GitHubReleaseUpdateSource(false);
            IUpdateSource direct = new DirectUrlUpdateSource("https://example.invalid/manifest.json");
            return m.Version == "0.2.2" && m.PackageSHA256.Length == 64 &&
                github.RequiresExplicitRequest && direct.RequiresExplicitRequest &&
                github.MetadataUri.Host == "api.github.com" && direct.MetadataUri.Host == "example.invalid";
        }
    }

    internal static class GitHubReleaseParser
    {
        internal static Uri ResolveManifestUri(string json, GitHubReleaseUpdateSource source)
        {
            if (source == null) throw new ArgumentNullException("source");
            object root;
            try { root = new JavaScriptSerializer().DeserializeObject(json); }
            catch (Exception ex) { throw new InvalidDataException("GitHub release metadata JSON is invalid.", ex); }

            Dictionary<string, object> release = null;
            object[] releases = root as object[];
            if (releases != null)
            {
                foreach (object item in releases)
                {
                    var candidate = item as Dictionary<string, object>;
                    if (candidate == null || Bool(candidate, "draft")) continue;
                    if (!source.PrereleaseOptIn && Bool(candidate, "prerelease")) continue;
                    release = candidate;
                    break;
                }
            }
            else
            {
                release = root as Dictionary<string, object>;
                if (release != null && (Bool(release, "draft") || (!source.PrereleaseOptIn && Bool(release, "prerelease"))))
                    release = null;
            }

            if (release == null) throw new InvalidDataException("No eligible GitHub release was found.");

            object assetsValue;
            if (!release.TryGetValue("assets", out assetsValue)) throw new InvalidDataException("GitHub release has no assets.");
            object[] assets = assetsValue as object[];
            if (assets == null) throw new InvalidDataException("GitHub release assets are invalid.");

            Uri found = null;
            int matches = 0;
            foreach (object item in assets)
            {
                var asset = item as Dictionary<string, object>;
                if (asset == null) continue;
                string name = StringValue(asset, "name");
                if (!String.Equals(name, source.ManifestAssetName, StringComparison.Ordinal)) continue;
                string url = StringValue(asset, "browser_download_url");
                if (String.IsNullOrWhiteSpace(url)) throw new InvalidDataException("GitHub manifest asset URL is missing.");
                found = UpdateManifestParser.RequireHttpsUri(url, "GitHub manifest asset URL");
                matches++;
            }
            if (matches != 1) throw new InvalidDataException(matches == 0
                ? "GitHub release does not contain ddoptimizer-update.json."
                : "GitHub release contains duplicate ddoptimizer-update.json assets.");
            return found;
        }

        private static bool Bool(Dictionary<string, object> map, string key)
        {
            object value;
            if (!map.TryGetValue(key, out value) || !(value is bool))
                throw new InvalidDataException("GitHub release field is invalid: " + key + ".");
            return (bool)value;
        }

        private static string StringValue(Dictionary<string, object> map, string key)
        {
            object value;
            if (!map.TryGetValue(key, out value) || value == null) return null;
            return value as string;
        }
    }

    internal enum UpdateCheckState
    {
        UpToDate,
        Available,
        InstallerTooOld
    }

    internal sealed class UpdateCheckResult
    {
        internal UpdateCheckState State;
        internal UpdateManifest Manifest;
        internal string Message;
    }

    internal interface IUpdateTransport
    {
        string GetString(Uri uri);
        void Download(Uri uri, string targetPath);
    }

    internal sealed class HttpsUpdateTransport : IUpdateTransport
    {
        private const int MaxRedirects = 5;

        public string GetString(Uri uri)
        {
            using (HttpWebResponse response = Open(uri))
            using (Stream stream = response.GetResponseStream())
            using (StreamReader reader = new StreamReader(stream, Encoding.UTF8, true))
                return reader.ReadToEnd();
        }

        public void Download(Uri uri, string targetPath)
        {
            if (String.IsNullOrWhiteSpace(targetPath)) throw new ArgumentException("targetPath");
            if (File.Exists(targetPath)) throw new IOException("Update target already exists.");
            try
            {
                using (HttpWebResponse response = Open(uri))
                using (Stream input = response.GetResponseStream())
                using (FileStream output = new FileStream(targetPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    input.CopyTo(output);
                    output.Flush(true);
                }
            }
            catch
            {
                try { if (File.Exists(targetPath)) File.Delete(targetPath); } catch { }
                throw;
            }
        }

        private static HttpWebResponse Open(Uri initial)
        {
            Uri current = UpdateManifestParser.RequireHttpsUri(initial == null ? null : initial.AbsoluteUri, "request URL");
            for (int redirect = 0; redirect <= MaxRedirects; redirect++)
            {
                HttpWebRequest request = (HttpWebRequest)WebRequest.Create(current);
                request.Method = "GET";
                request.AllowAutoRedirect = false;
                request.Timeout = 30000;
                request.ReadWriteTimeout = 30000;
                request.UserAgent = "DDOptimizer-Manager/" + Constants.Version;
                request.Accept = "application/vnd.github+json, application/json, application/octet-stream;q=0.9, */*;q=0.1";
                HttpWebResponse response = (HttpWebResponse)request.GetResponse();
                int code = (int)response.StatusCode;
                if (code >= 200 && code <= 299) return response;
                if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308)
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
                throw new WebException("Update server returned HTTP " + code + ".");
            }
            throw new WebException("Too many HTTPS redirects.");
        }
    }

    internal static class UpdateClient
    {
        internal static UpdateCheckResult Check(IUpdateSource source, IUpdateTransport transport, string currentVersion, string installerVersion)
        {
            if (source == null || transport == null) throw new ArgumentNullException();
            if (!source.RequiresExplicitRequest) throw new InvalidOperationException("Update source must require an explicit request.");

            string manifestJson;
            var github = source as GitHubReleaseUpdateSource;
            if (github != null)
            {
                string releaseJson = transport.GetString(source.MetadataUri);
                Uri manifestUri = GitHubReleaseParser.ResolveManifestUri(releaseJson, github);
                manifestJson = transport.GetString(manifestUri);
            }
            else
            {
                manifestJson = transport.GetString(source.MetadataUri);
            }

            UpdateManifest manifest = UpdateManifestParser.Parse(manifestJson);
            SemanticVersion current = SemanticVersion.Parse(currentVersion, "Current version");
            SemanticVersion remote = SemanticVersion.Parse(manifest.Version, "Remote version");
            SemanticVersion manager = SemanticVersion.Parse(installerVersion, "Installer version");

            if (remote.IsPrerelease && (github == null || !github.PrereleaseOptIn))
                return new UpdateCheckResult { State = UpdateCheckState.UpToDate, Manifest = manifest, Message = "Предварительная версия не предлагается без явного opt-in." };
            if (remote.CompareTo(current) <= 0)
                return new UpdateCheckResult { State = UpdateCheckState.UpToDate, Manifest = manifest, Message = "Установлена актуальная версия." };

            if (!String.IsNullOrEmpty(manifest.MinimumInstallerVersion))
            {
                SemanticVersion minimum = SemanticVersion.Parse(manifest.MinimumInstallerVersion, "Minimum installer version");
                if (manager.CompareTo(minimum) < 0)
                    return new UpdateCheckResult
                    {
                        State = UpdateCheckState.InstallerTooOld,
                        Manifest = manifest,
                        Message = "Доступна версия " + manifest.Version + ", но для безопасного обновления нужен менеджер не ниже " + manifest.MinimumInstallerVersion + "."
                    };
            }

            return new UpdateCheckResult
            {
                State = UpdateCheckState.Available,
                Manifest = manifest,
                Message = "Доступна DDOptimizer " + manifest.Version + "."
            };
        }

        internal static string DownloadVerified(UpdateManifest manifest, IUpdateTransport transport, string directory)
        {
            if (manifest == null || transport == null) throw new ArgumentNullException();
            if (String.IsNullOrWhiteSpace(directory)) throw new ArgumentException("directory");
            Directory.CreateDirectory(directory);
            string package = Path.Combine(directory, "DDOptimizer-update-" + Guid.NewGuid().ToString("N") + ".zip");
            try
            {
                transport.Download(manifest.PackageUri, package);
                if (!UpdateManifestParser.VerifyPackageFile(package, manifest))
                    throw new InvalidDataException("Downloaded update package SHA256 does not match the manifest.");
                return package;
            }
            catch
            {
                try { if (File.Exists(package)) File.Delete(package); } catch { }
                throw;
            }
        }
    }
}
