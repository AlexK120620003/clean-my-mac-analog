using System.Collections.ObjectModel;
using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.LargeFiles;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Duplicates;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Removal;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Duplicates;

/// <summary>One copy in a duplicate group.</summary>
public sealed partial class DupCopy : ObservableObject
{
    public DupCopy(DuplicateFile file, DupGroup group, string? protectedReason)
    {
        File = file; Group = group; ProtectedReason = protectedReason;
    }

    public DuplicateFile File { get; }
    public DupGroup Group { get; }
    public string? ProtectedReason { get; }
    public bool CanSelect => ProtectedReason == null;
    public string Name => File.Name;
    public string Folder => AppServices.Current.Env.Pretty(File.Folder);
    public string Path => File.Path;
    public DateTimeOffset Modified => new(File.ModifiedUtc, TimeSpan.Zero);
    public long Size => File.Allocated;
    public bool InProject => File.InProject;

    [ObservableProperty] bool _isChecked;
    /// <summary>The copy that stays when the others go.</summary>
    public bool IsKept => !IsChecked && Group.Copies.Any(c => c.IsChecked);

    internal bool Silent;

    partial void OnIsCheckedChanged(bool value)
    {
        if (Silent) return;
        if (value && (!CanSelect || Group.Copies.All(c => c.IsChecked)))
        {
            Silent = true; IsChecked = false; Silent = false;
            if (CanSelect) AppServices.Current.Toasts.Show("One copy of every file is always kept. Deselect another copy first.");
            return;
        }
        Group.Changed();
    }

    internal void Refresh() => OnPropertyChanged(nameof(IsKept));
}

/// <summary>Files with identical contents.</summary>
public sealed partial class DupGroup : ObservableObject
{
    readonly DuplicatesViewModel _owner;

    public DupGroup(DuplicatesViewModel owner, DuplicateGroup group)
    {
        _owner = owner; Group = group;
        var policy = AppServices.Current.Policy;
        foreach (var f in group.Files)
        {
            var d = policy.Check(f.Path, LargeFilesViewModel.UserScope);
            Copies.Add(new DupCopy(f, this, d.Allowed ? null : d.Reason));
        }
    }

    public DuplicateGroup Group { get; }
    public ObservableCollection<DupCopy> Copies { get; } = [];
    public string Name => Group.DisplayName;
    public string CountText => $"{Group.Files.Count} copies · {Fmt.Bytes(Group.Files[0].Allocated)} each";
    public long Wasted => Group.WastedBytes;
    public int SelectedCount => Copies.Count(c => c.IsChecked);
    public long SelectedBytes => Copies.Where(c => c.IsChecked).Sum(c => c.Size);
    public bool OnlyInProjects => Group.OnlyInProjects;

    public bool? IsChecked
    {
        get
        {
            int n = SelectedCount;
            return n == 0 ? false : n >= Copies.Count - 1 ? true : null;
        }
        set
        {
            if (value == true) _owner.AutoSelectGroup(this);
            else SetSelection(new HashSet<string>());
        }
    }

    internal void SetSelection(ISet<string> paths)
    {
        foreach (var c in Copies)
        {
            c.Silent = true;
            c.IsChecked = paths.Contains(c.Path) && c.CanSelect;
            c.Silent = false;
        }
        Changed();
    }

    internal void Changed()
    {
        foreach (var c in Copies) c.Refresh();
        OnPropertyChanged(nameof(IsChecked));
        OnPropertyChanged(nameof(SelectedCount));
        _owner.SelectionChanged();
    }
}

/// <summary>
/// Duplicates and Similar Photos (spec 7). One screen, two tabs. Selection rules: one copy of
/// every file always stays, project copies are never picked for you, and every group is checked
/// again right before anything moves to the Recycle Bin.
/// </summary>
public sealed partial class DuplicatesViewModel : ObservableObject
{
    public static DuplicatesViewModel Shared { get; } = new();
    public const string Id = "duplicates";

    AppServices S => AppServices.Current;
    CancellationTokenSource? _cts;
    List<DuplicateGroup> _all = [];

    DuplicatesViewModel()
    {
        Photos = new SimilarPhotosViewModel(this);
        S.EnvironmentChanged += () => Ui.Post(() => { _cts?.Cancel(); _all = []; Groups.Clear(); State = ScreenState.NotScanned; Root = null; Photos.Reset(); SelectionChanged(); });
        S.SettingsChanged += () => OnPropertyChanged(nameof(DryRunNote));
    }

    public SimilarPhotosViewModel Photos { get; }

    // ----- tabs -----
    [ObservableProperty] bool _photosTab;
    public string Subtitle => "Identical files, and photos that look alike.";

    // ----- folder -----
    [ObservableProperty] string? _root;
    public string RootPath => Root ?? S.Env.UserProfile;
    public string RootText => Root == null ? "User folder" : S.Env.Pretty(Root);
    partial void OnRootChanged(string? value) { OnPropertyChanged(nameof(RootText)); OnPropertyChanged(nameof(RootPath)); OnPropertyChanged(nameof(HasCustomRoot)); }
    public bool HasCustomRoot => Root != null;

    [RelayCommand]
    void ChooseFolder()
    {
        var f = S.Dialogs.ChooseFolder("Choose a folder to search", RootPath);
        if (f == null) return;
        if (!Core.Paths.PathUtil.IsSameOrInside(f, S.Env.UserProfile))
        {
            S.Toasts.Show("Choose a folder inside your user folder.");
            return;
        }
        Root = Core.Paths.PathUtil.PathEquals(f, S.Env.UserProfile) ? null : f;
    }

    [RelayCommand] void UseHomeFolder() => Root = null;

    // ----- state -----
    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] double _progressValue;
    [ObservableProperty] bool _progressIndeterminate = true;
    [ObservableProperty] DupGroup? _selectedGroup;
    [ObservableProperty] bool _isBusy;
    [ObservableProperty] bool _showProjectGroups;
    [ObservableProperty] int _ruleIndex;
    [ObservableProperty] string _inaccessibleText = "";
    public DateTimeOffset? Scanned { get; private set; }

    public bool IsEmptyVisible => State == ScreenState.NotScanned || (State == ScreenState.Results && !HasResults);
    public bool IsScanningVisible => State == ScreenState.Scanning;
    public bool IsResultsVisible => State == ScreenState.Results && HasResults;
    public string EmptyTitle => State == ScreenState.Results ? "No duplicates found" : "Not scanned yet";
    public string EmptyMessage => State == ScreenState.Results
        ? $"No identical files of 100 KB or more in {RootText}." + (ProjectOnlyCount > 0 ? $" {Fmt.Count(ProjectOnlyCount, "group")} inside project folders are hidden." : "")
        : "Finds files with identical contents in your user folder. One copy of every file is always kept.";
    partial void OnStateChanged(ScreenState value) => NotifyState();
    void NotifyState()
    {
        foreach (var p in new[] { nameof(IsEmptyVisible), nameof(IsScanningVisible), nameof(IsResultsVisible), nameof(EmptyTitle), nameof(EmptyMessage), nameof(StatusText) })
            OnPropertyChanged(p);
    }

    public ObservableCollection<DupGroup> Groups { get; } = [];
    public IReadOnlyList<string> RuleOptions { get; } = ["Keep the original", "Keep newest", "Keep oldest", "Keep in folder…"];
    KeepRule _rule = KeepRule.Smart;

    partial void OnShowProjectGroupsChanged(bool value) => Rebuild();
    partial void OnRuleIndexChanged(int value)
    {
        if (value == 3)
        {
            var f = S.Dialogs.ChooseFolder("Keep the copies in this folder", RootPath);
            if (f == null) { RuleIndex = _rule.Kind switch { KeepRuleKind.Newest => 1, KeepRuleKind.Oldest => 2, _ => 0 }; return; }
            _rule = KeepRule.InFolder(f);
        }
        else _rule = value switch { 1 => KeepRule.Newest, 2 => KeepRule.Oldest, _ => KeepRule.Smart };
        AutoSelectAll();
    }

    public int ProjectOnlyCount => _all.Count(g => g.OnlyInProjects);
    public string ProjectGroupsText => $"Show {Fmt.Count(ProjectOnlyCount, "group")} found only inside project folders (git, databases)";
    public bool HasResults => Groups.Count > 0;
    public long WastedBytes => Groups.Sum(g => g.Wasted);
    public int ExtraCopies => Groups.Sum(g => g.Copies.Count - 1);
    public string SummaryText => $"{Fmt.Count(Groups.Count, "group")} · {Fmt.Count(ExtraCopies, "extra copy", "extra copies")} · {Fmt.Bytes(WastedBytes)} extra space";
    public string StatusText => Scanned == null ? "" : $"Scanned {Fmt.Ago(Scanned)} · {RootText}" + (S.IsDemo ? " · demo data" : "");
    public int SelectedCount => Groups.Sum(g => g.SelectedCount);
    public long SelectedBytes => Groups.Sum(g => g.SelectedBytes);
    public string SelectionText => SelectedCount == 0 ? "Nothing selected" : $"Selected {Fmt.Count(SelectedCount, "copy", "copies")}, about {Fmt.Bytes(SelectedBytes)} of {Fmt.Bytes(WastedBytes)} in extra copies";
    public string DryRunNote => S.Settings.DryRun ? "Dry run is on: nothing will be changed. Turn it off in Settings." : "Copies go to the Recycle Bin. You can undo.";

    internal void SelectionChanged()
    {
        OnPropertyChanged(nameof(SelectedCount));
        OnPropertyChanged(nameof(SelectedBytes));
        OnPropertyChanged(nameof(SelectionText));
        RemoveCommand.NotifyCanExecuteChanged();
    }

    void Rebuild()
    {
        var keep = Groups.SelectMany(g => g.Copies).Where(c => c.IsChecked).Select(c => c.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var prevSel = SelectedGroup?.Group.Id;
        Groups.Clear();
        foreach (var g in _all.Where(g => ShowProjectGroups || !g.OnlyInProjects))
        {
            var vm = new DupGroup(this, g);
            vm.SetSelection(keep);
            Groups.Add(vm);
        }
        SelectedGroup = Groups.FirstOrDefault(g => g.Group.Id == prevSel) ?? Groups.FirstOrDefault();
        foreach (var p in new[] { nameof(HasResults), nameof(WastedBytes), nameof(ExtraCopies), nameof(SummaryText), nameof(StatusText), nameof(ProjectOnlyCount), nameof(ProjectGroupsText) })
            OnPropertyChanged(p);
        NotifyState();
        SelectionChanged();
    }

    void AutoSelectAll()
    {
        var sel = DuplicateSelection.AutoSelect(Groups.Select(g => g.Group), _rule, S.Env, IsRemovable);
        foreach (var g in Groups) g.SetSelection(sel);
    }

    internal void AutoSelectGroup(DupGroup g) => g.SetSelection(DuplicateSelection.AutoSelect([g.Group], _rule, S.Env, IsRemovable));

    bool IsRemovable(DuplicateFile f) => S.Policy.Check(f.Path, LargeFilesViewModel.UserScope).Allowed;

    [RelayCommand] void SelectByRule() => AutoSelectAll();
    [RelayCommand] void ClearSelection() { foreach (var g in Groups) g.SetSelection(new HashSet<string>()); }

    // ----- scan -----
    [RelayCommand]
    public async Task ScanAsync()
    {
        if (PhotosTab) { await Photos.ScanAsync(); return; }
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        var previous = State == ScreenState.Results ? ScreenState.Results : ScreenState.NotScanned;
        State = ScreenState.Scanning;
        ProgressText = "Walking folders…";
        ProgressIndeterminate = true;
        var progress = new Progress<ScanProgress>(p =>
        {
            ProgressText = p.CurrentPath is { } cp ? $"{p.Phase}\n{S.Env.Pretty(cp)}" : p.Phase ?? "";
            if (p.Fraction is { } f && f > 0) { ProgressIndeterminate = false; ProgressValue = f; }
        });
        try
        {
            var root = RootPath;
            var (groups, inaccessible) = await Task.Run(() => RunScan(root, progress, ct), ct);
            ApplyResult(groups, inaccessible);
        }
        catch (OperationCanceledException) { State = previous; }
        catch (Exception ex) { State = previous; S.Toasts.Error("Scan failed: " + ex.Message); }
    }

    /// <summary>The scan itself (also used by Smart Scan). Reads files, changes nothing.</summary>
    internal static (List<DuplicateGroup> Groups, List<string> Inaccessible) RunScan(string root, IProgress<ScanProgress>? progress, CancellationToken ct, long minBytes = 100 * 1024)
    {
        var s = AppServices.Current;
        DiskKit.EnsureDemo(new DuplicatesDemoSeed(), "duplicates");
        var walker = new DuplicateWalker(s.Env, s.Settings.Exclusions, DiskKit.Alloc(root));
        var (files, inaccessible) = walker.Walk(root, new DuplicateWalkOptions { MinBytes = minBytes }, progress, ct);
        var projects = new ProjectDetector(s.Env.UserProfile);
        var result = new DuplicateFinder(DiskKit.Ids).Find(files, projects.IsInProject, progress, ct);
        return (result.Groups.ToList(), inaccessible.Concat(result.Unreadable).ToList());
    }

    /// <summary>Shows a result (from a scan here or from Smart Scan). UI thread.</summary>
    public void ApplyResult(List<DuplicateGroup> groups, List<string> inaccessible)
    {
        _all = groups;
        Scanned = DateTimeOffset.Now;
        Groups.Clear();
        Rebuild();
        AutoSelectAll();
        InaccessibleText = inaccessible.Count == 0 ? "" :
            $"{string.Join(", ", inaccessible.Take(2).Select(S.Env.Pretty))}{(inaccessible.Count > 2 ? $" and {inaccessible.Count - 2} other places" : "")} could not be read and were skipped.";
        State = ScreenState.Results;
        UpdateBadge();
    }

    void UpdateBadge()
    {
        var wasted = _all.Where(g => !g.OnlyInProjects).Sum(g => g.WastedBytes);
        S.Badges.Set(Id, wasted > 0 ? Fmt.Bytes(wasted) : null);
    }

    [RelayCommand]
    void Cancel()
    {
        _cts?.Cancel();
        Photos.CancelScan();
    }

    [RelayCommand] void Reveal(DupCopy? c) { if (c != null) ShellActions.Reveal(c.Path); }
    [RelayCommand] void Open(DupCopy? c) { if (c != null) ShellActions.Open(c.Path); }
    [RelayCommand] void CopyPath(DupCopy? c) { if (c != null) ShellActions.CopyText(c.Path); }

    // ----- remove -----
    bool CanRemove() => SelectedCount > 0 && !IsBusy;

    [RelayCommand(CanExecute = nameof(CanRemove))]
    async Task RemoveAsync()
    {
        var selection = Groups.SelectMany(g => g.Copies).Where(c => c.IsChecked).Select(c => c.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var groups = Groups.Select(g => g.Group).ToList();
        var plan = await Task.Run(() => DuplicateRemovalPlan.Make(groups, selection, S.Env, Id));
        if (plan.Items.Count == 0)
        {
            S.Toasts.Show("Nothing removed: the files changed since the scan. Rescan and try again.", isError: true);
            return;
        }
        var removed = await ConfirmAndRemoveAsync(plan.Items, Id, "extra copy", "extra copies", plan.Skipped.Count, () => _ = ScanAsync());
        if (removed == null) return;
        _all = _all.Select(g => g with { Files = g.Files.Where(f => !removed.Contains(f.Path)).ToList() }).Where(g => g.Files.Count > 1).ToList();
        Rebuild();
        UpdateBadge();
    }

    /// <summary>
    /// Confirm, remove through SafeRemover (user data: Recycle Bin only), toast with Undo.
    /// Returns the removed paths (empty for a dry run), or null when cancelled.
    /// </summary>
    internal async Task<HashSet<string>?> ConfirmAndRemoveAsync(IReadOnlyList<ScanItem> items, string moduleId, string one, string many, int skipped, Action rescan)
    {
        var dry = S.Settings.DryRun;
        var bytes = items.Sum(i => i.SizeBytes);
        var notes = new List<string>();
        if (skipped > 0) notes.Add($"{Fmt.Count(skipped, "file")} changed since the scan and will be left alone.");
        notes.Add("One copy of every file is always kept.");
        if (dry) notes.Add("Dry run is on, so nothing will change. You get the same report.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? $"Simulate moving {Fmt.Count(items.Count, one, many)} to the Recycle Bin?" : $"Move {Fmt.Count(items.Count, one, many)} to the Recycle Bin?",
            Message = dry ? $"About {Fmt.Bytes(bytes)} would go to the Recycle Bin." : $"About {Fmt.Bytes(bytes)}. You can put them back until you empty the Recycle Bin.",
            Notes = notes,
            ConfirmText = dry ? "Run dry run" : "Move to Recycle Bin",
        });
        if (!ok) return null;
        IsBusy = true;
        try
        {
            var report = await S.Remover.RemoveAsync(items, new RemoveRequest
            {
                ModuleId = moduleId,
                Scope = LargeFilesViewModel.UserScope,
                DryRun = dry,
                DeleteRebuildablePermanently = false,
            });
            ShowReport(report, rescan);
            return report.DryRun ? [] : report.Removed.Select(r => r.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        }
        finally { IsBusy = false; SelectionChanged(); }
    }

    void ShowReport(RemoveReport report, Action rescan)
    {
        var bytes = Fmt.Bytes(report.EstimatedBytes);
        var extra = report.Failed.Count > 0 ? $", {report.Failed.Count} could not be moved ({report.Failed[0].Message.TrimEnd('.')})" : "";
        if (report.DryRun)
        {
            S.Toasts.Show($"Dry run: {Fmt.Count(report.Removed.Count, "item")} would be moved to the Recycle Bin, about {bytes}{extra}. Nothing changed.",
                "Turn off dry run", () => S.Navigation.Go("settings"));
            return;
        }
        var msg = $"Moved {Fmt.Count(report.Removed.Count, "item")} to the Recycle Bin, {bytes}{extra}.";
        if (report.CanUndo)
            S.Toasts.Show(msg, "Undo", async () =>
            {
                var r = await Task.Run(() => S.Remover.Undo(report));
                S.Toasts.Show(r.NotRestored == 0 ? $"Restored {Fmt.Count(r.Restored, "item")}." : $"Restored {r.Restored}, {r.NotRestored} could not be put back.");
                rescan();
            }, "Reveal in Recycle Bin", () => S.RecycleBin.Reveal());
        else S.Toasts.Show(msg, isError: report.Removed.Count == 0);
    }
}

/// <summary>Duplicates as a Smart Scan area: a quick pass over files of 1 MB and more.</summary>
public sealed class DuplicatesSmartScan : ISmartScanSource
{
    public string ModuleId => DuplicatesViewModel.Id;
    public int Order => 30;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        var s = AppServices.Current;
        var (groups, inaccessible) = DuplicatesViewModel.RunScan(s.Env.UserProfile, progress, ct, minBytes: 1_000_000);
        Ui.Post(() =>
        {
            var vm = DuplicatesViewModel.Shared;
            if (vm.State != ScreenState.Results && vm.Root == null) vm.ApplyResult(groups, inaccessible);
        });
        var visible = groups.Where(g => !g.OnlyInProjects).ToList();
        long wasted = visible.Sum(g => g.WastedBytes);
        var extra = visible.Sum(g => g.Files.Count - 1);
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "Duplicates",
            visible.Count == 0 ? "No duplicate files of 1 MB or more." : $"{Fmt.Count(extra, "extra copy", "extra copies")} of identical files, {Fmt.Bytes(wasted)}.",
            wasted, extra);
    }, ct);
}
