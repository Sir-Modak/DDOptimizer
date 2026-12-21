using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DDResearch;

internal enum SourceKind { Steam, Fixture }
internal enum Category { VideoPreview, Lifetime, StaticTexture, Catalog, AVPro, ProfileStorage }
internal enum EdgeKind { FallThrough, Branch, Taken, NotTaken, SwitchCase, SwitchDefault, Return, Throw, Leave, Indirect }
internal enum OriginKind { Unknown, This, Argument, Literal, CallResult, FieldValue, LocalAddress, Exception }
internal enum Decision { Always, TrueOrNonZero, FalseOrZero, Equal, NotEqual, Greater, GreaterOrEqual, Less, LessOrEqual, SwitchIndex, Unknown }
internal enum StackState { ProvedHeight, Partial, Conflict }
internal enum Effect
{
    ManagedAllocation, CreateSprite, CreateTexture, AcquireRenderTexture, ReleaseRenderTexture, ActiveRenderRead,
    ActiveRenderWrite, GraphicsCopy, ReadPixels, TextureApply, ReadSpriteTexture, PublishThumbnail, ReadThumbnail,
    DestroyUnityObject, HideOrShowObject, BindSprite, VideoTexture, VideoControl, VideoEvent, AVProOperation,
    AllocateUnityObject, LoadUnityResource, UnloadUnityResource, DecodeImage, CatalogLayout, ReadCpuTexture, ConfigureAlphaHitTest, UseProfileStorage, ReadCommandLine,
    FieldRead, FieldWrite, ManagedCall, ExternalCall, IndirectCall, AddressEscape, MemoryWrite
}

internal sealed record Source(SourceKind Kind, int AppId, int BuildId, string Unity, string Architecture, string Runtime, string GameSHA256, string ModuleId, string AssemblyVersion);
internal sealed record Symbol(string Scope, string Type, string Name, int ParameterCount, string[] Parameters, string Result);
internal sealed record Edge(int From, int At, int? To, EdgeKind Kind, int? Case, Decision Decision, bool UnsignedOrUnordered);
internal sealed record Block(int Start, int End, int? StackIn, int? StackOut, int RequiredStack, int NetStack,
    int[] ReadsBeforeWrite, int[] Writes, int[] Addresses, int[] LiveIn, int[] LiveOut);
internal sealed record Handler(int TryStart, int TryEnd, int HandlerStart, int HandlerEnd, int? FilterStart, string Kind);
internal readonly record struct Origin(OriginKind Kind, int? At, int? Index);
internal sealed record Event(int At, Effect Effect, Symbol? Target, bool Virtual, int? StackBefore, int? StackAfter, Origin[]? Inputs);
internal sealed record CallsFrom(Symbol Caller, int At, bool Virtual, bool FunctionReference);
internal sealed record Region(string Name, int Start, int End, Edge[] Entries, Edge[] Exits, int[] EntryLocalReads,
    int[] WrittenLocalsLiveAfterExit, int? StackIn, int? StackAtEnd, bool TouchesHandlers, Effect[] Effects);
internal sealed record Method(Symbol Signature, Category Category, string BodySHA256, int Bytes, bool InitLocals,
    int DeclaredMaxStack, int? ObservedMaxStack, StackState Stack, int LocalCount, int UnknownStackTransitions,
    Block[] Blocks, Edge[] Edges, Handler[] Handlers, Event[] Events, CallsFrom[] Incoming, int IncomingCount,
    Region[] Regions, bool EventsTruncated, int ThumbnailStoreCount);
internal sealed record Selection(Category Category, int Found, Symbol[] Candidates, bool Truncated);
internal sealed record NamedTarget(string Type, string Method, int Matched, int Analyzed);
internal sealed record Report(int Schema, Source Source, NamedTarget[] NamedTargets, Selection[] Selections, Method[] Methods, int DetailsOmittedForSize);

internal static class ReportFile
{
    internal const int MaximumBytes = 768 * 1024;
    private static readonly JsonSerializerOptions Options = new()
    {
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        Converters = { new JsonStringEnumConverter(allowIntegerValues: false) }
    };

    internal static int EncodedSize(Report report) => JsonSerializer.SerializeToUtf8Bytes(report, Options).Length;

    internal static void Write(string directory, Report report)
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(report, Options);
        Report validated = Read(bytes, report.Source.Kind);
        File.WriteAllBytes(Path.Combine(directory, "research.json"), bytes);
        File.WriteAllText(Path.Combine(directory, "research.md"), Render(validated), new UTF8Encoding(false));
    }

    internal static void Verify(string directory, SourceKind expected)
    {
        var json = new FileInfo(Path.Combine(directory, "research.json"));
        if (json.Length > MaximumBytes) throw new InvalidDataException("report-size");
        Report report = Read(File.ReadAllBytes(json.FullName), expected);
        var markdown = new FileInfo(Path.Combine(directory, "research.md"));
        if (markdown.Length > 32768 || File.ReadAllText(markdown.FullName) != Render(report))
            throw new InvalidDataException("summary-not-canonical");
    }

    internal static Report Read(byte[] bytes, SourceKind expected)
    {
        if (bytes.Length > MaximumBytes) throw new InvalidDataException("report-size");
        Report report = JsonSerializer.Deserialize<Report>(bytes, Options) ?? throw new InvalidDataException("report-null");
        if (!bytes.AsSpan().SequenceEqual(JsonSerializer.SerializeToUtf8Bytes(report, Options)))
            throw new InvalidDataException("report-not-canonical");
        Check(report.Schema == 1 && report.Source.Kind == expected && report.Source.AppId == 1694430);
        Check(report.Source.Unity == "6000.3.6f1");
        Hash(report.Source.GameSHA256);
        if (expected == SourceKind.Steam)
            Check(ResearchProgram.TryGetSteamBuild(report.Source.GameSHA256, out int build) &&
                report.Source.BuildId == build && report.Source.Architecture == "AMD64" && report.Source.Runtime == "Mono");
        else Check(report.Source.BuildId == 26266074 && report.Source.Architecture == "unavailable" && report.Source.Runtime == "fixture");
        Check(Guid.TryParseExact(report.Source.ModuleId, "D", out _) &&
            Version.TryParse(report.Source.AssemblyVersion, out _) && report.Source.AssemblyVersion.Length <= 24);
        Check(report.DetailsOmittedForSize >= 0 && report.Methods.Length <= Analyzer.MaxMethods && report.Selections.Length <= 6 && report.NamedTargets.Length <= 24);
        foreach (var target in report.NamedTargets)
        {
            Check(Symbols.IsIdentifier(target.Type) && Symbols.IsIdentifier(target.Method));
            Check(target.Matched >= target.Analyzed && target.Analyzed >= 0);
        }
        foreach (var selection in report.Selections)
        {
            Check(selection.Candidates.Length <= Analyzer.CandidateLimit && selection.Found >= selection.Candidates.Length);
            foreach (var item in selection.Candidates) CheckSymbol(item);
        }
        foreach (var method in report.Methods) CheckMethod(method);
        return report;
    }

    private static void CheckMethod(Method method)
    {
        CheckSymbol(method.Signature);
        Hash(method.BodySHA256);
        Check(method.Bytes > 0 && method.Bytes <= Analyzer.MaxBody && method.Blocks.Length <= Analyzer.MaxBlocks &&
            method.Edges.Length <= Analyzer.MaxEdges && method.Events.Length <= Analyzer.MaxEvents &&
            method.Handlers.Length <= 32 && method.Regions.Length <= 3 && method.Incoming.Length <= Analyzer.MaxIncoming &&
            method.IncomingCount >= method.Incoming.Length && method.ThumbnailStoreCount >= 0 && method.LocalCount is >= 0 and <= 256);
        var starts = method.Blocks.Select(b => b.Start).ToHashSet();
        Check(method.Blocks.Length > 0 && method.Blocks[0].Start == 0 && method.Blocks[^1].End == method.Bytes);
        for (int i = 0; i < method.Blocks.Length; i++)
        {
            var block = method.Blocks[i];
            Check(block.Start >= 0 && block.End > block.Start && (i == 0 || block.Start == method.Blocks[i - 1].End));
            Check(block.StackIn is null or >= 0 && block.StackOut is null or >= 0);
            foreach (var locals in new[] {block.ReadsBeforeWrite, block.Writes, block.Addresses, block.LiveIn, block.LiveOut})
                Check(locals.Length <= method.LocalCount && locals.All(n => n >= 0 && n < method.LocalCount));
        }
        foreach (var edge in method.Edges)
            Check(starts.Contains(edge.From) && edge.At >= edge.From && edge.At < method.Bytes &&
                (edge.To is null || starts.Contains(edge.To.Value)));
        foreach (var handler in method.Handlers)
        {
            Check(starts.Contains(handler.TryStart) && (starts.Contains(handler.TryEnd) || handler.TryEnd == method.Bytes) &&
                starts.Contains(handler.HandlerStart) && (starts.Contains(handler.HandlerEnd) || handler.HandlerEnd == method.Bytes) &&
                (handler.FilterStart == null || starts.Contains(handler.FilterStart.Value)));
            Check(handler.Kind is "Catch" or "Filter" or "Finally" or "Fault");
        }
        foreach (var region in method.Regions)
        {
            Check(region.Name is "BeforeThumbnailStore" or "ThumbnailStore" or "AfterThumbnailStore");
            Check(region.Start >= 0 && region.End > region.Start && region.End <= method.Bytes);
            Check(region.Entries.Length <= method.Edges.Length && region.Exits.Length <= method.Edges.Length &&
                region.Entries.Concat(region.Exits).All(method.Edges.Contains));
            Check(region.EntryLocalReads.Concat(region.WrittenLocalsLiveAfterExit).All(n => n >= 0 && n < method.LocalCount));
        }
        foreach (var item in method.Events)
        {
            Check(item.At >= 0 && item.At < method.Bytes);
            if (item.Target != null) CheckSymbol(item.Target);
            if (item.Inputs != null)
            {
                Check(item.Inputs.Length <= 16);
                foreach (var origin in item.Inputs)
                    Check((origin.At is null || (origin.At >= 0 && origin.At < method.Bytes)) &&
                        (origin.Index is null or >= 0 and <= 256));
            }
        }
        foreach (var item in method.Incoming)
        {
            Check(item.At is >= 0 and < 65536);
            CheckSymbol(item.Caller);
        }
    }

    private static void CheckSymbol(Symbol symbol)
    {
        Check(Symbols.IsScope(symbol.Scope) && Symbols.IsType(symbol.Type) && Symbols.IsIdentifier(symbol.Name));
        Check(symbol.ParameterCount >= 0 && symbol.Parameters.Length == Math.Min(symbol.ParameterCount, 12) &&
            symbol.Parameters.All(Symbols.IsType) && Symbols.IsType(symbol.Result));
    }

    private static void Hash(string hash) => Check(hash.Length == 64 && hash.All(c => c is >= '0' and <= '9' or >= 'A' and <= 'F'));
    private static void Check(bool condition)
    {
        if (!condition) throw new InvalidDataException("report-schema");
    }

    internal static string Render(Report report)
    {
        var output = new StringBuilder("# DDOptimizer research — schema 1\n\n");
        output.AppendLine("Evidence: static analysis (" + report.Source.Kind + ")");
        output.AppendLine("Steam AppID / build: 1694430 / " + report.Source.BuildId + ", Unity " + report.Source.Unity +
            ", runtime " + report.Source.Runtime + ", architecture " + report.Source.Architecture);
        output.AppendLine("Assembly SHA256: `" + report.Source.GameSHA256 + "`");
        output.AppendLine();
        output.AppendLine("Stack results cover height on normal-flow edges. A value origin is a conservative static relation, not runtime identity. Handler layout, unresolved references, virtual targets, and ownership require review.");
        output.AppendLine();
        output.AppendLine("| Method | IL bytes | Blocks / edges | Stack | Events | Static references |");
        output.AppendLine("| --- | ---: | ---: | --- | ---: | ---: |");
        foreach (var method in report.Methods)
            output.AppendLine($"| `{method.Signature.Type}::{method.Signature.Name}` | {method.Bytes} | {method.Blocks.Length} / {method.Edges.Length} | {method.Stack} | {method.Events.Length}{(method.EventsTruncated ? "+" : "")} | {method.IncomingCount} |");
        output.AppendLine();
        if (report.DetailsOmittedForSize > 0) output.AppendLine($"- Detailed methods omitted for size: {report.DetailsOmittedForSize}.");
        foreach (var target in report.NamedTargets.Where(t => t.Analyzed == 0))
            output.AppendLine($"- Target without detailed analysis: `{target.Type}::{target.Method}` ({target.Matched} matches)");
        foreach (var selection in report.Selections)
            output.AppendLine($"- {selection.Category}: {selection.Found} static candidates, {selection.Candidates.Length} reported.");
        output.AppendLine();
        foreach (var method in report.Methods.Where(m => m.Regions.Length > 0))
        {
            output.AppendLine($"## {method.Signature.Name}");
            output.AppendLine();
            output.AppendLine("IL body SHA256: `" + method.BodySHA256 + "`");
            foreach (var r in method.Regions)
                output.AppendLine($"- {r.Name} [{r.Start:X4}, {r.End:X4}): {r.Entries.Length} external edges in, {r.Exits.Length} out. Stack {Height(r.StackIn)} → {Height(r.StackAtEnd)}. Live local writes at exit: {r.WrittenLocalsLiveAfterExit.Length}.");
            output.AppendLine();
        }
        foreach (var method in report.Methods.Where(m => m.Signature.Name is "ProcessFrame" or "Dispose"))
        {
            output.AppendLine("### " + method.Signature.Name + " — selected evidence");
            output.AppendLine();
            foreach (var edge in method.Edges.Where(e => e.Kind is EdgeKind.Taken or EdgeKind.Branch or EdgeKind.Leave or EdgeKind.SwitchCase).Take(12))
                output.AppendLine($"- Edge IL_{edge.At:X4} → IL_{edge.To:X4} ({edge.Kind}, {edge.Decision})");
            foreach (var item in method.Events.Where(e => e.Effect is >= Effect.CreateSprite and <= Effect.CatalogLayout).Take(24))
            {
                string target = item.Target != null ? $" `{item.Target.Type}::{item.Target.Name}`" : "";
                string inputs = item.Inputs == null ? "unknown" : string.Join(", ", item.Inputs.Select(Describe));
                output.AppendLine($"- IL_{item.At:X4} {item.Effect}{target}; stack {Height(item.StackBefore)} → {Height(item.StackAfter)}; inputs [{inputs}].");
            }
            output.AppendLine();
        }
        output.AppendLine("See research.json for all retained edges, lifetime events, local liveness, call signatures, and handler boundaries.");
        return output.ToString();
    }

    private static string Describe(Origin value) =>
        value.At is int at ? $"{value.Kind} at IL_{at:X4}" : value.Kind.ToString();

    private static string Height(int? value) => value?.ToString() ?? "unknown";
}
