using System.Text.Json;
using System.Text.Json.Serialization;

namespace CleanAnalog.Core.Journal;

public sealed record OperationError(string Path, string Message);

/// <summary>One line of operations.jsonl: a cleanup, or another action (Wi-Fi forget, Gmail archive, a maintenance task).</summary>
public sealed record OperationRecord
{
    public string Id { get; init; } = Guid.NewGuid().ToString("N");
    public DateTimeOffset Date { get; init; } = DateTimeOffset.Now;
    public required string Module { get; init; }
    /// <summary>"trash", "delete" or "action".</summary>
    public string Mode { get; init; } = "trash";
    public bool DryRun { get; init; }
    public int Succeeded { get; init; }
    public int Failed { get; init; }
    public int SkippedAdmin { get; init; }
    public long EstimatedBytes { get; init; }
    /// <summary>Measured change of free space (permanent deletes only).</summary>
    public long? MeasuredBytes { get; init; }
    public IReadOnlyList<string> Paths { get; init; } = [];
    public IReadOnlyList<OperationError> Errors { get; init; } = [];
    /// <summary>Short human title for non-file actions ("Gmail · Archive · news@x.com (12)").</summary>
    public string? Title { get; init; }
}

/// <summary>Append-only JSON Lines journal. Bad lines are skipped on read.</summary>
public sealed class OperationJournal
{
    static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };
    readonly object _lock = new();

    public OperationJournal(string filePath) { FilePath = filePath; }

    public string FilePath { get; }

    public static string DefaultPath(string localAppData) => Path.Combine(localAppData, "CleanAnalog", "Logs", "operations.jsonl");

    public event Action<OperationRecord>? Appended;

    public void Append(OperationRecord record)
    {
        var line = JsonSerializer.Serialize(record, Options);
        lock (_lock)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.AppendAllText(FilePath, line + "\n");
        }
        Appended?.Invoke(record);
    }

    public IReadOnlyList<OperationRecord> ReadAll()
    {
        var list = new List<OperationRecord>();
        if (!File.Exists(FilePath)) return list;
        string[] lines;
        lock (_lock)
        {
            try { lines = File.ReadAllLines(FilePath); }
            catch { return list; }
        }
        foreach (var line in lines)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            try
            {
                var rec = JsonSerializer.Deserialize<OperationRecord>(line, Options);
                if (rec != null) list.Add(rec);
            }
            catch (JsonException) { /* damaged line: skip, keep the rest */ }
        }
        return list;
    }
}
