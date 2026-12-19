using System.Collections.ObjectModel;
using System.ComponentModel;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Settings;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Common;

public enum ScreenState { NotScanned, Scanning, Results }

/// <summary>One row in a review list.</summary>
public sealed partial class ReviewItem : ObservableObject
{
    public ReviewItem(ScanItem item, ReviewGroup group, string? protectedReason = null)
    {
        Item = item; Group = group; ProtectedReason = protectedReason;
        _isChecked = item.SelectedByDefault && protectedReason == null && !item.RequiresAdmin;
    }

    public ScanItem Item { get; }
    public ReviewGroup Group { get; }
    /// <summary>Set when the policy would refuse it; shown as "Protected" and never selectable.</summary>
    public string? ProtectedReason { get; }
    public bool CanSelect => ProtectedReason == null;

    [ObservableProperty] bool _isChecked;

    partial void OnIsCheckedChanged(bool value)
    {
        if (value && !CanSelect) { IsChecked = false; return; }
        Group.Recount();
    }

    public string Name => Item.DisplayName;
    public string? Detail => Item.Detail;
    public string Reason => Item.Reason;
    public long Size => Item.SizeBytes;
    public Risk Risk => Item.Risk;
    public bool RequiresAdmin => Item.RequiresAdmin;
    public DateTimeOffset? LastUsed => Item.LastUsed;
    public string Path => Item.Path;
    public string Glyph => Item.IsDirectory ? Icons.Folder : Icons.File;
}

/// <summary>A heading on the left with a tri-state checkbox.</summary>
public sealed partial class ReviewGroup : ObservableObject
{
    readonly ReviewViewModel _owner;
    bool _updating;

    public ReviewGroup(ReviewViewModel owner, string key, string name, string description, string glyph)
    {
        _owner = owner; Key = key; Name = name; Description = description; Glyph = glyph;
    }

    public string Key { get; }
    public string Name { get; }
    public string Description { get; }
    public string Glyph { get; }
    public ObservableCollection<ReviewItem> Items { get; } = [];

    public long Size => Items.Sum(i => i.Size);
    public Risk MaxRisk => Items.Select(i => i.Risk).Max();
    public bool HasAdmin => Items.Any(i => i.RequiresAdmin);
    public string CountText => Fmt.Count(Items.Count, "item");

    public bool? IsChecked
    {
        get
        {
            var selectable = Items.Where(i => i.CanSelect && !i.RequiresAdmin).ToList();
            if (selectable.Count == 0) return false;
            int n = selectable.Count(i => i.IsChecked);
            return n == 0 ? false : n == selectable.Count ? true : null;
        }
        set
        {
            _updating = true;
            var target = value ?? false;
            if (value == null) target = false;
            foreach (var i in Items) if (i.CanSelect && !i.RequiresAdmin) i.IsChecked = target;
            _updating = false;
            Recount();
        }
    }

    public void Recount()
    {
        if (_updating) return;
        OnPropertyChanged(nameof(IsChecked));
        OnPropertyChanged(nameof(Size));
        OnPropertyChanged(nameof(CountText));
        OnPropertyChanged(nameof(MaxRisk));
        _owner.SelectionChanged();
    }
}

/// <summary>
/// The shared "scan, review, remove" screen logic (spec 2.10): empty state, scanning with
/// progress and cancel, groups with tri-state boxes, selection summary, confirmation, Safe
/// removal through <see cref="SafeRemover"/>, toast with Undo. Modules override the scan.
/// </summary>
public abstract partial class ReviewViewModel : ObservableObject
{
    CancellationTokenSource? _cts;
    protected AppServices S => AppServices.Current;

    protected ReviewViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(Reset);
        _exclusions = ExclusionList.Signature(S.Settings.Exclusions);
        S.SettingsChanged += OnSettingsChanged;
    }

    string _exclusions;

    /// <summary>Settings apply at once: the Dry run note, and results inside a new exclusion leave the list.</summary>
    void OnSettingsChanged()
    {
        OnPropertyChanged(nameof(DryRunNote));
        var now = ExclusionList.Signature(S.Settings.Exclusions);
        if (now == _exclusions) return;
        _exclusions = now;
        if (State == ScreenState.Results && LastResult != null) OnExclusionsChanged();
    }

    /// <summary>True when Settings > Exclusions covers the path now.</summary>
    protected bool IsExcluded(string path) => ExclusionList.Contains(S.Settings.Exclusions, path);

    /// <summary>Drops results that are now excluded. Folders taken out of the exclusions come back with the next scan.</summary>
    protected virtual void OnExclusionsChanged()
    {
        if (LastResult is { } r && r.Items.Any(i => IsExcluded(i.Path)))
            Apply(r with { Items = r.Items.Where(i => !IsExcluded(i.Path)).ToList() });
    }

    // ----- what a module provides -----
    public abstract string ModuleId { get; }
    public abstract string Title { get; }
    public abstract string Subtitle { get; }
    public virtual string EmptyTitle => "Not scanned yet";
    public virtual string EmptyMessage => "Scan to see what can go. Nothing is removed until you review it.";
    public virtual string EmptyGlyph => Icons.Search;
    public virtual string ScanLabel => "Scan";
    public virtual string ActionLabel => "Move to Trash";
    public virtual string NothingFoundText => "Nothing found.";
    /// <summary>Whether the "Select Safe only" button makes sense.</summary>
    public virtual bool ShowSelectSafe => true;

    protected abstract Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct);
    protected virtual string GroupKeyOf(ScanItem item) => item.CategoryId;
    protected virtual (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample) => (key, "", Icons.Folder);
    protected virtual RemovalScope ScopeFor(IReadOnlyList<ScanItem> items) => items.ScopeFromItemsOrEmpty();
    /// <summary>Policy check before an item is offered. Return a reason to show it as Protected.</summary>
    protected virtual string? ProtectedReasonOf(ScanItem item) => null;
    /// <summary>Let a module handle some items itself (e.g. emptying the Recycle Bin). Returns the rest.</summary>
    protected virtual Task<IReadOnlyList<ScanItem>> HandleSpecialAsync(IReadOnlyList<ScanItem> items, bool dryRun) => Task.FromResult(items);

    /// <summary>Items <see cref="HandleSpecialAsync"/> took but could not handle: they stay in the list.</summary>
    protected HashSet<ScanItem> SpecialFailed { get; } = [];
    /// <summary>Called after a scan completes (badges, Overview summary).</summary>
    protected virtual void OnScanned(ScanResult result) { }

    /// <summary>Why removing this item cannot be undone (an in-place edit, not the Recycle Bin), or null.</summary>
    protected virtual string? IrreversibleNoteOf(ScanItem item) => null;
    /// <summary>Order groups on the left. Default: by size.</summary>
    protected virtual IEnumerable<ReviewGroup> OrderGroups(IEnumerable<ReviewGroup> groups) => groups.OrderByDescending(g => g.Size);

    // ----- state -----
    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] double _progressValue;
    [ObservableProperty] bool _progressIndeterminate = true;
    [ObservableProperty] ReviewGroup? _selectedGroup;
    [ObservableProperty] string _filter = "";
    [ObservableProperty] string _inaccessibleText = "";
    [ObservableProperty] bool _isBusy;

    public ObservableCollection<ReviewGroup> Groups { get; } = [];
    public ObservableCollection<ReviewItem> VisibleItems { get; } = [];
    public ScanResult? LastResult { get; private set; }

    public int SelectedCount => AllItems.Count(i => i.IsChecked);
    public long SelectedBytes => AllItems.Where(i => i.IsChecked).Sum(i => i.Size);
    public string SelectionText => SelectedCount == 0 ? "Nothing selected" : $"Selected {Fmt.Count(SelectedCount, "item")}, about {Fmt.Bytes(SelectedBytes)}";
    public string DryRunNote => S.Settings.DryRun ? "Dry run is on: nothing will be changed. Turn it off in Settings." : "Items go to the Recycle Bin. You can undo.";
    public string StatusText => LastResult == null ? "" : $"Scanned {Fmt.Ago(LastResult.Finished)} · {Fmt.Count(LastResult.Items.Count, "item")}, {Fmt.Bytes(LastResult.TotalBytes)}" + (S.IsDemo ? " · demo data" : "");
    public bool HasResults => Groups.Count > 0;
    public IEnumerable<ReviewItem> AllItems => Groups.SelectMany(g => g.Items);

    partial void OnSelectedGroupChanged(ReviewGroup? value) => RefreshVisible();
    partial void OnFilterChanged(string value) => RefreshVisible();

    void RefreshVisible()
    {
        var source = SelectedGroup?.Items ?? (IEnumerable<ReviewItem>)[];
        if (!string.IsNullOrWhiteSpace(Filter))
            source = source.Where(i => i.Name.Contains(Filter, StringComparison.OrdinalIgnoreCase) || i.Path.Contains(Filter, StringComparison.OrdinalIgnoreCase));
        VisibleItems.ReplaceWith(source.OrderByDescending(i => i.Size));
    }

    internal void SelectionChanged()
    {
        OnPropertyChanged(nameof(SelectedCount));
        OnPropertyChanged(nameof(SelectedBytes));
        OnPropertyChanged(nameof(SelectionText));
        RemoveCommand.NotifyCanExecuteChanged();
    }

    protected virtual void Reset()
    {
        _cts?.Cancel();
        Groups.Clear(); VisibleItems.Clear(); LastResult = null;
        State = ScreenState.NotScanned;
        OnPropertyChanged(nameof(StatusText));
        OnPropertyChanged(nameof(HasResults));
        SelectionChanged();
    }

    // ----- commands -----
    [RelayCommand]
    public async Task ScanAsync()
    {
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        var previous = State == ScreenState.Results ? ScreenState.Results : ScreenState.NotScanned;
        State = ScreenState.Scanning;
        ProgressText = "Starting…";
        ProgressIndeterminate = true;
        var progress = new Progress<ScanProgress>(p =>
        {
            var where = p.CurrentPath is { } cp ? S.Env.Pretty(cp) : p.Phase ?? "";
            ProgressText = p.ItemsFound > 0 ? $"{where}\n{Fmt.Count(p.ItemsFound, "item")}, {Fmt.Bytes(p.BytesFound)} so far" : where;
            if (p.Fraction is { } f) { ProgressIndeterminate = false; ProgressValue = f; }
        });
        try
        {
            var result = await Task.Run(() => ScanCoreAsync(progress, ct), ct);
            Apply(result);
            OnScanned(result);
        }
        catch (OperationCanceledException)
        {
            State = previous;
        }
        catch (Exception ex)
        {
            State = previous;
            S.Toasts.Error("Scan failed: " + ex.Message);
        }
    }

    [RelayCommand]
    void Cancel() => _cts?.Cancel();

    /// <summary>Shows a result scanned elsewhere (Smart Scan on Overview). Call on the UI thread.</summary>
    public void LoadResult(ScanResult result) => Apply(result);

    protected void Apply(ScanResult result)
    {
        LastResult = result;
        var prevSelected = SelectedGroup?.Key;
        var prevChecks = AllItems.ToDictionary(i => i.Item.Id, i => i.IsChecked);
        Groups.Clear();
        var groups = new Dictionary<string, ReviewGroup>();
        foreach (var item in result.Items)
        {
            var key = GroupKeyOf(item);
            if (!groups.TryGetValue(key, out var g))
            {
                var (name, desc, glyph) = GroupInfo(key, item);
                g = new ReviewGroup(this, key, name, desc, glyph);
                groups[key] = g;
            }
            var ri = new ReviewItem(item, g, ProtectedReasonOf(item));
            if (prevChecks.TryGetValue(item.Id, out var was) && ri.CanSelect && !item.RequiresAdmin) ri.IsChecked = was;
            g.Items.Add(ri);
        }
        foreach (var g in OrderGroups(groups.Values)) Groups.Add(g);
        InaccessibleText = result.Inaccessible.Count == 0 ? "" :
            $"{string.Join(", ", result.Inaccessible.Take(2).Select(S.Env.Pretty))}{(result.Inaccessible.Count > 2 ? $" and {result.Inaccessible.Count - 2} other locations" : "")} could not be read and were skipped.";
        State = ScreenState.Results;
        SelectedGroup = Groups.FirstOrDefault(g => g.Key == prevSelected) ?? Groups.FirstOrDefault();
        RefreshVisible();
        OnPropertyChanged(nameof(StatusText));
        OnPropertyChanged(nameof(HasResults));
        SelectionChanged();
    }

    [RelayCommand]
    void SelectSafeOnly()
    {
        foreach (var i in AllItems) i.IsChecked = i.Risk == Risk.Safe && i.CanSelect && !i.RequiresAdmin;
    }

    [RelayCommand]
    void SelectAllInGroup()
    {
        if (SelectedGroup != null) SelectedGroup.IsChecked = true;
    }

    [RelayCommand] void Reveal(ReviewItem? item) { if (item != null) ShellActions.Reveal(item.Path); }
    [RelayCommand] void CopyPath(ReviewItem? item) { if (item != null) ShellActions.CopyText(item.Path); }
    [RelayCommand] void Open(ReviewItem? item) { if (item != null) ShellActions.Open(item.Path); }

    bool CanRemove() => SelectedCount > 0 && !IsBusy;

    [RelayCommand(CanExecute = nameof(CanRemove))]
    async Task RemoveAsync()
    {
        var selected = AllItems.Where(i => i.IsChecked).Select(i => i.Item).ToList();
        if (selected.Count == 0) return;
        var dry = S.Settings.DryRun;
        var permanentRebuildable = S.Settings.DeleteRebuildablePermanently;
        var notes = new List<string>();
        var admin = selected.Count(i => i.RequiresAdmin);
        if (admin > 0) notes.Add($"{Fmt.Count(admin, "item")} need administrator rights and are skipped for now.");
        var perm = selected.Where(i => i.Tag == "recycle-bin" || (permanentRebuildable && i.Mode == RemovalMode.Delete)).ToList();
        if (perm.Count > 0) notes.Add(perm.Any(p => p.Tag == "recycle-bin") ? "Emptying the Recycle Bin is permanent." : $"{Fmt.Count(perm.Count, "rebuildable cache")} will be deleted permanently.");
        var irreversible = selected.Select(IrreversibleNoteOf).Where(n => n != null).Cast<string>().ToList();
        foreach (var n in irreversible.Distinct()) notes.Add(n);
        if (dry) notes.Add("Dry run is on, so nothing will change. You get the same report.");
        bool onlySafe = selected.All(i => i.Risk == Risk.Safe);

        if (!(onlySafe && S.Settings.SkipConfirmForSafe && !dry && irreversible.Count == 0))
        {
            var (ok, dontAsk) = await S.Dialogs.ConfirmWithCheckboxAsync(new ConfirmRequest
            {
                Title = dry ? $"Simulate removing {Fmt.Count(selected.Count, "item")}?" : $"{ActionLabel}: {Fmt.Count(selected.Count, "item")}?",
                // A dry run changes nothing: say what would happen, not what happens.
                Message = dry
                    ? (irreversible.Count == selected.Count
                        ? "Nothing changes now. Done for real, this could not be undone."
                        : perm.Count == selected.Count
                        ? $"About {Fmt.Bytes(selected.Sum(i => i.SizeBytes))} would be deleted permanently."
                        : $"About {Fmt.Bytes(selected.Sum(i => i.SizeBytes))} would go to the Recycle Bin.")
                    : irreversible.Count == selected.Count
                    ? "This cannot be undone."
                    : perm.Count == selected.Count
                    ? $"About {Fmt.Bytes(selected.Sum(i => i.SizeBytes))} is deleted permanently."
                    : $"About {Fmt.Bytes(selected.Sum(i => i.SizeBytes))} goes to the Recycle Bin. You can put it back until you empty it.",
                Notes = notes,
                ConfirmText = dry ? "Run dry run" : ActionLabel,
                Destructive = (perm.Count > 0 || irreversible.Count > 0) && !dry,
                CheckboxText = onlySafe ? "Don't ask again for Safe items" : null,
            });
            if (!ok) return;
            if (dontAsk) { S.Settings.SkipConfirmForSafe = true; S.SaveSettings(); }
        }

        IsBusy = true;
        // Hundreds of folders can take a while: say what is going on instead of only dimming the button.
        WorkText = dry ? $"Checking {Fmt.Count(selected.Count, "item")}…"
            : perm.Count == selected.Count ? $"Deleting {Fmt.Count(selected.Count, "item")}…"
            : $"Moving {Fmt.Count(selected.Count, "item")} to the Recycle Bin…";
        try
        {
            SpecialFailed.Clear();
            var rest = await HandleSpecialAsync(selected, dry);
            if (rest.Count == 0) { if (!dry) await AfterRemovalAsync(selected.Except(SpecialFailed).ToHashSet()); return; }
            var report = await S.Remover.RemoveAsync(rest, new RemoveRequest
            {
                ModuleId = ModuleId,
                Scope = ScopeFor(rest),
                DryRun = dry,
                DeleteRebuildablePermanently = permanentRebuildable,
            });
            ShowReport(report, RowsDone(selected, report), ReportNote(report));
            if (!report.DryRun)
            {
                var gone = report.Removed.Concat(selected.Except(rest).Except(SpecialFailed)).ToHashSet();
                await AfterRemovalAsync(gone);
            }
        }
        finally { IsBusy = false; WorkText = ""; SelectionChanged(); }
    }

    /// <summary>Shown with a progress bar in the bottom bar while a removal runs; empty otherwise.</summary>
    [ObservableProperty] string _workText = "";

    /// <summary>How many of the rows the user confirmed the removal took care of (screens whose rows stand for several files count rows).</summary>
    protected virtual int RowsDone(IReadOnlyList<ScanItem> selected, RemoveReport report) => report.Removed.Count;

    /// <summary>A sentence for the end of the removal toast, such as what was cleared for good besides the files.</summary>
    protected virtual string? ReportNote(RemoveReport report) => null;

    /// <summary>Shows the standard toast for a removal report (with Undo when possible).</summary>
    protected void ShowReport(RemoveReport report, int? rows = null, string? note = null)
    {
        var count = rows ?? report.Removed.Count;
        var tail = string.IsNullOrEmpty(note) ? "" : " " + note;
        var bytes = Fmt.Bytes(report.EstimatedBytes);
        string extra = "";
        if (report.SkippedAdmin.Count > 0) extra += $", {report.SkippedAdmin.Count} skipped (need admin rights)";
        if (report.Failed.Count > 0) extra += $", {report.Failed.Count} could not be removed ({report.Failed[0].Message.TrimEnd('.')}{(report.Failed.Count > 1 ? ", …" : "")})";
        // Usually files a running program holds open (a browser's cache): say how to get them too.
        if (report.Failed.Count > 0 && !report.DryRun) tail += " Close the programs that use them and run it again.";
        if (report.DryRun)
        {
            S.Toasts.Show($"Dry run: {Fmt.Count(count, "item")} would be removed, about {bytes}{extra}.{tail} Nothing changed.",
                "Turn off dry run", () => S.Navigation.Go("settings"));
            return;
        }
        var verb = report.PermanentCount > 0 && report.Trashed.Count == 0 ? "Deleted" : "Moved";
        var where = report.PermanentCount > 0 && report.Trashed.Count == 0 ? "" : " to the Recycle Bin";
        var msg = $"{verb} {Fmt.Count(count, "item")}{where}, {bytes}{extra}.{tail}";
        if (report.CanUndo)
            S.Toasts.Show(msg, "Undo", () => _ = UndoAsync(report), "Reveal in Recycle Bin", () => S.RecycleBin.Reveal());
        else
            S.Toasts.Show(msg, isError: report.Removed.Count == 0 && report.Failed.Count > 0);
    }

    async Task UndoAsync(RemoveReport report)
    {
        var r = await Task.Run(() => S.Remover.Undo(report));
        if (r.Restored > 0 && r.NotRestored == 0 && report.OperationId != null)
            Modules.History.HistoryViewModel.MarkUndone(report.OperationId);
        S.Toasts.Show(r.NotRestored == 0 ? $"Restored {Fmt.Count(r.Restored, "item")}." : $"Restored {r.Restored}, {r.NotRestored} could not be put back.");
        await ScanAsync();
    }

    /// <summary>Drops removed items from the lists, empty groups disappear, badge refreshes.</summary>
    protected virtual Task AfterRemovalAsync(ISet<ScanItem> removed)
    {
        foreach (var g in Groups.ToList())
        {
            foreach (var i in g.Items.Where(i => removed.Contains(i.Item)).ToList()) g.Items.Remove(i);
            if (g.Items.Count == 0) Groups.Remove(g);
            else g.Recount();
        }
        if (LastResult != null)
            LastResult = LastResult with { Items = LastResult.Items.Where(i => !removed.Contains(i)).ToList() };
        if (SelectedGroup != null && !Groups.Contains(SelectedGroup)) SelectedGroup = Groups.FirstOrDefault();
        RefreshVisible();
        OnPropertyChanged(nameof(StatusText));
        OnPropertyChanged(nameof(HasResults));
        if (LastResult != null) OnScanned(LastResult);
        return Task.CompletedTask;
    }
}

public static class ReviewScopeExtensions
{
    public static RemovalScope ScopeFromItemsOrEmpty(this IEnumerable<ScanItem> items) => Core.Rules.ScopeExtensions.ScopeFromItems(items);
}
