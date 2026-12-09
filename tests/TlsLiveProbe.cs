using System;

namespace DDOptimizerSetup
{
    internal static class TlsLiveProbe
    {
        private static int Main()
        {
            try
            {
                string json = new HttpsUpdateTransport().GetString(new Uri("https://api.github.com/repos/Sir-Modak/DDOptimizer/releases/latest"));
                if (String.IsNullOrWhiteSpace(json) || json.IndexOf("\\\"tag_name\\\":\\\"v0.2.1\\\"", StringComparison.OrdinalIgnoreCase) < 0)
                {
                    Console.Error.WriteLine("TLS_LIVE_PROBE=BAD_RESPONSE");
                    return 2;
                }
                Console.WriteLine("TLS_LIVE_PROBE=PASS");
                return 0;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("TLS_LIVE_PROBE=FAIL");
                Console.Error.WriteLine(ex.ToString());
                return 1;
            }
        }
    }
}
