using System;
using System.Linq;
using System.Text.RegularExpressions;
using Mono.Cecil;

namespace DDResearch;

internal static class Symbols
{
    internal const string Redacted = "[unmapped]";
    private static readonly Regex Identifier = new(@"\A[A-Za-z_][A-Za-z0-9_]{0,80}(?:`[1-9][0-9]?)?\z", RegexOptions.CultureInvariant);
    private static readonly Regex TypeNamePattern = new(@"\A[A-Za-z_][A-Za-z0-9_]*(?:`[1-9][0-9]?)?(?:[./][A-Za-z_][A-Za-z0-9_]*(?:`[1-9][0-9]?)?)*(?:\[\])?&?\z", RegexOptions.CultureInvariant);
    private static readonly string[] Roots = { "DynamicDungeons.", "UnityEngine.", "Unity.", "System.", "RenderHeads.", "AVPro." };
    private static readonly Regex Assembly = new(@"\A(?:Assembly-CSharp|mscorlib|netstandard|System(?:\.[A-Za-z0-9_]+)*|Unity(?:Engine)?(?:\.[A-Za-z0-9_]+)*|RenderHeads(?:\.[A-Za-z0-9_]+)*|AVPro[A-Za-z0-9_.]*)\z", RegexOptions.CultureInvariant);

    internal static bool IsNamedGlobalType(string value) => value is "PropVideo" or "HoverMouseMenu" or
        "BasePropInspector" or "DragableLoadedFile" or "LoadedFilesVisualizer";

    internal static bool IsIdentifier(string value) =>
        value is ".ctor" or ".cctor" or Redacted || (value != null && Identifier.IsMatch(value));
    internal static bool IsScope(string value) =>
        value == Redacted || (value != null && value.Length <= 120 && Assembly.IsMatch(value));
    internal static bool IsType(string value) => value == Redacted || IsNamedGlobalType(value) ||
        (value != null && value.Length <= 180 && Roots.Any(r => value.StartsWith(r, StringComparison.Ordinal)) &&
            TypeNamePattern.IsMatch(value));

    private static string TypeName(TypeReference type)
    {
        if (type is GenericInstanceType generic) type = generic.ElementType;
        string name = type.FullName;
        return IsType(name) ? name : Redacted;
    }

    private static (string Scope, string Type, string Name) Member(MemberReference member)
    {
        string type = TypeName(member.DeclaringType);
        string scope = member.DeclaringType.Scope?.Name ?? Redacted;
        if (scope == "Assembly-CSharp.dll") scope = "Assembly-CSharp";
        if (!IsScope(scope) || type == Redacted) return (Redacted, Redacted, Redacted);
        return (scope, type, IsIdentifier(member.Name) ? member.Name : Redacted);
    }

    internal static Symbol Method(MethodReference method)
    {
        var entry = Member(method);
        return new Symbol(entry.Scope, entry.Type, entry.Name, method.Parameters.Count, method.Parameters.Take(12).Select(p => TypeName(p.ParameterType)).ToArray(),
            TypeName(method.ReturnType));
    }

    internal static Symbol Field(FieldReference field)
    {
        var entry = Member(field);
        return new Symbol(entry.Scope, entry.Type, entry.Name, 0, Array.Empty<string>(), TypeName(field.FieldType));
    }
}
