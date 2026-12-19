using System.Collections.ObjectModel;
using System.Windows;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.App.Shell;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Rules;
using CleanAnalog.Core.SmartScan;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Overview;

public enum CardStatus { NotScanned, Pending, Running, Done, Failed }

/// <summary>One Smart Scan area on Overview: status, a big value, one line, and a Review link.</summary>
public sealed partial class SmartScanCard : ObservableObject
{
    public SmartScanCard(ISmartScanSource source)
    {
        Source = source;
        var d = ModuleRegistry.All.FirstOrDefault(m => m.Id == source.ModuleId);
        _title = d?.Title ?? source.ModuleId;
        Glyph = d?.Glyph ?? Icons.Sparkle;
    }

    public ISmartScanSource Source { get; }
    public string ModuleId => Source.ModuleId;
    public string Glyph { get; }

    [ObservableProperty] string _title;
    [ObservableProperty] CardStatus _status = CardStatus.NotScanned;
    [ObservableProperty] string _value = "—";
    [ObservableProperty] string _detail = "Not part of a scan yet. Run Smart Scan or open the screen.";
    [ObservableProperty] string _note = "";
    [ObservableProperty] bool _wantsReview;
    [ObservableProperty] SmartScanFinding? _finding;
    [ObservableProperty] SmartScanArea? _area;

    public bool IsRunning => Status == CardStatus.Running;
    public bool IsFailed => Status == CardStatus.Failed;
    partial void OnStatusChanged(CardStatus value) { OnPropertyChanged(nameof(IsRunning)); OnPropertyChanged(nameof(IsFailed)); }

    /// <summary>Shows the saved result of the last scan, marked as old.</summary>
    public void ShowSaved(SmartScanArea area)
    {
        Area = area;
        Title = area.Title;
        Value = area.ValueText;
        Detail = area.Error != null ? "Scan failed: " + area.Error : area.Summary;
        WantsReview = area.WantsReview;
        Note = "Last result";
    }

    [RelayCommand]
    void Review()
    {
        if (Application.Current is App app) app.ShowMainWindow(ModuleId);
        else AppServices.Current.Navigation.Go(ModuleId);
    }
}

/// <summary>
/// Smart Scan (spec 4): runs every <see cref="ISmartScanSource"/>, keeps a card per area, saves a
/// summary that survives restarts, and "Run safe actions" removes only each area's Safe items through
/// <see cref="SafeRemover"/> after confirmation. Shared by Overview and the tray popup.
/// </summary>
public sealed partial class SmartScanService : ObservableObject
{
    public static SmartScanService Shared { get; } = new();

    const string SnapshotKey = "overview.lastScan";
    const int Parallel = 3;
    CancellationTokenSource? _cts;
    bool _runSafeWhenDone;

    static AppServices S => AppServices.Current;

    SmartScanService()
    {
        foreach (var src in SmartScanSources.All()) Cards.Add(new SmartScanCard(src));
        _lastSnapshot = SmartScanSnapshot.Deserialize(S.GetState(SnapshotKey));
        if (S.IsDemo && _lastSnapshot == null) _lastSnapshot = DemoSnapshot();
        ShowSaved();
        S.EnvironmentChanged += () => Ui.Post(() =>
        {
            Cancel();
            LastSnapshot = S.IsDemo ? DemoSnapshot() : SmartScanSnapshot.Deserialize(S.GetState(SnapshotKey));
            foreach (var c in Cards) { c.Finding = null; c.Status = CardStatus.NotScanned; }
            ShowSaved();
        });
        S.SettingsChanged += () => OnPropertyChanged(nameof(SafeActionsNote));
    }

    public ObservableCollection<SmartScanCard> Cards { get; } = [];

    [ObservableProperty] bool _isScanning;
    [ObservableProperty] bool _isCleaning;
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] SmartScanSnapshot? _lastSnapshot;
    [ObservableProperty] bool _waitingForScan;
    [ObservableProperty] DateTimeOffset? _startedAt;

    /// <summary>Raised on the UI thread when a scan finishes (health score, tray).</summary>
    public event Action? Finished;

    public bool HasRun => Cards.Any(c => c.Finding != null);

    /// <summary>"4.2 GB safe to clean, 2 areas to review".</summary>
    public string Headline => IsScanning ? "Smart Scan in progress" : LastSnapshot?.Headline ?? "Run a Smart Scan";

    /// <summary>"Last scan yesterday: … Run it again to review the details." or the explanation before the first scan.</summary>
    public string SubLine => IsScanning ? ProgressText
        : LastSnapshot is { } s ? (HasRun ? $"Scanned {Fmt.Ago(s.FinishedAt)} · {Fmt.Count(s.Areas.Count, "area")}" + (S.IsDemo ? " · demo data" : "") : s.LastScanLine(DateTimeOffset.Now))
        : "Looks for junk, large files, unused apps, startup items and maintenance in one pass. Nothing changes until you review it.";

    public SafeActionPlan Plan => SafeActions.Plan(Cards.Select(c => (c.ModuleId, c.Finding?.SafeItems)));

    public bool CanRunSafeActions => !IsCleaning && (Plan.Count > 0 || IsScanning);

    public string SafeActionsNote => WaitingForScan ? "Waiting for the scan to finish. Only Safe items are cleaned from here."
        : !HasRun ? "Safe junk only, after a Smart Scan." + (S.Settings.DryRun ? " Dry run is on." : "")
        : Plan.IsEmpty ? "No Safe junk right now. Review the other areas on their screens."
        : $"{Fmt.Bytes(Plan.Bytes)} of Safe junk, {Fmt.Count(Plan.Count, "item")}." + (S.Settings.DryRun ? " Dry run is on, so nothing changes." : "");

    void Changed()
    {
        OnPropertyChanged(nameof(Headline));
        OnPropertyChanged(nameof(SubLine));
        OnPropertyChanged(nameof(Plan));
        OnPropertyChanged(nameof(CanRunSafeActions));
        OnPropertyChanged(nameof(SafeActionsNote));
        OnPropertyChanged(nameof(HasRun));
        RunSafeActionsCommand.NotifyCanExecuteChanged();
    }

    partial void OnIsScanningChanged(bool value) => Changed();
    partial void OnIsCleaningChanged(bool value) => Changed();
    partial void OnProgressTextChanged(string value) => OnPropertyChanged(nameof(SubLine));
    partial void OnLastSnapshotChanged(SmartScanSnapshot? value) => Changed();
    partial void OnWaitingForScanChanged(bool value) => Changed();

    void ShowSaved()
    {
        if (LastSnapshot == null) return;
        foreach (var c in Cards)
            if (LastSnapshot.Area(c.ModuleId) is { } a) c.ShowSaved(a);
    }

    // ---------------- Scan ----------------

    [RelayCommand]
    public Task ScanAsync() => RunAsync(Cards.ToList());

    [RelayCommand]
    public void Cancel() => _cts?.Cancel();

    async Task RunAsync(IReadOnlyList<SmartScanCard> cards)
    {
        if (IsScanning) return;
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        IsScanning = true;
        var started = DateTimeOffset.Now;
        StartedAt = started;
        foreach (var c in cards) { c.Status = CardStatus.Pending; c.Note = "Waiting"; }
        int done = 0;
        void UpdateProgress() => ProgressText = $"Scanning, {done} of {cards.Count} {(cards.Count == 1 ? "area" : "areas")}";
        UpdateProgress();

        using var gate = new SemaphoreSlim(Parallel);
        var tasks = cards.Select(async card =>
        {
            await gate.WaitAsync(ct).ConfigureAwait(true);
            try { await ScanCardAsync(card, ct); }
            finally { gate.Release(); done++; UpdateProgress(); }
        }).ToList();
        try { await Task.WhenAll(tasks); }
        catch (OperationCanceledException) { }

        var cancelled = ct.IsCancellationRequested;
        foreach (var c in cards.Where(c => c.Status is CardStatus.Pending or CardStatus.Running))
        {
            c.Status = c.Finding != null ? CardStatus.Done : CardStatus.NotScanned;
            c.Note = cancelled ? "Cancelled" : "";
        }

        if (!cancelled || Cards.Any(c => c.Finding != null))
        {
            // Merge with areas not part of this run so a partial rescan keeps the rest.
            var areas = Cards.Select(c => c.Area).Where(a => a != null).Cast<SmartScanArea>().ToList();
            LastSnapshot = new SmartScanSnapshot { StartedAt = started, FinishedAt = DateTimeOffset.Now, Areas = areas };
            if (!cancelled) S.SetState(SnapshotKey, LastSnapshot.Serialize());
        }
        IsScanning = false;
        ProgressText = "";
        Changed();
        Finished?.Invoke();

        if (_runSafeWhenDone)
        {
            _runSafeWhenDone = false;
            WaitingForScan = false;
            if (!cancelled) await RunSafeActionsAsync();
        }
    }

    async Task ScanCardAsync(SmartScanCard card, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        card.Status = CardStatus.Running;
        card.Note = "Scanning…";
        var progress = new Progress<ScanProgress>(p =>
        {
            if (card.Status != CardStatus.Running) return;
            card.Note = p.Phase ?? (p.ItemsFound > 0 ? $"{Fmt.Count(p.ItemsFound, "item")}, {Fmt.Bytes(p.BytesFound)} so far" : "Scanning…");
        });
        try
        {
            var finding = await card.Source.ScanAsync(progress, ct);
            if (finding == null)
            {
                card.Finding = null;
                card.Area = null;
                card.Status = CardStatus.Done;
                card.Value = "—";
                card.Detail = "Nothing to report for this area.";
                card.Note = "";
                card.WantsReview = false;
                return;
            }
            var area = SafeActions.Summarize(finding.ModuleId, finding.Title, finding.Summary, finding.Bytes, finding.Count,
                finding.SafeItems, finding.NeedsAttention);
            card.Finding = finding;
            card.Area = area;
            card.Title = finding.Title;
            card.Value = area.ValueText;
            card.Detail = finding.Summary;
            card.WantsReview = area.WantsReview;
            card.Note = "";
            card.Status = CardStatus.Done;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex)
        {
            card.Finding = null;
            card.Area = new SmartScanArea { ModuleId = card.ModuleId, Title = card.Title, Error = ex.Message };
            card.Status = CardStatus.Failed;
            card.Value = "Failed";
            card.Detail = "Scan failed: " + ex.Message;
            card.Note = "";
            card.WantsReview = false;
        }
    }

    // ---------------- Run safe actions ----------------

    [RelayCommand(CanExecute = nameof(CanRunSafeActions))]
    public async Task RunSafeActionsAsync()
    {
        if (IsScanning)
        {
            // Remember the intent and continue when the results are in.
            _runSafeWhenDone = true;
            WaitingForScan = true;
            return;
        }
        var plan = Plan;
        if (plan.IsEmpty)
        {
            S.Toasts.Show(HasRun ? "No Safe junk right now. Review the other areas on their screens." : "Run a Smart Scan first.");
            return;
        }
        var dry = S.Settings.DryRun;
        var permanent = S.Settings.DeleteRebuildablePermanently;

        // The confirmation lives in the main window.
        if (Application.Current is App app) app.ShowMainWindow("overview");

        if (!(S.Settings.SkipConfirmForSafe && !dry))
        {
            var notes = new List<string>();
            if (dry) notes.Add("Dry run is on, so nothing will change. You get the same report.");
            var (ok, dontAsk) = await S.Dialogs.ConfirmWithCheckboxAsync(new ConfirmRequest
            {
                Title = dry ? $"Simulate cleaning {Fmt.Count(plan.Count, "Safe item")}?" : $"Clean {Fmt.Count(plan.Count, "Safe item")}?",
                Message = plan.ConfirmMessage(permanent),
                Notes = notes,
                ConfirmText = dry ? "Run dry run" : "Run safe actions",
                CheckboxText = "Don't ask again for Safe items",
            });
            if (!ok) return;
            if (dontAsk) { S.Settings.SkipConfirmForSafe = true; S.SaveSettings(); }
        }

        IsCleaning = true;
        try
        {
            var reports = new List<RemoveReport>();
            foreach (var (module, items) in plan.Batches)
            {
                reports.Add(await S.Remover.RemoveAsync(items, new RemoveRequest
                {
                    ModuleId = module,
                    Scope = items.ScopeFromItems(),
                    DryRun = dry,
                    DeleteRebuildablePermanently = permanent,
                    Title = "Run safe actions",
                }));
            }
            ShowReport(reports);
            if (!dry && reports.Any(r => r.Removed.Count > 0))
            {
                var touched = plan.Batches.Select(b => b.ModuleId).ToHashSet();
                await RunAsync(Cards.Where(c => touched.Contains(c.ModuleId)).ToList());
            }
        }
        catch (Exception ex) { S.Toasts.Error("Cleaning failed: " + ex.Message); }
        finally { IsCleaning = false; }
    }

    void ShowReport(IReadOnlyList<RemoveReport> reports)
    {
        int removed = reports.Sum(r => r.Removed.Count), failed = reports.Sum(r => r.Failed.Count);
        long bytes = reports.Sum(r => r.EstimatedBytes);
        var extra = failed > 0 ? $", {failed} could not be removed" : "";
        if (reports.All(r => r.DryRun))
        {
            S.Toasts.Show($"Dry run: {Fmt.Count(removed, "item")} would be removed, about {Fmt.Bytes(bytes)}{extra}. Nothing changed.",
                "Turn off dry run", () => S.Navigation.Go("settings"));
            return;
        }
        var anyPermanent = reports.Any(r => r.PermanentCount > 0);
        var msg = anyPermanent && reports.All(r => r.Trashed.Count == 0)
            ? $"Deleted {Fmt.Count(removed, "item")}, {Fmt.Bytes(bytes)}{extra}."
            : $"Moved {Fmt.Count(removed, "item")} to the Recycle Bin, {Fmt.Bytes(bytes)}{extra}.";
        var undoable = reports.Where(r => r.CanUndo).ToList();
        if (undoable.Count > 0)
            S.Toasts.Show(msg, "Undo", () => _ = UndoAsync(undoable), "Reveal in Recycle Bin", () => S.RecycleBin.Reveal());
        else
            S.Toasts.Show(msg, isError: removed == 0 && failed > 0);
    }

    async Task UndoAsync(IReadOnlyList<RemoveReport> reports)
    {
        int ok = 0, bad = 0;
        foreach (var r in reports)
        {
            var res = await Task.Run(() => S.Remover.Undo(r));
            ok += res.Restored; bad += res.NotRestored;
        }
        S.Toasts.Show(bad == 0 ? $"Restored {Fmt.Count(ok, "item")}." : $"Restored {ok}, {bad} could not be put back.");
        var touched = reports.Select(r => r.ModuleId).ToHashSet();
        await RunAsync(Cards.Where(c => touched.Contains(c.ModuleId)).ToList());
    }

    /// <summary>A believable "last scan" for demo mode before the first Smart Scan.</summary>
    static SmartScanSnapshot DemoSnapshot() => new()
    {
        StartedAt = DateTimeOffset.Now.AddHours(-26).AddMinutes(-3),
        FinishedAt = DateTimeOffset.Now.AddHours(-26),
        Areas =
        [
            new SmartScanArea { ModuleId = "junk", Title = "System Junk", Summary = "Safe to clean. Caches and logs that rebuild on their own.", Bytes = 8_900_000_000, Count = 38, SafeBytes = 6_300_000_000, SafeCount = 29 },
            new SmartScanArea { ModuleId = "maintenance", Title = "Maintenance", Summary = "No task is recommended right now.", Count = 0 },
        ],
    };
}
