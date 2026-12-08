using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using DDOptimizerSetup;

internal static class UpdateSourceTests
{
    private sealed class FakeTransport : IUpdateTransport
    {
        internal readonly Dictionary<string, string> Text = new Dictionary<string, string>(StringComparer.Ordinal);
        internal byte[] Package;
        internal bool ThrowDownload;
        internal int Calls;

        public string GetString(Uri uri)
        {
            Calls++;
            string value;
            if (!Text.TryGetValue(uri.AbsoluteUri, out value)) throw new IOException("fixture-missing-" + uri.AbsoluteUri);
            return value;
        }

        public void Download(Uri uri, string targetPath)
        {
            Calls++;
            if (ThrowDownload) throw new IOException("fixture-download-failure");
            if (Package == null) throw new IOException("fixture-package-missing");
            File.WriteAllBytes(targetPath, Package);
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

    private static bool Reject(Action action)
    {
        try { action(); return false; }
        catch (InvalidDataException) { return true; }
    }

    private static string Manifest(string version, string hash, string minimum)
    {
        return "{\"version\":\"" + version + "\",\"packageUrl\":\"https://downloads.example/DDOptimizer-" + version +
            ".zip\",\"packageSHA256\":\"" + hash + "\"" +
            (minimum == null ? "" : ",\"minimumInstallerVersion\":\"" + minimum + "\"") +
            ",\"recommendedInstallerVersion\":\"0.2.2\",\"releaseNotes\":\"https://downloads.example/notes\",\"future\":{\"ok\":true}}";
    }

    private static string Release(string manifestUrl, bool draft, bool prerelease, int manifestCount)
    {
        string assets = "";
        for (int i = 0; i < manifestCount; i++)
        {
            if (i > 0) assets += ",";
            assets += "{\"name\":\"ddoptimizer-update.json\",\"browser_download_url\":\"" + manifestUrl + "\"}";
        }
        if (manifestCount == 0)
            assets = "{\"name\":\"other.zip\",\"browser_download_url\":\"https://downloads.example/other.zip\"}";
        return "{\"draft\":" + (draft ? "true" : "false") + ",\"prerelease\":" + (prerelease ? "true" : "false") + ",\"assets\":[" + assets + "]}";
    }

    public static int Main()
    {
        try
        {
            byte[] package = Encoding.UTF8.GetBytes("ddoptimizer-update-fixture");
            string hash = Sha256(package);

            UpdateManifest parsed = UpdateManifestParser.Parse(Manifest("0.2.2", hash, "0.2.1"));
            Need(parsed.Version == "0.2.2", "manifest-version");
            Need(parsed.PackageUri.Scheme == "https", "manifest-https");
            Need(parsed.PackageSHA256 == hash, "manifest-hash");
            Need(parsed.MinimumInstallerVersion == "0.2.1", "manifest-minimum");
            Need(parsed.RecommendedInstallerVersion == "0.2.2", "manifest-recommended");
            Need(parsed.ReleaseNotesUri.Scheme == "https", "manifest-notes");

            Need(Reject(delegate { new DirectUrlUpdateSource("http://downloads.example/update.json"); }), "direct-http-reject");
            Need(Reject(delegate { new DirectUrlUpdateSource("file:///C:/update.json"); }), "direct-file-reject");
            Need(Reject(delegate { UpdateManifestParser.Parse(Manifest("0.2.2", hash, null).Replace("https://downloads.example/DDOptimizer-0.2.2.zip", "http://downloads.example/x.zip")); }), "package-http-reject");
            Need(Reject(delegate { UpdateManifestParser.Parse("{\"version\":\"bad\",\"packageUrl\":\"https://downloads.example/x.zip\",\"packageSHA256\":\"" + hash + "\"}"); }), "version-malformed-reject");

            Need(SemanticVersion.Parse("0.2.10", "v").CompareTo(SemanticVersion.Parse("0.2.9", "v")) > 0, "numeric-version-compare");
            Need(SemanticVersion.Parse("1.0.0", "v").CompareTo(SemanticVersion.Parse("1.0.0-beta.1", "v")) > 0, "stable-after-prerelease");

            var github = new GitHubReleaseUpdateSource(false);
            var transport = new FakeTransport();
            string manifestUri = "https://downloads.example/ddoptimizer-update.json";
            transport.Text[github.MetadataUri.AbsoluteUri] = Release(manifestUri, false, false, 1);
            transport.Text[manifestUri] = Manifest("0.2.2", hash, "0.2.1");
            Need(transport.Calls == 0, "no-network-before-explicit-check");
            UpdateCheckResult available = UpdateClient.Check(github, transport, "0.2.1", "0.2.1");
            Need(available.State == UpdateCheckState.Available && available.Manifest.Version == "0.2.2", "github-newer");
            Need(transport.Calls == 2, "github-two-gets");

            var sameTransport = new FakeTransport();
            var direct = new DirectUrlUpdateSource("https://downloads.example/direct.json");
            sameTransport.Text[direct.MetadataUri.AbsoluteUri] = Manifest("0.2.1", hash, null);
            Need(UpdateClient.Check(direct, sameTransport, "0.2.1", "0.2.1").State == UpdateCheckState.UpToDate, "same-version");
            sameTransport.Text[direct.MetadataUri.AbsoluteUri] = Manifest("0.2.0", hash, null);
            Need(UpdateClient.Check(direct, sameTransport, "0.2.1", "0.2.1").State == UpdateCheckState.UpToDate, "older-version");
            sameTransport.Text[direct.MetadataUri.AbsoluteUri] = Manifest("0.2.2-beta.1", hash, null);
            Need(UpdateClient.Check(direct, sameTransport, "0.2.1", "0.2.1").State == UpdateCheckState.UpToDate, "direct-prerelease-not-offered");

            sameTransport.Text[direct.MetadataUri.AbsoluteUri] = Manifest("0.2.2", hash, "0.3.0");
            UpdateCheckResult blocked = UpdateClient.Check(direct, sameTransport, "0.2.1", "0.2.1");
            Need(blocked.State == UpdateCheckState.InstallerTooOld, "minimum-installer-enforced");

            Need(Reject(delegate { GitHubReleaseParser.ResolveManifestUri(Release(manifestUri, false, false, 0), github); }), "github-manifest-missing");
            Need(Reject(delegate { GitHubReleaseParser.ResolveManifestUri(Release(manifestUri, false, false, 2), github); }), "github-manifest-duplicate");
            Need(Reject(delegate { GitHubReleaseParser.ResolveManifestUri(Release(manifestUri, true, false, 1), github); }), "github-draft-reject");
            Need(Reject(delegate { GitHubReleaseParser.ResolveManifestUri(Release(manifestUri, false, true, 1), github); }), "github-prerelease-default-reject");
            var prerelease = new GitHubReleaseUpdateSource(true);
            Need(GitHubReleaseParser.ResolveManifestUri("[" + Release(manifestUri, false, true, 1) + "]", prerelease).AbsoluteUri == manifestUri, "github-prerelease-optin");

            string temp = Path.Combine(Path.GetTempPath(), "ddoptimizer-update-test-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temp);
            try
            {
                var download = new FakeTransport { Package = package };
                string downloaded = UpdateClient.DownloadVerified(parsed, download, temp);
                Need(File.Exists(downloaded) && UpdateManifestParser.VerifyPackageFile(downloaded, parsed), "download-hash-pass");

                var tamper = new FakeTransport { Package = Encoding.UTF8.GetBytes("tampered") };
                bool rejected = false;
                try { UpdateClient.DownloadVerified(parsed, tamper, temp); }
                catch (InvalidDataException) { rejected = true; }
                Need(rejected, "download-tamper-reject");

                var broken = new FakeTransport { Package = package, ThrowDownload = true };
                bool networkFailed = false;
                try { UpdateClient.DownloadVerified(parsed, broken, temp); }
                catch (IOException) { networkFailed = true; }
                Need(networkFailed, "download-network-failure");
            }
            finally
            {
                try { Directory.Delete(temp, true); } catch { }
            }

            Need(UpdateManifestParser.SelfTest(), "selftest");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.ToString());
            return 1;
        }
    }
}
