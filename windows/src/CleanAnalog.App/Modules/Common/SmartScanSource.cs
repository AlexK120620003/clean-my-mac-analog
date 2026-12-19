using CleanAnalog.Core.Models;

namespace CleanAnalog.App.Modules.Common;

/// <summary>What one Smart Scan area found (spec 4.2): a card on Overview.</summary>
public sealed record SmartScanFinding(
    string ModuleId,
    string Title,
    string Summary,
    long Bytes = 0,
    int Count = 0,
    /// <summary>Items "Run safe actions" may remove without asking (Risk.Safe only). Empty = nothing safe.</summary>
    IReadOnlyList<ScanItem>? SafeItems = null,
    bool NeedsAttention = false);

/// <summary>
/// A module that takes part in Smart Scan on Overview. Implement it on a class with a public
/// parameterless constructor anywhere in the App assembly; Overview finds it by reflection and
/// orders cards by <see cref="Order"/>. Must not change anything on disk.
/// </summary>
public interface ISmartScanSource
{
    string ModuleId { get; }
    int Order { get; }
    Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct);
}

public static class SmartScanSources
{
    public static IReadOnlyList<ISmartScanSource> All() =>
        typeof(SmartScanSources).Assembly.GetTypes()
            .Where(t => typeof(ISmartScanSource).IsAssignableFrom(t) && t is { IsAbstract: false, IsInterface: false } && t.GetConstructor(Type.EmptyTypes) != null)
            .Select(t => (ISmartScanSource)Activator.CreateInstance(t)!)
            .OrderBy(s => s.Order)
            .ToList();
}
