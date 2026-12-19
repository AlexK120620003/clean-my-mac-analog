using System.Collections.ObjectModel;
using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.Uninstaller;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Startup;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Startup;

/// <summary>One row: an app, task or service that starts by itself.</summary>
public sealed partial class StartupRow : ObservableObject
{
    readonly StartupViewModel _owner;
    bool _quiet;

    public StartupRow(StartupViewModel owner, StartupItem item, bool isNew)
    {
        _owner = owner; Item = item; IsNew = isNew;
        _isOn = item.Enabled;
    }

    public StartupItem Item { get; private set; }
    public bool IsNew { get; }

    [ObservableProperty] bool _isOn;
    [ObservableProperty] bool _isBusy;

    partial void OnIsOnChanged(bool value)
    {
        if (_quiet) return;
        _ = _owner.ToggleAsync(this, value);
    }

    /// <summary>Sets the switch without asking for a change (after a refusal or an undo).</summary>
    internal void SetQuietly(bool on, StartupItem? updated = null)
    {
        if (updated != null) Item = updated;
        _quiet = true;
        IsOn = on;
        _quiet = false;
        OnPropertyChanged(nameof(StateText));
    }

    public string Name => Item.Name;
    public string KindLabel => Item.KindLabel;
    public string Command => Item.Command ?? Item.FilePath ?? "";
    public string Where => Item.Kind switch
    {
        StartupKind.ScheduledTask => L.T("Task Scheduler") + (Item.TaskPath is { } p ? " · " + p : ""),
        StartupKind.Service => L.T("Service") + " · " + Item.ServiceName,
        _ => (Item.AllUsers ? L.T("All users") : L.T("This user")) + " · " + Item.Location,
    };
    public string? Publisher => Item.Signature.Status switch
    {
        SignatureStatus.Microsoft => "Microsoft",
        SignatureStatus.Signed => Item.Signature.Publisher ?? L.T("Signed"),
        SignatureStatus.Unsigned => L.T("Not signed"),
        SignatureStatus.Invalid => L.T("Signature not valid"),
        _ => null,
    };
    public bool Suspicious => Item.Signature.Suspicious;
    public bool Missing => Item.ProgramMissing;
    public string? When => Item.When is { } w ? L.T(w) : null;
    public string? Description => Item.Description;
    public bool CanToggle => Item.Kind is StartupKind.RunKey or StartupKind.StartupFolder or StartupKind.Service;
    public bool NeedsAdmin => Item.NeedsAdmin;
    public bool CanBin => Item.Kind == StartupKind.StartupFolder && !Item.AllUsers && Item.FilePath != null;
    public string StateText => Item.Kind switch
    {
        StartupKind.RunOnce => L.T("Runs once at the next sign-in"),
        StartupKind.ScheduledTask => IsOn ? L.T("On") : L.T("Off"),
        _ when !IsOn && Item.DisabledAt is { } d => L.F("Off since {0}", Fmt.Date(d)),
        _ => IsOn ? L.T("On") : L.T("Off"),
    };
    public string ToggleTip => Item.Kind switch
    {
        StartupKind.RunOnce => L.T("Runs once and removes itself. It cannot be switched off here."),
        StartupKind.ScheduledTask => L.T("Change tasks in Task Scheduler."),
        StartupKind.Service => L.T("Needs administrator rights. Off means it starts only when something needs it."),
        _ when Item.AllUsers => L.T("Starts for all users. Needs administrator rights, so Settings > Startup apps handles it."),
        _ => L.T("Turn off to stop it starting at sign-in. You can turn it back on any time."),
    };
}

public sealed class StartupSection
{
    public required string Title { get; init; }
    public required string Description { get; init; }
    public ObservableCollection<StartupRow> Rows { get; } = [];
    public string? FooterText { get; init; }
    public bool HasRows => Rows.Count > 0;
}

/// <summary>
/// Startup Items (spec 17): what starts at sign-in. Run keys and Startup folder entries switch
/// on and off through StartupApproved like Task Manager does, so nothing is deleted and the
/// previous value is remembered for Undo. Services go through an elevated sc config.
/// </summary>
public sealed partial class StartupViewModel : ObservableObject
{
    public static StartupViewModel Shared { get; } = new();
    CancellationTokenSource? _cts;
    StartupScanResult? _last;
    static AppServices S => AppServices.Current;
    const string SeenKey = "startup.seen";

    StartupViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { Sections.Clear(); State = ScreenState.NotScanned; _last = null; OnPropertyChanged(nameof(StatusText)); });
        S.SettingsChanged += () => OnPropertyChanged(nameof(DryRunNote));
        // Section titles are made when the list is built: rebuild them in the new language.
        L.Changed += () => Ui.Post(Build);
    }

    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    public bool HasResults => State == ScreenState.Results;
    partial void OnStateChanged(ScreenState value) => OnPropertyChanged(nameof(HasResults));
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] string _problemText = "";
    [ObservableProperty] string _filter = "";

    public ObservableCollection<StartupSection> Sections { get; } = [];
    public string StatusText => _last == null ? "" :
        L.F("{0} start at sign-in", Fmt.Count(SignInOn, "app")) + (Missing > 0 ? " · " + L.F("{0} point to a missing program", Missing) : "") + (S.IsDemo ? " · " + L.T("demo data") : "");
    public string DryRunNote => S.Settings.DryRun ? L.T("Dry run is on: switches show what would change, nothing is changed.") : L.T("Changes apply now. Each one can be undone.");
    int SignInOn => _last?.Items.Count(i => i.Kind is StartupKind.RunKey or StartupKind.StartupFolder && i.Enabled) ?? 0;
    int Missing => _last?.Items.Count(i => i.ProgramMissing) ?? 0;

    partial void OnFilterChanged(string value) => Build();

    /// <summary>Reads everything that starts by itself. Read-only.</summary>
    public static async Task<StartupScanResult> RunScanAsync(IProgress<string>? progress, CancellationToken ct)
    {
        var p = AppsPlatform.Current;
        var scanner = new StartupScanner(S.Env, p.Registry, p.Shortcuts, p.Signatures, p.Commands, p.Services);
        var r = await scanner.ScanAsync(progress, ct);
        // Services switched off here no longer show as automatic: keep them in the list so they can go back on.
        var extra = new List<StartupItem>();
        foreach (var (key, value) in S.Settings.ModuleState.ToList())
        {
            if (!key.StartsWith("startup.svc.", StringComparison.Ordinal)) continue;
            var name = key["startup.svc.".Length..];
            if (r.Items.Any(i => i.Kind == StartupKind.Service && string.Equals(i.ServiceName, name, StringComparison.OrdinalIgnoreCase))) continue;
            // Value: "<previous start type>|<display name>" (older builds stored only the start type).
            var bar = (value ?? "").IndexOf('|');
            var display = bar >= 0 && bar + 1 < value!.Length ? value[(bar + 1)..] : name;
            extra.Add(new StartupItem
            {
                // Same id as the scanner gives services, so the row is not taken for a new item.
                Id = StartupItem.MakeId(StartupKind.Service, "services", name), Name = display, Kind = StartupKind.Service, AllUsers = true,
                Location = "Services", ServiceName = name, Enabled = false, StartMode = "Manual",
                Description = L.T("Switched to manual start by CleanAnalog. Turn it back on to start it with Windows again."),
            });
        }
        return extra.Count == 0 ? r : r with { Items = r.Items.Concat(extra).ToList() };
    }

    [RelayCommand]
    public async Task ScanAsync()
    {
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        State = ScreenState.Scanning;
        ProgressText = L.T("Reading startup entries…");
        try
        {
            var progress = new Progress<string>(t => ProgressText = t);
            var r = await Task.Run(() => RunScanAsync(progress, ct), ct);
            Load(r);
        }
        catch (OperationCanceledException) { State = _last == null ? ScreenState.NotScanned : ScreenState.Results; }
        catch (Exception ex)
        {
            State = _last == null ? ScreenState.NotScanned : ScreenState.Results;
            S.Toasts.Error(L.F("Could not read startup items: {0}", ex.Message));
        }
    }

    [RelayCommand] void Cancel() => _cts?.Cancel();

    HashSet<string>? _seen;

    /// <summary>Shows a scan result (from here or from Smart Scan). Call on the UI thread.</summary>
    public void Load(StartupScanResult r)
    {
        _last = r;
        var stored = S.GetState(SeenKey);
        if (stored == null)
        {
            // First look: nothing is "new" yet.
            _seen = r.Items.Select(i => i.Id).ToHashSet();
            S.SetState(SeenKey, string.Join('\n', _seen));
        }
        else _seen = stored.Split('\n', StringSplitOptions.RemoveEmptyEntries).ToHashSet();
        var problems = r.Problems.ToList();
        ProblemText = problems.Count == 0 ? "" : string.Join(" ", problems);
        Build();
        State = ScreenState.Results;
        var fresh = r.Items.Count(i => !_seen.Contains(i.Id));
        S.Badges.Set("startup", fresh > 0 ? L.F("{0} new", fresh) : null);
        OnPropertyChanged(nameof(StatusText));
    }

    /// <summary>Called when the screen closes: what was shown is no longer new.</summary>
    public void MarkSeen()
    {
        if (_last == null) return;
        _seen = _last.Items.Select(i => i.Id).ToHashSet();
        S.SetState(SeenKey, string.Join('\n', _seen));
        S.Badges.Set("startup", null);
    }

    void Build()
    {
        if (_last == null) return;
        bool Match(StartupItem i) => string.IsNullOrWhiteSpace(Filter) || i.Name.Contains(Filter, StringComparison.OrdinalIgnoreCase) ||
                                     (i.Command?.Contains(Filter, StringComparison.OrdinalIgnoreCase) ?? false);
        StartupRow Row(StartupItem i) => new(this, i, _seen != null && !_seen.Contains(i.Id));
        IEnumerable<StartupItem> Ordered(IEnumerable<StartupItem> items) => items.Where(Match).OrderByDescending(i => i.Enabled).ThenBy(i => i.Name, StringComparer.CurrentCultureIgnoreCase);

        var signIn = new StartupSection
        {
            Title = L.T("Apps at sign-in"),
            Description = L.T("Run keys and Startup folders. Turning one off works like Task Manager: the entry stays, Windows just skips it."),
        };
        foreach (var i in Ordered(_last.Items.Where(i => i.Kind is StartupKind.RunKey or StartupKind.RunOnce or StartupKind.StartupFolder))) signIn.Rows.Add(Row(i));
        var tasks = new StartupSection
        {
            Title = L.T("Scheduled tasks"),
            Description = L.T("Tasks that run when you sign in or when Windows starts. Shown here, changed in Task Scheduler."),
            FooterText = _last.HiddenWindowsTasks > 0 ? L.F("{0} not shown.", Fmt.Count(_last.HiddenWindowsTasks, "Windows task")) : null,
        };
        foreach (var i in Ordered(_last.Items.Where(i => i.Kind == StartupKind.ScheduledTask))) tasks.Rows.Add(Row(i));
        var services = new StartupSection
        {
            Title = L.T("Services"),
            Description = L.T("Services from other vendors that start with Windows. Off sets them to start manually, when something needs them."),
            FooterText = _last.HiddenWindowsServices > 0 ? L.F("{0} not shown.", Fmt.Count(_last.HiddenWindowsServices, "Windows service")) : null,
        };
        foreach (var i in Ordered(_last.Items.Where(i => i.Kind == StartupKind.Service))) services.Rows.Add(Row(i));
        Sections.ReplaceWith([signIn, tasks, services]);
    }

    // ----- switching -----

    internal async Task ToggleAsync(StartupRow row, bool on)
    {
        var item = row.Item;
        if (!row.CanToggle) { row.SetQuietly(!on); return; }
        if (item.Kind == StartupKind.Service) { await ToggleServiceAsync(row, on); return; }
        if (item.AllUsers)
        {
            row.SetQuietly(!on);
            S.Toasts.Show(L.F("{0} starts for all users. Switching it needs administrator rights, so use Startup apps in Settings.", item.Name),
                L.T("Open Settings"), () => ShellActions.OpenSettings("ms-settings:startupapps"));
            return;
        }
        var change = StartupToggle.Plan(item, on);
        if (change == null) { row.SetQuietly(!on); return; }
        if (S.Settings.DryRun)
        {
            row.SetQuietly(!on);
            Journal(item, on, dry: true, error: null);
            S.Toasts.Show(on ? L.F("Dry run: would turn on {0} at sign-in. Nothing changed.", item.Name) : L.F("Dry run: would turn off {0} at sign-in. Nothing changed.", item.Name),
                L.T("Turn off dry run"), () => S.Navigation.Go("settings"));
            return;
        }
        var stateKey = "startup.prev." + item.Id;
        try
        {
            var p = AppsPlatform.Current;
            await Task.Run(() => StartupToggle.Apply(p.RegistryWriter, change));
            if (S.GetState(stateKey) == null) S.SetState(stateKey, StartupToggle.EncodePrevious(change.Previous));
            var updated = item with { Enabled = on, ApprovedValue = change.Next, DisabledAt = on ? null : DateTimeOffset.Now };
            row.SetQuietly(on, updated);
            Replace(item, updated);
            Journal(item, on, dry: false, error: null);
            S.Toasts.Show(on ? L.F("{0} starts at every sign-in again.", item.Name) : L.F("{0} no longer starts at sign-in. It is not removed.", item.Name),
                L.T("Undo"), () => _ = UndoAsync(row, change, item));
        }
        catch (Exception ex)
        {
            row.SetQuietly(!on);
            Journal(item, on, dry: false, error: ex.Message);
            S.Toasts.Error(on ? L.F("Could not turn on {0}: {1}", item.Name, ex.Message) : L.F("Could not turn off {0}: {1}", item.Name, ex.Message));
        }
    }

    async Task UndoAsync(StartupRow row, ToggleChange change, StartupItem before)
    {
        try
        {
            var p = AppsPlatform.Current;
            await Task.Run(() => StartupToggle.Revert(p.RegistryWriter, change));
            S.SetState("startup.prev." + before.Id, null);
            // A Rescan may have built new rows since the toast appeared: update the one on screen.
            Replace(before, before);
            (LiveRow(before.Id) ?? row).SetQuietly(before.Enabled, before);
            S.Toasts.Show(L.F("Put {0} back as it was.", before.Name));
        }
        catch (Exception ex) { S.Toasts.Error(L.F("Could not undo: {0}", ex.Message)); }
    }

    async Task ToggleServiceAsync(StartupRow row, bool on)
    {
        var item = row.Item;
        var name = item.ServiceName!;
        row.SetQuietly(!on);
        // Turning back on restores what it was: delayed automatic start stays delayed.
        var previous = (S.GetState("startup.svc." + name) ?? "").Split('|')[0];
        var target = !on ? "demand" : previous == "auto-delayed" || (previous.Length == 0 && item.DelayedStart) ? "delayed-auto" : "auto";
        var dry = S.Settings.DryRun;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = on ? L.F("Start {0} with Windows again?", item.Name) : L.F("Stop {0} starting with Windows?", item.Name),
            Message = on ? L.T("It goes back to starting automatically.") : L.T("It is set to start manually: programs that need it can still start it."),
            Notes = dry
                ? [L.T("Needs administrator rights. Windows asks for permission."), L.F("Runs: {0}", $"sc config {name} start= {target}"), L.T("Dry run is on, so nothing will change.")]
                : [L.T("Needs administrator rights. Windows asks for permission."), L.F("Runs: {0}", $"sc config {name} start= {target}")],
            ConfirmText = dry ? L.T("Run dry run") : on ? L.T("Turn on") : L.T("Turn off"),
        });
        if (!ok) return;
        var cmd = PrivilegedCommand.SetServiceStartType(name, target);
        if (dry)
        {
            Journal(item, on, dry: true, error: null);
            S.Toasts.Show(L.F("Dry run: would run {0}. Nothing changed.", cmd.Display), L.T("Turn off dry run"), () => S.Navigation.Go("settings"));
            return;
        }
        row.IsBusy = true;
        try
        {
            var r = await AppsPlatform.Current.Elevated.RunAsync(cmd);
            if (!r.Ok)
            {
                var why = r.ExitCode == 1223 ? "The administrator prompt was cancelled." : (r.StdErr + " " + r.StdOut).Trim();
                Journal(item, on, dry: false, error: why);
                S.Toasts.Error(L.F("{0} was not changed. {1}", item.Name, r.ExitCode == 1223 ? L.T(why) : why));
                return;
            }
            S.SetState("startup.svc." + name, on ? null : (item.DelayedStart ? "auto-delayed" : "auto") + "|" + item.Name);
            var updated = item with { Enabled = on, StartMode = on ? "Auto" : "Manual" };
            row.SetQuietly(on, updated);
            Replace(item, updated);
            Journal(item, on, dry: false, error: null);
            S.Toasts.Show(on ? L.F("{0} starts with Windows again.", item.Name) : L.F("{0} now starts only when needed.", item.Name),
                L.T("Undo"), () =>
                {
                    var live = LiveRow(item.Id) ?? row;
                    live.SetQuietly(!on);
                    _ = ToggleServiceAsync(live, !on);
                });
        }
        finally { row.IsBusy = false; }
    }

    /// <summary>The row now on screen for this item (rows are rebuilt on every scan and filter change).</summary>
    StartupRow? LiveRow(string id) => Sections.SelectMany(s => s.Rows).FirstOrDefault(r => r.Item.Id == id);

    void Replace(StartupItem old, StartupItem updated)
    {
        if (_last == null) return;
        _last = _last with { Items = _last.Items.Select(i => i.Id == old.Id ? updated : i).ToList() };
        OnPropertyChanged(nameof(StatusText));
    }

    static void Journal(StartupItem item, bool on, bool dry, string? error) =>
        S.Journal.Append(new OperationRecord
        {
            Module = "startup", Mode = "action", DryRun = dry, Succeeded = error == null ? 1 : 0, Failed = error == null ? 0 : 1,
            Paths = [item.Kind == StartupKind.Service ? "service:" + item.ServiceName : item.Slot != null ? $"{RegistryExtensions.HiveLabel(item.Slot.Hive)}\\{item.Slot.KeyPath}\\{item.Slot.ValueName}" : item.Name],
            Errors = error == null ? [] : [new OperationError(item.Name, error)],
            Title = (on ? "Turn on " : "Turn off ") + item.Name,
        });

    // ----- row actions -----

    [RelayCommand]
    void Reveal(StartupRow? row)
    {
        if (row == null) return;
        var path = row.Item.FilePath ?? row.Item.Executable;
        if (path != null && FileProbe.Exists(path) == true) ShellActions.Reveal(path);
        else S.Toasts.Show(L.T("The program is not there any more."));
    }

    [RelayCommand] void CopyCommand(StartupRow? row) { if (row != null) ShellActions.CopyText(row.Command); }
    [RelayCommand] void OpenTaskScheduler() => ShellActions.Open("taskschd.msc");
    [RelayCommand] void OpenServices() => ShellActions.Open("services.msc");
    [RelayCommand] void OpenStartupSettings() => ShellActions.OpenSettings("ms-settings:startupapps");

    /// <summary>A shortcut in the user's Startup folder can go to the Recycle Bin (most useful when it points nowhere).</summary>
    [RelayCommand]
    async Task BinAsync(StartupRow? row)
    {
        if (row?.Item.FilePath is not { } path || !row.CanBin) return;
        var dry = S.Settings.DryRun;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.F("Move \"{0}\" to the Recycle Bin?", Path.GetFileName(path)),
            Message = row.Missing ? L.T("It points to a program that is not there any more.") : L.T("It stops starting at sign-in. You can put it back from the Recycle Bin."),
            Notes = dry ? [L.T("Dry run is on, so nothing will change.")] : [],
            ConfirmText = dry ? L.T("Run dry run") : L.T("Move to Recycle Bin"),
        });
        if (!ok) return;
        long size = 0;
        try { size = new FileInfo(path).Length; } catch { }
        var item = new ScanItem { Path = path, Name = Path.GetFileName(path), SizeBytes = size, ModuleId = "startup", CategoryId = "startup-folder", Risk = Risk.Review }.Normalized();
        var folder = StartupScanner.UserStartupFolder(S.Env);
        var report = await S.Remover.RemoveAsync([item], new RemoveRequest
        {
            ModuleId = "startup",
            Scope = new RemovalScope { AllowedRoots = [folder] },
            DryRun = dry,
            Title = "Remove startup shortcut " + row.Name,
        });
        RemovalToasts.Show(report, ScanAsync);
        if (!report.DryRun && report.Removed.Count > 0) await ScanAsync();
    }
}

/// <summary>Startup Items as a Smart Scan area: counts, never changes anything.</summary>
public sealed class StartupSmartScan : ISmartScanSource
{
    public string ModuleId => "startup";
    public int Order => 40;

    public async Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var r = await Task.Run(() => StartupViewModel.RunScanAsync(null, ct), ct);
        Ui.Post(() => StartupViewModel.Shared.Load(r));
        var on = r.Items.Count(i => i.Kind is StartupKind.RunKey or StartupKind.StartupFolder && i.Enabled);
        var missing = r.Items.Count(i => i.ProgramMissing && i.Enabled);
        var summary = missing > 0
            ? L.F("{0} start at sign-in, {1} point to a missing program.", Fmt.Count(on, "app"), missing)
            : L.F("{0} start at sign-in.", Fmt.Count(on, "app"));
        return new SmartScanFinding(ModuleId, "Startup Items", summary, 0, on, [], NeedsAttention: missing > 0);
    }
}
