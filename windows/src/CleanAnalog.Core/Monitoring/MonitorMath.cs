namespace CleanAnalog.Core.Monitoring;

/// <summary>Cumulative CPU times in 100 ns ticks. On Windows kernel time includes idle time.</summary>
public readonly record struct CpuTimes(ulong Idle, ulong Kernel, ulong User);

public static class CpuLoad
{
    /// <summary>(total, user, kernel) load between two readings, each 0..1.</summary>
    public static (double Total, double User, double Kernel) Between(CpuTimes a, CpuTimes b)
    {
        double idle = Delta(a.Idle, b.Idle), kernel = Delta(a.Kernel, b.Kernel), user = Delta(a.User, b.User);
        var all = kernel + user;
        if (all <= 0) return (0, 0, 0);
        var busy = Math.Max(0, all - idle);
        var kernelBusy = Math.Max(0, kernel - idle);
        return (Clamp(busy / all), Clamp(user / all), Clamp(kernelBusy / all));
    }

    static double Delta(ulong a, ulong b) => b >= a ? b - a : 0;
    static double Clamp(double v) => Math.Clamp(v, 0, 1);
}

/// <summary>Per-second rate of a growing counter (bytes received, bytes read). Resets count as 0.</summary>
public sealed class RateCounter
{
    long? _last;
    DateTimeOffset _at;

    public double Update(long value, DateTimeOffset at)
    {
        double rate = 0;
        if (_last is { } last)
        {
            var secs = (at - _at).TotalSeconds;
            if (secs > 0 && value >= last) rate = (value - last) / secs;
        }
        _last = value; _at = at;
        return rate;
    }
}

/// <summary>Raw per-process reading: cumulative CPU time in 100 ns ticks.</summary>
public readonly record struct ProcessTimes(int Pid, long CreateTime, string Name, long CpuTicks, long? MemoryBytes);

/// <summary>
/// CPU use per process from the difference of cumulative CPU time between readings, as a share of
/// one core (can exceed 100%, like Task Manager's "per core" view). Keyed by PID + start time so a
/// reused PID does not inherit another process's counter.
/// </summary>
public sealed class ProcessCpuTracker
{
    Dictionary<(int, long), long> _previous = [];
    DateTimeOffset? _at;

    public IReadOnlyList<(ProcessTimes Process, double? CpuPercent)> Update(IEnumerable<ProcessTimes> processes, DateTimeOffset at)
    {
        var elapsed = _at is { } prev ? (at - prev).TotalSeconds : 0;
        var next = new Dictionary<(int, long), long>();
        var result = new List<(ProcessTimes, double?)>();
        foreach (var p in processes)
        {
            var key = (p.Pid, p.CreateTime);
            next[key] = p.CpuTicks;
            double? cpu = null;
            if (elapsed > 0 && _previous.TryGetValue(key, out var before) && p.CpuTicks >= before)
                cpu = (p.CpuTicks - before) / 1e7 / elapsed * 100;
            result.Add((p, cpu));
        }
        _previous = next;
        _at = at;
        return result;
    }
}

/// <summary>The last N values for the 60-second graphs.</summary>
public sealed class History
{
    readonly double[] _values;
    int _start, _count;

    public History(int capacity = 60) { _values = new double[capacity]; }

    public int Capacity => _values.Length;
    public int Count => _count;

    public void Add(double v)
    {
        if (_count < _values.Length) { _values[(_start + _count) % _values.Length] = v; _count++; }
        else { _values[_start] = v; _start = (_start + 1) % _values.Length; }
    }

    /// <summary>Oldest first.</summary>
    public IReadOnlyList<double> Values => Enumerable.Range(0, _count).Select(i => _values[(_start + i) % _values.Length]).ToList();

    public double Max => _count == 0 ? 0 : Values.Max();
    public void Clear() { _start = 0; _count = 0; }
}

/// <summary>Processes Monitor refuses to quit (spec 19.2). Killing them ends the session or breaks Windows.</summary>
public static class ProtectedProcesses
{
    public const string SystemReason = "System process, cannot be quit";

    static readonly HashSet<string> Names = new(StringComparer.OrdinalIgnoreCase)
    {
        "System", "Idle", "System Idle Process", "Registry", "Secure System", "Memory Compression",
        "smss", "csrss", "wininit", "winlogon", "services", "lsass", "lsaiso", "svchost", "dwm",
        "fontdrvhost", "MsMpEng", "NisSrv", "SecurityHealthService", "sihost", "ctfmon", "audiodg", "spoolsv",
    };

    static string Bare(string name) => name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? name[..^4] : name;

    /// <summary>Null if the process may be quit, otherwise why not.</summary>
    public static string? Reason(int pid, string name, int ownPid, bool otherUser = false)
    {
        if (pid <= 4) return SystemReason;
        if (pid == ownPid) return "This is CleanAnalog";
        if (Names.Contains(Bare(name))) return SystemReason;
        if (otherUser) return "Belongs to another user";
        return null;
    }

    /// <summary>Quitting Explorer is allowed but worth a warning: the taskbar and desktop disappear until it restarts.</summary>
    public static bool NeedsWarning(string name) => string.Equals(Bare(name), "explorer", StringComparison.OrdinalIgnoreCase);
}
