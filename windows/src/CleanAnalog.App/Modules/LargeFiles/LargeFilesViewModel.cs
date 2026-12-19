using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Drives;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.LargeFiles;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Platform.DiskMap;
using CommunityToolkit.Mvvm.ComponentModel;

namespace CleanAnalog.App.Modules.LargeFiles;

/// <summary>One finished Large Files search: the items, the drives searched and the top folders the policy may remove from.</summary>
internal sealed record LargeFilesScan(ScanResult Result, IReadOnlyList<DriveEntry> Drives, IReadOnlyList<string> Roots);

/// <summary>Large & Old Files (spec 6): big files in the user folder and on the other drives, and when they were last opened.</summary>
public sealed partial class LargeFilesViewModel : ReviewViewModel
{
    public static LargeFilesViewModel Shared { get; } = new();

    public override string ModuleId => LargeFileScanner.ModuleId;
    public override string Title => L.T("Large & Old Files");
    public override string Subtitle => L.T("Big files in your user folder and on your other drives, and when you last opened them.");
    public override string EmptyMessage => L.T("Finds big files in your user folder and on your other drives and shows when you last opened them. Nothing is selected for you: they are your files.");
    // When the filters hide everything, say so: Scan then clears them (see ScanCoreAsync).
    public override string NothingFoundText => _full is { Items.Count: > 0 } ? L.T("No files match these filters. Scan again to clear them.") : L.T("No large files found.");
    public override string EmptyGlyph => Icons.LargeFiles;
    public override bool ShowSelectSafe => false;

    ScanResult? _full;
    IReadOnlyList<DriveEntry> _drives = [];
    IReadOnlyList<string> _roots = [];

    LargeFilesViewModel()
    {
        S.EnvironmentChanged += () => { _full = null; _scannedThresholdMB = null; ThresholdNote = ""; };
        _threshold = S.Settings.LargeFileThresholdMB;
        S.SettingsChanged += OnThresholdSetting;
        ListDrives();
    }

    // ----- Settings > Large file threshold, live -----
    int _threshold;
    /// <summary>The threshold the results on screen were scanned with.</summary>
    int? _scannedThresholdMB;
    [ObservableProperty] string _thresholdNote = "";
    public bool HasThresholdNote => ThresholdNote.Length > 0;
    partial void OnThresholdNoteChanged(string value) => OnPropertyChanged(nameof(HasThresholdNote));

    void OnThresholdSetting()
    {
        var now = S.Settings.LargeFileThresholdMB;
        if (now == _threshold) return;
        _threshold = now;
        // The size filter starts at the threshold; a higher one filters what is on screen right away.
        OnPropertyChanged(nameof(SizeOptions));
        SizeIndex = 0;
        Refilter();
        UpdateThresholdNote();
    }

    void UpdateThresholdNote() => ThresholdNote = _full != null && _scannedThresholdMB is { } scanned && _threshold < scanned
        ? L.F("The large file threshold is now {0}. Scan again to find files from {0} to {1}.", SizeLabel(_threshold), SizeLabel(scanned))
        : "";

    static string SizeLabel(int mb) => mb >= 1000 && mb % 1000 == 0 ? L.F("{0} GB", mb / 1000) : L.F("{0} MB", mb);

    /// <summary>Fills the drive chooser before the first scan.</summary>
    void ListDrives()
    {
        try { DriveOptions = [L.T("All drives"), .. AppDrives.Fixed().Select(d => d.Name)]; } catch { }
    }

    // ----- filters (spec 6.2) -----
    public IReadOnlyList<string> AgeOptions => [L.T("Any date"), L.T("Not opened for 3 months"), L.T("Not opened for 6 months"), L.T("Not opened for 1 year"), L.T("Not opened for 2 years")];
    static readonly int[] AgeDays = [0, 91, 182, 365, 730];
    public IReadOnlyList<string> KindOptions => [L.T("All kinds"), .. Enum.GetValues<FileKind>().Select(k => L.T(k.Title()))];

    public IReadOnlyList<string> SizeOptions => SizeValues.Select(v => v >= 1000 ? L.F("{0} GB and larger", v / 1000) : L.F("{0} MB and larger", v)).ToList();
    IReadOnlyList<int> SizeValues => new[] { 50, 100, 500, 1000 }.Where(v => v >= S.Settings.LargeFileThresholdMB).DefaultIfEmpty(S.Settings.LargeFileThresholdMB).ToList();

    [ObservableProperty] int _sizeIndex;
    [ObservableProperty] int _ageIndex;
    [ObservableProperty] int _kindIndex;
    [ObservableProperty] bool _groupByFolder;
    [ObservableProperty] int _driveIndex;
    [ObservableProperty] IReadOnlyList<string> _driveOptions = [L.T("All drives")];
    public bool ShowDriveFilter => DriveOptions.Count > 2;
    partial void OnDriveIndexChanged(int value) => Refilter();
    partial void OnDriveOptionsChanged(IReadOnlyList<string> value) => OnPropertyChanged(nameof(ShowDriveFilter));

    partial void OnSizeIndexChanged(int value) => Refilter();
    partial void OnAgeIndexChanged(int value) => Refilter();
    partial void OnKindIndexChanged(int value) => Refilter();
    partial void OnGroupByFolderChanged(bool value) => Refilter();

    public string NotSearchedText => L.T("Not searched: AppData, hidden folders and folders whose name starts with a dot; on other drives also Windows, app, game library and Recycle Bin folders. Removable drives are skipped: they have no Recycle Bin. Space Map shows what they hold.");

    void Refilter()
    {
        if (_full != null && State == ScreenState.Results) Apply(Filtered(_full));
    }

    ScanResult Filtered(ScanResult full)
    {
        long minBytes = (long)SizeValues[Math.Clamp(SizeIndex, 0, SizeValues.Count - 1)] * 1000 * 1000;
        int days = AgeDays[Math.Clamp(AgeIndex, 0, AgeDays.Length - 1)];
        var cutoff = DateTimeOffset.Now.AddDays(-days);
        FileKind? kind = KindIndex <= 0 ? null : (FileKind)(KindIndex - 1);
        var drive = DriveIndex > 0 && DriveIndex < DriveOptions.Count ? DriveOptions[DriveIndex] : null;
        var items = full.Items.Where(i =>
            i.SizeBytes >= minBytes
            && (drive == null || string.Equals(DriveNameOf(i.Path), drive, StringComparison.OrdinalIgnoreCase))
            && (days == 0 || (i.LastUsed is { } d && d <= cutoff)) // files without a date are not "old"
            && (kind == null || i.CategoryId == kind.ToString())
            && !IsExcluded(i.Path)).ToList();
        return full with { Items = items };
    }

    protected override Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct)
    {
        var threshold = S.Settings.LargeFileThresholdMB;
        var scan = RunScan(progress, ct);
        Ui.Post(() => { SetDrives(scan); _scannedThresholdMB = threshold; UpdateThresholdNote(); });
        _full = scan.Result;
        _drives = scan.Drives;
        _roots = scan.Roots;
        var filtered = Filtered(scan.Result);
        if (filtered.Items.Count == 0 && scan.Result.Items.Count > 0)
        {
            // The filters would hide every file and the empty screen has no filter bar: start over unfiltered.
            Ui.Post(() => { SizeIndex = 0; AgeIndex = 0; KindIndex = 0; DriveIndex = 0; });
            return Task.FromResult(scan.Result);
        }
        return Task.FromResult(filtered);
    }

    void SetDrives(LargeFilesScan scan)
    {
        var names = scan.Drives.Select(d => d.Name).ToList();
        var current = DriveIndex > 0 && DriveIndex < DriveOptions.Count ? DriveOptions[DriveIndex] : null;
        DriveOptions = [L.T("All drives"), .. names];
        DriveIndex = current != null && names.IndexOf(current) is var at and >= 0 ? at + 1 : 0;
    }

    /// <summary>"C:", "D:" for a found file.</summary>
    string DriveNameOf(string path) =>
        DriveFilter.Of(_drives, path)?.Name ?? (System.IO.Path.GetPathRoot(path) ?? "").TrimEnd('\\');

    /// <summary>The scan itself (also used by Smart Scan). Never changes anything.</summary>
    internal static LargeFilesScan RunScan(IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var s = AppServices.Current;
        DiskKit.EnsureDemo(new LargeFilesDemoSeed(), "largeFiles");
        if (s.IsDemo) LargeFilesDriveDemoSeed.EnsureSeeded(s.Env);
        var policy = s.Policy;
        var options = new LargeFileOptions
        {
            MinBytes = (long)s.Settings.LargeFileThresholdMB * 1000 * 1000,
            TrustAccessTime = !s.IsDemo && LastAccessSetting.UpdatesEnabled(),
        };
        var home = new LargeFileScanner(s.Env, policy, DiskKit.Alloc(s.Env.UserProfile)).Scan(options, progress, ct);

        // Other fixed drives: their top folders, each a root the policy may remove from (Recycle Bin only).
        var drives = AppDrives.Fixed(fresh: true);
        var items = home.Items.ToList();
        var seen = new HashSet<string>(items.Select(i => i.Path), StringComparer.OrdinalIgnoreCase);
        var inaccessible = home.Inaccessible.ToList();
        var roots = new List<string>();
        foreach (var d in drives.Where(d => !d.IsSystem && !d.Contains(s.Env.UserProfile)))
        {
            ct.ThrowIfCancellationRequested();
            var driveRoots = DriveFolders.ScanRoots(d, s.Env, policy).Where(policy.IsUsableUserFileRoot).ToList();
            roots.AddRange(driveRoots);
            var r = new LargeFileScanner(s.Env, policy, DiskKit.Alloc(d.Root)).ScanDrive(d, driveRoots, options, progress, ct);
            items.AddRange(r.Items.Where(i => seen.Add(i.Path)));
            inaccessible.AddRange(r.Inaccessible);
        }
        if (drives.Count > 1)
        {
            // Name the drive on files from the user folder too, so a mixed list reads clearly.
            var homeDrive = DriveFilter.Of(drives, s.Env.UserProfile)?.Name;
            if (homeDrive != null)
                items = items.Select(i => i.Detail is { } det && det.StartsWith('~') ? i with { Detail = homeDrive + " · " + det } : i).ToList();
        }
        items.Sort((a, b) => b.SizeBytes.CompareTo(a.SizeBytes));
        var result = new ScanResult(items, home.Started, DateTimeOffset.Now, inaccessible);
        return new LargeFilesScan(result, drives, roots);
    }

    /// <summary>Shows a Smart Scan result here. Call on the UI thread.</summary>
    internal void LoadFull(LargeFilesScan scan)
    {
        _full = scan.Result;
        _scannedThresholdMB = S.Settings.LargeFileThresholdMB;
        UpdateThresholdNote();
        _drives = scan.Drives;
        _roots = scan.Roots;
        SetDrives(scan);
        LoadResult(Filtered(scan.Result));
        OnPropertyChanged(nameof(SizeOptions));
    }

    protected override string GroupKeyOf(ScanItem item)
    {
        if (!GroupByFolder) return item.CategoryId;
        if (item.Root != null) return item.Root;
        if (DriveFilter.Of(_drives, item.Path) is { IsSystem: false } d && !d.Contains(S.Env.UserProfile)) return d.Root;
        var home = S.Env.UserProfile;
        var dir = Path.GetDirectoryName(item.Path) ?? home;
        if (!PathUtil.IsStrictlyInside(dir, home)) return dir;
        var first = dir[(home.Length + 1)..].Split('\\')[0];
        return Path.Combine(home, first);
    }

    protected override (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample)
    {
        if (GroupByFolder)
        {
            if (DriveFilter.Of(_drives, key) is { IsSystem: false } d && !d.Contains(S.Env.UserProfile))
                return PathUtil.PathEquals(key, d.Root) ? (d.Title, L.T("Straight in the drive"), Icons.Disk) : (Path.GetFileName(key), d.Display(key), Icons.Folder);
            return (Path.GetFileName(key), S.Env.Pretty(key), Icons.Folder);
        }
        var kind = Enum.TryParse<FileKind>(key, out var k) ? k : FileKind.Other;
        var desc = kind switch
        {
            FileKind.Video => L.T("Films, recordings and exports."),
            FileKind.Image => L.T("Big pictures, RAW photos and image projects."),
            FileKind.Archive => L.T("Zip, 7z and other archives. Often already unpacked somewhere."),
            FileKind.DiskImage => L.T("ISO files, installers and virtual machine disks. Often used once."),
            FileKind.Document => L.T("PDFs, office files and design documents."),
            _ => L.T("Files of other kinds."),
        };
        var glyph = kind switch
        {
            FileKind.Video => "\uE714",
            FileKind.Image => Icons.Image,
            FileKind.Archive => Icons.Archive,
            FileKind.DiskImage => Icons.Disk,
            FileKind.Document => Icons.Doc,
            _ => Icons.File,
        };
        return (L.T(kind.Title()), desc, glyph);
    }

    protected override string? ProtectedReasonOf(ScanItem item)
    {
        if (DriveFilter.Of(_drives, item.Path) is { IsSystem: false } drive && PathUtil.PathEquals(Path.GetDirectoryName(item.Path) ?? "", drive.Root))
            return L.T("Straight in the drive root: move it into a folder to remove it here");
        var d = S.Policy.Check(item.Path, Scope);
        return d.Allowed ? null : d.Reason;
    }

    /// <summary>Personal files in the user folder (Duplicates and Space Map use it too).</summary>
    internal static RemovalScope UserScope => new() { AllowsUserData = true };

    /// <summary>Personal files in the user folder, plus the searched top folders of other drives. Recycle Bin only.</summary>
    RemovalScope Scope => UserScope with { UserFileRoots = _roots };

    protected override RemovalScope ScopeFor(IReadOnlyList<ScanItem> items) => Scope;

    protected override Task AfterRemovalAsync(ISet<ScanItem> removed)
    {
        if (_full != null) _full = _full with { Items = _full.Items.Where(i => !removed.Contains(i)).ToList() };
        return base.AfterRemovalAsync(removed);
    }

    /// <summary>Filters the full scan (not only what is shown), so a filter change cannot bring excluded files back.</summary>
    protected override void OnExclusionsChanged() => Refilter();

    protected override void Reset()
    {
        _full = null;
        _scannedThresholdMB = null;
        ThresholdNote = "";
        _drives = [];
        _roots = [];
        DriveIndex = 0;
        ListDrives();
        base.Reset();
    }
}

/// <summary>Large & Old Files as a Smart Scan area. Nothing is ever safe here: they are the user's files.</summary>
public sealed class LargeFilesSmartScan : ISmartScanSource
{
    public string ModuleId => LargeFileScanner.ModuleId;
    public int Order => 20;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        var scan = LargeFilesViewModel.RunScan(progress, ct);
        var full = scan.Result;
        Ui.Post(() => LargeFilesViewModel.Shared.LoadFull(scan));
        var old = full.Items.Where(i => i.LastUsed is { } d && d < DateTimeOffset.Now.AddYears(-1)).ToList();
        var summary = full.Items.Count == 0
            ? L.T("No large files found.")
            : old.Count > 0 ? L.F("{0}, {1}. {2} not used for a year.", Fmt.Count(full.Items.Count, "large file"), Fmt.Bytes(full.TotalBytes), Fmt.Count(old.Count, "file"))
            : $"{Fmt.Count(full.Items.Count, "large file")}, {Fmt.Bytes(full.TotalBytes)}.";
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "Large & Old Files", summary, full.TotalBytes, full.Items.Count);
    }, ct);
}
