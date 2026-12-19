using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;
using CleanAnalog.Core.Models;

namespace CleanAnalog.Core.Rules;

/// <summary>One cleanup category, described as data (junk-rules.windows.json).</summary>
public sealed record CleanupRule
{
    public required string Id { get; init; }
    public string Module { get; init; } = "junk";
    public required string Title { get; init; }
    /// <summary>Heading the rule is shown under. Defaults to <see cref="Title"/>.</summary>
    public string? Group { get; init; }
    /// <summary>Icon name (Segoe Fluent glyph key, see the app's Icons).</summary>
    public string? Symbol { get; init; }
    /// <summary>Path patterns with %VARS% and * in any segment.</summary>
    public IReadOnlyList<string> Paths { get; init; } = [];
    /// <summary>Names (globs) to skip.</summary>
    public IReadOnlyList<string> Exclude { get; init; } = [];
    public int MinAgeDays { get; init; }
    public Risk Risk { get; init; } = Risk.Review;
    public RemovalMode Mode { get; init; } = RemovalMode.Trash;
    public bool RequiresAdmin { get; init; }
    /// <summary>Process names ("devenv.exe"). If one runs, the whole rule is skipped.</summary>
    public IReadOnlyList<string> SkipIfRunning { get; init; } = [];
    /// <summary>Skip a match when a process named like the first wildcard capture runs (app caches).</summary>
    public bool SkipIfCaptureRunning { get; init; }
    /// <summary>"any" (default), "dir" or "file".</summary>
    public string Kind { get; init; } = "any";
    /// <summary>Display name template: {0}, {1} are the wildcard captures, {name} the file name.</summary>
    public string? Label { get; init; }
    /// <summary>Special handling in code: "ios-backup", "recycle-bin".</summary>
    public string? Special { get; init; }
    public required string Reason { get; init; }

    public string GroupName => Group ?? Title;
}

public sealed record RuleGroupInfo(string Name, string Description, string? Symbol);

public sealed record RuleSet(int Version, IReadOnlyList<CleanupRule> Rules, IReadOnlyList<RuleGroupInfo> Groups)
{
    static readonly JsonSerializerOptions Options = new()
    {
        PropertyNameCaseInsensitive = true,
        ReadCommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };

    public static RuleSet Parse(string json) =>
        JsonSerializer.Deserialize<RuleSet>(json, Options) ?? throw new InvalidDataException("Empty rule set");

    /// <summary>The rules shipped inside the app.</summary>
    public static RuleSet LoadBuiltIn()
    {
        var asm = typeof(RuleSet).Assembly;
        var name = asm.GetManifestResourceNames().First(n => n.EndsWith("junk-rules.windows.json", StringComparison.Ordinal));
        using var s = asm.GetManifestResourceStream(name)!;
        using var r = new StreamReader(s);
        return Parse(r.ReadToEnd());
    }

    public RuleGroupInfo? GroupInfo(string name) => Groups.FirstOrDefault(g => g.Name == name);
}
