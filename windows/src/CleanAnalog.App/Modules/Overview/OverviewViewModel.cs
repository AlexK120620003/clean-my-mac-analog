using System.Collections.ObjectModel;
using CleanAnalog.App.Background;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Health;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Monitoring;
using CleanAnalog.Core.SmartScan;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Overview;

/// <summary>One legend row of the disk card.</summary>
public sealed record DiskLegendRow(string Title, string SizeText, string BrushKey, string PercentText);

/// <summary>A compact row for another fixed drive on the disk card.</summary>
public sealed record DriveRow(string Title, string FreeText, string FactsText, double UsedFraction, string BrushKey);

/// <summary>One factor that takes points off the health score.</summary>
public sealed record FactorRow(string Title, string PenaltyText);

/// <summary>Live readings in the language of the moment (Core keeps its own texts in English).</summary>
public static class LiveText
{
    /// <summary>"Charging", "Charged", "On battery, 2 h 10 min left".</summary>
    public static string Battery(BatterySample b)
    {
        if (!b.Present) return L.T("No battery");
        if (b.Charging) return L.T("Charging");
        if (b.OnAc) return L.T(b.Percent >= 95 ? "Charged" : "Plugged in, not charging");
        return b.Remaining is { } r && r.TotalMinutes >= 1
            ? L.F("On battery, {0} h {1} min left", (int)r.TotalHours, r.Minutes)
            : L.T("On battery");
    }

    /// <summary>"3 d 4 h", "2 h 5 min", "12 min".</summary>
    public static string Uptime(TimeSpan t) =>
        t.TotalDays >= 1 ? L.F("{0} d {1} h", (int)t.TotalDays, t.Hours)
        : t.TotalHours >= 1 ? L.F("{0} h {1} min", (int)t.TotalHours, t.Minutes)
        : L.F("{0} min", t.Minutes);
}

/// <summary>Overview (spec 4): disk card, Smart Scan cards and "Run safe actions", live health.</summary>
public sealed partial class OverviewViewModel : ObservableObject
{
    public static OverviewViewModel Shared { get; } = new();

    static AppServices S => AppServices.Current;
    CancellationTokenSource? _measureCts;

    OverviewViewModel()
    {
        Health.Updated += RefreshLive;
        Scan.PropertyChanged += (_, e) => { if (e.PropertyName is nameof(SmartScanService.IsScanning)) OnPropertyChanged(nameof(ScanButtonText)); };
        S.EnvironmentChanged += () => Ui.Post(() => { _measureCts?.Cancel(); RefreshDisk(); RefreshLive(); });
        S.SettingsChanged += () => OnPropertyChanged(nameof(StatusText));
        // A shared view model: its texts are made in the language of the moment, so make them again.
        L.Changed += () => Ui.Post(() =>
        {
            OnPropertyChanged(nameof(ScanButtonText));
            OnPropertyChanged(nameof(StatusText));
            RefreshDisk();
            RefreshLive();
        });
        RefreshDisk();
        RefreshLive();
    }

    public SmartScanService Scan => SmartScanService.Shared;
    public HealthMonitor Health => HealthMonitor.Shared;

    /// <summary>App.xaml.cs "--scan" runs this.</summary>
    public IAsyncRelayCommand ScanCommand => Scan.ScanCommand;

    public string ScanButtonText => L.T(Scan.IsScanning ? "Scanning…" : Scan.HasRun || Scan.LastSnapshot != null ? "Scan again" : "Smart Scan");
    public string StatusText => (S.Settings.DryRun ? L.T("Dry run on") : "") + (S.IsDemo ? (S.Settings.DryRun ? " · " : "") + L.T("demo data") : "");

    // ---------- Disk card ----------
    [ObservableProperty] string _diskName = L.T("System disk");
    [ObservableProperty] string _diskFacts = "";
    [ObservableProperty] string _diskPercent = "";
    [ObservableProperty] string _diskFree = "";
    [ObservableProperty] string _diskNote = "";
    [ObservableProperty] IReadOnlyList<DonutSegment> _diskSegments = [];
    public ObservableCollection<DiskLegendRow> DiskLegend { get; } = [];
    /// <summary>The other fixed drives (the breakdown above is the system drive's).</summary>
    public ObservableCollection<DriveRow> OtherDrives { get; } = [];
    [ObservableProperty] bool _hasOtherDrives;

    public void RefreshDisk()
    {
        var v = DiskOverview.Volume();
        if (v == null) { DiskFacts = L.T("Could not read the system disk."); return; }
        DiskName = v.Name;
        DiskFacts = $"{v.FileSystem} · {Fmt.Bytes(v.Total)} · " + L.F("{0} used", Fmt.Bytes(v.Used));
        DiskPercent = Fmt.Percent(v.UsedFraction);
        DiskFree = L.F("{0} free", Fmt.Bytes(v.Free));
        var cached = DiskOverview.Cached();
        var slices = DiskBreakdown.Fit(v.Total, v.Free, cached?.Slices ?? []);
        DiskNote = cached is { } c ? L.F("Folder sizes measured {0}.", Fmt.Ago(c.At)) : L.T("Measuring folders…");
        var brushes = DiskOverview.Categories.ToDictionary(c => c.Id, c => c.Brush);
        DiskSegments = slices.Where(s => s.Id != DiskBreakdown.FreeId)
            .Select(s => new DonutSegment(v.Total > 0 ? (double)s.Bytes / v.Total : 0, brushes.GetValueOrDefault(s.Id, "Muted"))).ToList();
        DiskLegend.ReplaceWith(slices.Where(s => s.Bytes > 0 || s.Id == DiskBreakdown.FreeId).Select(s =>
            new DiskLegendRow(L.T(s.Title), Fmt.Bytes(s.Bytes), brushes.GetValueOrDefault(s.Id, "Muted"), v.Total > 0 ? Fmt.Percent((double)s.Bytes / v.Total) : "")));

        RefreshOtherDrives();
        if (DiskOverview.IsStale) _ = MeasureAsync();
    }

    void RefreshOtherDrives()
    {
        IReadOnlyList<Core.Drives.DriveEntry> drives;
        try { drives = AppDrives.Fixed(); } catch { drives = []; }
        OtherDrives.ReplaceWith(drives.Where(d => !d.IsSystem).Select(d => new DriveRow(
            d.Title, L.F("{0} free", Fmt.Bytes(d.Free)), $"{(string.IsNullOrEmpty(d.FileSystem) ? "" : d.FileSystem + " · ")}{Fmt.Bytes(d.Total)} · " + L.F("{0} used", Fmt.Percent(d.UsedFraction)),
            d.UsedFraction, LevelBrush(d.Free, d.Total))));
        HasOtherDrives = OtherDrives.Count > 0;
    }

    static string LevelBrush(long free, long total) =>
        DiskLevels.Of(free, total) switch { DiskLevel.Ok => "Accent", DiskLevel.Low => "RiskReview", _ => "RiskCaution" };

    async Task MeasureAsync()
    {
        if (_measureCts != null) return;
        _measureCts = new CancellationTokenSource();
        try
        {
            await DiskOverview.MeasureAsync(_measureCts.Token);
            await Task.Delay(50);
        }
        catch { }
        finally { _measureCts = null; }
        RefreshDisk();
    }

    [RelayCommand] void OpenDiskHistory() => S.Navigation.Go("diskHistory");
    [RelayCommand] void OpenSpaceMap() => S.Navigation.Go("spaceMap");
    [RelayCommand] void OpenMonitor() => S.Navigation.Go("monitor");

    // ---------- Health and live readings ----------
    [ObservableProperty] int _score = 100;
    [ObservableProperty] string _grade = "Good";
    [ObservableProperty] string _gradeBrush = "RiskSafe";
    [ObservableProperty] IReadOnlyList<DonutSegment> _scoreSegments = [];
    public ObservableCollection<FactorRow> Factors { get; } = [];
    [ObservableProperty] bool _noFactors = true;

    [ObservableProperty] string _memoryValue = "—";
    [ObservableProperty] string _memoryDetail = "";
    [ObservableProperty] string _memoryBrush = "RiskSafe";
    [ObservableProperty] string _batteryValue = "—";
    [ObservableProperty] string _batteryDetail = "";
    [ObservableProperty] string _freeLabel = "Disk free";
    [ObservableProperty] string _freeValue = "—";
    [ObservableProperty] string _freeDetail = "";
    [ObservableProperty] string _freeBrush = "RiskSafe";
    [ObservableProperty] string _cpuValue = "—";
    [ObservableProperty] string _cpuDetail = "";

    void RefreshLive()
    {
        var score = Health.Score;
        Score = score.Value;
        Grade = score.Grade.Label();
        GradeBrush = score.Grade switch { HealthGrade.Good => "RiskSafe", HealthGrade.Fair => "RiskReview", _ => "RiskCaution" };
        ScoreSegments = [new DonutSegment(score.Value / 100.0, GradeBrush)];
        Factors.ReplaceWith(score.Factors.Select(f => new FactorRow(L.T(f.Title), $"−{f.Penalty}")));
        NoFactors = score.Factors.Count == 0;

        if (Health.Sample is not { } s) return;
        var m = s.Memory;
        MemoryValue = m.Pressure.Label();
        MemoryBrush = m.Pressure switch { MemoryPressure.Normal => "RiskSafe", MemoryPressure.Warning => "RiskReview", _ => "RiskCaution" };
        MemoryDetail = m.Total > 0 ? L.F("{0} of {1} used", Fmt.Bytes(m.Used), Fmt.Bytes(m.Total)) : "";

        var b = s.Battery;
        if (!b.Present) { BatteryValue = L.T("None"); BatteryDetail = L.T("This PC has no battery."); }
        else
        {
            BatteryValue = b.Percent is { } p ? $"{p}%" : "—";
            var parts = new List<string> { LiveText.Battery(b) };
            if (b.Health is { } h) parts.Add(L.F("health {0}%", Math.Round(h * 100)));
            if (b.Cycles is { } cy) parts.Add(L.F("{0} cycles", cy));
            BatteryDetail = string.Join(", ", parts);
        }

        // The fullest fixed drive: the system drive unless another one is lower on space.
        if (AppDrives.ForHealth(s.SystemDiskFree, s.SystemDiskTotal) is { Total: > 0 } disk)
        {
            var (name, free, total) = disk;
            FreeLabel = name == null ? L.T("Disk free") : L.F("Free on {0}", name);
            FreeValue = Fmt.Bytes(free);
            FreeDetail = L.F("{0} of {1}", Fmt.Percent((double)free / total), Fmt.Bytes(total));
            FreeBrush = DiskLevels.Of(free, total) switch { DiskLevel.Ok => "RiskSafe", DiskLevel.Low => "RiskReview", _ => "RiskCaution" };
        }
        CpuValue = Fmt.Percent(s.Cpu.Total);
        CpuDetail = L.F("Up {0}", LiveText.Uptime(s.Uptime));
    }

    /// <summary>Called when the screen becomes visible.</summary>
    public void Activated()
    {
        Health.Refresh();
        RefreshDisk();
    }
}
