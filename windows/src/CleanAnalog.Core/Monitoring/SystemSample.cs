using CleanAnalog.Core.Health;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.Monitoring;

/// <summary>CPU load, 0..1. Per core in processor order.</summary>
public sealed record CpuSample(double Total, double User, double Kernel, IReadOnlyList<double> PerCore, double? QueueLength = null);

public sealed record MemorySample
{
    public long Total { get; init; }
    public long Available { get; init; }
    public long CommitTotal { get; init; }
    public long CommitLimit { get; init; }
    /// <summary>File cache (standby + system cache), roughly "Cached files".</summary>
    public long Cached { get; init; }
    /// <summary>Working set of the "Memory Compression" process, 0 when unknown.</summary>
    public long Compressed { get; init; }
    public long? PageFileUsed { get; init; }
    public long? PageFileTotal { get; init; }

    public long Used => Math.Max(0, Total - Available);
    public double UsedFraction => Total > 0 ? (double)Used / Total : 0;
    public double? CommitFraction => CommitLimit > 0 ? (double)CommitTotal / CommitLimit : null;
    public MemoryPressure Pressure => MemoryPressureRules.From(UsedFraction, CommitFraction);
}

public sealed record DiskIoSample(double ReadPerSec, double WritePerSec);

public sealed record NetworkSample(double RxPerSec, double TxPerSec, long TotalRx, long TotalTx, string? Ipv4, string? InterfaceName);

public sealed record BatterySample
{
    public static BatterySample None { get; } = new() { Present = false };

    public bool Present { get; init; }
    public int? Percent { get; init; }
    public bool Charging { get; init; }
    public bool OnAc { get; init; }
    public TimeSpan? Remaining { get; init; }
    /// <summary>Full charge capacity, mWh (Windows reports energy, not mAh).</summary>
    public long? FullCapacity { get; init; }
    public long? DesignCapacity { get; init; }
    public int? Cycles { get; init; }
    public bool BatterySaver { get; init; }

    /// <summary>Full charge capacity relative to new, 0..1 (can be a little over 1 on new batteries).</summary>
    public double? Health => FullCapacity is { } f && DesignCapacity is { } d && d > 0 ? (double)f / d : null;

    /// <summary>"Charging", "Charged", "On battery, 2 h 10 min left".</summary>
    public string StatusText
    {
        get
        {
            if (!Present) return L.T("No battery");
            if (Charging) return L.T("Charging");
            if (OnAc) return Percent >= 95 ? L.T("Charged") : L.T("Plugged in, not charging");
            return Remaining is { } r && r.TotalMinutes >= 1
                ? L.F("On battery, {0} h {1} min left", (int)r.TotalHours, r.Minutes)
                : L.T("On battery");
        }
    }
}

public sealed record ProcessSample(int Pid, string Name, double? CpuPercent, long? MemoryBytes)
{
    /// <summary>"System process, cannot be quit" etc. Null when the process may be quit.</summary>
    public string? ProtectedReason { get; init; }
    public bool CanQuit => ProtectedReason == null;
}

/// <summary>One reading of everything Monitor shows.</summary>
public sealed record SystemSample
{
    public DateTimeOffset At { get; init; } = DateTimeOffset.Now;
    public required CpuSample Cpu { get; init; }
    public required MemorySample Memory { get; init; }
    public DiskIoSample? Disk { get; init; }
    public NetworkSample? Network { get; init; }
    public BatterySample Battery { get; init; } = BatterySample.None;
    public IReadOnlyList<ProcessSample> Processes { get; init; } = [];
    public TimeSpan Uptime { get; init; }
    public long? SystemDiskFree { get; init; }
    public long? SystemDiskTotal { get; init; }
}

/// <summary>
/// Reads live system numbers. The first call returns zero rates (there is nothing to compare with yet).
/// Not thread-safe: one sampler per consumer.
/// </summary>
public interface ISystemSampler : IDisposable
{
    SystemSample Sample(bool includeProcesses);
}

/// <summary>Quits processes for Monitor. Callers check <see cref="ProtectedProcesses"/> first.</summary>
public interface IProcessControl
{
    /// <summary>Polite: asks the main window to close (the app may ask about unsaved work).</summary>
    bool Quit(int pid);
    /// <summary>Force quit: TerminateProcess.</summary>
    bool ForceQuit(int pid);
}
