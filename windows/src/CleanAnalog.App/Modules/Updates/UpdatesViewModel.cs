using System.Collections.ObjectModel;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.Uninstaller;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Updates;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Updates;

public enum UpdateAction { Run, Copy, Store, None }

public sealed partial class UpdateRow : ObservableObject
{
    public UpdateRow(AppUpdate u)
    {
        Update = u;
        Action = UpdateCommands.For(u) != null ? UpdateAction.Run
               : UpdateCommands.StorePage(u) != null ? UpdateAction.Store
               : UpdateCommands.CopyText(u) != null ? UpdateAction.Copy
               : UpdateAction.None;
    }

    public AppUpdate Update { get; }
    public UpdateAction Action { get; }
    [ObservableProperty] bool _isBusy;
    [ObservableProperty] string? _doneText;

    public string Name => Update.Name;
    // winget shows "< 1.2" when it only knows the installed version is older.
    public string Versions => (Update.CurrentVersion is { Length: > 0 } c
        ? (c.StartsWith('<') ? L.F("older than {0}", c.TrimStart('<', ' ')) : c) + "  →  " : "→  ") + Update.AvailableVersion;
    public string SourceLabel => Update.SourceLabel;
    public string Id => Update.Id;
    public string? Note =>
        Update.Pinned ? L.T("Pinned in Chocolatey. It stays on this version until you unpin it.")
        : Update.Source == UpdateSource.Chocolatey ? L.T("Chocolatey updates need an administrator terminal. Copy the command and run it there.")
        : Update.IdTruncated ? L.T("winget shortened its id, so it cannot be updated from here. Update it in the app or with winget.")
        : Update.Explicit ? L.T("winget skips it in \"upgrade --all\". It updates only when asked for by name, like here.")
        : null;
    public string ButtonText => Action switch
    {
        UpdateAction.Run => L.T("Update"),
        UpdateAction.Store => L.T("Open in Store"),
        UpdateAction.Copy => L.T("Copy command"),
        _ => "",
    };
    public bool HasButton => Action != UpdateAction.None && DoneText == null;
    partial void OnDoneTextChanged(string? value) => OnPropertyChanged(nameof(HasButton));
}

public sealed record SourceLine(string Title, string Text, bool Problem);

/// <summary>
/// Updates (spec 15): asks winget (and Chocolatey or Scoop when installed) which apps have a
/// newer version. Nothing updates without a click on that app's Update button, and in dry run
/// that click only reports the command.
/// </summary>
public sealed partial class UpdatesViewModel : ObservableObject
{
    public static UpdatesViewModel Shared { get; } = new();
    static AppServices S => AppServices.Current;
    CancellationTokenSource? _cts;
    UpdateCheckResult? _last;

    UpdatesViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { Rows.Clear(); Sources.Clear(); _last = null; State = ScreenState.NotScanned; Notify(); });
        S.SettingsChanged += () => OnPropertyChanged(nameof(DryRunNote));
    }

    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    public bool HasResults => State == ScreenState.Results;
    partial void OnStateChanged(ScreenState value) => OnPropertyChanged(nameof(HasResults));
    [ObservableProperty] string _progressText = "";

    public ObservableCollection<UpdateRow> Rows { get; } = [];
    public ObservableCollection<SourceLine> Sources { get; } = [];
    public bool HasRows => Rows.Count > 0;
    public bool AllUpToDate => _last != null && Rows.Count == 0 && !_last.AnyProblem && !_last.NothingChecked;
    public bool NothingChecked => _last != null && _last.NothingChecked;
    public string Headline => _last == null ? "" : Rows.Count == 0 ? L.T(_last.AnyProblem ? "Some sources could not be checked" : "Your apps are up to date") : Pending == 0 ? L.T("Everything listed is updated") : L.F("{0} available", Fmt.Count(Pending, "update"));
    /// <summary>Rows not updated yet in this session.</summary>
    int Pending => Rows.Count(r => string.IsNullOrEmpty(r.DoneText));
    public string StatusText => _last == null ? "" : L.F("Checked {0} · {1}", Fmt.Ago(_last.Finished), UpdateChecker.Summary(_last)) + (S.IsDemo ? " · " + L.T("demo data") : "");
    public string DryRunNote => L.T(S.Settings.DryRun ? "Dry run is on: Update shows the command it would run. Nothing is installed." : "Update opens a console window and runs the package manager there.");

    void Notify()
    {
        foreach (var n in new[] { nameof(HasRows), nameof(AllUpToDate), nameof(NothingChecked), nameof(Headline), nameof(StatusText) }) OnPropertyChanged(n);
    }

    public static Task<UpdateCheckResult> RunCheckAsync(IProgress<string>? progress, CancellationToken ct)
    {
        var p = AppsPlatform.Current;
        return new UpdateChecker(p.Commands, p.Tools).CheckAsync(progress, ct);
    }

    [RelayCommand]
    public async Task ScanAsync()
    {
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        State = ScreenState.Scanning;
        ProgressText = L.T("Asking winget for newer versions…");
        try
        {
            var progress = new Progress<string>(t => ProgressText = t);
            var r = await Task.Run(() => RunCheckAsync(progress, ct), ct);
            Load(r);
        }
        catch (OperationCanceledException) { State = _last == null ? ScreenState.NotScanned : ScreenState.Results; }
        catch (Exception ex)
        {
            State = _last == null ? ScreenState.NotScanned : ScreenState.Results;
            S.Toasts.Error(L.F("Could not check for updates: {0}", ex.Message));
        }
    }

    [RelayCommand] void Cancel() => _cts?.Cancel();

    public void Load(UpdateCheckResult r)
    {
        _last = r;
        Rows.ReplaceWith(r.Updates.OrderBy(u => u.Source == UpdateSource.Chocolatey).ThenBy(u => u.Name, StringComparer.CurrentCultureIgnoreCase).Select(u => new UpdateRow(u)));
        Sources.ReplaceWith(r.Sources.Select(s => new SourceLine(s.Title,
            !s.Installed ? L.T("Not installed")
            : !s.Checked ? (s.Problem ?? L.T("Could not be checked"))
            : s.Count == 0 ? L.T("Up to date") : Fmt.Count(s.Count, "update"),
            s.Installed && !s.Checked)));
        State = ScreenState.Results;
        S.Badges.Set("updates", Rows.Count > 0 ? Rows.Count.ToString() : null);
        Notify();
    }

    [RelayCommand]
    async Task ActAsync(UpdateRow? row)
    {
        if (row == null || row.IsBusy) return;
        var u = row.Update;
        switch (row.Action)
        {
            case UpdateAction.Store:
                ShellActions.Open(UpdateCommands.StorePage(u)!);
                return;
            case UpdateAction.Copy:
                ShellActions.CopyText(UpdateCommands.CopyText(u)!);
                S.Toasts.Show(L.T("Copied. Paste it into a terminal opened as administrator."));
                return;
            case UpdateAction.Run:
                break;
            default:
                return;
        }
        var cmd = UpdateCommands.For(u)!;
        var dry = S.Settings.DryRun;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.F("Update {0} to {1}?", u.Name, u.AvailableVersion),
            Message = L.T("Runs the package manager in a console window. The installer may ask for administrator rights or close the app."),
            Notes = dry ? [cmd.Display, L.T("Dry run is on, so nothing will be installed.")] : [cmd.Display],
            ConfirmText = L.T(dry ? "Run dry run" : "Update"),
        });
        if (!ok) return;
        if (dry)
        {
            Journal(u, cmd.Display, dry: true, error: null);
            S.Toasts.Show(L.F("Dry run: would run {0}. Nothing changed.", cmd.Display), L.T("Copy command"), () => ShellActions.CopyText(cmd.Display));
            return;
        }
        row.IsBusy = true;
        try
        {
            var (code, error) = await AppsPlatform.Current.Updater.RunAsync(cmd);
            if (error != null || code is not (0 or null))
            {
                var why = error ?? $"It ended with code {code}.";
                Journal(u, cmd.Display, dry: false, error: why);
                S.Toasts.Show(L.F("{0} was not updated. {1}", u.Name, error != null ? L.T(error) : L.F("It ended with code {0}.", code)), L.T("Copy command"), () => ShellActions.CopyText(cmd.Display), isError: true);
                return;
            }
            Journal(u, cmd.Display, dry: false, error: null);
            row.DoneText = L.T("Updated");
            S.Badges.Set("updates", Pending > 0 ? Pending.ToString() : null);
            Notify();
            S.Toasts.Show(L.F("Updated {0}.", u.Name), L.T("Check again"), () => _ = ScanAsync());
        }
        finally { row.IsBusy = false; }
    }

    [RelayCommand] void CopyId(UpdateRow? row) { if (row != null) ShellActions.CopyText(row.Id); }
    [RelayCommand] void OpenWindowsUpdate() => ShellActions.OpenSettings("ms-settings:windowsupdate");
    [RelayCommand] void OpenStoreUpdates() => ShellActions.Open("ms-windows-store://downloadsandupdates");

    static void Journal(AppUpdate u, string command, bool dry, string? error) =>
        S.Journal.Append(new OperationRecord
        {
            Module = "updates", Mode = "action", DryRun = dry, Succeeded = error == null ? 1 : 0, Failed = error == null ? 0 : 1,
            Paths = [command], Errors = error == null ? [] : [new OperationError(u.Id, error)], Title = $"Update {u.Name} to {u.AvailableVersion}",
        });
}

/// <summary>Updates as a Smart Scan area: lists, never installs.</summary>
public sealed class UpdatesSmartScan : ISmartScanSource
{
    public string ModuleId => "updates";
    public int Order => 60;

    public async Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var r = await UpdatesViewModel.RunCheckAsync(null, ct);
        Ui.Post(() => UpdatesViewModel.Shared.Load(r));
        if (r.NothingChecked) return new SmartScanFinding(ModuleId, "Updates", L.T("winget is not available, so updates were not checked."));
        var summary = r.Updates.Count == 0 ? L.T(r.AnyProblem ? "Some sources could not be checked." : "Your apps are up to date.")
            : L.F("{0} can be updated.", Fmt.Count(r.Updates.Count, "app"));
        return new SmartScanFinding(ModuleId, "Updates", summary, 0, r.Updates.Count, [], NeedsAttention: r.Updates.Count > 0);
    }
}
