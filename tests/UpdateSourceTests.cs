using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using DDOptimizerSetup;

internal static class UpdateSourceTests
{
    private static void Need(bool condition, string name)
    {
        if (!condition) throw new Exception(name);
    }

    private static string Sha256(byte[] bytes)
    {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "");
    }

    public static int Main()
    {
        try
        {
            byte[] package = Encoding.UTF8.GetBytes("ddoptimizer-update-fixture");
            string hash = Sha256(package);
            string json = "{\"version\":\"0.2.2\",\"packageUrl\":\"https://downloads.example/DDOptimizer-0.2.2.zip\",\"packageSHA256\":\"" + hash +
                "\",\"minimumInstallerVersion\":\"0.2.1\",\"recommendedInstallerVersion\":\"0.2.2\",\"releaseNotes\":\"https://downloads.example/notes\"}";
            UpdateManifest m = UpdateManifestParser.Parse(json);
            Need(m.Version == "0.2.2", "version");
            Need(m.PackageUri.Scheme == "https", "package-uri");
            Need(m.PackageSHA256 == hash, "hash");
            Need(m.MinimumInstallerVersion == "0.2.1" && m.RecommendedInstallerVersion == "0.2.2", "installer-versions");

            IUpdateSource gh = new GitHubReleaseUpdateSource(false);
            IUpdateSource pre = new GitHubReleaseUpdateSource(true);
            IUpdateSource direct = new DirectUrlUpdateSource("https://downloads.example/manifest.json");
            Need(gh.Kind == "github-releases" && gh.MetadataUri.AbsoluteUri.EndsWith("/releases/latest"), "github-latest");
            Need(pre.MetadataUri.AbsoluteUri.EndsWith("/releases"), "github-prerelease-optin-model");
            Need(direct.Kind == "direct-url" && direct.ManifestAssetName == null, "direct");
            Need(gh.RequiresExplicitRequest && direct.RequiresExplicitRequest, "explicit");

            string temp = Path.Combine(Path.GetTempPath(), "ddoptimizer-update-test-" + Guid.NewGuid().ToString("N") + ".zip");
            try
            {
                File.WriteAllBytes(temp, package);
                Need(UpdateManifestParser.VerifyPackageFile(temp, m), "verify-package");
                File.AppendAllText(temp, "tamper");
                Need(!UpdateManifestParser.VerifyPackageFile(temp, m), "reject-tamper");
            }
            finally { try { File.Delete(temp); } catch { } }

            bool bad = false;
            try { UpdateManifestParser.Parse("{\"version\":\"0.2.2\",\"packageUrl\":\"file:///x\",\"packageSHA256\":\"00\"}"); }
            catch (InvalidDataException) { bad = true; }
            Need(bad, "reject-invalid");
            Need(UpdateManifestParser.SelfTest(), "selftest");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.Message);
            return 1;
        }
    }
}
