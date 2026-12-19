namespace CleanAnalog.Core.Monitoring;

/// <summary>Believable live numbers for demo mode: a 12-core laptop with 32 GB, a busy browser and a battery at 78%.</summary>
public sealed class DemoSystemSampler : ISystemSampler
{
    readonly Random _rng = new(7);
    readonly DateTimeOffset _bootedAt = DateTimeOffset.Now - TimeSpan.FromHours(51.3);
    long _rx = 8_420_000_000, _tx = 1_130_000_000;
    double _t;

    static readonly (string Name, double Cpu, long Mem)[] Apps =
    [
        ("chrome.exe", 14, 1_850_000_000), ("Code.exe", 6, 1_120_000_000), ("Teams.exe", 3.5, 890_000_000),
        ("Spotify.exe", 1.2, 410_000_000), ("explorer.exe", 0.8, 230_000_000), ("Slack.exe", 0.9, 520_000_000),
        ("MsMpEng.exe", 2.5, 310_000_000), ("dwm.exe", 2.1, 140_000_000), ("OneDrive.exe", 0.4, 120_000_000),
        ("WindowsTerminal.exe", 0.6, 160_000_000), ("svchost.exe", 0.7, 95_000_000), ("Figma.exe", 4.2, 760_000_000),
        ("Memory Compression", 0.1, 640_000_000), ("Discord.exe", 0.5, 380_000_000), ("powershell.exe", 0.2, 80_000_000),
    ];

    public SystemSample Sample(bool includeProcesses)
    {
        _t += 1;
        double wave = (Math.Sin(_t / 9) + 1) / 2;
        var cores = Enumerable.Range(0, 12).Select(i => Math.Clamp(0.08 + 0.35 * wave * ((i % 4) + 1) / 4 + _rng.NextDouble() * 0.12, 0, 1)).ToList();
        var total = cores.Average();
        const long GB = 1_000_000_000;
        var used = (long)(19.6 * GB + wave * 1.4 * GB);
        long rxRate = (long)(1_200_000 + wave * 3_800_000 + _rng.Next(0, 400_000));
        long txRate = (long)(90_000 + _rng.Next(0, 160_000));
        _rx += rxRate; _tx += txRate;

        var processes = includeProcesses
            ? Apps.Select((a, i) => new ProcessSample(1200 + i * 37, a.Name, Math.Max(0, a.Cpu * (0.6 + wave * 0.8) + _rng.NextDouble()), a.Mem + _rng.Next(0, 20_000_000))
                { ProtectedReason = ProtectedProcesses.Reason(1200 + i * 37, a.Name, -1) }).ToList()
            : [];

        return new SystemSample
        {
            Cpu = new CpuSample(total, total * 0.7, total * 0.3, cores, 1 + Math.Round(wave * 3)),
            Memory = new MemorySample
            {
                Total = 34_200_000_000, Available = 34_200_000_000 - used, CommitTotal = used + 6 * GB, CommitLimit = 39_000_000_000,
                Cached = 7_900_000_000, Compressed = 640_000_000, PageFileUsed = 1_200_000_000, PageFileTotal = 4_800_000_000,
            },
            Disk = new DiskIoSample(2_100_000 + wave * 9_000_000, 600_000 + _rng.Next(0, 2_400_000)),
            Network = new NetworkSample(rxRate, txRate, _rx, _tx, "192.168.1.24", "Wi-Fi"),
            Battery = new BatterySample
            {
                Present = true, Percent = 78, Charging = false, OnAc = false, Remaining = TimeSpan.FromMinutes(196),
                FullCapacity = 52_400, DesignCapacity = 60_000, Cycles = 214,
            },
            Processes = processes,
            Uptime = DateTimeOffset.Now - _bootedAt,
            SystemDiskFree = 61_800_000_000,
            SystemDiskTotal = 511_000_000_000,
        };
    }

    public void Dispose() { }
}

/// <summary>Process control that changes nothing (demo mode).</summary>
public sealed class NoOpProcessControl : IProcessControl
{
    public List<(int Pid, bool Force)> Calls { get; } = [];
    public bool Quit(int pid) { Calls.Add((pid, false)); return true; }
    public bool ForceQuit(int pid) { Calls.Add((pid, true)); return true; }
}
