using System.Collections.ObjectModel;
using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.LargeFiles;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Drives;
using CleanAnalog.Core.Duplicates;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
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
            if (CanSelect) AppServices.Current.Toasts.Show(L.T("One copy of every file is always kept. Deselect another copy first."));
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
            var d = policy.Check(f.Path, owner.Scope);
            Copies.Add(new DupCopy(f, this, d.Allowed ? null : d.Reason));
        }
    }

    public DuplicateGroup Group { get; }
    public ObservableCollection<DupCopy> Copies { get; } = [];
    public string Name => Group.DisplayName;
    public string CountText => L.F("{0} · {1} each", Fmt.Count(Group.Files.Count, "copy", "copies"), Fmt.Bytes(Group.Files[0].Allocated));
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
        S.EnvironmentChanged += () => Ui.Post(() => { _cts?.Cancel(); _all = []; Groups.Clear(); State = ScreenState.NotScanned; Root = null; _driveRoots.Clear(); DriveIndex = 0; RefreshDrives(); Photos.Reset(); SelectionChanged(); });
        L.Changed += () => Ui.Post(RefreshDrives);
        RefreshDrives();
        S.SettingsChanged += () => OnPropertyChanged(nameof(DryRunNote));
    }

    public SimilarPhotosViewModel Photos { get; }

    // ----- tabs -----
    [ObservableProperty] bool _photosTab;
    public string Subtitle => L.T("Identical files, and photos that look alike.");

    // ----- folder -----
    [ObservableProperty] string? _root;
    public string RootPath => Root ?? S.Env.UserProfile;
    public string RootText => AreaText();
    partial void OnRootChanged(string? value) { OnPropertyChanged(nameof(RootText)); OnPropertyChanged(nameof(RootPath)); OnPropertyChanged(nameof(HasCustomRoot)); OnPropertyChanged(nameof(ShowDrivePicker)); OnPropertyChanged(nameof(FolderButtonText)); }
    public bool HasCustomRoot => Root != null;

    [RelayCommand]
    void ChooseFolder()
    {
        var f = S.Dialogs.ChooseFolder(L.T("Choose a folder to search"), RootPath);
        if (f == null) return;
        if (!Core.Paths.PathUtil.IsSameOrInside(f, S.Env.UserProfile) && DriveFilter.Of(_otherDrives, f) == null)
        {
            S.Toasts.Show(L.T("Choose a folder inside your user folder or on another drive."));
            return;
        }
        Root = Core.Paths.PathUtil.PathEquals(f, S.Env.UserProfile) ? null : f;
    }

    [RelayCommand] void UseHomeFolder() { Root = null; DriveIndex = 0; }

    // ----- drives: the user folder, the user folder and every other drive, or one other drive -----
    /// <summary>"User folder", "All drives" (the user folder and every other drive), then each other fixed drive ("Data (D:)").</summary>
    [ObservableProperty] IReadOnlyList<string> _driveOptions = [];
    [ObservableProperty] int _driveIndex;
    List<DriveEntry> _otherDrives = [];
    bool _listingDrives;
    /// <summary>Top folders of other drives searched so far: removal may use them (Recycle Bin only).</summary>
    readonly HashSet<string> _driveRoots = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Only shown when the PC has another fixed drive and no folder is chosen.</summary>
    public bool ShowDrivePicker => _otherDrives.Count > 0 && Root == null;
    public string DrivePickerTip => L.T("Where to look: your user folder, other drives, or both");
    partial void OnDriveIndexChanged(int value)
    {
        if (!_listingDrives && value >= 0) Root = null;
        OnPropertyChanged(nameof(RootText));
    }

    /// <summary>Lists the other fixed drives again, keeping the choice. UI thread.</summary>
    public void RefreshDrives()
    {
        var keep = DriveIndex >= 2 && DriveIndex - 2 < _otherDrives.Count ? _otherDrives[DriveIndex - 2].Name : null;
        var all = DriveIndex == 1;
        List<DriveEntry> list;
        try { list = AppDrives.Fixed().Where(d => !d.IsSystem && !d.Contains(S.Env.UserProfile)).ToList(); } catch { list = []; }
        _listingDrives = true;
        try
        {
            _otherDrives = list;
            DriveOptions = [L.T("User folder"), L.T("All drives"), .. list.Select(d => d.Title)];
            var at = keep == null ? -1 : list.FindIndex(d => string.Equals(d.Name, keep, StringComparison.OrdinalIgnoreCase));
            DriveIndex = at >= 0 ? at + 2 : all && list.Count > 0 ? 1 : 0;
        }
        finally { _listingDrives = false; }
        OnPropertyChanged(nameof(ShowDrivePicker));
    }

    /// <summary>What a search covers: the chosen folder, or the user folder and/or the chosen drives.</summary>
    internal (string? Folder, List<DriveEntry> Drives, bool Home) SearchArea()
    {
        if (Root != null) return (Root, DriveFilter.Of(_otherDrives, Root) is { } d ? [d] : [], false);
        return DriveIndex switch
        {
            1 => (null, _otherDrives.ToList(), true),
            >= 2 when DriveIndex - 2 < _otherDrives.Count => (null, [_otherDrives[DriveIndex - 2]], false),
            _ => (null, [], true),
        };
    }

    /// <summary>
    /// The folders to walk for an area, and the top folders of its drives that removal may use.
    /// Drives are searched like Large Files does: their top folders, without Windows, app, game
    /// library and Recycle Bin folders. Lists folders, so call it off the UI thread.
    /// </summary>
    internal static (List<string> Walk, List<string> DriveRoots) Plan((string? Folder, List<DriveEntry> Drives, bool Home) area)
    {
        var s = AppServices.Current;
        var driveRoots = area.Drives.SelectMany(d => DriveFolders.ScanRoots(d, s.Env, s.Policy).Where(s.Policy.IsUsableUserFileRoot)).ToList();
        var walk = new List<string>();
        if (area.Folder != null) walk.Add(area.Folder);
        else
        {
            if (area.Home) walk.Add(s.Env.UserProfile);
            walk.AddRange(driveRoots);
        }
        return (walk, driveRoots);
    }

    internal void AddDriveRoots(IEnumerable<string> roots) { foreach (var r in roots) _driveRoots.Add(r); }

    /// <summary>The user folder, plus the top folders of other drives searched so far. Recycle Bin only.</summary>
    internal RemovalScope Scope => LargeFilesViewModel.UserScope with { UserFileRoots = _driveRoots.ToList() };

    /// <summary>The chosen area in words ("User folder", "Data (D:)", a folder), for the status line and the empty screen.</summary>
    string AreaText()
    {
        var (folder, drives, home) = SearchArea();
        if (folder != null) return S.Env.Pretty(folder);
        if (home && drives.Count > 0) return L.T("All drives");
        if (!home && drives.Count == 1) return drives[0].Title;
        return L.T("User folder");
    }

    /// <summary>The folder button: "Choose folder…" until a folder is chosen.</summary>
    public string FolderButtonText => Root == null ? L.T("Choose folder…") : S.Env.Pretty(Root);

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
    public string EmptyTitle => State == ScreenState.Results ? L.T("No duplicates found") : L.T("Not scanned yet");
    public string EmptyMessage => State == ScreenState.Results
        ? L.F("No identical files of 100 KB or more in {0}.", RootText) + (ProjectOnlyCount > 0 ? " " + L.F("{0} inside project folders are hidden.", Fmt.Count(ProjectOnlyCount, "group")) : "")
        : L.T("Finds files with identical contents in your user folder. One copy of every file is always kept.");
    partial void OnStateChanged(ScreenState value) => NotifyState();
    void NotifyState()
    {
        foreach (var p in new[] { nameof(IsEmptyVisible), nameof(IsScanningVisible), nameof(IsResultsVisible), nameof(EmptyTitle), nameof(EmptyMessage), nameof(StatusText) })
            OnPropertyChanged(p);
    }

    public ObservableCollection<DupGroup> Groups { get; } = [];
    public IReadOnlyList<string> RuleOptions => [L.T("Keep the original"), L.T("Keep newest"), L.T("Keep oldest"), L.T("Keep in folder…")];
    KeepRule _rule = KeepRule.Smart;

    partial void OnShowProjectGroupsChanged(bool value) => Rebuild();
    partial void OnRuleIndexChanged(int value)
    {
        if (value == 3)
        {
            var f = S.Dialogs.ChooseFolder(L.T("Keep the copies in this folder"), RootPath);
            if (f == null) { RuleIndex = _rule.Kind switch { KeepRuleKind.Newest => 1, KeepRuleKind.Oldest => 2, _ => 0 }; return; }
            _rule = KeepRule.InFolder(f);
        }
        else _rule = value switch { 1 => KeepRule.Newest, 2 => KeepRule.Oldest, _ => KeepRule.Smart };
        AutoSelectAll();
    }

    public int ProjectOnlyCount => _all.Count(g => g.OnlyInProjects);
    public string ProjectGroupsText => L.F("Show {0} found only inside project folders (git, databases)", Fmt.Count(ProjectOnlyCount, "group"));
    public bool HasResults => Groups.Count > 0;
    public long WastedBytes => Groups.Sum(g => g.Wasted);
    public int ExtraCopies => Groups.Sum(g => g.Copies.Count - 1);
    public string SummaryText => L.F("{0} · {1} · {2} extra space", Fmt.Count(Groups.Count, "group"), Fmt.Count(ExtraCopies, "extra copy", "extra copies"), Fmt.Bytes(WastedBytes));
    public string StatusText => Scanned == null ? "" : L.F("Scanned {0} · {1}", Fmt.Ago(Scanned), RootText) + (S.IsDemo ? " · " + L.T("demo data") : "");
    public int SelectedCount => Groups.Sum(g => g.SelectedCount);
    public long SelectedBytes => Groups.Sum(g => g.SelectedBytes);
    public string SelectionText => SelectedCount == 0 ? L.T("Nothing selected") : L.F("Selected {0}, about {1} of {2} in extra copies", Fmt.Count(SelectedCount, "copy", "copies"), Fmt.Bytes(SelectedBytes), Fmt.Bytes(WastedBytes));
    public string DryRunNote => S.Settings.DryRun ? L.T("Dry run is on: nothing will be changed. Turn it off in Settings.") : L.T("Copies go to the Recycle Bin. You can undo.");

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

    bool IsRemovable(DuplicateFile f) => S.Policy.Check(f.Path, Scope).Allowed;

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
        ProgressText = L.T("Walking folders…");
        ProgressIndeterminate = true;
        var progress = new Progress<ScanProgress>(p =>
        {
            ProgressText = p.CurrentPath is { } cp ? $"{p.Phase}\n{S.Env.Pretty(cp)}" : p.Phase ?? "";
            if (p.Fraction is { } f && f > 0) { ProgressIndeterminate = false; ProgressValue = f; }
        });
        try
        {
            var area = SearchArea();
            var (groups, inaccessible, driveRoots) = await Task.Run(() =>
            {
                var plan = Plan(area);
                var (g, i) = RunScan(plan.Walk, progress, ct);
                return (g, i, plan.DriveRoots);
            }, ct);
            AddDriveRoots(driveRoots);
            ApplyResult(groups, inaccessible);
        }
        catch (OperationCanceledException) { State = previous; }
        catch (Exception ex) { State = previous; S.Toasts.Error(L.F("Scan failed: {0}", ex.Message)); }
    }

    /// <summary>The scan itself (also used by Smart Scan). Reads files, changes nothing.</summary>
    internal static (List<DuplicateGroup> Groups, List<string> Inaccessible) RunScan(string root, IProgress<ScanProgress>? progress, CancellationToken ct, long minBytes = 100 * 1024) =>
        RunScan([root], progress, ct, minBytes);

    /// <summary>Several folders (the user folder and other drives) compared as one set: a copy on D: of a file in Documents counts.</summary>
    internal static (List<DuplicateGroup> Groups, List<string> Inaccessible) RunScan(IReadOnlyList<string> roots, IProgress<ScanProgress>? progress, CancellationToken ct, long minBytes = 100 * 1024)
    {
        var s = AppServices.Current;
        DiskKit.EnsureDemo(new DuplicatesDemoSeed(), "duplicates");
        var (files, inaccessible) = WalkAll(roots, new DuplicateWalkOptions { MinBytes = minBytes }, progress, ct);
        var projects = new ProjectDetector(s.Env.UserProfile);
        var result = new DuplicateFinder(DiskKit.Ids).Find(files, projects.IsInProject, progress, ct);
        return (result.Groups.ToList(), inaccessible.Concat(result.Unreadable).ToList());
    }

    /// <summary>Walks each folder with the size-on-disk estimate of its own drive; a file reached twice counts once.</summary>
    internal static (List<DuplicateCandidate> Files, List<string> Inaccessible) WalkAll(IReadOnlyList<string> roots, DuplicateWalkOptions options, IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var s = AppServices.Current;
        var files = new List<DuplicateCandidate>();
        var inaccessible = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var root in roots)
        {
            ct.ThrowIfCancellationRequested();
            var (f, i) = new DuplicateWalker(s.Env, s.Settings.Exclusions, DiskKit.Alloc(root)).Walk(root, options, progress, ct);
            files.AddRange(f.Where(c => seen.Add(c.Path)));
            inaccessible.AddRange(i);
        }
        return (files, inaccessible);
    }

    /// <summary>Shows a result (from a scan here or from Smart Scan). UI thread.</summary>
    public void ApplyResult(List<DuplicateGroup> groups, List<string> inaccessible)
    {
        _all = groups;
        Scanned = DateTimeOffset.Now;
        Groups.Clear();
        Rebuild();
        AutoSelectAll();
        var unread = string.Join(", ", inaccessible.Take(2).Select(S.Env.Pretty));
        InaccessibleText = inaccessible.Count == 0 ? ""
            : inaccessible.Count > 2 ? L.F("{0} and {1} other places could not be read and were skipped.", unread, inaccessible.Count - 2)
            : L.F("{0} could not be read and were skipped.", unread);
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
            S.Toasts.Show(L.T("Nothing removed: the files changed since the scan. Rescan and try again."), isError: true);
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
        if (skipped > 0) notes.Add(L.F("{0} changed since the scan and will be left alone.", Fmt.Count(skipped, "file")));
        notes.Add(L.T("One copy of every file is always kept."));
        if (dry) notes.Add(L.T("Dry run is on, so nothing will change. You get the same report."));
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? L.F("Simulate moving {0} to the Recycle Bin?", Fmt.Count(items.Count, one, many)) : L.F("Move {0} to the Recycle Bin?", Fmt.Count(items.Count, one, many)),
            Message = dry ? L.F("About {0} would go to the Recycle Bin.", Fmt.Bytes(bytes)) : L.F("About {0}. You can put them back until you empty the Recycle Bin.", Fmt.Bytes(bytes)),
            Notes = notes,
            ConfirmText = dry ? L.T("Run dry run") : L.T("Move to Recycle Bin"),
        });
        if (!ok) return null;
        IsBusy = true;
        try
        {
            var report = await S.Remover.RemoveAsync(items, new RemoveRequest
            {
                ModuleId = moduleId,
                Scope = Scope,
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
        var count = Fmt.Count(report.Removed.Count, "item");
        var failed = report.Failed.Count;
        var why = failed > 0 ? report.Failed[0].Message.TrimEnd('.') : "";
        if (report.DryRun)
        {
            S.Toasts.Show(failed > 0
                    ? L.F("Dry run: {0} would be moved to the Recycle Bin, about {1}, {2} could not be moved ({3}). Nothing changed.", count, bytes, failed, why)
                    : L.F("Dry run: {0} would be moved to the Recycle Bin, about {1}. Nothing changed.", count, bytes),
                L.T("Turn off dry run"), () => S.Navigation.Go("settings"));
            return;
        }
        var msg = failed > 0
            ? L.F("Moved {0} to the Recycle Bin, {1}, {2} could not be moved ({3}).", count, bytes, failed, why)
            : L.F("Moved {0} to the Recycle Bin, {1}.", count, bytes);
        if (report.CanUndo)
            S.Toasts.Show(msg, L.T("Undo"), async () =>
            {
                var r = await Task.Run(() => S.Remover.Undo(report));
                S.Toasts.Show(r.NotRestored == 0 ? L.F("Restored {0}.", Fmt.Count(r.Restored, "item")) : L.F("Restored {0}, {1} could not be put back.", r.Restored, r.NotRestored));
                rescan();
            }, L.T("Reveal in Recycle Bin"), () => S.RecycleBin.Reveal());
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
            if (vm.State != ScreenState.Results && vm.Root == null && vm.DriveIndex == 0) vm.ApplyResult(groups, inaccessible);
        });
        var visible = groups.Where(g => !g.OnlyInProjects).ToList();
        long wasted = visible.Sum(g => g.WastedBytes);
        var extra = visible.Sum(g => g.Files.Count - 1);
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "Duplicates",
            visible.Count == 0 ? L.T("No duplicate files of 1 MB or more.") : L.F("{0} of identical files, {1}.", Fmt.Count(extra, "extra copy", "extra copies"), Fmt.Bytes(wasted)),
            wasted, extra);
    }, ct);
}
