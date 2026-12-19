using System.Collections.ObjectModel;
using System.IO;
using System.Windows.Media;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Uninstaller;

public sealed partial class AppRow : ObservableObject
{
    public AppRow(InstalledApp app, DateTimeOffset? lastUsed, CommandParts? command)
    {
        App = app; LastUsed = lastUsed; Command = command;
        _sizeBytes = app.EstimatedBytes > 0 ? app.EstimatedBytes : null;
    }

    public InstalledApp App { get; }
    public DateTimeOffset? LastUsed { get; }
    public CommandParts? Command { get; }

    [ObservableProperty] ImageSource? _icon;
    [ObservableProperty] long? _sizeBytes;
    [ObservableProperty] bool _measuring;

    public string Name => App.Name;
    public string? Publisher => App.Publisher;
    public string? Version => App.Version;
    public DateTimeOffset? InstallDate => App.InstallDate;
    public string Initial
    {
        get
        {
            var ch = App.Name.FirstOrDefault(char.IsLetterOrDigit);
            return ch == '\0' ? "?" : char.ToUpperInvariant(ch).ToString();
        }
    }
    public string SourceLabel => App.SourceLabel + (App.PerUser && App.Source != AppSource.Store ? " · this user" : "");
    public bool IsProtected => App.IsProtected;
    public string? ProtectedReason => App.ProtectedReason;
    public string? Warning => App.Warning;
    public bool CanUninstall => Command != null;
    public bool IsStore => App.Source == AppSource.Store;
    public bool HasFolder => App.InstallLocation != null;
    public string? Location => App.InstallLocation;
    public string SizeText => SizeBytes is { } b ? Fmt.Bytes(b) : Measuring ? "Measuring…" : "—";
    public string LastUsedText => LastUsed is { } d ? Fmt.Relative(d) : "Unknown";
    public string InstalledText => InstallDate is { } d ? d.LocalDateTime.ToString("d MMM yyyy") : "Unknown";
    public string? CommandText => Command?.Display;
    partial void OnSizeBytesChanged(long? value) => OnPropertyChanged(nameof(SizeText));
    partial void OnMeasuringChanged(bool value) => OnPropertyChanged(nameof(SizeText));
}

public sealed partial class LeftoverRow : ObservableObject
{
    public LeftoverRow(ScanItem item) { Item = item; _isChecked = item.SelectedByDefault && !item.RequiresAdmin; }
    public ScanItem Item { get; }
    [ObservableProperty] bool _isChecked;
    public string Name => Item.DisplayName;
    public string? Detail => Item.Detail;
    public string Reason => Item.Reason;
    public long Size => Item.SizeBytes;
    public Risk Risk => Item.Risk;
    public bool RequiresAdmin => Item.RequiresAdmin;
    public bool CanSelect => !Item.RequiresAdmin;
    public string Glyph => Item.IsDirectory ? "\uE8B7" : "\uE71B";
}

/// <summary>
/// Uninstaller (spec 14): installed programs from the Uninstall keys (both views, HKLM and HKCU)
/// and Store packages (read-only). Uninstall runs only the program's own uninstaller after a
/// confirmation (in dry run it only reports), then offers a review of what it left behind.
/// </summary>
public sealed partial class UninstallerViewModel : ObservableObject
{
    public static UninstallerViewModel Shared { get; } = new();
    static AppServices S => AppServices.Current;
    CancellationTokenSource? _cts, _measureCts, _leftCts;
    List<AppRow> _all = [];
    IReadOnlyList<InstalledApp> _apps = [];

    UninstallerViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { _all = []; Visible.Clear(); Selected = null; CloseLeftovers(); State = ScreenState.NotScanned; Notify(); });
        S.SettingsChanged += () => OnPropertyChanged(nameof(DryRunNote));
    }

    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    public bool HasResults => State == ScreenState.Results;
    partial void OnStateChanged(ScreenState value) => OnPropertyChanged(nameof(HasResults));
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] string _filter = "";
    [ObservableProperty] string _kind = "all";
    [ObservableProperty] string _sort = "name";
    [ObservableProperty] AppRow? _selected;
    [ObservableProperty] string _problemText = "";
    [ObservableProperty] bool _isBusy;

    // Leftover review
    [ObservableProperty] bool _showLeftovers;
    [ObservableProperty] bool _findingLeftovers;
    [ObservableProperty] string _leftoverTitle = "";
    [ObservableProperty] string _leftoverMessage = "";
    InstalledApp? _leftoverApp;
    bool _leftoverAfterUninstall;
    public ObservableCollection<LeftoverRow> Leftovers { get; } = [];

    public ObservableCollection<AppRow> Visible { get; } = [];
    public bool HasSelection => Selected != null;
    public string CountText => _all.Count == 0 ? "" : Visible.Count == _all.Count ? Fmt.Count(_all.Count, "app") : $"{Visible.Count} of {_all.Count} apps";
    public string StatusText => _all.Count == 0 ? "" : $"{Fmt.Count(_all.Count, "app")} · {Fmt.Bytes(_all.Sum(a => a.SizeBytes ?? 0))} reported by installers" + (S.IsDemo ? " · demo data" : "");
    public string DryRunNote => S.Settings.DryRun ? "Dry run is on: Uninstall shows the command it would run. Nothing is removed." : "Uninstall runs the program's own uninstaller. Data goes to the Recycle Bin.";
    public int SelectedLeftovers => Leftovers.Count(l => l.IsChecked);
    public string LeftoverActionText => SelectedLeftovers == 0 ? "Nothing selected" : $"Move {Fmt.Count(SelectedLeftovers, "item")} to Recycle Bin, {Fmt.Bytes(Leftovers.Where(l => l.IsChecked).Sum(l => l.Size))}";

    void Notify()
    {
        foreach (var n in new[] { nameof(CountText), nameof(StatusText), nameof(HasSelection) }) OnPropertyChanged(n);
    }

    partial void OnFilterChanged(string value) => Refresh();
    partial void OnKindChanged(string value) => Refresh();
    partial void OnSortChanged(string value) => Refresh();

    partial void OnSelectedChanged(AppRow? value)
    {
        OnPropertyChanged(nameof(HasSelection));
        if (ShowLeftovers && !_leftoverAfterUninstall && value?.App.Id != _leftoverApp?.Id) CloseLeftovers();
        UninstallCommand.NotifyCanExecuteChanged();
        FindDataCommand.NotifyCanExecuteChanged();
        if (value is { SizeBytes: null, App.InstallLocation: { } loc } && !value.Measuring) _ = MeasureAsync(value, loc);
    }

    void Refresh()
    {
        IEnumerable<AppRow> rows = _all;
        rows = Kind switch
        {
            "programs" => rows.Where(r => r.App.Source is AppSource.Installer or AppSource.Msi),
            "store" => rows.Where(r => r.App.Source == AppSource.Store),
            "system" => rows.Where(r => r.App.Source == AppSource.System),
            _ => rows,
        };
        if (!string.IsNullOrWhiteSpace(Filter))
            rows = rows.Where(r => r.Name.Contains(Filter, StringComparison.CurrentCultureIgnoreCase) || (r.Publisher?.Contains(Filter, StringComparison.CurrentCultureIgnoreCase) ?? false));
        rows = Sort switch
        {
            "size" => rows.OrderByDescending(r => r.SizeBytes ?? -1).ThenBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase),
            "used" => rows.OrderBy(r => r.LastUsed == null).ThenBy(r => r.LastUsed).ThenBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase),
            _ => rows.OrderBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase),
        };
        var keep = Selected;
        Visible.ReplaceWith(rows);
        Selected = keep != null && Visible.Contains(keep) ? keep : Visible.FirstOrDefault();
        Notify();
    }

    // ----- scan -----

    sealed record Snapshot(IReadOnlyList<InstalledApp> Apps, IReadOnlyList<AppRow> Rows, string? StoreProblem);

    static Snapshot Read(CancellationToken ct)
    {
        var p = AppsPlatform.Current;
        var inv = new AppInventory(p.Registry, p.Store).Read(ct);
        LastUsedIndex used;
        try { used = new LastUsedIndex(UserAssist.Read(p.Registry, S.Env)); } catch { used = new LastUsedIndex([]); }
        var rows = inv.Apps.Select(a => new AppRow(a, used.For(a), UninstallCommandBuilder.For(a, S.Env))).ToList();
        return new Snapshot(inv.Apps, rows, inv.StoreProblem);
    }

    [RelayCommand]
    public async Task ScanAsync()
    {
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        if (_all.Count == 0) State = ScreenState.Scanning;
        ProgressText = "Reading installed programs…";
        try
        {
            var snap = await Task.Run(() => Read(ct), ct);
            Apply(snap);
        }
        catch (OperationCanceledException) { State = _all.Count == 0 ? ScreenState.NotScanned : ScreenState.Results; }
        catch (Exception ex)
        {
            State = _all.Count == 0 ? ScreenState.NotScanned : ScreenState.Results;
            S.Toasts.Error("Could not read installed programs: " + ex.Message);
        }
    }

    [RelayCommand] void Cancel() => _cts?.Cancel();

    void Apply(Snapshot snap)
    {
        var selectedId = Selected?.App.Id;
        _apps = snap.Apps;
        _all = snap.Rows.ToList();
        ProblemText = snap.StoreProblem == null ? "" : "Store apps could not be listed: " + snap.StoreProblem.TrimEnd('.') + ".";
        State = ScreenState.Results;
        Selected = null;
        Refresh();
        Selected = Visible.FirstOrDefault(r => r.App.Id == selectedId) ?? Visible.FirstOrDefault();
        _ = LoadIconsAsync(_all);
    }

    async Task LoadIconsAsync(IReadOnlyList<AppRow> rows)
    {
        if (S.IsDemo) return; // demo programs are not real executables
        await Task.Run(() =>
        {
            foreach (var r in rows)
            {
                if (r.IsStore) continue;
                var src = AppIcons.Load(r.App.DisplayIcon, r.App.MainExecutable);
                if (src != null) Ui.Post(() => r.Icon = src);
            }
        });
    }

    async Task MeasureAsync(AppRow row, string folder)
    {
        if (!Directory.Exists(folder)) return;
        _measureCts?.Cancel();
        _measureCts = new CancellationTokenSource();
        var ct = _measureCts.Token;
        row.Measuring = true;
        try
        {
            var size = await Task.Run(() => S.Sizer.Measure(folder, ct), ct);
            row.SizeBytes = size.Bytes;
        }
        catch { }
        finally { row.Measuring = false; }
    }

    // ----- actions -----

    bool CanUninstall() => Selected?.CanUninstall == true && !IsBusy;
    bool CanFindData() => Selected is { IsProtected: false } || Selected?.IsStore == true;

    [RelayCommand(CanExecute = nameof(CanUninstall))]
    async Task UninstallAsync()
    {
        var row = Selected;
        if (row?.Command is not { } cmd) return;
        var app = row.App;
        var dry = S.Settings.DryRun;
        var notes = new List<string> { cmd.Display };
        if (app.Warning != null) notes.Add(app.Warning);
        if (!app.PerUser) notes.Add("It may ask for administrator rights.");
        if (dry) notes.Add("Dry run is on, so the uninstaller will not run.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = $"Uninstall {app.Name}?",
            Message = "Runs the program's own uninstaller. Follow its steps; afterwards you can review what it left behind.",
            Notes = notes,
            ConfirmText = dry ? "Run dry run" : "Uninstall",
            Destructive = !dry,
        });
        if (!ok) return;

        if (dry)
        {
            Journal(app, cmd.Display, dry: true, error: null);
            S.Toasts.Show($"Dry run: would run {cmd.Display}. Nothing changed.", "Copy command", () => ShellActions.CopyText(cmd.Display));
            await FindLeftoversAsync(app, afterUninstall: false, preview: true);
            return;
        }

        IsBusy = true;
        UninstallCommand.NotifyCanExecuteChanged();
        try
        {
            var (code, error) = await AppsPlatform.Current.Uninstaller.RunAsync(cmd);
            if (error != null)
            {
                Journal(app, cmd.Display, dry: false, error: error);
                S.Toasts.Error($"{app.Name} was not uninstalled. {error}");
                return;
            }
            var snap = await Task.Run(() => Read(CancellationToken.None));
            var gone = snap.Apps.All(a => a.Id != app.Id);
            Apply(snap);
            if (!gone)
            {
                Journal(app, cmd.Display, dry: false, error: $"Still installed (exit code {code}).");
                S.Toasts.Show($"{app.Name} is still installed. The uninstaller may have been cancelled or needs a restart to finish.");
                return;
            }
            Journal(app, cmd.Display, dry: false, error: null);
            S.Toasts.Show($"Uninstalled {app.Name}.");
            await FindLeftoversAsync(app, afterUninstall: true, preview: false);
        }
        finally
        {
            IsBusy = false;
            UninstallCommand.NotifyCanExecuteChanged();
        }
    }

    [RelayCommand(CanExecute = nameof(CanFindData))]
    Task FindDataAsync() => Selected == null ? Task.CompletedTask : FindLeftoversAsync(Selected.App, afterUninstall: false, preview: false);

    async Task FindLeftoversAsync(InstalledApp app, bool afterUninstall, bool preview)
    {
        _leftCts?.Cancel();
        _leftCts = new CancellationTokenSource();
        var ct = _leftCts.Token;
        _leftoverApp = app;
        _leftoverAfterUninstall = afterUninstall;
        ShowLeftovers = true;
        FindingLeftovers = true;
        Leftovers.Clear();
        LeftoverTitle = afterUninstall ? $"{app.Name} left this behind" : preview ? $"What {app.Name} would leave behind" : $"{app.Name}'s data";
        LeftoverMessage = "Looking in AppData, ProgramData and the Start menu…";
        try
        {
            var others = _apps.Where(a => a.Id != app.Id).Select(a => new AppKeys(a)).ToList();
            var keys = new AppKeys(app);
            var items = await Task.Run(() =>
            {
                var index = FolderIndex.Build(S.Env, ct);
                return new AppLeftoverFinder(S.Env, S.Sizer, index, [.. others, keys]).Find(keys, afterUninstall, ct);
            }, ct);
            foreach (var i in items.OrderByDescending(i => i.Tag == "high").ThenByDescending(i => i.SizeBytes))
            {
                var row = new LeftoverRow(i);
                if (!afterUninstall) row.IsChecked = false; // still installed: nothing preselected
                row.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(LeftoverRow.IsChecked)) LeftoverSelectionChanged(); };
                Leftovers.Add(row);
            }
            LeftoverMessage = items.Count == 0 ? "Nothing found outside its install folder."
                : afterUninstall ? "Items with strong evidence are selected. Matching is a guess, so check each one."
                : preview ? "After uninstalling you can move these to the Recycle Bin."
                : "Its settings and caches. The program stays installed and may recreate them.";
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { LeftoverMessage = "Could not look for its data: " + ex.Message; }
        finally
        {
            FindingLeftovers = false;
            LeftoverSelectionChanged();
        }
    }

    void LeftoverSelectionChanged()
    {
        OnPropertyChanged(nameof(SelectedLeftovers));
        OnPropertyChanged(nameof(LeftoverActionText));
        RemoveLeftoversCommand.NotifyCanExecuteChanged();
    }

    [RelayCommand]
    void CloseLeftovers()
    {
        _leftCts?.Cancel();
        ShowLeftovers = false;
        Leftovers.Clear();
        _leftoverApp = null;
        _leftoverAfterUninstall = false;
        LeftoverSelectionChanged();
    }

    bool CanRemoveLeftovers() => SelectedLeftovers > 0 && !IsBusy;

    [RelayCommand(CanExecute = nameof(CanRemoveLeftovers))]
    async Task RemoveLeftoversAsync()
    {
        var items = Leftovers.Where(l => l.IsChecked).Select(l => l.Item).ToList();
        if (items.Count == 0 || _leftoverApp is not { } app) return;
        var dry = S.Settings.DryRun;
        var notes = new List<string>();
        if (!_leftoverAfterUninstall) notes.Add($"{app.Name} is still installed and may stop working properly or start fresh.");
        if (dry) notes.Add("Dry run is on, so nothing will change. You get the same report.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? $"Simulate removing {Fmt.Count(items.Count, "item")}?" : $"Move {Fmt.Count(items.Count, "item")} to the Recycle Bin?",
            Message = $"About {Fmt.Bytes(items.Sum(i => i.SizeBytes))} goes to the Recycle Bin. You can put it back until you empty it.",
            Notes = notes,
            ConfirmText = dry ? "Run dry run" : "Move to Recycle Bin",
        });
        if (!ok) return;
        IsBusy = true;
        try
        {
            var programFolder = _leftoverAfterUninstall && IsOwnProgramFolder(app.InstallLocation, S.Env) ? app.InstallLocation : null;
            var report = await S.Remover.RemoveAsync(items, new RemoveRequest
            {
                ModuleId = "uninstaller",
                Scope = LeftoverScope.For(items, S.Env, programFolder),
                DryRun = dry,
                Title = $"Remove data of {app.Name}",
            });
            RemovalToasts.Show(report);
            if (!report.DryRun)
            {
                foreach (var r in Leftovers.Where(l => report.Removed.Contains(l.Item)).ToList()) Leftovers.Remove(r);
                if (Leftovers.Count == 0) CloseLeftovers();
            }
        }
        finally { IsBusy = false; LeftoverSelectionChanged(); }
    }

    /// <summary>The install folder may go only when it is clearly the app's own folder (never a shared or system one).</summary>
    static bool IsOwnProgramFolder(string? folder, PathEnvironment env)
    {
        if (folder == null || !PathUtil.IsCleanAbsolute(folder)) return false;
        foreach (var root in new[] { env.ProgramFiles, env.ProgramFilesX86, Path.Combine(env.LocalAppData, "Programs"), env.LocalAppData, env.RoamingAppData })
        {
            if (!PathUtil.IsStrictlyInside(folder, root)) continue;
            var top = Path.GetRelativePath(root, folder).Split('\\')[0];
            return !AppNames.IsShared(top);
        }
        return false;
    }

    [RelayCommand] void RevealFolder() { if (Selected?.Location is { } l && Directory.Exists(l)) ShellActions.Reveal(l); }
    [RelayCommand] void OpenAppsSettings() => ShellActions.OpenSettings("ms-settings:appsfeatures");
    [RelayCommand] void CopyUninstallCommand() { if (Selected?.CommandText is { } c) ShellActions.CopyText(c); }
    [RelayCommand] void RevealLeftover(LeftoverRow? row) { if (row != null) ShellActions.Reveal(row.Item.Path); }
    [RelayCommand] void OpenLeftovers() => S.Navigation.Go("leftovers");

    static void Journal(InstalledApp app, string command, bool dry, string? error) =>
        S.Journal.Append(new OperationRecord
        {
            Module = "uninstaller", Mode = "action", DryRun = dry, Succeeded = error == null ? 1 : 0, Failed = error == null ? 0 : 1,
            Paths = [command], Errors = error == null ? [] : [new OperationError(app.Name, error)], Title = "Uninstall " + app.Name,
        });
}
