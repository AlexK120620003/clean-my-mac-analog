using System.Collections.ObjectModel;
using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.DiskHistory;
using CleanAnalog.App.Modules.LargeFiles;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Drives;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Settings;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.SpaceMap;

/// <summary>Something put aside in the basket, to move to the Recycle Bin in one go.</summary>
public sealed record BasketItem(DiskNode Node, string Path, long Size, bool IsDirectory)
{
    public string Name => System.IO.Path.GetFileName(Path.TrimEnd('\\'));
    public string Folder => AppServices.Current.Env.Pretty(System.IO.Path.GetDirectoryName(Path) ?? "");
}

/// <summary>A drive button on the Space Map: its title, how full it is, and its place in the target list.</summary>
public sealed record DriveChoice(DriveEntry Drive, int Index)
{
    public string Title => Drive.Title;
    public string Detail => Drive.Total > 0 ? L.F("{0} free out of {1}", Fmt.Bytes(Drive.Free), Fmt.Bytes(Drive.Total)) : "";
    public double UsedFraction => Drive.UsedFraction;
}

/// <summary>
/// Space Map (spec 12): what takes the disk, as blocks you can open. Walks off the UI thread
/// with progress; the map fills in as top-level folders finish; the last map is cached on disk.
/// </summary>
public sealed partial class SpaceMapViewModel : ObservableObject
{
    public static SpaceMapViewModel Shared { get; } = new();
    public const string Id = "spaceMap";
    AppServices S => AppServices.Current;
    CancellationTokenSource? _cts;

    SpaceMapViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { _cts?.Cancel(); Tree = null; Current = null; Basket.Clear(); _driveRoots.Clear(); RefreshDrives(); LoadCache(); });
        L.Changed += () => Ui.Post(RefreshDrives);
        RefreshDrives();
        // Settings apply at once: the Dry run note, and nothing excluded stays in the basket.
        S.SettingsChanged += () =>
        {
            foreach (var b in Basket.Where(b => ExclusionList.Contains(S.Settings.Exclusions, b.Path)).ToList()) Basket.Remove(b);
            Notify();
        };
        LoadCache();
    }

    // ----- what to map: the user folder, any drive, or a chosen folder -----
    /// <summary>"User folder", then every drive ("Local Disk (C:)", "Data (D:)", USB drives), then "Choose folder…".</summary>
    [ObservableProperty] IReadOnlyList<string> _targetOptions = [];
    /// <summary>The drives in <see cref="TargetOptions"/>, as one-click buttons on the empty screen.</summary>
    [ObservableProperty] IReadOnlyList<DriveChoice> _driveChoices = [];
    [ObservableProperty] int _targetIndex;
    IReadOnlyList<DriveEntry> _drives = [];
    string? _customFolder;
    bool _listing;
    readonly Dictionary<string, IReadOnlyList<string>> _driveRoots = new(StringComparer.OrdinalIgnoreCase);

    int ChooseIndex => _drives.Count + 1;
    DriveEntry? TargetDrive => TargetIndex >= 1 && TargetIndex <= _drives.Count ? _drives[TargetIndex - 1] : null;

    /// <summary>Lists the drives again (a USB drive may have come or gone), keeping what is chosen.</summary>
    public void RefreshDrives()
    {
        var before = RootPath;
        var keepDrive = TargetDrive?.Name;
        var keepFolder = TargetIndex == ChooseIndex && _customFolder != null;
        List<DriveEntry> list;
        try { list = DriveFilter.Local(AppDrives.Source.List(), includeRemovable: true); } catch { list = []; }
        _listing = true;
        try
        {
            _drives = list;
            TargetOptions = [L.T("User folder"), .. list.Select(d => d.Title), L.T("Choose folder…")];
            DriveChoices = list.Select((d, i) => new DriveChoice(d, i + 1)).ToList();
            var at = keepDrive == null ? -1 : list.FindIndex(d => string.Equals(d.Name, keepDrive, StringComparison.OrdinalIgnoreCase));
            TargetIndex = keepFolder ? ChooseIndex : at >= 0 ? at + 1 : 0;
        }
        finally { _listing = false; }
        if (!string.Equals(before, RootPath, StringComparison.OrdinalIgnoreCase)) Retarget();
    }

    partial void OnTargetIndexChanged(int oldValue, int newValue)
    {
        if (_listing || newValue < 0) return;
        if (newValue == ChooseIndex)
        {
            var f = S.Dialogs.ChooseFolder(L.T("Choose a folder to map"), _customFolder ?? S.Env.UserProfile);
            if (f == null) { TargetIndex = oldValue; return; }
            _customFolder = f;
        }
        Retarget();
    }

    void Retarget()
    {
        _cts?.Cancel();
        Tree = null; Current = null;
        LoadCache();
    }

    /// <summary>One click on a drive button: map that drive (the saved map if there is one, otherwise scan).</summary>
    [RelayCommand]
    async Task MapDriveAsync(DriveChoice? choice)
    {
        if (choice == null || choice.Index > _drives.Count) return;
        TargetIndex = choice.Index;
        if (Tree == null) await ScanAsync();
    }

    public string RootPath => TargetDrive is { } d ? d.Root
        : TargetIndex == ChooseIndex && _customFolder != null ? _customFolder
        : S.Env.UserProfile;

    // The system drive keeps its old cache name, so a map saved by an older build still loads.
    string CacheFile => Path.Combine(S.ModuleDataDir(Id), TargetDrive is { } d ? (d.IsSystem ? "drive.bin" : $"drive-{d.Name.TrimEnd(':')}.bin")
        : TargetIndex == ChooseIndex ? "folder.bin" : "home.bin");

    /// <summary>
    /// What the basket may remove: the user folder, plus the top folders of the non-system fixed
    /// drive being mapped (as Large Files does). Removable drives get none: no Recycle Bin.
    /// </summary>
    RemovalScope Scope
    {
        get
        {
            var d = DriveFilter.Of(_drives, RootPath);
            if (d is not { Kind: DriveKind.Fixed, IsSystem: false } || d.Contains(S.Env.UserProfile)) return LargeFilesViewModel.UserScope;
            if (!_driveRoots.TryGetValue(d.Name, out var roots))
            {
                try { roots = DriveFolders.ScanRoots(d, S.Env, S.Policy).Where(S.Policy.IsUsableUserFileRoot).ToList(); } catch { roots = []; }
                _driveRoots[d.Name] = roots;
            }
            return LargeFilesViewModel.UserScope with { UserFileRoots = roots };
        }
    }

    void LoadCache()
    {
        var t = DiskTree.Load(CacheFile);
        if (t != null && string.Equals(t.RootPath.TrimEnd('\\'), RootPath.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
        {
            Tree = t;
            Current = t.Root;
            State = ScreenState.Results;
        }
        else State = ScreenState.NotScanned;
        Notify();
    }

    // ----- state -----
    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] double _progressValue;
    [ObservableProperty] bool _progressIndeterminate = true;
    [ObservableProperty] DiskTree? _tree;
    [ObservableProperty] DiskNode? _current;
    /// <summary>The map while scanning: top-level folders that are done.</summary>
    [ObservableProperty] DiskNode? _partial;
    [ObservableProperty] bool _isBusy;

    public ObservableCollection<DiskNode> Breadcrumbs { get; } = [];
    public ObservableCollection<DiskNode> Children { get; } = [];
    public ObservableCollection<BasketItem> Basket { get; } = [];

    public bool IsEmptyVisible => State == ScreenState.NotScanned;
    public bool IsScanningVisible => State == ScreenState.Scanning;
    public bool IsResultsVisible => State == ScreenState.Results && Tree != null;
    public string StatusText => Tree == null ? "" : S.IsDemo
        ? L.F("Scanned {0} · {1} · demo data", Fmt.Ago(Tree.Scanned), Fmt.Bytes(Tree.TotalSize))
        : L.F("Scanned {0} · {1}", Fmt.Ago(Tree.Scanned), Fmt.Bytes(Tree.TotalSize));
    public string InaccessibleText => Tree is { Inaccessible.Count: > 0 } t
        ? L.F("{0} could not be read (hatched blocks), for example {1}. Run as administrator to see inside.", Fmt.Count(t.Inaccessible.Count, "folder"), S.Env.Pretty(t.Inaccessible[0]))
        : "";
    public string CurrentTitle => Current == null ? "" : Current.IsRoot ? (TargetDrive?.Title ?? S.Env.Pretty(Current.Name)) : Current.Name;
    public string CurrentInfo => Current == null ? "" : $"{Fmt.Bytes(Current.Size)} · {Fmt.Count(Current.Files, "file")}";
    public long BasketBytes => Basket.Sum(b => b.Size);
    public string BasketText => Basket.Count == 0 ? L.T("Basket is empty. Right-click a block to add it.") : $"{Fmt.Count(Basket.Count, "item")}, {Fmt.Bytes(BasketBytes)}";
    public bool CanGoUp => Current?.Parent != null;
    public string DryRunNote => S.Settings.DryRun ? L.T("Dry run is on: nothing will be changed.") : L.T("Items go to the Recycle Bin. You can undo.");

    partial void OnStateChanged(ScreenState value) => Notify();
    partial void OnCurrentChanged(DiskNode? value)
    {
        Breadcrumbs.ReplaceWith(value?.Lineage() ?? []);
        Children.ReplaceWith(value?.Children ?? []);
        Notify();
    }

    void Notify()
    {
        foreach (var p in new[] { nameof(IsEmptyVisible), nameof(IsScanningVisible), nameof(IsResultsVisible), nameof(StatusText), nameof(InaccessibleText),
                     nameof(CurrentTitle), nameof(CurrentInfo), nameof(CanGoUp), nameof(BasketText), nameof(BasketBytes), nameof(RootPath), nameof(DryRunNote) })
            OnPropertyChanged(p);
        MoveBasketToTrashCommand.NotifyCanExecuteChanged();
    }

    // ----- scan -----
    [RelayCommand]
    public async Task ScanAsync()
    {
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        var root = RootPath;
        var hadTree = Tree != null;
        long? expected = Tree?.TotalSize;
        if (expected == null && TargetDrive is { Used: > 0 } drive && !S.IsDemo) expected = drive.Used;
        State = ScreenState.Scanning;
        ProgressIndeterminate = expected == null;
        ProgressValue = 0;
        ProgressText = L.T("Starting…");
        Partial = null;
        var progress = new Progress<DiskWalkProgress>(p =>
        {
            ProgressText = L.F("{0}\n{1}, {2} so far", S.Env.Pretty(p.CurrentPath), Fmt.Count(p.Files, "file"), Fmt.Bytes(p.Bytes));
            if (p.Fraction is { } f) { ProgressIndeterminate = false; ProgressValue = f; }
            if (p.Ready is { Count: > 0 } ready)
            {
                Partial = DiskNode.Preview(root, ready);
            }
        });
        try
        {
            var result = await Task.Run(() =>
            {
                if (S.IsDemo)
                {
                    DiskKit.EnsureDemo(new LargeFilesDemoSeed(), "largeFiles");
                    DiskKit.EnsureDemo(new Duplicates.DuplicatesDemoSeed(), "duplicates");
                }
                return DiskKit.Walker(root).Walk(root, new DiskWalkOptions
                {
                    ExpectedBytes = expected,
                    Parallelism = 4,
                }, progress, ct);
            }, ct);
            Tree = result.Tree;
            Current = Tree.Root;
            Partial = null;
            State = ScreenState.Results;
            var tree = Tree;
            _ = Task.Run(() =>
            {
                try { tree.Save(CacheFile, minBytes: 0); } catch { }
                try { DiskHistoryService.Shared.RecordTree(tree); } catch { }
            });
        }
        catch (OperationCanceledException) { Partial = null; State = hadTree ? ScreenState.Results : ScreenState.NotScanned; }
        catch (Exception ex) { Partial = null; State = hadTree ? ScreenState.Results : ScreenState.NotScanned; S.Toasts.Error(L.F("Scan failed: {0}", ex.Message)); }
    }

    [RelayCommand] void Cancel() => _cts?.Cancel();

    // ----- navigation -----
    [RelayCommand]
    public void Open(DiskNode? node)
    {
        if (node == null) return;
        if (node.CanOpen) Current = node;
        else if (node.Kind == DiskNodeKind.File) ShellActions.Reveal(node.FullPath);
    }

    [RelayCommand] void Up() { if (Current?.Parent != null) Current = Current.Parent; }
    [RelayCommand] void GoTo(DiskNode? node) { if (node != null) Current = node; }
    [RelayCommand] void Reveal(DiskNode? node) { if (node != null) ShellActions.Reveal(node.FullPath); }
    [RelayCommand] void ShowHistory() => S.Navigation.Go("diskHistory");

    // ----- basket -----
    /// <summary>Why a block cannot go in the basket, or null when it can.</summary>
    public string? ProtectedReason(DiskNode node)
    {
        if (node.Kind == DiskNodeKind.SmallFiles) return "Merged small files are not one item. Open the folder in Explorer instead";
        if (node.Kind == DiskNodeKind.NoAccess) return "No access";
        if (node.IsRoot) return "The folder being mapped";
        var d = S.Policy.Check(node.FullPath, Scope);
        return d.Allowed ? null : d.Reason;
    }

    [RelayCommand]
    public void AddToBasket(DiskNode? node)
    {
        if (node == null) return;
        if (ProtectedReason(node) is { } why) { S.Toasts.Show(L.F("Protected: {0}.", why)); return; }
        var path = node.FullPath;
        if (Basket.Any(b => Core.Paths.PathUtil.IsSameOrInside(path, b.Path))) { S.Toasts.Show(L.T("Already in the basket.")); return; }
        foreach (var inside in Basket.Where(b => Core.Paths.PathUtil.IsStrictlyInside(b.Path, path)).ToList()) Basket.Remove(inside);
        Basket.Add(new BasketItem(node, path, node.Size, node.Kind == DiskNodeKind.Directory));
        Notify();
    }

    [RelayCommand] void RemoveFromBasket(BasketItem? item) { if (item != null) { Basket.Remove(item); Notify(); } }
    [RelayCommand] void ClearBasket() { Basket.Clear(); Notify(); }

    bool CanMoveBasket() => Basket.Count > 0 && !IsBusy;

    [RelayCommand(CanExecute = nameof(CanMoveBasket))]
    async Task MoveBasketToTrashAsync()
    {
        var items = Basket.Select(b => new ScanItem
        {
            Path = b.Path, SizeBytes = b.Size, IsDirectory = b.IsDirectory, ModuleId = Id, CategoryId = "basket",
            Risk = Risk.Review, Reason = "Put in the basket on the Space Map", Mode = RemovalMode.Trash,
            ModifiedAtScan = b.IsDirectory || b.Node.ModifiedUtc == default ? null : new DateTimeOffset(b.Node.ModifiedUtc, TimeSpan.Zero),
        }.Normalized()).ToList();
        var dry = S.Settings.DryRun;
        var notes = new List<string>();
        if (dry) notes.Add("Dry run is on, so nothing will change. You get the same report.");
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? $"Simulate moving {Fmt.Count(items.Count, "item")} to the Recycle Bin?" : $"Move {Fmt.Count(items.Count, "item")} to the Recycle Bin?",
            Message = dry ? $"About {Fmt.Bytes(items.Sum(i => i.SizeBytes))} would go to the Recycle Bin." : $"About {Fmt.Bytes(items.Sum(i => i.SizeBytes))}. You can put them back until you empty the Recycle Bin.",
            Notes = notes,
            ConfirmText = dry ? "Run dry run" : "Move to Recycle Bin",
        });
        if (!ok) return;
        IsBusy = true;
        try
        {
            var report = await S.Remover.RemoveAsync(items, new RemoveRequest { ModuleId = Id, Scope = Scope, DryRun = dry });
            var bytes = Fmt.Bytes(report.EstimatedBytes);
            var extra = report.Failed.Count > 0 ? $", {report.Failed.Count} could not be moved ({report.Failed[0].Message.TrimEnd('.')})" : "";
            if (report.DryRun)
            {
                S.Toasts.Show($"Dry run: {Fmt.Count(report.Removed.Count, "item")} would be moved to the Recycle Bin, about {bytes}{extra}. Nothing changed.",
                    "Turn off dry run", () => S.Navigation.Go("settings"));
                return;
            }
            // Removed blocks leave the map without a rescan.
            var gone = report.Removed.Select(r => r.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var b in Basket.Where(b => gone.Contains(b.Path)).ToList())
            {
                b.Node.Detach();
                Basket.Remove(b);
            }
            // Save the smaller map too, or the removed blocks come back after a restart.
            if (Tree is { } saved) { var file = CacheFile; _ = Task.Run(() => { try { saved.Save(file, minBytes: 0); } catch { } }); }
            var cur = Current;
            Current = null;
            Current = cur != null && Tree != null && Tree.Root.Find(cur.FullPath) is { } still ? still : Tree?.Root;
            var msg = $"Moved {Fmt.Count(report.Removed.Count, "item")} to the Recycle Bin, {bytes}{extra}.";
            if (report.CanUndo)
                S.Toasts.Show(msg, "Undo", async () =>
                {
                    var r = await Task.Run(() => S.Remover.Undo(report));
                    S.Toasts.Show(r.NotRestored == 0 ? $"Restored {Fmt.Count(r.Restored, "item")}." : $"Restored {r.Restored}, {r.NotRestored} could not be put back.");
                    await ScanAsync();
                }, "Reveal in Recycle Bin", () => S.RecycleBin.Reveal());
            else S.Toasts.Show(msg, isError: report.Removed.Count == 0);
        }
        finally { IsBusy = false; Notify(); }
    }
}
