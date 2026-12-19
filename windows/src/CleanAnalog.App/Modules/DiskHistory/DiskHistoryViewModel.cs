using System.Collections.ObjectModel;
using System.IO;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Services;
using CleanAnalog.Core.DiskHistory;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Drives;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.DiskHistory;

/// <summary>One line of "What took the space", with its next level down.</summary>
public sealed partial class ChangeRow : ObservableObject
{
    public ChangeRow(DiskChange c, PathEnvironment env)
    {
        Change = c;
        Parts = c.Parts.Select(p => new ChangeRow(p, env)).ToList();
        PathText = string.IsNullOrEmpty(c.Path) ? "" : env.Pretty(c.Path);
    }

    public DiskChange Change { get; }
    public string Name => Change.Name;
    public string PathText { get; }
    public string BytesText => (Change.Bytes >= 0 ? "+" : "−") + Fmt.Bytes(Math.Abs(Change.Bytes));
    public bool Grew => Change.Bytes > 0;
    public IReadOnlyList<ChangeRow> Parts { get; }
    public bool HasParts => Parts.Count > 0;
    public bool CanReveal => Change.Kind == DiskChangeKind.Item && !string.IsNullOrEmpty(Change.Path) && (Directory.Exists(Change.Path) || File.Exists(Change.Path));
    public bool IsUnexplained => Change.Kind == DiskChangeKind.Unexplained;
    public string? Tip => Change.Kind switch
    {
        DiskChangeKind.Unexplained => L.T("Space no measured folder accounts for: usually Windows itself (restore points, pagefile.sys, hiberfil.sys, the update cache) or folders outside the checked ones."),
        DiskChangeKind.Merged => L.T("Several smaller changes added together."),
        DiskChangeKind.Rest => L.T("Files directly in this folder, not in any listed subfolder."),
        _ => Change.Before is { } b && Change.After is { } a ? $"{Fmt.Bytes(b)} → {Fmt.Bytes(a)}" : null,
    };
    [ObservableProperty] bool _isExpanded;
}

public sealed record FeedRow(string Title, string DateText, string ChangeText, bool Lost, string? Note, bool Estimated, bool Quiet, DiskEvent? Event);

/// <summary>
/// Disk History (spec 13): how free space on the system drive changed, and which folders took it.
/// Readings come from the background sampler; the first two weeks can be estimated from file dates.
/// </summary>
public sealed partial class DiskHistoryViewModel : ObservableObject
{
    public static DiskHistoryViewModel Shared { get; } = new();
    AppServices S => AppServices.Current;
    DiskHistoryService Svc => DiskHistoryService.Shared;
    CancellationTokenSource? _checkCts;
    int _loadVersion;

    DiskHistoryViewModel()
    {
        // Settings > Disk History is the one place the style lives; the page switcher writes it too.
        // (An older build kept the page's choice in module state, which then hid the setting: drop it.)
        if (S.GetState("diskHistory.style") != null) S.SetState("diskHistory.style", null);
        _styleIndex = StyleFromSettings;
        S.SettingsChanged += () => StyleIndex = StyleFromSettings;
        _periodIndex = int.TryParse(S.GetState("diskHistory.period"), out var pe) && pe is >= 0 and <= 2 ? pe : 1;
        _driveOptions = [SystemDriveName];
        _wantedDrive = S.GetState("diskHistory.drive");
        Svc.Changed += () => Ui.Post(() => _ = LoadAsync());
    }

    public IReadOnlyList<string> PeriodOptions { get; } = [L.Count(7, "day"), L.Count(30, "day"), L.Count(3, "month")];
    public IReadOnlyList<string> StyleOptions { get; } = [L.T("Tide line"), L.T("Chronicle"), L.T("Waterfall")];

    /// <summary>A date in the app language, with the English or the Russian pattern.</summary>
    internal static string When(DateTime d, string en, string ru) => d.ToString(L.IsRussian ? ru : en, L.Culture);
    [ObservableProperty] int _periodIndex;
    [ObservableProperty] int _styleIndex;
    partial void OnPeriodIndexChanged(int value) { S.SetState("diskHistory.period", value.ToString()); SelectedEvent = null; _ = LoadAsync(); }
    int StyleFromSettings => Math.Clamp((int)S.Settings.DiskHistoryStyle, 0, 2);
    partial void OnStyleIndexChanged(int value)
    {
        if (value is >= 0 and <= 2 && value != (int)S.Settings.DiskHistoryStyle)
        {
            S.Settings.DiskHistoryStyle = (Core.Settings.DiskHistoryStyle)value;
            S.SaveSettings();
        }
        OnPropertyChanged(nameof(IsChronicle)); OnPropertyChanged(nameof(IsChart)); OnPropertyChanged(nameof(IsWaterfall));
    }
    // ----- drive switcher: the system drive has the full story, other drives free space only -----
    string? _wantedDrive;
    bool _settingDrives;
    [ObservableProperty] IReadOnlyList<string> _driveOptions;
    [ObservableProperty] int _driveIndex;
    public bool ShowDriveSwitcher => DriveOptions.Count > 1;
    partial void OnDriveOptionsChanged(IReadOnlyList<string> value) => OnPropertyChanged(nameof(ShowDriveSwitcher));
    partial void OnDriveIndexChanged(int value)
    {
        if (_settingDrives) return;
        _wantedDrive = value > 0 && value < DriveOptions.Count ? DriveOptions[value] : null;
        S.SetState("diskHistory.drive", _wantedDrive);
        SelectedEvent = null;
        _ = LoadAsync();
    }
    /// <summary>The drive shown, or null for the system drive.</summary>
    string? OtherDrive => DriveIndex > 0 && DriveIndex < DriveOptions.Count ? DriveOptions[DriveIndex] : null;
    public bool IsOtherDrive => OtherDrive != null;
    string SystemDriveName => S.IsDemo ? "C:" : (Path.GetPathRoot(S.Env.Windows) ?? "C:\\").TrimEnd('\\');

    void SetDriveOptions(IReadOnlyList<string> others)
    {
        var options = new List<string> { SystemDriveName };
        options.AddRange(others.Where(o => !string.Equals(o, SystemDriveName, StringComparison.OrdinalIgnoreCase)));
        if (options.SequenceEqual(DriveOptions, StringComparer.OrdinalIgnoreCase)) return;
        _settingDrives = true;
        try
        {
            DriveOptions = options;
            var at = _wantedDrive == null ? -1 : options.FindIndex(o => string.Equals(o, _wantedDrive, StringComparison.OrdinalIgnoreCase));
            DriveIndex = at > 0 ? at : 0;
        }
        finally { _settingDrives = false; }
    }

    public bool IsChronicle => StyleIndex == 1;
    public bool IsChart => StyleIndex != 1;
    public bool IsWaterfall => StyleIndex == 2;

    DiskHistoryPeriod Period => PeriodIndex switch { 0 => DiskHistoryPeriod.Week, 2 => DiskHistoryPeriod.Quarter, _ => DiskHistoryPeriod.Month };

    [ObservableProperty] DiskTimeline? _timeline;
    [ObservableProperty] DiskEvent? _selectedEvent;
    [ObservableProperty] bool _isLoaded;
    [ObservableProperty] bool _isChecking;
    [ObservableProperty] string _checkProgress = "";

    public ObservableCollection<ChangeRow> Rows { get; } = [];
    public ObservableCollection<FeedRow> Feed { get; } = [];
    public ObservableCollection<string> RecentChecks { get; } = [];

    public bool HasData => Timeline != null;
    public bool IsEmpty => IsLoaded && Timeline == null;
    public string DriveName => OtherDrive ?? SystemDriveName;
    public string FreeNowText => Timeline == null ? "" : L.F("{0} free of {1}", Fmt.Bytes(Timeline.EndFree), Fmt.Bytes(Timeline.Total));
    public string HeadlineText
    {
        get
        {
            if (Timeline is not { } t) return "";
            var days = Math.Max(1, (int)Math.Round(t.SpanDays));
            var span = L.Count(days, "day");
            var ch = t.FreeChange;
            if (Math.Abs(ch) < DiskHistoryAnalysis.MinDelta)
                return days == 1 ? L.F("{0} free space barely changed today.", DriveName) : L.F("{0} free space barely changed in {1}.", DriveName, span);
            if (ch < 0)
                return days == 1 ? L.F("{0} lost {1} of free space today.", DriveName, Fmt.Bytes(-ch)) : L.F("{0} lost {1} of free space in {2}.", DriveName, Fmt.Bytes(-ch), span);
            return days == 1 ? L.F("{0} got {1} of free space back today.", DriveName, Fmt.Bytes(ch)) : L.F("{0} got {1} of free space back in {2}.", DriveName, Fmt.Bytes(ch), span);
        }
    }
    public string PaceText => Timeline?.PaceText(DriveName) ?? "";
    public string StatusText => Timeline == null ? "" : (S.IsDemo ? L.T("Demo data") : L.F("Updated {0}", Fmt.Ago(Timeline.End)));
    public string HonestNote
    {
        get
        {
            if (Timeline is not { } t) return "";
            var notes = new List<string>();
            if (t.IsPartial) notes.Add(L.F("History starts {0}: CleanAnalog keeps it from its first run.", Fmt.Ago(t.Start)));
            if (t.EstimatedUntil != null) notes.Add(L.T("The dashed part is estimated from file dates: Windows keeps no record of free space, and files deleted before that are not seen."));
            return string.Join(" ", notes);
        }
    }

    DiskComparison? Comparison => SelectedEvent?.Comparison ?? (SelectedEvent == null ? Timeline?.Comparison : null);
    public string BreakdownTitle
    {
        get
        {
            var lost = SelectedEvent?.FreeChange is { } f ? f < 0 : (Comparison?.FreeLost ?? 0) >= 0;
            return lost ? L.T("What took the space") : L.T("Where the space came from");
        }
    }
    public string BreakdownSubtitle
    {
        get
        {
            if (IsOtherDrive)
                return L.F("Folder checks cover the system drive and the user folder only, so changes on {0} are not split by folder. Space Map shows what it holds.", DriveName);
            if (Comparison is not { } c)
                return SelectedEvent != null ? L.T("No folder check around this day, so it cannot be split by folder.") : L.T("Needs two folder checks. The first one runs in the background, or press Check folders now.");
            var range = $"{When(c.FromDate.LocalDateTime, "MMM d, HH:mm", "d MMM, HH:mm")} → {When(c.ToDate.LocalDateTime, "MMM d, HH:mm", "d MMM, HH:mm")}";
            if (c.Estimated) range = L.F("{0} · estimated", range);
            return (SelectedEvent != null ? SelectedEvent.Title + " · " : "") + range;
        }
    }
    public bool HasSelectedEvent => SelectedEvent != null;

    partial void OnTimelineChanged(DiskTimeline? value) => Refresh();
    partial void OnSelectedEventChanged(DiskEvent? value) => Refresh();
    partial void OnIsLoadedChanged(bool value) => OnPropertyChanged(nameof(IsEmpty));

    void Refresh()
    {
        Rows.ReplaceWith(Comparison?.Rows(10, S.Env).Select(r => new ChangeRow(r, S.Env)) ?? []);
        foreach (var p in new[] { nameof(HasData), nameof(IsEmpty), nameof(FreeNowText), nameof(HeadlineText), nameof(PaceText), nameof(StatusText),
                     nameof(HonestNote), nameof(BreakdownTitle), nameof(BreakdownSubtitle), nameof(HasSelectedEvent), nameof(DriveName), nameof(IsOtherDrive) })
            OnPropertyChanged(p);
    }

    public async Task LoadAsync()
    {
        var version = ++_loadVersion;
        var period = Period;
        var other = OtherDrive;
        var (timeline, checks, names) = await Task.Run(() =>
        {
            var r = Svc.Recorder;
            var samples = r.Store.Load();
            var drives = AppDrives.Fixed();
            // Drives seen in the history or attached now, so a drive gets its tab from its first reading.
            var names = DriveHistory.Names(samples).Union(drives.Where(d => !d.IsSystem).Select(d => d.Name), StringComparer.OrdinalIgnoreCase)
                .OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
            var journal = S.Journal.ReadAll();
            var now = DateTimeOffset.Now;
            DiskSample? live;
            if (other != null)
            {
                samples = DriveHistory.For(samples, other);
                var d = drives.FirstOrDefault(x => string.Equals(x.Name, other, StringComparison.OrdinalIgnoreCase));
                live = d == null ? null : new DiskSample { Date = now, Free = d.Free, Total = d.Total };
                journal = d == null ? [] : journal.Where(j => j.Paths.Count > 0 && d.Contains(j.Paths[0])).ToList();
            }
            else live = r.Live();
            var t = DiskHistoryAnalysis.Timeline(samples, period, live, journal, S.Env, now);
            var c = other != null ? [] : DiskHistoryAnalysis.RecentChecks(samples, S.Env, now, TimeSpan.FromDays(S.IsDemo ? 3 : 1));
            return (t, c, names);
        });
        if (version != _loadVersion) return;
        SetDriveOptions(names);
        if (OtherDrive != other) { _ = LoadAsync(); return; } // the saved drive just appeared in the list
        if (SelectedEvent != null && timeline?.Events.Any(e => e.Time == SelectedEvent.Time) != true) SelectedEvent = null;
        Timeline = timeline;
        Feed.ReplaceWith(timeline?.Feed.Select(ToFeedRow) ?? []);
        RecentChecks.ReplaceWith(checks.Select(c =>
        {
            var what = c.Headline(c.FreeLost >= 0) is { } h ? (c.FreeLost >= 0 ? L.F("mostly {0}", h) : L.F("back from {0}", h)) : L.T("no big changes");
            var sign = c.FreeLost > 0 ? "−" : "+";
            return L.F("{0} → {1}: {2} free, {3}", When(c.FromDate.LocalDateTime, "MMM d HH:mm", "d MMM HH:mm"), When(c.ToDate.LocalDateTime, "HH:mm", "HH:mm"),
                sign + Fmt.Bytes(Math.Abs(c.FreeLost)), what);
        }));
        IsLoaded = true;
    }

    static FeedRow ToFeedRow(DiskFeedEntry f)
    {
        var date = f.From == f.To ? When(f.From, "ddd, MMM d", "ddd, d MMM") : $"{When(f.From, "MMM d", "d MMM")} – {When(f.To, "MMM d", "d MMM")}";
        var change = (f.FreeChange < 0 ? "−" : "+") + Fmt.Bytes(Math.Abs(f.FreeChange));
        var title = f.Event?.Title ?? (f.Days == 1 ? L.T("A quiet day") : L.Count(f.Days, "quiet day"));
        return new FeedRow(title, date, change, f.FreeChange < 0, f.Note, f.Estimated, f.IsQuiet, f.Event);
    }

    /// <summary>Reload (also what <c>--scan</c> runs).</summary>
    [RelayCommand] Task Scan() => LoadAsync();
    [RelayCommand] void SelectEvent(DiskEvent? e) => SelectedEvent = e;
    [RelayCommand] void ShowWholePeriod() => SelectedEvent = null;
    [RelayCommand] void ToggleRow(ChangeRow? r) { if (r is { HasParts: true }) r.IsExpanded = !r.IsExpanded; }
    [RelayCommand] void Reveal(ChangeRow? r) { if (r?.CanReveal == true) ShellActions.Reveal(r.Change.Path); }
    [RelayCommand] void OpenSpaceMap() => S.Navigation.Go("spaceMap");
    [RelayCommand] void OpenMaintenance() => S.Navigation.Go("maintenance");

    [RelayCommand]
    async Task CheckFoldersAsync()
    {
        if (IsChecking) { _checkCts?.Cancel(); return; }
        _checkCts = new CancellationTokenSource();
        IsChecking = true;
        CheckProgress = L.T("Checking folders…");
        var progress = new Progress<DiskWalkProgress>(p => CheckProgress = L.F("Checking {0}", S.Env.Pretty(p.CurrentPath)));
        try
        {
            await Svc.CheckFoldersAsync(progress, _checkCts.Token);
            S.Toasts.Show(L.T("Folder check done."));
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { S.Toasts.Error(L.F("Folder check failed: {0}", ex.Message)); }
        finally { IsChecking = false; CheckProgress = ""; await LoadAsync(); }
    }
}
