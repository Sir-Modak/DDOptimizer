using System;
using System.Linq;

internal static class ThumbnailInstallPlanTests
{
    private static void Need(bool condition, string name)
    {
        if (!condition) throw new Exception(name);
    }

    public static int Main()
    {
        try
        {
            var all = ThumbnailInstallPlan.Build(true, true, true, true);
            Need(all.Select(x => x.Key).SequenceEqual(new[] { "1111", "1011", "1110", "1010" }), "full-order");

            // Model a decoder-only incompatibility: the first exact group fails,
            // then CPU-copy/direct/lazy tracking remain requested and eligible.
            ThumbnailInstallAttempt decoderFallback = all.First(x => !x.Decoder);
            Need(decoderFallback.CpuCopy && decoderFallback.Direct && decoderFallback.Track, "decoder-isolation");

            // Model a tracking-boundary incompatibility: decoder and the
            // independent CPU/direct functions remain requested.
            ThumbnailInstallAttempt trackingFallback = all.First(x => !x.Track);
            Need(trackingFallback.CpuCopy && trackingFallback.Decoder && trackingFallback.Direct, "tracking-isolation");

            var simple = ThumbnailInstallPlan.Build(true, false, false, false);
            Need(simple.Length == 1 && simple[0].Key == "1000", "no-artificial-fallback");

            Console.WriteLine("PASS thumbnail minimal-group fallback policy");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.Message);
            return 1;
        }
    }
}
