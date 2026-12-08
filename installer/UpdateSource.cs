using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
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
    }

    internal sealed class DirectUrlUpdateSource : IUpdateSource
    {
        private readonly Uri manifestUri;

        internal DirectUrlUpdateSource(string manifestUrl)
        {
            manifestUri = UpdateManifestParser.RequireHttpUri(manifestUrl, "manifest URL");
        }

        public string Kind { get { return "direct-url"; } }
        public Uri MetadataUri { get { return manifestUri; } }
        public string ManifestAssetName { get { return null; } }
        public bool RequiresExplicitRequest { get { return true; } }
    }

    internal static class UpdateManifestParser
    {
        private static readonly Regex VersionPattern = new Regex(@"^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.-]+)?$", RegexOptions.CultureInvariant);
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
            if (!VersionPattern.IsMatch(version)) throw new InvalidDataException("Update manifest version is invalid.");
            string sha = RequiredString(map, "packageSHA256");
            if (!HashPattern.IsMatch(sha)) throw new InvalidDataException("Update package SHA256 is invalid.");

            var result = new UpdateManifest();
            result.Version = version;
            result.PackageUri = RequireHttpUri(RequiredString(map, "packageUrl"), "package URL");
            result.PackageSHA256 = sha.ToUpperInvariant();
            result.MinimumInstallerVersion = OptionalVersion(map, "minimumInstallerVersion");
            result.RecommendedInstallerVersion = OptionalVersion(map, "recommendedInstallerVersion");
            string notes = OptionalString(map, "releaseNotes");
            result.ReleaseNotesUri = String.IsNullOrEmpty(notes) ? null : RequireHttpUri(notes, "release notes URL");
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

        internal static Uri RequireHttpUri(string value, string label)
        {
            Uri uri;
            if (!Uri.TryCreate(value, UriKind.Absolute, out uri) ||
                !(String.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase) ||
                  String.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)))
                throw new InvalidDataException("Update " + label + " must be an absolute HTTP(S) URL.");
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
            if (!VersionPattern.IsMatch(value)) throw new InvalidDataException("Update installer version is invalid: " + key + ".");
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
                github.MetadataUri.Host == "api.github.com" && direct.MetadataUri.Host == "example.invalid";
        }
    }
}
