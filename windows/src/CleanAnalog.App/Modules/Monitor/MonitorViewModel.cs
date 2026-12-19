using System.Collections.ObjectModel;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Health;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Monitoring;
using CleanAnalog.Platform.Monitoring;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Monitor;

/// <summary>One process row with Quit and Force Quit.</summary>
public sealed partial class ProcessRow : ObservableObject
{
    public ProcessRow(ProcessSample p) { Update(p); }

    public int Pid { get; private set; }
    [ObservableProperty] string _name = "";
    [ObservableProperty] string _cpuText = "";
    [ObservableProperty] string _memoryText = "";
    [ObservableProperty] string? _protectedReason;
    public bool CanQuit => ProtectedReason == null;
    partial void OnProtectedReasonChanged(string? value) => OnPropertyChanged(nameof(CanQuit));

    public void Update(ProcessSample p)
    {
        Pid = p.Pid;
        Name = p.Name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? p.Name[..^4] : p.Name;
        CpuText = p.CpuPercent is { } c ? (c < 0.05 ? "0" : c.ToString(c < 10 ? "0.0" : "0", System.Globalization.CultureInfo.InvariantCulture)) + "%" : "";
        MemoryText = p.MemoryBytes is { } m ? Fmt.Bytes(m) : "";
        ProtectedReason = p.ProtectedReason is { } why ? L.T(why) : null;
    }
}

public enum ProcessSort { Cpu, Memory }

/// <summary>
/// Monitor (spec 19): live numbers once a second, only while the screen is visible. The sampler runs
/// off the UI thread; quitting a process always asks first and refuses system processes.
/// </summary>
public sealed partial class MonitorViewModel : ObservableObject
{
    public static MonitorViewModel Shared { get; } = new();

    const int TopProcesses = 14;
    static AppServices S => AppServices.Current;

    readonly CleanAnalog.Core.Monitoring.History _cpu = new(), _mem = new(), _rx = new(), _tx = new(), _read = new(), _write = new();
    CancellationTokenSource? _loop;
    ISystemSampler? _sampler;
    readonly object _lock = new();

    MonitorViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() =>
        {
            lock (_lock) { _sampler?.Dispose(); _sampler = null; }
            foreach (var h in new[] { _cpu, _mem, _rx, _tx, _read, _write }) h.Clear();
            Processes.Clear();
        });
    }

    public IProcessControl Control => S.IsDemo ? DemoControl : RealControl;
    static readonly IProcessControl RealControl = new WindowsProcessControl();
    static readonly NoOpProcessControl DemoControl = new();

    public ObservableCollection<ProcessRow> Processes { get; } = [];

    [ObservableProperty] ProcessSort _sort = ProcessSort.Cpu;
    [ObservableProperty] bool _hasSample;

    // CPU
    [ObservableProperty] string _cpuValue = "—";
    [ObservableProperty] string _cpuDetail = "";
    [ObservableProperty] string _cpuQueue = "";
    [ObservableProperty] IReadOnlyList<double> _cpuGraph = [];
    [ObservableProperty] IReadOnlyList<double> _coreLoads = [];
    [ObservableProperty] string _coresText = "";

    // Memory
    [ObservableProperty] string _memValue = "—";
    [ObservableProperty] string _memPressure = "";
    [ObservableProperty] string _memBrush = "RiskSafe";
    [ObservableProperty] string _memDetail = "";
    [ObservableProperty] string _memCommit = "";
    [ObservableProperty] string _memCached = "";
    [ObservableProperty] string _memCompressed = "";
    [ObservableProperty] string _memPageFile = "";
    [ObservableProperty] IReadOnlyList<double> _memGraph = [];

    // Disk and network
    [ObservableProperty] string _diskValue = "—";
    [ObservableProperty] IReadOnlyList<double> _readGraph = [];
    [ObservableProperty] IReadOnlyList<double> _writeGraph = [];
    [ObservableProperty] string _netValue = "—";
    [ObservableProperty] string _netDetail = "";
    [ObservableProperty] IReadOnlyList<double> _rxGraph = [];
    [ObservableProperty] IReadOnlyList<double> _txGraph = [];

    // Battery
    [ObservableProperty] bool _hasBattery;
    [ObservableProperty] string _batteryValue = "";
    [ObservableProperty] string _batteryStatus = "";
    [ObservableProperty] string _batteryHealth = "";
    [ObservableProperty] string _batteryHealthNote = "";
    [ObservableProperty] string _batteryCycles = "";
    [ObservableProperty] string _batteryCapacity = "";
    [ObservableProperty] double _batteryFraction;

    [ObservableProperty] string _uptime = "";

    /// <summary>Starts sampling once a second. Called when the screen becomes visible.</summary>
    public void Start()
    {
        if (_loop != null) return;
        _loop = new CancellationTokenSource();
        var ct = _loop.Token;
        _ = Task.Run(async () =>
        {
            using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
            do
            {
                try
                {
                    SystemSample sample;
                    lock (_lock)
                    {
                        _sampler ??= S.IsDemo ? new DemoSystemSampler() : new WindowsSystemSampler();
                        sample = _sampler.Sample(includeProcesses: true);
                    }
                    if (!ct.IsCancellationRequested) Ui.Post(() => Apply(sample));
                }
                catch (Exception ex) { System.Diagnostics.Debug.WriteLine(ex); }
            }
            while (await timer.WaitForNextTickAsync(ct).ConfigureAwait(false));
        }, ct).ContinueWith(_ => { }, TaskScheduler.Default);
    }

    /// <summary>Stops sampling (screen hidden, window closed).</summary>
    public void Stop()
    {
        _loop?.Cancel();
        _loop = null;
    }

    void Apply(SystemSample s)
    {
        if (_loop == null) return;
        HasSample = true;
        // CPU
        _cpu.Add(s.Cpu.Total);
        CpuValue = Fmt.Percent(s.Cpu.Total);
        CpuDetail = L.F("User {0} · System {1}", Fmt.Percent(s.Cpu.User), Fmt.Percent(s.Cpu.Kernel));
        CpuQueue = s.Cpu.QueueLength is { } q ? L.F("{0:0} waiting for a core", q) : "";
        CpuGraph = _cpu.Values;
        CoreLoads = s.Cpu.PerCore;
        CoresText = s.Cpu.PerCore.Count > 0 ? L.F("{0} logical cores", s.Cpu.PerCore.Count) : "";

        // Memory
        var m = s.Memory;
        _mem.Add(m.UsedFraction);
        MemValue = L.F("{0} of {1}", Fmt.Bytes(m.Used), Fmt.Bytes(m.Total));
        MemPressure = L.F("Pressure: {0}", m.Pressure.Label());
        MemBrush = m.Pressure switch { MemoryPressure.Normal => "RiskSafe", MemoryPressure.Warning => "RiskReview", _ => "RiskCaution" };
        MemDetail = L.F("{0} in use, {1} available", Fmt.Percent(m.UsedFraction), Fmt.Bytes(m.Available));
        MemCommit = m.CommitLimit > 0 ? L.F("{0} of {1}", Fmt.Bytes(m.CommitTotal), Fmt.Bytes(m.CommitLimit)) : "—";
        MemCached = m.Cached > 0 ? Fmt.Bytes(m.Cached) : "—";
        MemCompressed = m.Compressed > 0 ? Fmt.Bytes(m.Compressed) : "—";
        MemPageFile = m.PageFileUsed is { } pu && m.PageFileTotal is { } pt && pt > 0 ? L.F("{0} of {1}", Fmt.Bytes(pu), Fmt.Bytes(pt)) : "—";
        MemGraph = _mem.Values;

        // Disk
        if (s.Disk is { } d)
        {
            _read.Add(d.ReadPerSec); _write.Add(d.WritePerSec);
            DiskValue = L.F("R {0} · W {1}", Rate(d.ReadPerSec), Rate(d.WritePerSec));
            ReadGraph = _read.Values; WriteGraph = _write.Values;
        }
        else DiskValue = L.T("Not available");

        // Network
        if (s.Network is { } n)
        {
            _rx.Add(n.RxPerSec); _tx.Add(n.TxPerSec);
            NetValue = $"↓ {Rate(n.RxPerSec)} · ↑ {Rate(n.TxPerSec)}";
            NetDetail = L.F("Received {0}, sent {1}", Fmt.Bytes(n.TotalRx), Fmt.Bytes(n.TotalTx)) + (n.Ipv4 != null ? $" · {n.InterfaceName} {n.Ipv4}" : "");
            RxGraph = _rx.Values; TxGraph = _tx.Values;
        }
        else NetValue = L.T("Not available");

        // Battery
        var b = s.Battery;
        HasBattery = b.Present;
        if (b.Present)
        {
            BatteryValue = b.Percent is { } p ? $"{p}%" : "—";
            BatteryFraction = (b.Percent ?? 0) / 100.0;
            BatteryStatus = b.StatusText + (b.BatterySaver ? " · " + L.T("Battery saver on") : "");
            BatteryHealth = b.Health is { } h ? Fmt.Percent(Math.Min(1, h)) : L.T("Unknown");
            BatteryHealthNote = b.Health is < 0.8 ? L.T("Below 80%: replacement recommended.") : b.Health != null ? L.T("Capacity compared with new.") : L.T("Windows does not report it for this battery.");
            BatteryCycles = b.Cycles is { } c ? c.ToString() : L.T("Not reported");
            BatteryCapacity = b.FullCapacity is { } f && b.DesignCapacity is { } dc ? L.F("{0:N0} of {1:N0} mWh", f, dc) : "—";
        }

        Uptime = L.F("Up {0} since the last restart", UptimeText(s.Uptime));

        // Processes
        var top = (Sort == ProcessSort.Cpu
                ? s.Processes.OrderByDescending(p => p.CpuPercent ?? -1).ThenByDescending(p => p.MemoryBytes ?? 0)
                : s.Processes.OrderByDescending(p => p.MemoryBytes ?? -1))
            .Where(p => p.Name != "System Idle Process")
            .Take(TopProcesses).ToList();
        if (top.Count > 0) SyncProcesses(top);
    }

    void SyncProcesses(List<ProcessSample> top)
    {
        // Update rows in place so the list does not flicker.
        while (Processes.Count > top.Count) Processes.RemoveAt(Processes.Count - 1);
        for (int i = 0; i < top.Count; i++)
        {
            if (i < Processes.Count) Processes[i].Update(top[i]);
            else Processes.Add(new ProcessRow(top[i]));
        }
    }

    partial void OnSortChanged(ProcessSort value) => OnPropertyChanged(nameof(SortByCpu));
    public bool SortByCpu { get => Sort == ProcessSort.Cpu; set => Sort = value ? ProcessSort.Cpu : ProcessSort.Memory; }

    static string Rate(double bytesPerSec) => L.F("{0}/s", Fmt.Bytes((long)bytesPerSec));
    static string UptimeText(TimeSpan t) => t.TotalDays >= 1 ? L.F("{0} d {1} h", (int)t.TotalDays, t.Hours) : t.TotalHours >= 1 ? L.F("{0} h {1} min", (int)t.TotalHours, t.Minutes) : L.F("{0} min", t.Minutes);

    // ---------- Quit ----------

    [RelayCommand]
    async Task QuitAsync(ProcessRow? row)
    {
        if (row == null || !row.CanQuit) return;
        string[] warn = ProtectedProcesses.NeedsWarning(row.Name) ? [L.T("The taskbar and desktop disappear until Explorer starts again.")] : [];
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.F("Quit {0}?", row.Name),
            Message = L.T("The program is asked to close, and it may ask you about unsaved work."),
            Notes = warn,
            ConfirmText = L.T("Quit"),
        });
        if (!ok) return;
        var done = Control.Quit(row.Pid);
        S.Toasts.Show(done ? L.F("Asked {0} to quit.", row.Name) + (S.IsDemo ? " " + L.T("Demo data: nothing was closed.") : "")
                           : L.F("{0} has no window to close. Use Force Quit if it does not respond.", row.Name));
    }

    [RelayCommand]
    async Task ForceQuitAsync(ProcessRow? row)
    {
        if (row == null || !row.CanQuit) return;
        var notes = new List<string> { L.T("Unsaved changes in this process will be lost.") };
        if (ProtectedProcesses.NeedsWarning(row.Name)) notes.Add(L.T("The taskbar and desktop disappear until Explorer starts again."));
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.F("Force quit {0}?", row.Name),
            Message = L.T("The process is stopped right away."),
            Notes = notes,
            ConfirmText = L.T("Force Quit"),
            Destructive = true,
        });
        if (!ok) return;
        var done = Control.ForceQuit(row.Pid);
        S.Toasts.Show(done ? L.F("Stopped {0}.", row.Name) + (S.IsDemo ? " " + L.T("Demo data: nothing was closed.") : "") : L.F("Could not stop {0}. It may need administrator rights.", row.Name),
            isError: !done);
    }
}
