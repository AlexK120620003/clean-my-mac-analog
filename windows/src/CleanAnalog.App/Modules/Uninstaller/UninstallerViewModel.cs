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
using CleanAnalog.Core.Startup;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Uninstaller;

public sealed partial class AppRow : ObservableObject
{
    public AppRow(InstalledApp app, DateTimeOffset? lastUsed, CommandParts? command, bool tracked = false, bool broken = false)
    {
        App = app; LastUsed = lastUsed; Command = command; IsTracked = tracked; IsBroken = broken;
        _sizeBytes = app.EstimatedBytes > 0 ? app.EstimatedBytes : null;
    }

    public InstalledApp App { get; }
    public DateTimeOffset? LastUsed { get; }
    public CommandParts? Command { get; }
    /// <summary>Installed with Install and track: its uninstall knows exactly what it created.</summary>
    public bool IsTracked { get; }
    /// <summary>Listed as installed, but its uninstaller is missing.</summary>
    public bool IsBroken { get; }
    /// <summary>Forced removal makes sense: not a Store app, not part of Windows.</summary>
    public bool CanForce => App.Source is AppSource.Installer or AppSource.Msi && !(App.ProtectedReason?.StartsWith("Part of Windows", StringComparison.Ordinal) ?? false);
    public string? BrokenNote => IsBroken ? "Its uninstaller is missing. Force removal can clear what it left without running it." : null;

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
    // A broken entry's uninstaller is missing: offer Force removal instead.
    public bool CanUninstall => Command != null && !IsBroken;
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

/// <summary>One trace in the review list (a folder, shortcut, registry key, service, task or firewall rule).</summary>
public sealed partial class TraceRow : ObservableObject
{
    public TraceRow(AppTrace trace, string? appName = null, bool preselect = true)
    {
        Trace = trace; AppName = appName;
        _isChecked = preselect && trace.SelectedByDefault && !trace.SkippedForAdmin(AppServices.Current.Env);
    }
    public AppTrace Trace { get; }
    public string? AppName { get; }
    [ObservableProperty] bool _isChecked;
    public string Name => Trace.Name;
    public string Detail => (AppName != null ? AppName + " · " : "") + Trace.KindLabel + " · " + (Trace.Detail ?? Trace.Target);
    public string Reason => Trace.ProtectedReason != null ? "Protected: " + Trace.ProtectedReason.TrimEnd('.') + ". It stays."
        : Trace.ConfidenceLabel + ". " + Trace.Reason.TrimEnd('.') + ".";
    public long Size => Trace.SizeBytes;
    // A protected folder is not measured (a shared install folder can hold hundreds of GB of games).
    public bool HasSize => Trace.IsFile && !(Trace.IsProtected && Trace.SizeBytes == 0);
    public Risk Risk => Trace.Confidence == TraceConfidence.High ? Risk.Review : Risk.Caution;
    public bool RequiresAdmin => Trace.RequiresAdmin && !Trace.IsProtected;
    public bool IsProtected => Trace.IsProtected;
    public bool CanSelect => !Trace.IsProtected;
    public string Glyph => Trace.Kind switch
    {
        TraceKind.Folder => "\uE8B7",
        TraceKind.Shortcut => "\uE71B",
        TraceKind.File => "\uE8A5",
        TraceKind.RegistryKey => "\uE74C",
        TraceKind.RegistryValue => "\uE8EC",
        TraceKind.Service => "\uE912",
        TraceKind.ScheduledTask => "\uE823",
        _ => "\uE83D",
    };
}


public enum TraceMode { Data, Preview, After, Forced, Batch }

/// <summary>
/// Uninstaller (spec 14): installed programs from the Uninstall keys (both views, HKLM and HKCU)
/// and Store packages (read-only). Uninstall runs the program's own uninstaller after a
/// confirmation (in dry run it only reports), then a deep trace scan: files, shortcuts, registry
/// keys, services, scheduled tasks and firewall rules it left. Force removal does the scan
/// without an uninstaller, for programs whose uninstaller is missing or broken. Install and
/// track records what a setup creates, so a later uninstall removes exactly that.
/// </summary>
public sealed partial class UninstallerViewModel : ObservableObject
{
    public static UninstallerViewModel Shared { get; } = new();
    static AppServices S => AppServices.Current;
    CancellationTokenSource? _cts, _measureCts, _leftCts;
    List<AppRow> _all = [];
    IReadOnlyList<InstalledApp> _apps = [];
    List<AppRow> _multi = [];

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
    [ObservableProperty] string _busyText = "";

    // Trace review
    [ObservableProperty] bool _showLeftovers;
    [ObservableProperty] bool _findingLeftovers;
    [ObservableProperty] string _leftoverTitle = "";
    [ObservableProperty] string _leftoverMessage = "";
    [ObservableProperty] string _traceSummary = "";
    IReadOnlyList<InstalledApp> _traceApps = [];
    TraceMode _mode;
    public ObservableCollection<TraceRow> Leftovers { get; } = [];

    public ObservableCollection<AppRow> Visible { get; } = [];
    public bool HasSelection => Selected != null;
    public bool ShowBatch => _multi.Count > 1;
    public string BatchText => $"{Fmt.Count(_multi.Count, "program")} selected";
    public string CountText => _all.Count == 0 ? "" : Visible.Count == _all.Count ? Fmt.Count(_all.Count, "app") : $"{Visible.Count} of {_all.Count} apps";
    public string StatusText => _all.Count == 0 ? "" : $"{Fmt.Count(_all.Count, "app")} · {Fmt.Bytes(_all.Sum(a => a.SizeBytes ?? 0))} reported by installers" + (S.IsDemo ? " · demo data" : "");
    public string DryRunNote => S.Settings.DryRun
        ? "Dry run is on: Uninstall shows the command it would run and the scan shows what it would remove. Nothing is removed."
        : "Uninstall runs the program's own uninstaller. Files go to the Recycle Bin; registry keys are backed up to .reg files first.";
    public int SelectedLeftovers => Leftovers.Count(l => l.IsChecked);
    public string LeftoverActionText
    {
        get
        {
            var n = SelectedLeftovers;
            if (n == 0) return "Nothing selected";
            var bytes = Leftovers.Where(l => l.IsChecked).Sum(l => l.Size);
            return $"Remove {Fmt.Count(n, "item")}" + (bytes > 0 ? $", {Fmt.Bytes(bytes)}" : "");
        }
    }

    void Notify()
    {
        foreach (var n in new[] { nameof(CountText), nameof(StatusText), nameof(HasSelection), nameof(ShowNoMatches), nameof(NoMatchesTitle), nameof(NoMatchesMessage), nameof(NoMatchesAction) })
            OnPropertyChanged(n);
    }

    partial void OnFilterChanged(string value) => Refresh();
    partial void OnKindChanged(string value) => Refresh();
    partial void OnSortChanged(string value) => Refresh();
    partial void OnIsBusyChanged(bool value) => NotifyCommands();

    void NotifyCommands()
    {
        UninstallCommand.NotifyCanExecuteChanged();
        ForceRemoveCommand.NotifyCanExecuteChanged();
        FindDataCommand.NotifyCanExecuteChanged();
        BatchUninstallCommand.NotifyCanExecuteChanged();
        InstallAndTrackCommand.NotifyCanExecuteChanged();
        RemoveLeftoversCommand.NotifyCanExecuteChanged();
    }

    partial void OnSelectedChanged(AppRow? value)
    {
        OnPropertyChanged(nameof(HasSelection));
        if (ShowLeftovers && _mode is TraceMode.Data or TraceMode.Preview && value?.App.Id != _traceApps.FirstOrDefault()?.Id) CloseLeftovers();
        NotifyCommands();
        if (value is { SizeBytes: null, App.InstallLocation: { } loc } && !value.Measuring) _ = MeasureAsync(value, loc);
    }

    /// <summary>The list's multi-selection (Ctrl/Shift-click), for batch uninstall.</summary>
    public void SetMultiSelection(IEnumerable<AppRow> rows)
    {
        _multi = rows.ToList();
        OnPropertyChanged(nameof(ShowBatch));
        OnPropertyChanged(nameof(BatchText));
        BatchUninstallCommand.NotifyCanExecuteChanged();
    }

    /// <summary>Opens the list on programs whose uninstaller is missing (App Leftovers links here).</summary>
    public void ShowBroken()
    {
        Kind = "broken";
        if (State != ScreenState.Results) _ = ScanAsync();
    }

    /// <summary>Opens the whole list (App Leftovers "Open Installed apps"): no kind filter, no search left over from before.</summary>
    public void ShowAll()
    {
        Kind = "all";
        Filter = "";
        if (State != ScreenState.Results) _ = ScanAsync();
    }

    /// <summary>The search (or kind filter) matched nothing while there are programs: say so instead of an empty list.</summary>
    public bool ShowNoMatches => _all.Count > 0 && Visible.Count == 0;
    public string NoMatchesTitle => !string.IsNullOrWhiteSpace(Filter) ? $"No programs match \u201C{Filter.Trim()}\u201D" : "No programs of this kind";
    public string NoMatchesMessage => !string.IsNullOrWhiteSpace(Filter)
        ? Kind == "all" ? "Check the spelling, or search by publisher." : "Check the spelling, or show all apps."
        : "Choose All to see every installed program.";
    public string NoMatchesAction => !string.IsNullOrWhiteSpace(Filter) ? "Clear search" : "Show all apps";

    [RelayCommand]
    void ClearSearch()
    {
        Filter = "";
        if (Visible.Count == 0) Kind = "all";
    }

    void Refresh()
    {
        IEnumerable<AppRow> rows = _all;
        rows = Kind switch
        {
            "programs" => rows.Where(r => r.App.Source is AppSource.Installer or AppSource.Msi),
            "store" => rows.Where(r => r.App.Source == AppSource.Store),
            "system" => rows.Where(r => r.App.Source == AppSource.System),
            "broken" => rows.Where(r => r.IsBroken),
            "tracked" => rows.Where(r => r.IsTracked),
            _ => rows,
        };
        if (!string.IsNullOrWhiteSpace(Filter))
            rows = rows.Where(r => r.Name.Contains(Filter, StringComparison.CurrentCultureIgnoreCase) || (r.Publisher?.Contains(Filter, StringComparison.CurrentCultureIgnoreCase) ?? false));
        rows = Sort switch
        {
            "size" => rows.OrderByDescending(r => r.SizeBytes ?? -1).ThenBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase),
            "used" => rows.OrderBy(r => r.LastUsed == null).ThenBy(r => r.LastUsed).ThenBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase),
            "installed" => rows.OrderByDescending(r => r.InstallDate ?? DateTimeOffset.MinValue).ThenBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase),
            _ => rows.OrderBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase),
        };
        var keep = Selected;
        Visible.ReplaceWith(rows);
        Selected = keep != null && Visible.Contains(keep) ? keep : Visible.FirstOrDefault();
        Notify();
    }

    // ----- scan -----

    sealed record Snapshot(IReadOnlyList<InstalledApp> Apps, IReadOnlyList<AppRow> Rows, string? StoreProblem);

    static TrackedInstallStore Tracked => new(Path.Combine(S.ModuleDataDir("uninstaller"), "tracked"));
    static string BackupRoot => Path.Combine(S.ModuleDataDir("uninstaller"), "backups");

    static Snapshot Read(CancellationToken ct)
    {
        var p = AppsPlatform.Current;
        var inv = new AppInventory(p.Registry, p.Store).Read(ct);
        LastUsedIndex used;
        try { used = new LastUsedIndex(UserAssist.Read(p.Registry, S.Env)); } catch { used = new LastUsedIndex([]); }
        var tracked = Tracked.All().Select(t => t.AppId).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var broken = OrphanScanner.BrokenEntries(inv.Apps, path => FileProbe.Exists(path) != false).Select(i => i.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var rows = inv.Apps.Select(a => new AppRow(a, used.For(a), UninstallCommandBuilder.For(a, S.Env), tracked.Contains(a.Id),
            a.RegistryKey != null && broken.Contains(a.RegistryKey))).ToList();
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

    void Apply(Snapshot snap, string? selectId = null)
    {
        var selectedId = selectId ?? Selected?.App.Id;
        _apps = snap.Apps;
        _all = snap.Rows.ToList();
        ProblemText = snap.StoreProblem == null ? "" : "Store apps could not be listed: " + snap.StoreProblem.TrimEnd('.') + ".";
        State = ScreenState.Results;
        Selected = null;
        Refresh();
        Selected = Visible.FirstOrDefault(r => r.App.Id == selectedId) ?? Visible.FirstOrDefault();
        _ = LoadIconsAsync(_all);
        _ = RefreshPendingAsync();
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

    // ----- uninstall -----

    bool CanUninstall() => Selected?.CanUninstall == true && !IsBusy;
    bool CanForce() => Selected?.CanForce == true && !IsBusy;
    bool CanFindData() => (Selected is { IsProtected: false } || Selected?.IsStore == true) && !IsBusy;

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
        if (row.IsTracked) notes.Add("Installed with Install and track: afterwards everything its setup created is listed for removal.");
        if (dry) notes.Add("Dry run is on, so the uninstaller will not run. You see what the scan would find.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = $"Uninstall {app.Name}?",
            Message = "Runs the program's own uninstaller. Follow its steps; afterwards CleanAnalog scans for files, registry keys, services, tasks and firewall rules it left behind.",
            Notes = notes,
            ConfirmText = dry ? "Run dry run" : "Uninstall",
            Destructive = !dry,
        });
        if (!ok) return;
        if (!await EnsureClosedAsync([app])) return;

        if (dry)
        {
            Journal(app, cmd.Display, dry: true, error: null);
            S.Toasts.Show($"Dry run: would run {cmd.Display}. Nothing changed.", "Copy command", () => ShellActions.CopyText(cmd.Display));
            await ScanTracesAsync([app], TraceMode.Preview);
            return;
        }

        IsBusy = true;
        BusyText = $"Waiting for the uninstaller of {app.Name}…";
        try
        {
            var (code, error) = await AppsPlatform.Current.Uninstaller.RunAsync(cmd);
            if (error != null)
            {
                Journal(app, cmd.Display, dry: false, error: error);
                ForceOffer($"{app.Name} was not uninstalled. {error}", app, error.Contains("cancelled", StringComparison.OrdinalIgnoreCase));
                return;
            }
            var snap = await Task.Run(() => Read(CancellationToken.None));
            var gone = snap.Apps.All(a => a.Id != app.Id);
            Apply(snap);
            if (!gone)
            {
                Journal(app, cmd.Display, dry: false, error: $"Still installed (exit code {code}).");
                ForceOffer($"{app.Name} is still installed. The uninstaller may have been cancelled or needs a restart to finish.", app, false);
                return;
            }
            Journal(app, cmd.Display, dry: false, error: null);
            S.Toasts.Show($"Uninstalled {app.Name}. Scanning for what it left…");
        }
        finally { IsBusy = false; BusyText = ""; }
        await ScanTracesAsync([app], TraceMode.After);
    }

    void ForceOffer(string message, InstalledApp app, bool cancelled)
    {
        if (cancelled) { S.Toasts.Error(message); return; }
        S.Toasts.Show(message, "Force removal…", () => _ = ForceRemoveAppAsync(app, failed: true), isError: true, seconds: 14);
    }

    [RelayCommand(CanExecute = nameof(CanForce))]
    Task ForceRemoveAsync() => Selected == null ? Task.CompletedTask : ForceRemoveAppAsync(Selected.App, failed: false);

    async Task ForceRemoveAppAsync(InstalledApp app, bool failed)
    {
        var plan = ForcedUninstall.Plan(app, S.Env, FileProbe.Exists, failed);
        if (!plan.Allowed) { S.Toasts.Error(plan.Refusal ?? "Forced removal is not available for it."); return; }
        var notes = plan.Steps.Concat(plan.Warnings).ToList();
        if (S.Settings.DryRun) notes.Add("Dry run is on: the scan runs, removal is only simulated.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = $"Force removal of {app.Name}?",
            Message = ForcedUninstall.Describe(plan.Reason) + " Use this only when its own uninstaller cannot remove it.",
            Notes = notes,
            ConfirmText = "Scan for traces",
        });
        if (!ok) return;
        if (!await EnsureClosedAsync([app])) return;
        await ScanTracesAsync([app], TraceMode.Forced);
    }

    bool CanBatch() => _multi.Count > 1 && !IsBusy;

    [RelayCommand(CanExecute = nameof(CanBatch))]
    async Task BatchUninstallAsync()
    {
        var rows = _multi.Where(r => r.CanUninstall && !r.IsProtected).ToList();
        var skipped = _multi.Count - rows.Count;
        if (rows.Count == 0) { S.Toasts.Error("None of the selected programs can be uninstalled here."); return; }
        var dry = S.Settings.DryRun;
        var notes = rows.Select(r => r.Name).Take(12).ToList();
        if (rows.Count > 12) notes.Add($"and {rows.Count - 12} more");
        if (skipped > 0) notes.Add($"{Fmt.Count(skipped, "program")} skipped: Store apps, parts of Windows or no uninstaller.");
        if (dry) notes.Add("Dry run is on, so no uninstaller will run.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = $"Uninstall {Fmt.Count(rows.Count, "program")}?",
            Message = "Runs each program's own uninstaller, one after another. Then one review lists everything they left behind.",
            Notes = notes,
            ConfirmText = dry ? "Run dry run" : "Uninstall all",
            Destructive = !dry,
        });
        if (!ok) return;
        if (!await EnsureClosedAsync(rows.Select(r => r.App).ToList())) return;
        if (dry)
        {
            foreach (var r in rows) Journal(r.App, r.Command!.Display, dry: true, error: null);
            S.Toasts.Show($"Dry run: would run {Fmt.Count(rows.Count, "uninstaller")}, one after another. Nothing changed.");
            await ScanTracesAsync(rows.Select(r => r.App).ToList(), TraceMode.Preview);
            return;
        }
        var gone = new List<InstalledApp>();
        var failed = new List<string>();
        IsBusy = true;
        try
        {
            int i = 0;
            foreach (var r in rows)
            {
                i++;
                BusyText = $"Uninstalling {r.Name} ({i} of {rows.Count})…";
                var (code, error) = await AppsPlatform.Current.Uninstaller.RunAsync(r.Command!);
                var still = error == null && (await Task.Run(() => Read(CancellationToken.None))).Apps.Any(a => a.Id == r.App.Id);
                if (error != null || still)
                {
                    failed.Add(r.Name);
                    Journal(r.App, r.Command!.Display, dry: false, error: error ?? $"Still installed (exit code {code}).");
                    if (error?.Contains("cancelled", StringComparison.OrdinalIgnoreCase) == true) break;
                    continue;
                }
                Journal(r.App, r.Command!.Display, dry: false, error: null);
                gone.Add(r.App);
            }
            Apply(await Task.Run(() => Read(CancellationToken.None)));
        }
        finally { IsBusy = false; BusyText = ""; }
        S.Toasts.Show($"Uninstalled {Fmt.Count(gone.Count, "program")}" + (failed.Count > 0 ? $"; still installed: {string.Join(", ", failed)}." : "."), isError: gone.Count == 0);
        if (gone.Count > 0) await ScanTracesAsync(gone, TraceMode.Batch);
    }

    [RelayCommand(CanExecute = nameof(CanFindData))]
    Task FindDataAsync() => Selected == null ? Task.CompletedTask : ScanTracesAsync([Selected.App], TraceMode.Data);

    // ----- trace scan -----

    /// <summary>Everything a trace scan reads, collected off the UI thread. Lists that fail stay null.</summary>
    static async Task<TraceSources> SourcesAsync(CancellationToken ct)
    {
        var p = AppsPlatform.Current;
        IReadOnlyList<ServiceInfo>? services = null;
        IReadOnlyList<TaskInfo>? tasks = null;
        try { services = await Task.Run(() => p.ServiceCatalog.All(), ct); } catch (OperationCanceledException) { throw; } catch { }
        try
        {
            var r = await p.Commands.RunAsync(Path.Combine(S.Env.Windows, "System32", "schtasks.exe"), ["/query", "/xml"], TimeSpan.FromMinutes(1), ct);
            if (r.Ok) tasks = ScheduledTaskXml.Parse(r.StdOut);
        }
        catch (OperationCanceledException) { throw; }
        catch { }
        var index = await Task.Run(() => FolderIndex.Build(S.Env, ct), ct);
        return new TraceSources
        {
            Env = S.Env,
            Sizer = S.Sizer,
            Registry = p.Registry,
            Shortcuts = p.Shortcuts,
            Policy = S.Policy,
            Index = index,
            Services = services,
            Tasks = tasks,
            FirewallRules = FirewallRule.Read(p.Registry),
            Expand = p.Expand,
        };
    }

    async Task ScanTracesAsync(IReadOnlyList<InstalledApp> apps, TraceMode mode)
    {
        _leftCts?.Cancel();
        _leftCts = new CancellationTokenSource();
        var ct = _leftCts.Token;
        _traceApps = apps;
        _mode = mode;
        ShowLeftovers = true;
        FindingLeftovers = true;
        Leftovers.Clear();
        TraceSummary = "";
        var name = apps.Count == 1 ? apps[0].Name : Fmt.Count(apps.Count, "program");
        LeftoverTitle = mode switch
        {
            TraceMode.After or TraceMode.Batch => $"{name} left this behind",
            TraceMode.Forced => $"Traces of {name}",
            TraceMode.Preview => $"What removing {name} would clear",
            _ => $"{name}'s data",
        };
        LeftoverMessage = mode == TraceMode.Data ? "Looking in AppData, ProgramData and the Start menu…"
            : "Looking in its folders, the registry, services, scheduled tasks and firewall rules…";
        try
        {
            var rows = new List<TraceRow>();
            if (mode == TraceMode.Data)
            {
                var app = apps[0];
                var others = _apps.Where(a => a.Id != app.Id).Select(a => new AppKeys(a)).ToList();
                var keys = new AppKeys(app);
                var items = await Task.Run(() =>
                {
                    var index = FolderIndex.Build(S.Env, ct);
                    return new AppLeftoverFinder(S.Env, S.Sizer, index, [.. others, keys]).Find(keys, afterUninstall: false, ct);
                }, ct);
                foreach (var i in items)
                    rows.Add(new TraceRow(new AppTrace
                    {
                        Kind = i.IsDirectory ? TraceKind.Folder : TraceKind.Shortcut, Target = i.Path, Name = i.DisplayName,
                        Reason = i.Reason.Replace("High confidence: ", "").Replace("Low confidence: ", ""),
                        Confidence = i.Tag == "high" ? TraceConfidence.High : TraceConfidence.Low, RequiresAdmin = i.RequiresAdmin,
                        SizeBytes = i.SizeBytes, Detail = i.Detail, Item = i,
                    }, preselect: false));
            }
            else
            {
                var src = await SourcesAsync(ct);
                var store = Tracked;
                var installed = _apps;
                foreach (var app in apps)
                {
                    var others = installed.Where(a => a.Id != app.Id && !apps.Any(x => x.Id == a.Id)).ToList();
                    var tracked = store.Load(app.Id)?.Diff;
                    var traces = await Task.Run(() => new TraceScanner(src).Scan(new TraceRequest
                    {
                        App = app, Others = others, Tracked = tracked, Forced = mode == TraceMode.Forced,
                    }, ct), ct);
                    foreach (var t in traces) rows.Add(new TraceRow(t, apps.Count > 1 ? app.Name : null));
                }
            }
            foreach (var row in rows)
            {
                row.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(TraceRow.IsChecked)) LeftoverSelectionChanged(); };
                Leftovers.Add(row);
            }
            TraceSummary = Summary(rows.Select(r => r.Trace).ToList());
            LeftoverMessage = rows.Count == 0
                ? (mode == TraceMode.Data ? "Nothing found outside its install folder." : "No traces found. Nothing it left behind can be told apart from other programs.")
                : mode switch
                {
                    TraceMode.Data => "Its settings and caches. The program stays installed and may recreate them.",
                    TraceMode.Preview => "The program is still installed: this is what the scan finds for it. Dry run removes nothing.",
                    _ => "High-confidence items are selected. Protected items stay. Matching is a guess, so check each one.",
                };
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { LeftoverMessage = "Could not scan: " + ex.Message; }
        finally
        {
            FindingLeftovers = false;
            LeftoverSelectionChanged();
        }
    }

    static string Summary(IReadOnlyList<AppTrace> t)
    {
        var parts = new List<string>();
        var files = t.Where(x => x.IsFile).ToList();
        if (files.Count > 0) parts.Add($"{Fmt.Count(files.Count, "file or folder", "files and folders")} ({Fmt.Bytes(files.Sum(f => f.SizeBytes))})");
        void Add(TraceKind k, string one, string many) { var n = t.Count(x => x.Kind == k); if (n > 0) parts.Add(Fmt.Count(n, one, many)); }
        Add(TraceKind.RegistryKey, "registry key", "registry keys");
        Add(TraceKind.RegistryValue, "registry value", "registry values");
        Add(TraceKind.Service, "service", "services");
        Add(TraceKind.ScheduledTask, "scheduled task", "scheduled tasks");
        Add(TraceKind.FirewallRule, "firewall rule", "firewall rules");
        var prot = t.Count(x => x.IsProtected);
        return string.Join(", ", parts) + (prot > 0 ? $" · {prot} protected" : "");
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
        _traceApps = [];
        TraceSummary = "";
        LeftoverSelectionChanged();
    }

    [RelayCommand] void SelectHighConfidence() { foreach (var r in Leftovers) r.IsChecked = r.CanSelect && r.Trace.SelectedByDefault && !r.Trace.SkippedForAdmin(S.Env); }
    [RelayCommand] void SelectNoTraces() { foreach (var r in Leftovers) r.IsChecked = false; }

    bool CanRemoveLeftovers() => SelectedLeftovers > 0 && !IsBusy;

    static TraceRemover NewRemover()
    {
        var p = AppsPlatform.Current;
        return new TraceRemover(new TraceActions
        {
            Registry = p.RegistryEditor,
            Elevated = p.Elevated,
            Commands = p.Commands,
            Env = S.Env,
            RemoveFiles = (items, req) => S.Remover.RemoveAsync(items, req),
            RecycleProgramFolder = p.RecycleProgramFolder,
            Policy = () => S.Policy,
            BackupRoot = BackupRoot,
            InUse = p.InUse,
        });
    }

    [RelayCommand(CanExecute = nameof(CanRemoveLeftovers))]
    async Task RemoveLeftoversAsync()
    {
        var traces = Leftovers.Where(l => l.IsChecked && !l.IsProtected).Select(l => l.Trace).ToList();
        if (traces.Count == 0 || _traceApps.Count == 0) return;
        var name = _traceApps.Count == 1 ? _traceApps[0].Name : Fmt.Count(_traceApps.Count, "program");
        var dry = S.Settings.DryRun;
        var notes = new List<string> { Summary(traces) };
        if (_mode is TraceMode.Data or TraceMode.Preview) notes.Add($"{name} is still installed and may stop working properly or start fresh.");
        if (traces.Any(t => t.Kind == TraceKind.RegistryKey)) notes.Add("Registry keys are saved to .reg files first. Undo puts them back.");
        var adminSkipped = traces.Count(t => t.SkippedForAdmin(S.Env));
        if (adminSkipped > 0) notes.Add($"{Fmt.Count(adminSkipped, "file")} for all users can't be removed from here and will be skipped.");
        var admin = traces.Count(t => t.RequiresAdmin && !t.SkippedForAdmin(S.Env));
        if (admin > 0) notes.Add($"{Fmt.Count(admin, "item")} need administrator rights. Windows asks once per service, task, rule or Program Files folder, and once for all machine registry keys.");
        if (traces.Any(t => t.Kind is TraceKind.Service or TraceKind.FirewallRule or TraceKind.ScheduledTask)) notes.Add("Services are stopped and deleted; tasks and firewall rules are deleted. Undo recreates them.");
        if (dry) notes.Add("Dry run is on, so nothing will change. You get the same report.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? $"Simulate removing {Fmt.Count(traces.Count, "item")}?" : $"Remove {Fmt.Count(traces.Count, "item")} left by {name}?",
            Message = "Files and folders go to the Recycle Bin. Everything else is backed up so Undo can put it back.",
            Notes = notes,
            ConfirmText = dry ? "Run dry run" : "Remove",
            Destructive = !dry,
        });
        if (!ok) return;
        TraceRemovalReport? finished = null;
        IsBusy = true;
        BusyText = dry ? "Checking…" : "Removing traces…";
        try
        {
            var remover = NewRemover();
            var report = await remover.RemoveAsync(traces, dry, $"Remove traces of {name}");
            S.Journal.Append(new OperationRecord
            {
                Module = "uninstaller", Mode = "action", DryRun = dry,
                Succeeded = report.Outcomes.Count(o => o.Done && !o.Trace.IsFile), Failed = report.Outcomes.Count(o => !o.Done && !o.Trace.IsFile),
                Paths = report.Outcomes.Where(o => !o.Trace.IsFile).Select(o => o.Trace.KindLabel + ": " + o.Trace.Target).ToList(),
                Errors = report.Outcomes.Where(o => !o.Done && o.Error != null).Select(o => new OperationError(o.Trace.Target, o.Error!)).ToList(),
                Title = (dry ? "Dry run: " : "") + $"Remove traces of {name}",
            });
            ShowReport(report, remover);
            finished = report;
            if (!dry)
            {
                foreach (var r in Leftovers.Where(l => report.Outcomes.Any(o => o.Done && o.Trace.Id == l.Trace.Id)).ToList()) Leftovers.Remove(r);
                TraceSummary = Summary(Leftovers.Select(l => l.Trace).ToList());
                if (Leftovers.Count == 0) CloseLeftovers();
                if (report.Outcomes.Any(o => o.Done && o.Trace.Kind == TraceKind.RegistryKey)) Apply(await Task.Run(() => Read(CancellationToken.None)));
            }
        }
        finally { IsBusy = false; BusyText = ""; LeftoverSelectionChanged(); }
        if (finished != null) await OfferRestartDeleteAsync(finished, traces, name);
    }

    void ShowReport(TraceRemovalReport report, TraceRemover remover)
    {
        var failed = report.Outcomes.Where(o => !o.Done).ToList();
        var extra = failed.Count == 0 ? "" : $" {failed.Count} not removed ({failed[0].Error?.TrimEnd('.')}).";
        var bytes = report.Bytes > 0 ? $", {Fmt.Bytes(report.Bytes)}" : "";
        if (report.DryRun)
        {
            S.Toasts.Show($"Dry run: would remove {Fmt.Count(report.Done, "item")}{bytes}.{extra} Nothing changed.", "Turn off dry run", () => S.Navigation.Go("settings"));
            return;
        }
        var msg = $"Removed {Fmt.Count(report.Done, "item")}{bytes}.{extra}";
        if (report.CanUndo)
            S.Toasts.Show(msg, "Undo", () => _ = UndoAsync(report, remover), "Show backups",
                () => { if (report.Undo?.Folder is { } f && Directory.Exists(f)) ShellActions.Reveal(f); else S.RecycleBin.Reveal(); },
                isError: report.Done == 0, seconds: 14);
        else
            S.Toasts.Show(msg, isError: report.Done == 0 && failed.Count > 0);
    }

    async Task UndoAsync(TraceRemovalReport report, TraceRemover remover)
    {
        int restored = 0, notRestored = 0;
        var errors = new List<string>();
        foreach (var r in report.FileReports.Where(r => r.CanUndo))
        {
            var res = await Task.Run(() => S.Remover.Undo(r));
            restored += res.Restored; notRestored += res.NotRestored;
        }
        if (report.Undo != null)
        {
            var (ok, errs) = await remover.UndoAsync(report.Undo);
            restored += ok; errors.AddRange(errs);
        }
        S.Journal.Append(new OperationRecord
        {
            Module = "uninstaller", Mode = "action", Succeeded = restored, Failed = notRestored + errors.Count,
            Errors = errors.Select(e => new OperationError("undo", e)).ToList(), Title = "Undo trace removal",
        });
        S.Toasts.Show(errors.Count == 0 && notRestored == 0 ? $"Put back {Fmt.Count(restored, "item")}."
            : $"Put back {restored}; {notRestored + errors.Count} could not be restored" + (errors.Count > 0 ? $" ({errors[0]})." : "."),
            isError: errors.Count + notRestored > 0);
        Apply(await Task.Run(() => Read(CancellationToken.None)));
    }

    // ----- Install and track -----

    bool CanTrack() => !IsBusy;

    [RelayCommand(CanExecute = nameof(CanTrack))]
    async Task InstallAndTrackAsync()
    {
        string? setup;
        if (S.IsDemo) setup = Path.Combine(S.Env.Downloads, "NotepadNext-v0.9-Installer.exe");
        else
        {
            var dlg = new Microsoft.Win32.OpenFileDialog
            {
                Title = "Choose a setup program to install and track",
                Filter = "Setup programs (*.exe;*.msi)|*.exe;*.msi",
                CheckFileExists = true,
            };
            setup = dlg.ShowDialog() == true ? dlg.FileName : null;
        }
        if (setup == null) return;
        var file = Path.GetFileName(setup);
        var notes = new List<string>
        {
            "Close other setups and updates first: what they create would be recorded too.",
            "Only names are recorded (folders, files, shortcuts, registry keys and values, services, tasks, firewall rules), never file contents.",
            "With administrator rights, Install Tracker watches the setup itself with Windows event tracing. Without them, CleanAnalog compares two snapshots instead.",
        };
        if (S.Settings.DryRun) notes.Add("Dry run only affects removals. The setup itself runs normally.");
        if (S.IsDemo) notes.Add("Demo: installs a pretend program on the demo machine.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = $"Install and track {file}?",
            Message = "CleanAnalog records what the setup creates and remembers it. Uninstalling the program later removes exactly that.",
            Notes = notes,
            ConfirmText = "Run setup",
        });
        if (!ok) return;

        var p = AppsPlatform.Current;
        var cmd = setup.EndsWith(".msi", StringComparison.OrdinalIgnoreCase)
            ? new CommandParts(Path.Combine(S.Env.Windows, "System32", "msiexec.exe"), $"/i \"{setup}\"")
            : new CommandParts(setup, "");
        IsBusy = true;
        try
        {
            if (await TraceInstallAsync(setup, file, cmd)) return;
            BusyText = "Taking the first snapshot…";
            var before = await Task.Run(async () => InstallTracker.Take(await TrackerSourcesAsync(), CancellationToken.None));
            BusyText = $"{file} is running. Finish its steps…";
            var (_, error) = await p.Installer.RunAsync(cmd);
            if (error != null) { S.Toasts.Error($"{file} did not run. {error}"); return; }
            var done = await S.Dialogs.ConfirmAsync(new ConfirmRequest
            {
                Title = "Has the setup finished?",
                Message = "Some setups keep working after their window closes. When it is completely done, take the second snapshot.",
                ConfirmText = "Done, take snapshot",
                CancelText = "Stop tracking",
            });
            if (!done) { S.Toasts.Show("Tracking stopped. Nothing was saved."); return; }
            BusyText = "Taking the second snapshot…";
            var after = await Task.Run(async () => InstallTracker.Take(await TrackerSourcesAsync(), CancellationToken.None));
            var diff = InstallTracker.Diff(before, after, S.Env);
            var snap = await Task.Run(() => Read(CancellationToken.None));
            var news = snap.Apps.Where(a => diff.NewPrograms.Contains(a.Id, StringComparer.OrdinalIgnoreCase)).ToList();
            if (news.Count == 0)
            {
                Apply(snap);
                S.Toasts.Show($"No new program appeared in Installed apps, so nothing was saved ({Fmt.Count(diff.Count, "change")} seen).");
                return;
            }
            foreach (var a in news)
                Tracked.Save(new TrackedInstall { AppId = a.Id, Name = a.Name, Installer = setup, Diff = diff });
            S.Journal.Append(new OperationRecord
            {
                Module = "uninstaller", Mode = "action", Succeeded = 1, Paths = [setup], Title = "Install and track " + string.Join(", ", news.Select(n => n.Name)),
            });
            Apply(await Task.Run(() => Read(CancellationToken.None)), news[0].Id);
            S.Toasts.Show($"Tracked {string.Join(", ", news.Select(n => n.Name))}: {Fmt.Count(diff.Count, "item")} recorded. Uninstalling it later removes exactly these.");
        }
        catch (Exception ex) { S.Toasts.Error("Install and track failed: " + ex.Message); }
        finally { IsBusy = false; BusyText = ""; }
    }

    static async Task<InstallTracker.Sources> TrackerSourcesAsync()
    {
        var p = AppsPlatform.Current;
        IReadOnlyList<string>? services = null;
        try { services = p.ServiceCatalog.All().Select(s => s.Name).ToList(); } catch { }
        IReadOnlyList<TaskInfo>? tasks = null;
        try
        {
            var r = await p.Commands.RunAsync(Path.Combine(S.Env.Windows, "System32", "schtasks.exe"), ["/query", "/xml"], TimeSpan.FromMinutes(1));
            if (r.Ok) tasks = ScheduledTaskXml.Parse(r.StdOut);
        }
        catch { }
        return new InstallTracker.Sources(S.Env, p.Registry, services, tasks, FirewallRule.Read(p.Registry));
    }

    // ----- small actions -----

    [RelayCommand] void RevealFolder() { if (Selected?.Location is { } l && Directory.Exists(l)) ShellActions.Reveal(l); }
    [RelayCommand] void OpenAppsSettings() => ShellActions.OpenSettings("ms-settings:appsfeatures");
    [RelayCommand] void CopyUninstallCommand() { if (Selected?.CommandText is { } c) ShellActions.CopyText(c); }

    [RelayCommand]
    void RevealLeftover(TraceRow? row)
    {
        if (row == null) return;
        if (row.Trace.IsFile) ShellActions.Reveal(row.Trace.Target);
        else { ShellActions.CopyText(row.Trace.Target); S.Toasts.Show("Copied " + row.Trace.Target); }
    }

    [RelayCommand] void OpenLeftovers() => S.Navigation.Go("leftovers");
    [RelayCommand] void OpenBackups() { var d = BackupRoot; Directory.CreateDirectory(d); ShellActions.Reveal(d); }

    static void Journal(InstalledApp app, string command, bool dry, string? error) =>
        S.Journal.Append(new OperationRecord
        {
            Module = "uninstaller", Mode = "action", DryRun = dry, Succeeded = error == null ? 1 : 0, Failed = error == null ? 0 : 1,
            Paths = [command], Errors = error == null ? [] : [new OperationError(app.Name, error)], Title = "Uninstall " + app.Name,
        });
}
