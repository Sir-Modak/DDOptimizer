using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using DDOptimizerSetup;

internal static class UpdateSourceTests
{
    private sealed class FakeTransport : IUpdateTransport
    {
        internal readonly Dictionary<string, string> Text = new Dictionary<string, string>(StringComparer.Ordinal);
        internal readonly Dictionary<string, byte[]> Files = new Dictionary<string, byte[]>(StringComparer.Ordinal);
        internal readonly List<string> Requests = new List<string>();
        internal bool FailNetwork;

        public string GetString(Uri uri)
        {
            Requests.Add("GET " + uri.AbsoluteUri);
            if (FailNetwork) throw new InvalidOperationException("network-failure");
            string value;
            if (!Text.TryGetValue(uri.AbsoluteUri, out value)) throw new InvalidOperationException("missing-text");
            return value;
        }

        public void Download(Uri uri, string targetPath)
        {
            Requests.Add("DOWNLOAD " + uri.AbsoluteUri);
            if (FailNetwork) throw new InvalidOperationException("network-failure");
            byte[] value;
            if (!Files.TryGetValue(uri.AbsoluteUri, out value)) throw new InvalidOperationException("missing-file");
            File.WriteAllBytes(targetPath, value);
        }
    }

    private static void Need(bool condition, string name)
    {
        if (!condition) throw new Exception(name);
    }

    private static string Sha256(byte[] bytes)
    {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "");
    }

    private static byte[] PackageBytes(bool includeSetup)
    {
        using (MemoryStream stream = new MemoryStream())
        {
            using (ZipArchive archive = new ZipArchive(stream, ZipArchiveMode.Create, true))
            {
                if (includeSetup)
                {
                    ZipArchiveEntry setup = archive.CreateEntry("DDOptimizer-Setup.exe");
                    using (Stream output = setup.Open())
                    {
                        byte[] bytes = Encoding.ASCII.GetBytes("fixture-setup");
                        output.Write(bytes, 0, bytes.Length);
                    }
                }
                ZipArchiveEntry readme = archive.CreateEntry("README.txt");
                using (Stream output = readme.Open())
                {
                    byte[] bytes = Encoding.UTF8.GetBytes("fixture");
                    output.Write(bytes, 0, bytes.Length);
                }
            }
            return stream.ToArray();
        }
    }

    private static string Manifest(string version, string packageUrl, string hash, string minimum, string extra)
    {
        return "{\"version\":\"" + version + "\",\"packageUrl\":\"" + packageUrl +
            "\",\"packageSHA256\":\"" + hash + "\"" +
            (minimum == null ? "" : ",\"minimumInstallerVersion\":\"" + minimum + "\"") +
            (extra == null ? "" : "," + extra) + "}";
    }

    private static string GitHubRelease(bool prerelease, params string[] assetUrls)
    {
        StringBuilder assets = new StringBuilder();
        for (int i = 0; i < assetUrls.Length; i++)
        {
            if (i > 0) assets.Append(',');
            assets.Append("{\"name\":\"ddoptimizer-update.json\",\"browser_download_url\":\"")
                .Append(assetUrls[i]).Append("\"}");
        }
        return "{\"draft\":false,\"prerelease\":" + (prerelease ? "true" : "false") +
            ",\"assets\":[" + assets.ToString() + "]}";
    }

    private static void ExpectInvalid(Action action, string name)
    {
        bool bad = false;
        try { action(); }
        catch (InvalidDataException) { bad = true; }
        Need(bad, name);
    }

    public static int Main()
    {
        string temp = null;
        try
        {
            byte[] package = PackageBytes(true);
            string hash = Sha256(package);
            string packageUrl = "https://downloads.example/DDOptimizer-0.2.2.zip";
            string manifestUrl = "https://downloads.example/ddoptimizer-update.json";
            string json = Manifest("0.2.2", packageUrl, hash, "0.2.1",
                "\"recommendedInstallerVersion\":\"0.2.2\",\"releaseNotes\":\"https://downloads.example/notes\",\"futureField\":\"ignored\"");

            UpdateManifest m = UpdateManifestParser.Parse(json);
            Need(m.Version == "0.2.2", "version");
            Need(m.PackageUri.Scheme == "https", "package-uri");
            Need(m.PackageSHA256 == hash, "hash");
            Need(m.MinimumInstallerVersion == "0.2.1" && m.RecommendedInstallerVersion == "0.2.2", "installer-versions");
            Need(m.ReleaseNotesUri.AbsoluteUri == "https://downloads.example/notes", "release-notes");

            IUpdateSource gh = new GitHubReleaseUpdateSource(false);
            IUpdateSource pre = new GitHubReleaseUpdateSource(true);
            IUpdateSource direct = new DirectUrlUpdateSource(manifestUrl);
            Need(gh.Kind == "github-releases" && gh.MetadataUri.AbsoluteUri.EndsWith("/releases/latest"), "github-latest");
            Need(pre.MetadataUri.AbsoluteUri.EndsWith("/releases") && pre.PrereleaseOptIn, "github-prerelease-optin-model");
            Need(direct.Kind == "direct-url" && direct.ManifestAssetName == null, "direct");
            Need(gh.RequiresExplicitRequest && direct.RequiresExplicitRequest, "explicit");

            ExpectInvalid(delegate { new DirectUrlUpdateSource("http://downloads.example/manifest.json"); }, "reject-direct-http");
            ExpectInvalid(delegate { new DirectUrlUpdateSource("file:///x"); }, "reject-direct-file");
            ExpectInvalid(delegate { UpdateManifestParser.Parse(Manifest("0.2.2", "http://downloads.example/x.zip", hash, null, null)); }, "reject-package-http");
            ExpectInvalid(delegate { UpdateManifestParser.Parse(Manifest("bad", packageUrl, hash, null, null)); }, "reject-malformed-version");
            ExpectInvalid(delegate { UpdateManifestParser.Parse("{\"version\":\"0.2.2\",\"packageUrl\":\"https://downloads.example/x.zip\"}"); }, "reject-missing-hash");

            Need(new SemanticVersionTest("0.2.2").Compare("0.2.1") > 0, "semver-newer");
            Need(new SemanticVersionTest("0.2.1").Compare("0.2.1") == 0, "semver-equal");
            Need(new SemanticVersionTest("0.2.0").Compare("0.2.1") < 0, "semver-older");
            Need(new SemanticVersionTest("0.2.2-beta.1").IsPrerelease, "semver-prerelease");

            string release = GitHubRelease(false, manifestUrl);
            Need(GitHubReleaseParser.SelectManifestUri(release, "ddoptimizer-update.json", false).AbsoluteUri == manifestUrl, "github-exact-asset");
            ExpectInvalid(delegate { GitHubReleaseParser.SelectManifestUri(GitHubRelease(false), "ddoptimizer-update.json", false); }, "github-missing-asset");
            ExpectInvalid(delegate { GitHubReleaseParser.SelectManifestUri(GitHubRelease(false, manifestUrl, manifestUrl), "ddoptimizer-update.json", false); }, "github-duplicate-asset");
            ExpectInvalid(delegate { GitHubReleaseParser.SelectManifestUri(GitHubRelease(true, manifestUrl), "ddoptimizer-update.json", false); }, "github-stable-reject-prerelease");
            Need(GitHubReleaseParser.SelectManifestUri(GitHubRelease(true, manifestUrl), "ddoptimizer-update.json", true).AbsoluteUri == manifestUrl, "github-optin-prerelease");

            FakeTransport directTransport = new FakeTransport();
            directTransport.Text[manifestUrl] = json;
            directTransport.Files[packageUrl] = package;
            UpdateClient directClient = new UpdateClient(directTransport);
            UpdateCheckResult available = directClient.Check(direct, "0.2.1", "0.2.1");
            Need(available.Status == UpdateCheckStatus.Available && available.Manifest.Version == "0.2.2", "direct-newer");
            Need(directTransport.Requests.Count == 1 && directTransport.Requests[0] == "GET " + manifestUrl, "direct-check-only-network");

            directTransport.Text[manifestUrl] = Manifest("0.2.1", packageUrl, hash, null, null);
            Need(directClient.Check(direct, "0.2.1", "0.2.1").Status == UpdateCheckStatus.NoUpdate, "same-no-update");
            directTransport.Text[manifestUrl] = Manifest("0.2.0", packageUrl, hash, null, null);
            Need(directClient.Check(direct, "0.2.1", "0.2.1").Status == UpdateCheckStatus.NoUpdate, "older-no-update");
            directTransport.Text[manifestUrl] = Manifest("0.2.2-beta.1", packageUrl, hash, null, null);
            Need(directClient.Check(direct, "0.2.1", "0.2.1").Status == UpdateCheckStatus.NoUpdate, "prerelease-no-stable-update");
            directTransport.Text[manifestUrl] = Manifest("0.2.2", packageUrl, hash, "0.3.0", null);
            Need(directClient.Check(direct, "0.2.1", "0.2.1").Status == UpdateCheckStatus.InstallerTooOld, "minimum-installer-enforced");

            FakeTransport ghTransport = new FakeTransport();
            ghTransport.Text[gh.MetadataUri.AbsoluteUri] = release;
            ghTransport.Text[manifestUrl] = json;
            UpdateCheckResult ghAvailable = new UpdateClient(ghTransport).Check(gh, "0.2.1", "0.2.1");
            Need(ghAvailable.Status == UpdateCheckStatus.Available, "github-newer");
            Need(ghTransport.Requests.Count == 2 &&
                ghTransport.Requests[0] == "GET " + gh.MetadataUri.AbsoluteUri &&
                ghTransport.Requests[1] == "GET " + manifestUrl, "github-request-sequence");

            FakeTransport networkFail = new FakeTransport();
            networkFail.FailNetwork = true;
            bool failed = false;
            try { new UpdateClient(networkFail).Check(direct, "0.2.1", "0.2.1"); }
            catch (InvalidOperationException) { failed = true; }
            Need(failed, "network-failure-propagated");

            directTransport.Text[manifestUrl] = json;
            available = directClient.Check(direct, "0.2.1", "0.2.1");
            temp = Path.Combine(Path.GetTempPath(), "ddoptimizer-update-test-" + Guid.NewGuid().ToString("N"));
            PreparedUpdate prepared = directClient.DownloadAndPrepare(available);
            try
            {
                Need(File.Exists(prepared.PackagePath), "download-package");
                Need(File.Exists(prepared.SetupPath), "extract-setup");
                Need(UpdateManifestParser.VerifyPackageFile(prepared.PackagePath, available.Manifest), "verify-package");
                string args = UpdateHandoff.BuildArguments(@"C:\Games\Dynamic Dungeons Editor", 1234, prepared.TempDirectory);
                Need(args.IndexOf("/apply-update", StringComparison.Ordinal) >= 0 &&
                    args.IndexOf(@"C:\Games\Dynamic Dungeons Editor", StringComparison.Ordinal) >= 0 &&
                    args.IndexOf("/wait-manager-pid 1234", StringComparison.Ordinal) >= 0, "handoff-root");
            }
            finally
            {
                UpdatePackage.TryDeleteTree(prepared.TempDirectory);
            }

            byte[] tampered = (byte[])package.Clone();
            tampered[tampered.Length - 1] ^= 0x5A;
            FakeTransport tamperTransport = new FakeTransport();
            tamperTransport.Text[manifestUrl] = json;
            tamperTransport.Files[packageUrl] = tampered;
            UpdateCheckResult tamperCheck = new UpdateClient(tamperTransport).Check(direct, "0.2.1", "0.2.1");
            bool tamperRejected = false;
            try { new UpdateClient(tamperTransport).DownloadAndPrepare(tamperCheck); }
            catch (InvalidDataException) { tamperRejected = true; }
            Need(tamperRejected, "reject-tamper-before-setup");

            byte[] missingSetup = PackageBytes(false);
            string missingHash = Sha256(missingSetup);
            FakeTransport missingTransport = new FakeTransport();
            missingTransport.Text[manifestUrl] = Manifest("0.2.2", packageUrl, missingHash, null, null);
            missingTransport.Files[packageUrl] = missingSetup;
            UpdateCheckResult missingCheck = new UpdateClient(missingTransport).Check(direct, "0.2.1", "0.2.1");
            bool missingRejected = false;
            try { new UpdateClient(missingTransport).DownloadAndPrepare(missingCheck); }
            catch (InvalidDataException) { missingRejected = true; }
            Need(missingRejected, "reject-package-without-setup");

            Need(UpdateManifestParser.SelfTest(), "selftest");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.ToString());
            return 1;
        }
        finally
        {
            if (temp != null) UpdatePackage.TryDeleteTree(temp);
        }
    }

    private sealed class SemanticVersionTest
    {
        private readonly SemanticVersion value;
        internal SemanticVersionTest(string text) { value = SemanticVersion.Parse(text, "test"); }
        internal bool IsPrerelease { get { return value.IsPrerelease; } }
        internal int Compare(string other) { return value.CompareTo(SemanticVersion.Parse(other, "test")); }
    }
}
