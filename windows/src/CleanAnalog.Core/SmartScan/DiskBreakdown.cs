namespace CleanAnalog.Core.SmartScan;

/// <summary>One slice of the Overview disk ring.</summary>
public sealed record DiskSlice(string Id, string Title, long Bytes);

/// <summary>
/// Fits measured folder sizes into the volume (spec 4.1): folder sizes can be older than the
/// volume numbers, so when they add up to more than is used now they shrink proportionally.
/// What is left of the used space is "System and other"; the ring always adds up to the disk size.
/// </summary>
public static class DiskBreakdown
{
    public const string SystemId = "system";
    public const string FreeId = "free";

    public static IReadOnlyList<DiskSlice> Fit(long totalBytes, long freeBytes, IEnumerable<DiskSlice> measured)
    {
        totalBytes = Math.Max(0, totalBytes);
        freeBytes = Math.Clamp(freeBytes, 0, totalBytes);
        long used = totalBytes - freeBytes;
        var parts = measured.Where(m => m.Bytes > 0).ToList();
        long sum = parts.Sum(p => p.Bytes);
        double scale = sum > used && sum > 0 ? (double)used / sum : 1;
        var result = parts.Select(p => p with { Bytes = (long)(p.Bytes * scale) }).ToList();
        long rest = Math.Max(0, used - result.Sum(r => r.Bytes));
        result.Add(new DiskSlice(SystemId, "System and other", rest));
        result.Add(new DiskSlice(FreeId, "Free", freeBytes));
        return result;
    }
}
