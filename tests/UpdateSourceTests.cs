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
            byte[] package = Encoding.UTF8.GetBytes("ddoptimizer-update-fixture");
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
            ExpectInvalid(delegate { new DirectUrlUpdateSource("https://user:secret@downloads.example/manifest.json"); }, "reject-direct-userinfo");
            ExpectInvalid(delegate { UpdateManifestParser.Parse(Manifest("0.2.2", "http://downloads.example/x.zip", hash, null, null)); }, "reject-package-http");
            ExpectInvalid(delegate { UpdateManifestParser.Parse(Manifest("bad", packageUrl, hash, null, null)); }, "reject-malformed-version");
            ExpectInvalid(delegate { UpdateManifestParser.Parse("{not-json"); }, "reject-malformed-json");
            ExpectInvalid(delegate { UpdateManifestParser.Parse("{\"version\":\"0.2.2\",\"packageUrl\":\"https://downloads.example/x.zip\"}"); }, "reject-missing-hash");

            SemanticVersion vNew = SemanticVersion.Parse("0.2.2", "test");
            SemanticVersion vCur = SemanticVersion.Parse("0.2.1", "test");
            SemanticVersion vOld = SemanticVersion.Parse("0.2.0", "test");
            SemanticVersion vPre = SemanticVersion.Parse("0.2.2-beta.1", "test");
            Need(vNew.CompareTo(vCur) > 0, "semver-newer");
            Need(SemanticVersion.Parse("0.2.10", "test").CompareTo(SemanticVersion.Parse("0.2.9", "test")) > 0, "semver-numeric-components");
            Need(vCur.CompareTo(SemanticVersion.Parse("0.2.1", "test")) == 0, "semver-equal");
            Need(vOld.CompareTo(vCur) < 0, "semver-older");
            Need(vPre.IsPrerelease, "semver-prerelease");

            string release = GitHubRelease(false, manifestUrl);
            Need(GitHubReleaseParser.SelectManifestUri(release, "ddoptimizer-update.json", false).AbsoluteUri == manifestUrl, "github-exact-asset");
            ExpectInvalid(delegate { GitHubReleaseParser.SelectManifestUri(GitHubRelease(false), "ddoptimizer-update.json", false); }, "github-missing-asset");
            ExpectInvalid(delegate { GitHubReleaseParser.SelectManifestUri(GitHubRelease(false, manifestUrl, manifestUrl), "ddoptimizer-update.json", false); }, "github-duplicate-asset");
            ExpectInvalid(delegate { GitHubReleaseParser.SelectManifestUri(GitHubRelease(true, manifestUrl), "ddoptimizer-update.json", false); }, "github-stable-reject-prerelease");
            Need(GitHubReleaseParser.SelectManifestUri(GitHubRelease(true, manifestUrl), "ddoptimizer-update.json", true).AbsoluteUri == manifestUrl, "github-optin-prerelease");

            FakeTransport directTransport = new FakeTransport();
            directTransport.Text[manifestUrl] = json;
            directTransport.Files[packageUrl] = package;
            UpdateCheckResult available = UpdateClient.Check(direct, directTransport, "0.2.1", "0.2.1");
            Need(available.State == UpdateCheckState.Available && available.Manifest.Version == "0.2.2", "direct-newer");
            Need(directTransport.Requests.Count == 1 && directTransport.Requests[0] == "GET " + manifestUrl, "direct-check-only-network");

            directTransport.Text[manifestUrl] = Manifest("0.2.1", packageUrl, hash, null, null);
            Need(UpdateClient.Check(direct, directTransport, "0.2.1", "0.2.1").State == UpdateCheckState.NoUpdate, "same-no-update");
            directTransport.Text[manifestUrl] = Manifest("0.2.0", packageUrl, hash, null, null);
            Need(UpdateClient.Check(direct, directTransport, "0.2.1", "0.2.1").State == UpdateCheckState.NoUpdate, "older-no-update");
            directTransport.Text[manifestUrl] = Manifest("0.2.2-beta.1", packageUrl, hash, null, null);
            Need(UpdateClient.Check(direct, directTransport, "0.2.1", "0.2.1").State == UpdateCheckState.NoUpdate, "prerelease-no-stable-update");
            directTransport.Text[manifestUrl] = Manifest("0.2.2", packageUrl, hash, "0.3.0", null);
            Need(UpdateClient.Check(direct, directTransport, "0.2.1", "0.2.1").State == UpdateCheckState.InstallerTooOld, "minimum-installer-enforced");

            FakeTransport ghTransport = new FakeTransport();
            ghTransport.Text[gh.MetadataUri.AbsoluteUri] = release;
            ghTransport.Text[manifestUrl] = json;
            UpdateCheckResult ghAvailable = UpdateClient.Check(gh, ghTransport, "0.2.1", "0.2.1");
            Need(ghAvailable.State == UpdateCheckState.Available, "github-newer");
            Need(ghTransport.Requests.Count == 2 &&
                ghTransport.Requests[0] == "GET " + gh.MetadataUri.AbsoluteUri &&
                ghTransport.Requests[1] == "GET " + manifestUrl, "github-request-sequence");

            string previousStateDir = Path.Combine(Path.GetTempPath(), "ddoptimizer-update-previous-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(previousStateDir);
            string previousState = Path.Combine(previousStateDir, "installed-state.bin");
            File.WriteAllBytes(previousState, Encoding.ASCII.GetBytes("working-version"));
            string previousHash = Sha256(File.ReadAllBytes(previousState));
            try
            {
                FakeTransport networkFail = new FakeTransport();
                networkFail.FailNetwork = true;
                bool failed = false;
                try { UpdateClient.Check(direct, networkFail, "0.2.1", "0.2.1"); }
                catch (InvalidOperationException) { failed = true; }
                Need(failed, "network-failure-propagated");
                Need(Sha256(File.ReadAllBytes(previousState)) == previousHash, "network-failure-preserves-previous-state");
            }
            finally
            {
                try { Directory.Delete(previousStateDir, true); } catch { }
            }

            directTransport.Text[manifestUrl] = json;
            available = UpdateClient.Check(direct, directTransport, "0.2.1", "0.2.1");
            temp = Path.Combine(Path.GetTempPath(), "DDOptimizer-update-download-test-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temp);
            string downloaded = UpdateClient.DownloadVerified(available.Manifest, directTransport, temp);
            Need(File.Exists(downloaded), "download-package");
            Need(UpdateManifestParser.VerifyPackageFile(downloaded, available.Manifest), "verify-package");

            byte[] tampered = Encoding.UTF8.GetBytes("tampered-update-fixture");
            FakeTransport tamperTransport = new FakeTransport();
            tamperTransport.Files[packageUrl] = tampered;
            string preservedDir = Path.Combine(Path.GetTempPath(), "ddoptimizer-update-preserved-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(preservedDir);
            string preserved = Path.Combine(preservedDir, "installed-state.bin");
            File.WriteAllBytes(preserved, Encoding.ASCII.GetBytes("previous-version"));
            string preservedHash = Sha256(File.ReadAllBytes(preserved));
            bool tamperRejected = false;
            try { UpdateClient.DownloadVerified(available.Manifest, tamperTransport, temp); }
            catch (InvalidDataException) { tamperRejected = true; }
            Need(tamperRejected, "reject-tamper-before-setup");
            Need(Sha256(File.ReadAllBytes(preserved)) == preservedHash, "tamper-preserves-previous-state");
            try { Directory.Delete(preservedDir, true); } catch { }

            string packageRoot = Path.Combine(Path.GetTempPath(), "ddoptimizer-update-package-test-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(packageRoot);
            try
            {
                string goodZip = Path.Combine(packageRoot, "good.zip");
                using (ZipArchive archive = ZipFile.Open(goodZip, ZipArchiveMode.Create))
                {
                    ZipArchiveEntry setupEntry = archive.CreateEntry("DDOptimizer-Setup.exe");
                    using (StreamWriter writer = new StreamWriter(setupEntry.Open())) writer.Write("setup");
                    ZipArchiveEntry readmeEntry = archive.CreateEntry("README.txt");
                    using (StreamWriter writer = new StreamWriter(readmeEntry.Open())) writer.Write("readme");
                }
                string extractRoot = Path.Combine(packageRoot, "good");
                Directory.CreateDirectory(extractRoot);
                string setupPath = UpdatePackage.ExtractVerifiedPackage(goodZip, extractRoot);
                Need(File.Exists(setupPath) && String.Equals(Path.GetFileName(setupPath), "DDOptimizer-Setup.exe", StringComparison.OrdinalIgnoreCase), "package-shape");

                string badZip = Path.Combine(packageRoot, "missing.zip");
                using (ZipArchive archive = ZipFile.Open(badZip, ZipArchiveMode.Create))
                {
                    ZipArchiveEntry readmeEntry = archive.CreateEntry("README.txt");
                    using (StreamWriter writer = new StreamWriter(readmeEntry.Open())) writer.Write("readme");
                }
                bool missingSetupRejected = false;
                try
                {
                    string badRoot = Path.Combine(packageRoot, "missing");
                    Directory.CreateDirectory(badRoot);
                    UpdatePackage.ExtractVerifiedPackage(badZip, badRoot);
                }
                catch (InvalidDataException) { missingSetupRejected = true; }
                Need(missingSetupRejected, "reject-package-without-setup");

                string unsafeZip = Path.Combine(packageRoot, "unsafe.zip");
                using (ZipArchive archive = ZipFile.Open(unsafeZip, ZipArchiveMode.Create))
                {
                    ZipArchiveEntry unsafeEntry = archive.CreateEntry("../DDOptimizer-Setup.exe");
                    using (StreamWriter writer = new StreamWriter(unsafeEntry.Open())) writer.Write("setup");
                }
                bool unsafeRejected = false;
                try
                {
                    string unsafeRoot = Path.Combine(packageRoot, "unsafe");
                    Directory.CreateDirectory(unsafeRoot);
                    UpdatePackage.ExtractVerifiedPackage(unsafeZip, unsafeRoot);
                }
                catch (InvalidDataException) { unsafeRejected = true; }
                Need(unsafeRejected, "reject-zip-slip");

                string handoff = UpdateHandoff.BuildArguments(@"C:\Games\Dynamic Dungeons Editor", 42, Path.Combine(Path.GetTempPath(), "DDOptimizer-Update-test"));
                Need(handoff.IndexOf("/apply-update", StringComparison.Ordinal) >= 0 &&
                    handoff.IndexOf(@"C:\Games\Dynamic Dungeons Editor", StringComparison.Ordinal) >= 0 &&
                    handoff.IndexOf("/wait-manager-pid 42", StringComparison.Ordinal) >= 0 &&
                    handoff.IndexOf("/update-temp", StringComparison.Ordinal) >= 0, "handoff-preserves-root-and-single-writer");
            }
            finally
            {
                try { if (Directory.Exists(packageRoot)) Directory.Delete(packageRoot, true); } catch { }
            }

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
            if (temp != null)
            {
                try { if (Directory.Exists(temp)) Directory.Delete(temp, true); } catch { }
            }
        }
    }
}
