using System.Security.Cryptography;
using System.Text;

namespace CleanAnalog.Core.Models;

/// <summary>How risky removing an item is. Only <see cref="Safe"/> items are pre-selected.</summary>
public enum Risk
{
    /// <summary>Nothing breaks; the owner rebuilds it.</summary>
    Safe = 0,
    /// <summary>Probably fine, but the user decides.</summary>
    Review = 1,
    /// <summary>Something valuable could be lost.</summary>
    Caution = 2,
}

/// <summary>Where removed items go.</summary>
public enum RemovalMode
{
    /// <summary>Recycle Bin, with Undo.</summary>
    Trash = 0,
    /// <summary>Gone for good.</summary>
    Delete = 1,
}

/// <summary>
/// One thing a module found on disk. Every module returns these, and only
/// <see cref="Removal.SafeRemover"/> ever deletes them.
/// </summary>
public sealed record ScanItem
{
    /// <summary>Stable id (hash of module + path) so selection survives a rescan.</summary>
    public string Id { get; init; } = "";
    public required string Path { get; init; }
    /// <summary>Display name. Defaults to the file name.</summary>
    public string Name { get; init; } = "";
    /// <summary>Size on disk (allocated), not the logical length. Folders: sum of their files.</summary>
    public long SizeBytes { get; init; }
    public bool IsDirectory { get; init; }
    public required string ModuleId { get; init; }
    public string CategoryId { get; init; } = "";
    public Risk Risk { get; init; } = Risk.Review;
    public bool SelectedByDefault { get; init; }
    /// <summary>One plain sentence: why this can go.</summary>
    public string Reason { get; init; } = "";
    /// <summary>Last opened if known, otherwise last modified.</summary>
    public DateTimeOffset? LastUsed { get; init; }
    /// <summary>Last write time when scanned; removal refuses if it changed since.</summary>
    public DateTimeOffset? ModifiedAtScan { get; init; }
    public bool RequiresAdmin { get; init; }
    public RemovalMode Mode { get; init; } = RemovalMode.Trash;
    /// <summary>Optional second line (e.g. a source site, a model kind).</summary>
    public string? Detail { get; init; }
    /// <summary>Optional tag for module-specific grouping (e.g. tool name, file kind).</summary>
    public string? Tag { get; init; }
    /// <summary>The folder this item may be removed from (whitelist root). Null: the module's own scope decides.</summary>
    public string? Root { get; init; }

    public string DisplayName => string.IsNullOrEmpty(Name) ? System.IO.Path.GetFileName(Path.TrimEnd('\\', '/')) : Name;

    public static string MakeId(string moduleId, string path)
    {
        var bytes = SHA1.HashData(Encoding.UTF8.GetBytes(moduleId + "|" + path.ToLowerInvariant()));
        return Convert.ToHexString(bytes, 0, 10);
    }

    /// <summary>Fills Id and Name when left empty.</summary>
    public ScanItem Normalized() => this with
    {
        Id = string.IsNullOrEmpty(Id) ? MakeId(ModuleId, Path) : Id,
        Name = string.IsNullOrEmpty(Name) ? System.IO.Path.GetFileName(Path.TrimEnd('\\', '/')) : Name,
    };
}

/// <summary>Result of one scan: items plus the places that could not be read.</summary>
public sealed record ScanResult(
    IReadOnlyList<ScanItem> Items,
    DateTimeOffset Started,
    DateTimeOffset Finished,
    IReadOnlyList<string> Inaccessible)
{
    public long TotalBytes => Items.Sum(i => i.SizeBytes);
    public static ScanResult Empty => new([], DateTimeOffset.Now, DateTimeOffset.Now, []);
}

/// <summary>Progress reported while scanning.</summary>
public sealed record ScanProgress(string? CurrentPath, int ItemsFound, long BytesFound, double? Fraction = null, string? Phase = null);

public static class RiskExtensions
{
    public static string Label(this Risk r) => r switch
    {
        Risk.Safe => "Safe",
        Risk.Review => "Review",
        _ => "Caution",
    };

    public static Risk Max(this IEnumerable<Risk> risks)
    {
        var max = Risk.Safe;
        foreach (var r in risks) if (r > max) max = r;
        return max;
    }
}
