using System.Collections.ObjectModel;
using CleanAnalog.App.Background;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Health;
using CleanAnalog.Core.Settings;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Tray;

/// <summary>One row (Classic) or tile (Tiles) of the popup. A click opens the matching screen.</summary>
public sealed record TrayMetric(string Glyph, string Title, string Value, string Detail, string ModuleId, string DotBrush)
{
    public IRelayCommand OpenCommand => new RelayCommand(() => App.Instance.ShowMainWindow(ModuleId));
}

public sealed record TrayAlert(string Title, string Detail, string Brush, string ModuleId)
{
    public IRelayCommand OpenCommand => new RelayCommand(() => App.Instance.ShowMainWindow(ModuleId));
}

/// <summary>The tray popup (spec 27.2): health score, Smart Scan, metrics, alerts, footer.</summary>
public sealed partial class TrayViewModel : ObservableObject
{
    static AppServices S => AppServices.Current;

    public TrayViewModel()
    {
        HealthMonitor.Shared.Updated += Refresh;
        S.SettingsChanged += Refresh;
        Scan.PropertyChanged += (_, _) => OnPropertyChanged(nameof(ScanAge));
        Refresh();
    }

    public SmartScanService Scan => SmartScanService.Shared;

    public ObservableCollection<TrayMetric> Metrics { get; } = [];
    public ObservableCollection<TrayAlert> Alerts { get; } = [];

    [ObservableProperty] int _score;
    [ObservableProperty] string _grade = "";
    [ObservableProperty] string _gradeBrush = "RiskSafe";
    [ObservableProperty] IReadOnlyList<DonutSegment> _scoreSegments = [];
    [ObservableProperty] string _factorsText = "";
    [ObservableProperty] string _compactLine = "";
    [ObservableProperty] string _footerText = "";
    [ObservableProperty] bool _hasAlerts;
    [ObservableProperty] TrayStyle _style;

    public bool IsTiles => Style == TrayStyle.Tiles;
    public bool IsCompact => Style == TrayStyle.Compact;
    public bool IsTide => Style == TrayStyle.Tide;
    public bool ShowRows => Style is TrayStyle.Classic or TrayStyle.Tide;
    partial void OnStyleChanged(TrayStyle value)
    {
        OnPropertyChanged(nameof(IsTiles)); OnPropertyChanged(nameof(IsCompact)); OnPropertyChanged(nameof(IsTide)); OnPropertyChanged(nameof(ShowRows));
    }

    /// <summary>Under "Run safe actions": follows Settings > Dry run live.</summary>
    public string SafeActionsNote => S.Settings.DryRun ? "Safe junk only. Dry run is on: nothing changes." : "Safe junk only. Items go to the Recycle Bin.";

    public string ScanAge => Scan.IsScanning ? Scan.ProgressText
        : Scan.LastSnapshot is { } s ? $"Last scan {Fmt.Ago(s.FinishedAt)}" : "Not scanned yet";

    public void Refresh()
    {
        Style = S.Settings.TrayStyle;
        OnPropertyChanged(nameof(SafeActionsNote));
        var h = HealthMonitor.Shared;
        var score = h.Score;
        Score = score.Value;
        Grade = score.Grade.Label();
        GradeBrush = score.Grade switch { HealthGrade.Good => "RiskSafe", HealthGrade.Fair => "RiskReview", _ => "RiskCaution" };
        ScoreSegments = [new DonutSegment(score.Value / 100.0, GradeBrush)];
        FactorsText = score.Factors.Count == 0 ? "No problems found." : string.Join(" · ", score.Factors.Take(3).Select(f => $"{f.Title} −{f.Penalty}"));
        OnPropertyChanged(nameof(ScanAge));

        var list = new List<TrayMetric>();
        if (h.Sample is { } s)
        {
            if (s.SystemDiskFree is { } free && s.SystemDiskTotal is { } total && total > 0)
            {
                var level = DiskLevels.Of(free, total);
                list.Add(new("\uEDA2", "Disk", $"{Fmt.Bytes(free)} free", $"{Fmt.Percent(1 - (double)free / total)} of {Fmt.Bytes(total)} used", "overview",
                    level switch { DiskLevel.Ok => "RiskSafe", DiskLevel.Low => "RiskReview", _ => "RiskCaution" }));
            }
            var m = s.Memory;
            list.Add(new("\uE964", "Memory", m.Pressure.Label(), m.Total > 0 ? $"{Fmt.Bytes(m.Used)} of {Fmt.Bytes(m.Total)}" : "", "monitor",
                m.Pressure switch { MemoryPressure.Normal => "RiskSafe", MemoryPressure.Warning => "RiskReview", _ => "RiskCaution" }));
            list.Add(new("\uE950", "CPU", Fmt.Percent(s.Cpu.Total), $"Up {Uptime(s.Uptime)}", "monitor", s.Cpu.Total > 0.85 ? "RiskReview" : "RiskSafe"));
            if (s.Battery.Present)
                list.Add(new("\uE83F", "Battery", s.Battery.Percent is { } p ? $"{p}%" : "—", s.Battery.StatusText, "monitor",
                    s.Battery.Percent is < 15 && !s.Battery.OnAc ? "RiskReview" : "RiskSafe"));
            if (s.Network is { } n)
                list.Add(new("\uE968", "Network", $"↓ {Rate(n.RxPerSec)}", $"↑ {Rate(n.TxPerSec)}" + (n.Ipv4 != null ? $" · {n.Ipv4}" : ""), "monitor", "Accent"));
            CompactLine = $"{Grade} · {(s.SystemDiskFree is { } f2 ? Fmt.Bytes(f2) + " free" : "")} · memory {m.Pressure.Label().ToLowerInvariant()} · CPU {Fmt.Percent(s.Cpu.Total)}";
        }
        Metrics.ReplaceWith(list);

        Alerts.ReplaceWith(h.Alerts.Select(a => new TrayAlert(a.Title, a.Detail,
            a.Severity switch { AlertSeverity.Critical => "RiskCaution", AlertSeverity.Warning => "RiskReview", _ => "Accent" }, a.ModuleId)));
        HasAlerts = Alerts.Count > 0;

        var parts = new List<string>();
        parts.Add(BackgroundServices.NextRunText ?? "Scheduled cleanup off");
        parts.Add(S.Settings.LaunchAtLogin ? "Starts at sign-in" : "Not started at sign-in");
        FooterText = string.Join(" · ", parts);
    }

    static string Rate(double bytesPerSec) => Fmt.Bytes((long)bytesPerSec) + "/s";
    static string Uptime(TimeSpan t) => t.TotalDays >= 1 ? $"{(int)t.TotalDays} d {t.Hours} h" : $"{(int)t.TotalHours} h {t.Minutes} min";

    [RelayCommand] void OpenApp() => App.Instance.ShowMainWindow();
    [RelayCommand] void OpenSettings() => App.Instance.ShowMainWindow("settings");
    [RelayCommand] void Quit() => System.Windows.Application.Current.Shutdown();
}
