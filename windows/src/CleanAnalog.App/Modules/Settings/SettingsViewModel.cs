using System.Collections.ObjectModel;
using System.IO;
using System.Windows.Media;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Settings;
using CleanAnalog.Platform.Settings;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Settings;

/// <summary>One option of a segmented control or icon picker.</summary>
public sealed partial class Choice : ObservableObject
{
    readonly ChoiceGroup _group;
    readonly bool _translate;
    public Choice(ChoiceGroup group, string label, object value, string? glyph = null, bool translate = true)
    {
        _group = group; Key = label; Value = value; Glyph = glyph; _translate = translate;
    }

    /// <summary>The English label, also the translation key.</summary>
    public string Key { get; }
    /// <summary>The label in the language of the moment (made when shown: the view model lives for the whole session).</summary>
    public string Label => _translate ? L.T(Key) : Key;
    public void Relocalize() => OnPropertyChanged(nameof(Label));
    public object Value { get; }
    public string? Glyph { get; }
    [ObservableProperty] ImageSource? _image;
    [ObservableProperty] bool _isSelected;

    partial void OnIsSelectedChanged(bool value)
    {
        if (value) _group.Picked(this);
        else if (_group.Selected == this) IsSelected = true; // a segmented control always has one choice
    }
}

/// <summary>A row of mutually exclusive choices bound to one setting.</summary>
public sealed class ChoiceGroup
{
    readonly Action<object> _apply;
    bool _quiet;

    public ChoiceGroup(Action<object> apply) { _apply = apply; }

    public ObservableCollection<Choice> Items { get; } = [];
    public Choice? Selected { get; private set; }

    public ChoiceGroup Add(string label, object value, string? glyph = null, bool translate = true) { Items.Add(new Choice(this, label, value, glyph, translate)); return this; }

    public void Relocalize() { foreach (var i in Items) i.Relocalize(); }

    /// <summary>Shows a value without applying it.</summary>
    public void Show(object value)
    {
        _quiet = true;
        Selected = Items.FirstOrDefault(i => Equals(i.Value, value));
        foreach (var i in Items) i.IsSelected = ReferenceEquals(i, Selected);
        _quiet = false;
    }

    internal void Picked(Choice c)
    {
        if (_quiet) return;
        var previous = Selected;
        Selected = c;
        foreach (var i in Items) if (!ReferenceEquals(i, c) && i.IsSelected) { _quiet = true; i.IsSelected = false; _quiet = false; }
        if (!ReferenceEquals(previous, c)) _apply(c.Value);
    }
}

/// <summary>A value with a label, for combo boxes.</summary>
public sealed record Option(string Label, int Value)
{
    public override string ToString() => Label;
}

public sealed partial class ExclusionItem(string path, string display) : ObservableObject
{
    public string Path { get; } = path;
    public string Display { get; } = display;
}

public sealed partial class NotificationKind : ObservableObject
{
    readonly Func<bool> _get;
    readonly Action<bool> _set;
    readonly string _key;
    public NotificationKind(string title, string glyph, Func<bool> get, Action<bool> set) { _key = title; Glyph = glyph; _get = get; _set = set; }
    public string Title => L.T(_key);
    public string Glyph { get; }
    public bool IsOn
    {
        get => _get();
        set { if (value == _get()) return; _set(value); OnPropertyChanged(); }
    }
    public void Refresh() { OnPropertyChanged(nameof(IsOn)); OnPropertyChanged(nameof(Title)); }
}

/// <summary>
/// Settings (spec 26). Every change mutates AppServices.Current.Settings and calls SaveSettings();
/// the shell, the theme and the modules react to SettingsChanged. In a --demo session nothing is
/// written to disk.
/// </summary>
public sealed partial class SettingsViewModel : ObservableObject
{
    public static SettingsViewModel Shared { get; } = new();

    AppServices S => AppServices.Current;
    AppSettings Set => S.Settings;
    readonly ISystemStatus _status = new WindowsSystemStatus();
    bool _loading;

    SettingsViewModel()
    {
        Appearance = new ChoiceGroup(v => Change(() => Set.Appearance = (Appearance)v))
            .Add("System", Core.Settings.Appearance.System).Add("Light", Core.Settings.Appearance.Light).Add("Dark", Core.Settings.Appearance.Dark);
        // Language names stay in their own language, so they can be found whichever one is on.
        Language = new ChoiceGroup(v => Change(() => Set.Language = (Core.Localization.AppLanguage)v))
            .Add("System", Core.Localization.AppLanguage.System)
            .Add("English", Core.Localization.AppLanguage.English, translate: false).Add("Русский", Core.Localization.AppLanguage.Russian, translate: false);
        Animations = new ChoiceGroup(v => { if (_loading) return; Theme.Motion.Mode = (Theme.MotionMode)v; S.NotifySettingsChanged(); })
            .Add("Match Windows", Theme.MotionMode.System).Add("Always", Theme.MotionMode.On).Add("Off", Theme.MotionMode.Off);
        Navigation = new ChoiceGroup(v => Change(() => Set.Navigation = (NavigationStyle)v))
            .Add("Sidebar", NavigationStyle.Sidebar, "\uE700").Add("Tabs", NavigationStyle.Tabs, "\uE8A9").Add("Dock", NavigationStyle.Dock, "\uE8FC");
        TrayStyle = new ChoiceGroup(v => Change(() => Set.TrayStyle = (TrayStyle)v))
            .Add("Classic", Core.Settings.TrayStyle.Classic).Add("Tide", Core.Settings.TrayStyle.Tide)
            .Add("Tiles", Core.Settings.TrayStyle.Tiles).Add("Compact", Core.Settings.TrayStyle.Compact);
        DiskHistoryStyle = new ChoiceGroup(v => Change(() => Set.DiskHistoryStyle = (DiskHistoryStyle)v))
            .Add("Tide line", Core.Settings.DiskHistoryStyle.TideLine).Add("Chronicle", Core.Settings.DiskHistoryStyle.Chronicle)
            .Add("Waterfall", Core.Settings.DiskHistoryStyle.Waterfall);
        AppIcon = new ChoiceGroup(v => Change(() => Set.AppIcon = (AppIconStyle)v))
            .Add("Broom", AppIconStyle.Broom).Add("Disk", AppIconStyle.Disk).Add("PC", AppIconStyle.Pc).Add("Whirlpool", AppIconStyle.Whirlpool);

        Notifications =
        [
            new("Low disk space", "\uEDA2", () => Set.Notifications.LowDisk, v => Change(() => Set.Notifications.LowDisk = v)),
            new("Memory pressure", "\uE964", () => Set.Notifications.MemoryPressure, v => Change(() => Set.Notifications.MemoryPressure = v)),
            new("CPU busy for a long time", "\uE950", () => Set.Notifications.CpuBusy, v => Change(() => Set.Notifications.CpuBusy = v)),
            new("New startup items", "\uE7E8", () => Set.Notifications.NewStartupItems, v => Change(() => Set.Notifications.NewStartupItems = v)),
            new("Junk to clean", "\uE74D", () => Set.Notifications.JunkBuildup, v => Change(() => Set.Notifications.JunkBuildup = v)),
        ];

        S.SettingsChanged += () => Ui.Post(Load);
        S.EnvironmentChanged += () => Ui.Post(Load);
        // A shared view model: labels and option lists are made in the language of the moment.
        L.Changed += () => Ui.Post(() =>
        {
            _frequencies = null; _days = null; _hours = null; _thresholds = null;
            foreach (var g in new[] { Appearance, Language, Animations, Navigation, TrayStyle, DiskHistoryStyle, AppIcon }) g.Relocalize();
            Load();
        });
        ThemeManager.Changed += RefreshIconPreviews;
        Load();
    }

    // ----- choices -----
    public ChoiceGroup Appearance { get; }
    public ChoiceGroup Language { get; }
    /// <summary>Animations: follow Windows' "Animation effects", always on, or off (stored in module state).</summary>
    public ChoiceGroup Animations { get; }
    public ChoiceGroup Navigation { get; }
    public ChoiceGroup TrayStyle { get; }
    public ChoiceGroup DiskHistoryStyle { get; }
    public ChoiceGroup AppIcon { get; }
    public IReadOnlyList<NotificationKind> Notifications { get; }
    public ObservableCollection<ExclusionItem> Exclusions { get; } = [];

    // Option lists are made per language (see the L.Changed handler).
    IReadOnlyList<Option>? _thresholds, _frequencies, _days, _hours;
    public IReadOnlyList<Option> Thresholds => _thresholds ??= new[] { 50, 100, 500, 1000 }.Select(mb => new Option(Core.Format.Fmt.Bytes(mb * 1_000_000L), mb)).ToList();
    public IReadOnlyList<Option> Frequencies => _frequencies ??= [new(L.T("Every day"), (int)Core.Settings.ScheduleFrequency.Daily), new(L.T("Every week"), (int)Core.Settings.ScheduleFrequency.Weekly)];
    public IReadOnlyList<Option> Days => _days ??= new[] { DayOfWeek.Monday, DayOfWeek.Tuesday, DayOfWeek.Wednesday, DayOfWeek.Thursday, DayOfWeek.Friday, DayOfWeek.Saturday, DayOfWeek.Sunday }
        .Select(d => new Option(L.T("on " + d), (int)d)).ToList();
    public IReadOnlyList<Option> Hours => _hours ??= Enumerable.Range(0, 24).Select(h => new Option(L.F("at {0}", $"{h:00}:00"), h)).ToList();

    // ----- toggles -----
    public bool ShowTrayIcon
    {
        get => Set.ShowTrayIcon;
        set { if (value == Set.ShowTrayIcon) return; Change(() => Set.ShowTrayIcon = value); SettingsHooks.RaiseTrayIcon(value); }
    }

    public bool LaunchAtLogin
    {
        get => Set.LaunchAtLogin;
        set { if (value == Set.LaunchAtLogin) return; Change(() => Set.LaunchAtLogin = value); SettingsHooks.RaiseLaunchAtLogin(value); }
    }

    public bool DryRun
    {
        get => Set.DryRun;
        set
        {
            if (value == Set.DryRun) return;
            Change(() => Set.DryRun = value);
            S.Toasts.Show(L.T(value ? "Dry run is on. Cleanups only report what they would do." : "Dry run is off. Cleanups now move items to the Recycle Bin."));
        }
    }

    public bool DeletePermanently
    {
        get => Set.DeleteRebuildablePermanently;
        set { if (value != Set.DeleteRebuildablePermanently) Change(() => Set.DeleteRebuildablePermanently = value); }
    }

    public bool SkipConfirmForSafe
    {
        get => Set.SkipConfirmForSafe;
        set { if (value != Set.SkipConfirmForSafe) Change(() => Set.SkipConfirmForSafe = value); }
    }

    public int LargeFileThreshold
    {
        get => Set.LargeFileThresholdMB;
        set { if (value > 0 && value != Set.LargeFileThresholdMB) Change(() => Set.LargeFileThresholdMB = value); }
    }

    // ----- schedule -----
    public bool ScheduleEnabled
    {
        get => Set.Schedule.Enabled;
        set { if (value == Set.Schedule.Enabled) return; Change(() => Set.Schedule.Enabled = value); SettingsHooks.RaiseSchedule(); }
    }

    public int ScheduleFrequency
    {
        get => (int)Set.Schedule.Frequency;
        set { if (value == (int)Set.Schedule.Frequency) return; Change(() => Set.Schedule.Frequency = (Core.Settings.ScheduleFrequency)value); SettingsHooks.RaiseSchedule(); }
    }

    public int ScheduleDay
    {
        get => (int)Set.Schedule.Day;
        set { if (value == (int)Set.Schedule.Day) return; Change(() => Set.Schedule.Day = (DayOfWeek)value); SettingsHooks.RaiseSchedule(); }
    }

    public int ScheduleHour
    {
        get => Set.Schedule.Hour;
        set { if (value == Set.Schedule.Hour) return; Change(() => Set.Schedule.Hour = value); SettingsHooks.RaiseSchedule(); }
    }

    public bool IsWeekly => Set.Schedule.Frequency == Core.Settings.ScheduleFrequency.Weekly;

    public string ScheduleNote
    {
        get
        {
            var next = SchedulePlanner.NextRun(Set.Schedule, DateTime.Now);
            var last = Set.Schedule.LastRun is { } l ? " " + L.F("Last run {0}.", Core.Format.Fmt.Ago(l)) : "";
            if (next is not { } n) return L.T("Off. Turning it on never starts a cleanup right away.") + last;
            var time = n.ToString("HH:mm", System.Globalization.CultureInfo.InvariantCulture);
            var text = n.Date == DateTime.Today ? L.F("Next run today at {0}. If the PC is off then, it runs at the next sign-in.", time)
                : n.Date == DateTime.Today.AddDays(1) ? L.F("Next run tomorrow at {0}. If the PC is off then, it runs at the next sign-in.", time)
                : L.F("Next run {0} at {1}. If the PC is off then, it runs at the next sign-in.", n.ToString(L.IsRussian ? "dddd, d MMMM" : "dddd, MMM d", L.Culture), time);
            return text + last;
        }
    }

    // ----- status -----
    public bool NotificationsBlocked => _status.NotificationsAllowed == false;
    public string NotificationsDetail => L.T(NotificationsBlocked
        ? "Notifications are off for apps in Windows Settings. Alerts still show in the tray window."
        : "Each alert is sent once, again only if it gets worse or after a quiet period. Always listed in the tray window.");

    public string AdminTitle => L.T(_status.IsElevated ? "Running as administrator" : "Administrator tasks");
    public string AdminDetail => L.T(_status.IsElevated
        ? "CleanAnalog does not need to run as administrator. Start it normally: Windows asks for permission (UAC) only when a task needs it."
        : "No lasting permission exists. Windows asks (UAC) each time a task needs administrator rights, and CleanAnalog only runs a fixed list of commands.");

    public bool DemoData
    {
        get => Set.DemoData;
        set
        {
            if (value == Set.DemoData) return;
            S.SetDemo(value);
            OnPropertyChanged();
            OnPropertyChanged(nameof(LogPath));
            S.Toasts.Show(L.T(value ? "Demo data is on. Nothing real is scanned or touched." : "Demo data is off. Modules now look at this PC."));
        }
    }

    public string LogPath => S.Journal.FilePath;
    public string SettingsPath => S.SessionOnly ? L.T("Not saved: this session uses --demo") : S.SettingsStore.FilePath;
    public string VersionText =>
        $"CleanAnalog {typeof(SettingsViewModel).Assembly.GetName().Version?.ToString(3) ?? "0.1.0"} · " + L.F("rules v{0}", S.Rules.Version) + " · " + Core.Format.Fmt.Count(S.Rules.Rules.Count, "cleanup rule");

    // ----- commands -----
    [RelayCommand]
    void AddExclusion()
    {
        var folder = S.Dialogs.ChooseFolder(L.T("Choose a folder CleanAnalog never touches"));
        if (string.IsNullOrEmpty(folder)) return;
        var full = Path.GetFullPath(folder).TrimEnd('\\');
        if (full.Length <= 3) { S.Toasts.Error(L.T("A whole drive cannot be an exclusion. Choose a folder.")); return; }
        if (Set.Exclusions.Any(e => string.Equals(e.TrimEnd('\\'), full, StringComparison.OrdinalIgnoreCase))) return;
        Change(() => Set.Exclusions = [.. Set.Exclusions.Append(full).OrderBy(p => p, StringComparer.OrdinalIgnoreCase)]);
        S.Toasts.Show(L.F("Excluded {0} from every module.", S.Env.Pretty(full)));
    }

    [RelayCommand]
    void RemoveExclusion(ExclusionItem? item)
    {
        if (item == null) return;
        Change(() => Set.Exclusions = Set.Exclusions.Where(e => !string.Equals(e, item.Path, StringComparison.OrdinalIgnoreCase)).ToList());
    }

    [RelayCommand] void OpenLogFolder()
    {
        var dir = Path.GetDirectoryName(S.Journal.FilePath);
        if (dir == null) return;
        Directory.CreateDirectory(dir);
        ShellActions.Open(dir);
    }

    [RelayCommand] void OpenNotificationSettings() => ShellActions.OpenSettings("ms-settings:notifications");

    [RelayCommand]
    void ShowOnboarding()
    {
        Change(() => Set.OnboardingDone = false);
        if (SettingsHooks.HasOnboardingHandler) SettingsHooks.RaiseShowOnboarding();
        else S.Toasts.Show(L.T("The welcome screen shows the next time CleanAnalog starts."));
    }

    [RelayCommand]
    async Task ResetAsync()
    {
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.T("Reset all settings?"),
            Message = L.T("Appearance, navigation, cleanup options, exclusions, schedule and notifications go back to their defaults. Dry run turns on again."),
            Notes = [L.T("Demo data, scan results and the operation log stay as they are.")],
            ConfirmText = L.T("Reset settings"),
            Destructive = true,
        });
        if (!ok) return;
        var defaults = new AppSettings();
        bool launch = Set.LaunchAtLogin, schedule = Set.Schedule.Enabled, tray = Set.ShowTrayIcon;
        Change(() => SettingsReset.Apply(Set, defaults));
        // Animations live outside AppSettings: reset them too.
        Theme.Motion.Mode = Theme.MotionMode.System;
        Animations.Show(Theme.Motion.Mode);
        if (launch != Set.LaunchAtLogin) SettingsHooks.RaiseLaunchAtLogin(Set.LaunchAtLogin);
        if (schedule != Set.Schedule.Enabled) SettingsHooks.RaiseSchedule();
        if (tray != Set.ShowTrayIcon) SettingsHooks.RaiseTrayIcon(Set.ShowTrayIcon);
        S.Toasts.Show(L.T("Settings are back to their defaults."));
    }

    // ----- plumbing -----
    void Change(Action apply)
    {
        if (_loading) return;
        apply();
        S.SaveSettings(); // raises SettingsChanged → Load()
    }

    void Load()
    {
        _loading = true;
        try
        {
            Appearance.Show(Set.Appearance);
            Language.Show(Set.Language);
            Animations.Show(Theme.Motion.Mode);
            Navigation.Show(Set.Navigation);
            TrayStyle.Show(Set.TrayStyle);
            DiskHistoryStyle.Show(Set.DiskHistoryStyle);
            AppIcon.Show(Set.AppIcon);
            RefreshIconPreviews();
            Exclusions.ReplaceWith(Set.Exclusions.Select(p => new ExclusionItem(p, S.Env.Pretty(p))));
            foreach (var n in Notifications) n.Refresh();
            OnPropertyChanged(string.Empty);
        }
        finally { _loading = false; }
    }

    void RefreshIconPreviews()
    {
        foreach (var c in AppIcon.Items) c.Image = AppIconManager.Preview((AppIconStyle)c.Value, ThemeManager.IsDark);
    }
}
