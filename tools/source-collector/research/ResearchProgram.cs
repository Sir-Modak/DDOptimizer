using System;
using System.IO;
using System.Reflection.PortableExecutable;

namespace DDResearch;

internal static class ResearchProgram
{
    internal const string GameHash = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A";
    internal const string GameHash13 = "7B9BCAA7AE5C319EBA3B145BA8075C8EEC05D8411936C1944EE87D66120771BD";

    internal static bool TryGetSteamBuild(string hash, out int build)
    {
        switch (hash)
        {
            case GameHash: build = 26266074; return true;
            case GameHash13: build = 27421972; return true;
            default: build = 0; return false;
        }
    }

    internal static int Main(string[] args)
    {
        try
        {
            if (args is ["analyze", var assembly, var editor, var player, var mono, var directory])
            {
                RequireAmd64(editor);
                RequireAmd64(player);
                RequireAmd64(mono);
                ReportFile.Write(directory, Analyzer.ReadAssembly(assembly, SourceKind.Steam));
            }
            else if (args is ["verify", var output]) ReportFile.Verify(output, SourceKind.Steam);
            else return 2;
            return 0;
        }
        catch (Exception ex)
        {
            // Game metadata, exception messages and local filesystem paths never enter the runner output.
            Console.Error.WriteLine("Research command failed: " + ex.GetType().Name);
            return 1;
        }
    }

    private static void RequireAmd64(string path)
    {
        using var file = File.OpenRead(path);
        using var pe = new PEReader(file);
        if (pe.PEHeaders.CoffHeader.Machine != Machine.Amd64) throw new InvalidDataException("unexpected-machine");
    }
}
