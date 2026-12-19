using System.Text.Json;
using System.Text.Json.Serialization;
using CleanAnalog.Core.Models;

namespace CleanAnalog.Core.AiClutter;

/// <summary>What a row on the AI Clutter screen is.</summary>
public enum AiKind { Model, History, Vm, Cache, Logs, OldVersion }

public static class AiKindExtensions
{
    public static string Label(this AiKind k) => k switch
    {
        AiKind.Model => "Model",
        AiKind.History => "Chat history",
        AiKind.Vm => "Virtual machine",
        AiKind.Cache => "Cache",
        AiKind.Logs => "Logs",
        _ => "Old version",
    };

    /// <summary>Models, chats and VM images are the user's call; caches, logs and old versions rebuild.</summary>
    public static Risk RiskOf(this AiKind k) => k is AiKind.Cache or AiKind.Logs or AiKind.OldVersion ? Risk.Safe : Risk.Review;
}

public sealed record AiTool
{
    public required string Id { get; init; }
    public required string Name { get; init; }
    public string Summary { get; init; } = "";
    /// <summary>Process names ("ollama.exe"). While one runs, the tool's files are not removed.</summary>
    public IReadOnlyList<string> Processes { get; init; } = [];
}

public sealed record AiRule
{
    public required string Id { get; init; }
    public required string Tool { get; init; }
    public AiKind Kind { get; init; } = AiKind.Cache;
    /// <summary>Patterns with %VARS% and * in any segment. %DOCUMENTS% is the Documents folder.</summary>
    public IReadOnlyList<string> Paths { get; init; } = [];
    public IReadOnlyList<string> Exclude { get; init; } = [];
    /// <summary>Small matches are shown as one row with this title ("App cache").</summary>
    public string? Combine { get; init; }
    /// <summary>Old versions: the newest match stays.</summary>
    public bool KeepNewest { get; init; }
    /// <summary>With KeepNewest: group matches by name without the version suffix ("github.copilot-1.2.3" → "github.copilot").</summary>
    public bool VersionGroup { get; init; }
    public required string Reason { get; init; }
}

/// <summary>The AI tools AI Clutter knows (ai-clutter-rules.windows.json). Only default locations: a tool pointed elsewhere (OLLAMA_MODELS, HF_HOME) is not found, never guessed.</summary>
public sealed record AiCatalog(int Version, IReadOnlyList<AiTool> Tools, IReadOnlyList<AiRule> Rules)
{
    static readonly JsonSerializerOptions Options = new()
    {
        PropertyNameCaseInsensitive = true,
        ReadCommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };

    public static AiCatalog Parse(string json) => JsonSerializer.Deserialize<AiCatalog>(json, Options) ?? throw new InvalidDataException("Empty AI catalog");

    public static AiCatalog LoadBuiltIn()
    {
        var asm = typeof(AiCatalog).Assembly;
        var name = asm.GetManifestResourceNames().First(n => n.EndsWith("ai-clutter-rules.windows.json", StringComparison.Ordinal));
        using var s = asm.GetManifestResourceStream(name)!;
        using var r = new StreamReader(s);
        return Parse(r.ReadToEnd());
    }

    public AiTool? Tool(string id) => Tools.FirstOrDefault(t => t.Id == id);

    public const string OllamaTool = "ollama";
    public const string OllamaModelsRelative = ".ollama\\models";
    public const string OllamaReason = "Pulled with ollama pull. Removing it is the same as ollama rm; pull it again to get it back.";
}
