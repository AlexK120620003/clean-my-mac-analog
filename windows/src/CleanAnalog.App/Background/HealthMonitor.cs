using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Health;
using CleanAnalog.Core.Monitoring;
using CleanAnalog.Platform.Monitoring;
using CommunityToolkit.Mvvm.ComponentModel;

namespace CleanAnalog.App.Background;

/// <summary>
/// Background sampler (spec 27.5): every 10 seconds reads disk, memory and CPU, keeps how long
/// pressure and CPU load have lasted, computes the health score and the active alerts, and posts a
/// notification when an alert turns on or gets worse (respecting each kind's quiet period).
/// </summary>
public sealed partial class HealthMonitor : ObservableObject
{
    public static HealthMonitor Shared { get; } = new();

    const string GateKey = "tray.alertGate";
    static readonly TimeSpan Interval = TimeSpan.FromSeconds(10);

    readonly SustainTracker _pressure = new(), _cpu = new();
    readonly History _cpuHistory = new(30);
    readonly object _lock = new();
    ISystemSampler? _sampler;
    System.Threading.Timer? _timer;
    AlertGate? _gate;
    int _busy;

    [ObservableProperty] HealthScore _score = new(100, []);
    [ObservableProperty] IReadOnlyList<HealthAlert> _alerts = [];
    [ObservableProperty] SystemSample? _sample;

    /// <summary>Raised on the UI thread after every reading.</summary>
    public event Action? Updated;

    static AppServices S => AppServices.Current;

    public bool IsRunning => _timer != null;

    public void Start()
    {
        if (_timer != null) return;
        S.EnvironmentChanged += () => { lock (_lock) { _sampler?.Dispose(); _sampler = null; } _cpuHistory.Clear(); Refresh(); };
        SmartScanService.Shared.Finished += Recompute;
        // Alert titles are made in the language of the moment: make them again when it changes.
        Core.Localization.L.Changed += () => Ui.Post(Recompute);
        _timer = new System.Threading.Timer(_ => Tick(), null, TimeSpan.FromSeconds(1), Interval);
    }

    public void Stop()
    {
        _timer?.Dispose();
        _timer = null;
        lock (_lock) { _sampler?.Dispose(); _sampler = null; }
    }

    /// <summary>Takes a reading now (the tray popup and Overview call this when they open).</summary>
    public void Refresh() => Task.Run(Tick);

    void Tick()
    {
        if (Interlocked.Exchange(ref _busy, 1) == 1) return;
        try
        {
            SystemSample sample;
            lock (_lock)
            {
                _sampler ??= S.IsDemo ? new DemoSystemSampler() : new WindowsSystemSampler();
                sample = _sampler.Sample(includeProcesses: false);
            }
            try { AppDrives.Fixed(); } catch { } // refresh the other drives off the UI thread
            Ui.Post(() => Apply(sample));
        }
        catch (Exception ex) { System.Diagnostics.Debug.WriteLine(ex); }
        finally { Interlocked.Exchange(ref _busy, 0); }
    }

    void Apply(SystemSample sample)
    {
        var now = sample.At;
        _pressure.Update(sample.Memory.Pressure != MemoryPressure.Normal, now);
        _cpu.Update(sample.Cpu.Total > HealthThresholds.Standard.HighCpu, now);
        _cpuHistory.Add(sample.Cpu.Total);
        Sample = sample;
        Recompute();
        Notify();
    }

    public HealthInputs Inputs(DateTimeOffset? at = null)
    {
        var now = at ?? DateTimeOffset.Now;
        var s = Sample;
        var disk = AppDrives.ForHealth(s?.SystemDiskFree, s?.SystemDiskTotal); // the fullest fixed drive
        return new HealthInputs
        {
            DiskFreeBytes = disk?.Free ?? s?.SystemDiskFree,
            DiskTotalBytes = disk?.Total ?? s?.SystemDiskTotal,
            DiskName = disk?.Name,
            MemoryPressure = s?.Memory.Pressure,
            PressureSustained = _pressure.Duration(now),
            CpuAverage = _cpuHistory.Count > 0 ? _cpuHistory.Values.Average() : null,
            CpuSustained = _cpu.Duration(now),
            Scan = SmartScanService.Shared.LastSnapshot,
            Now = now,
        };
    }

    void Recompute()
    {
        var inputs = Inputs();
        Score = HealthScore.Compute(inputs);
        Alerts = HealthAlertRules.Active(inputs);
        Updated?.Invoke();
    }

    void Notify()
    {
        _gate ??= AlertGate.Deserialize(S.GetState(GateKey));
        var enabled = HealthAlertKinds.Enabled(S.Settings.Notifications);
        var post = _gate.ToNotify(Alerts, enabled, DateTimeOffset.Now);
        if (post.Count == 0) return;
        foreach (var a in post) Notifier.Show(a.Title, a.Detail, a.ModuleId);
        S.SetState(GateKey, _gate.Serialize());
    }
}
