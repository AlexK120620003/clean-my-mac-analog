using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Maintenance;
using CleanAnalog.Core.Services;
using CleanAnalog.Platform.Background;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Maintenance;

/// <summary>One task card.</summary>
public sealed partial class MaintenanceTaskRow : ObservableObject
{
    public MaintenanceTaskRow(MaintenanceTask task, IReadOnlyList<MaintenanceStep> steps)
    {
        Task = task;
        Steps = steps;
    }

    public MaintenanceTask Task { get; }
    public IReadOnlyList<MaintenanceStep> Steps { get; }
    // The catalog is English (it is journaled); the card shows it in the UI language.
    public string Title => L.T(Task.Title);
    public string Summary => L.T(Task.Summary);
    public string WhenToUse => L.F("When to use: {0}", L.T(Task.WhenToUse));
    public string? Note => Task.Note is { } n ? L.T(n) : null;
    public bool HasNote => Task.Note != null;
    public bool RequiresAdmin => Task.RequiresAdmin;
    public string Glyph => Task.Glyph;
    public string CommandsText => string.Join("\n", Steps.Select(s => s.DisplayUi));

    [ObservableProperty] bool _recommended;
    [ObservableProperty] DateTimeOffset? _lastRun;
    [ObservableProperty] bool _isRunning;
    [ObservableProperty] string? _result;
    [ObservableProperty] bool _resultIsError;
    [ObservableProperty] bool _showCommands;

    public string LastRunText => L.F("Last run: {0}", Fmt.Ago(LastRun));
    partial void OnLastRunChanged(DateTimeOffset? value) => OnPropertyChanged(nameof(LastRunText));
    partial void OnResultChanged(string? value) => OnPropertyChanged(nameof(HasResult));
    public bool HasResult => Result != null;
}

/// <summary>
/// Maintenance (spec 18): a fixed list of Windows tasks. Admin tasks run one by one through UAC
/// (<see cref="PrivilegedCommand"/> + ElevatedRunner); the others ask first too. Dry run only shows the commands.
/// </summary>
public sealed partial class MaintenanceViewModel : ObservableObject
{
    public static MaintenanceViewModel Shared { get; } = new();

    static AppServices S => AppServices.Current;
    const string LastRunPrefix = "maintenance.lastRun.";

    public ObservableCollection<MaintenanceTaskRow> Tasks { get; } = [];

    [ObservableProperty] string _statusText = "";
    [ObservableProperty] string _advice = "";
    [ObservableProperty] bool _hasAdvice;
    [ObservableProperty] bool _isDryRun;
    [ObservableProperty] bool _anyRunning;

    MaintenanceViewModel()
    {
        Build();
        S.EnvironmentChanged += () => Ui.Post(Build);
        S.SettingsChanged += () => Ui.Post(() => IsDryRun = S.Settings.DryRun);
    }

    public static MaintenanceContext Context()
    {
        var env = S.Env;
        var systemDrive = char.ToUpperInvariant((Environment.GetEnvironmentVariable("SystemDrive") ?? "C:")[0]);
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        return new MaintenanceContext(systemDrive, env.UserProfile, Path.Combine(windows, "System32"), windows);
    }

    void Build()
    {
        IsDryRun = S.Settings.DryRun;
        var ctx = Context();
        Tasks.ReplaceWith(MaintenanceCatalog.All.Select(t => new MaintenanceTaskRow(t, MaintenanceCatalog.Steps(t.Id, ctx))
        {
            LastRun = ReadLastRun(t.Key),
        }));
        ApplyAdvice(MaintenanceSmartScan.LastAdvice);
    }

    static DateTimeOffset? ReadLastRun(string key) =>
        DateTimeOffset.TryParse(S.GetState(LastRunPrefix + key), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var d) ? d : null;

    internal void ApplyAdvice(MaintenanceAdvice? advice)
    {
        var rec = advice?.Recommended ?? new HashSet<MaintenanceTaskId>();
        foreach (var t in Tasks) t.Recommended = rec.Contains(t.Task.Id);
        HasAdvice = rec.Count > 0;
        Advice = advice?.Summary ?? "";
        StatusText = rec.Count > 0 ? L.F("{0} recommended", rec.Count) : "";
        S.Badges.Set("maintenance", rec.Count > 0 ? rec.Count.ToString() : null);
    }

    public void Activated()
    {
        IsDryRun = S.Settings.DryRun;
        if (MaintenanceSmartScan.LastAdvice == null || DateTimeOffset.Now - MaintenanceSmartScan.LastAdvice.At > TimeSpan.FromMinutes(10))
            _ = RefreshAdviceAsync();
    }

    async Task RefreshAdviceAsync()
    {
        try { ApplyAdvice(await MaintenanceSmartScan.AdviseAsync(CancellationToken.None)); }
        catch (Exception ex) { System.Diagnostics.Debug.WriteLine(ex); }
    }

    [RelayCommand]
    static void ToggleCommands(MaintenanceTaskRow? row) { if (row != null) row.ShowCommands = !row.ShowCommands; }

    [RelayCommand]
    async Task RunAsync(MaintenanceTaskRow? row)
    {
        if (row == null || row.IsRunning) return;
        var t = row.Task;
        var dry = S.Settings.DryRun;
        if (dry)
        {
            row.ShowCommands = true;
            await Execute(row, dryRun: true);
            return;
        }
        var notes = new List<string>();
        if (row.Note != null) notes.Add(row.Note);
        if (t.RequiresAdmin) notes.Add(L.T("Windows asks for administrator permission for this task."));
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.F("{0}?", row.Title),
            Message = row.Summary + "\n\n" + L.F("Runs: {0}", string.Join("; ", row.Steps.Select(s => s.DisplayUi))),
            Notes = notes,
            ConfirmText = L.T("Run"),
            Destructive = t.RemovesData,
        });
        if (!ok) return;
        await Execute(row, dryRun: false);
    }

    async Task Execute(MaintenanceTaskRow row, bool dryRun)
    {
        row.IsRunning = true;
        AnyRunning = true;
        row.Result = dryRun ? null : (row.RequiresAdmin ? L.T("Running. Approve the Windows prompt if it asks.") : L.T("Running…"));
        row.ResultIsError = false;
        try
        {
            var executor = new MaintenanceExecutor(Runner(), S.Journal);
            var outcome = await Task.Run(() => executor.RunAsync(row.Task, row.Steps, dryRun));
            switch (outcome.Kind)
            {
                case MaintenanceOutcomeKind.DryRun:
                    row.Result = L.T("Dry run: nothing ran. These commands would run:");
                    S.Toasts.Show(L.F("Dry run: {0} was not run.", row.Title));
                    break;
                case MaintenanceOutcomeKind.Cancelled:
                    row.Result = L.T("Cancelled at the Windows prompt. Nothing changed.");
                    break;
                case MaintenanceOutcomeKind.Failed:
                    row.Result = outcome.Message;
                    row.ResultIsError = true;
                    S.Toasts.Error(L.F("{0}: {1}", row.Title, outcome.Message));
                    break;
                default:
                    row.Result = S.IsDemo ? L.T("Done (demo: nothing ran).") : L.T("Done.");
                    row.LastRun = DateTimeOffset.Now;
                    S.SetState(LastRunPrefix + row.Task.Key, row.LastRun.Value.ToString("O", CultureInfo.InvariantCulture));
                    S.Toasts.Show(L.F("{0}: done.", row.Title));
                    if (row.Task.RemovesData) _ = RefreshAdviceAsync();
                    break;
            }
        }
        catch (Exception ex)
        {
            row.Result = L.F("Failed: {0}", ex.Message);
            row.ResultIsError = true;
        }
        finally
        {
            row.IsRunning = false;
            AnyRunning = Tasks.Any(x => x.IsRunning);
        }
    }

    /// <summary>The demo never runs anything: every step "succeeds" after a short pause.</summary>
    static IMaintenanceRunner Runner() => S.IsDemo
        ? new DemoMaintenanceRunner()
        : new MaintenanceRunner(S.Commands, S.Elevated, (file, args) => DetachedProcess.Start(file, args));
}

sealed class DemoMaintenanceRunner : IMaintenanceRunner
{
    public async Task<CommandResult> RunAsync(MaintenanceStep step, CancellationToken ct = default)
    {
        await Task.Delay(900, ct);
        return new CommandResult(0, "", "");
    }
}
