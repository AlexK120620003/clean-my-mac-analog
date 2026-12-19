using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.LargeFiles;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Platform.DiskMap;
using CommunityToolkit.Mvvm.ComponentModel;

namespace CleanAnalog.App.Modules.LargeFiles;

/// <summary>Large & Old Files (spec 6): big files in the user folder and when they were last opened.</summary>
public sealed partial class LargeFilesViewModel : ReviewViewModel
{
    public static LargeFilesViewModel Shared { get; } = new();

    public override string ModuleId => LargeFileScanner.ModuleId;
    public override string Title => "Large & Old Files";
    public override string Subtitle => "Big files in your user folder, and when you last opened them.";
    public override string EmptyMessage => "Finds big files in your user folder and shows when you last opened them. Nothing is selected for you: they are your files.";
    public override string NothingFoundText => "No large files found.";
    public override string EmptyGlyph => Icons.LargeFiles;
    public override bool ShowSelectSafe => false;

    ScanResult? _full;

    LargeFilesViewModel()
    {
        S.EnvironmentChanged += () => _full = null;
    }

    // ----- filters (spec 6.2) -----
    public IReadOnlyList<string> AgeOptions { get; } = ["Any date", "Not opened for 3 months", "Not opened for 6 months", "Not opened for 1 year", "Not opened for 2 years"];
    static readonly int[] AgeDays = [0, 91, 182, 365, 730];
    public IReadOnlyList<string> KindOptions { get; } = ["All kinds", .. Enum.GetValues<FileKind>().Select(k => k.Title())];

    public IReadOnlyList<string> SizeOptions => SizeValues.Select(v => v >= 1000 ? $"{v / 1000} GB and larger" : $"{v} MB and larger").ToList();
    IReadOnlyList<int> SizeValues => new[] { 50, 100, 500, 1000 }.Where(v => v >= S.Settings.LargeFileThresholdMB).DefaultIfEmpty(S.Settings.LargeFileThresholdMB).ToList();

    [ObservableProperty] int _sizeIndex;
    [ObservableProperty] int _ageIndex;
    [ObservableProperty] int _kindIndex;
    [ObservableProperty] bool _groupByFolder;

    partial void OnSizeIndexChanged(int value) => Refilter();
    partial void OnAgeIndexChanged(int value) => Refilter();
    partial void OnKindIndexChanged(int value) => Refilter();
    partial void OnGroupByFolderChanged(bool value) => Refilter();

    public string NotSearchedText => "Not searched: AppData, hidden folders and folders whose name starts with a dot. Space Map shows what they hold.";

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
        var items = full.Items.Where(i =>
            i.SizeBytes >= minBytes
            && (days == 0 || (i.LastUsed is { } d && d <= cutoff)) // files without a date are not "old"
            && (kind == null || i.CategoryId == kind.ToString())).ToList();
        return full with { Items = items };
    }

    protected override Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct)
    {
        var full = RunScan(progress, ct);
        _full = full;
        return Task.FromResult(Filtered(full));
    }

    /// <summary>The scan itself (also used by Smart Scan). Never changes anything.</summary>
    internal static ScanResult RunScan(IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var s = AppServices.Current;
        DiskKit.EnsureDemo(new LargeFilesDemoSeed(), "largeFiles");
        var scanner = new LargeFileScanner(s.Env, s.Policy, DiskKit.Alloc(s.Env.UserProfile));
        var options = new LargeFileOptions
        {
            MinBytes = (long)s.Settings.LargeFileThresholdMB * 1000 * 1000,
            TrustAccessTime = !s.IsDemo && LastAccessSetting.UpdatesEnabled(),
        };
        return scanner.Scan(options, progress, ct);
    }

    /// <summary>Shows a Smart Scan result here. Call on the UI thread.</summary>
    public void LoadFull(ScanResult full)
    {
        _full = full;
        LoadResult(Filtered(full));
        OnPropertyChanged(nameof(SizeOptions));
    }

    protected override string GroupKeyOf(ScanItem item)
    {
        if (!GroupByFolder) return item.CategoryId;
        var home = S.Env.UserProfile;
        var dir = Path.GetDirectoryName(item.Path) ?? home;
        if (!PathUtil.IsStrictlyInside(dir, home)) return dir;
        var first = dir[(home.Length + 1)..].Split('\\')[0];
        return Path.Combine(home, first);
    }

    protected override (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample)
    {
        if (GroupByFolder) return (Path.GetFileName(key), S.Env.Pretty(key), Icons.Folder);
        var kind = Enum.TryParse<FileKind>(key, out var k) ? k : FileKind.Other;
        var desc = kind switch
        {
            FileKind.Video => "Films, recordings and exports.",
            FileKind.Image => "Big pictures, RAW photos and image projects.",
            FileKind.Archive => "Zip, 7z and other archives. Often already unpacked somewhere.",
            FileKind.DiskImage => "ISO files, installers and virtual machine disks. Often used once.",
            FileKind.Document => "PDFs, office files and design documents.",
            _ => "Files of other kinds.",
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
        return (kind.Title(), desc, glyph);
    }

    protected override string? ProtectedReasonOf(ScanItem item)
    {
        var d = S.Policy.Check(item.Path, UserScope);
        return d.Allowed ? null : d.Reason;
    }

    internal static RemovalScope UserScope => new() { AllowsUserData = true };

    protected override RemovalScope ScopeFor(IReadOnlyList<ScanItem> items) => UserScope;

    protected override Task AfterRemovalAsync(ISet<ScanItem> removed)
    {
        if (_full != null) _full = _full with { Items = _full.Items.Where(i => !removed.Contains(i)).ToList() };
        return base.AfterRemovalAsync(removed);
    }

    protected override void Reset()
    {
        _full = null;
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
        var full = LargeFilesViewModel.RunScan(progress, ct);
        Ui.Post(() => LargeFilesViewModel.Shared.LoadFull(full));
        var old = full.Items.Where(i => i.LastUsed is { } d && d < DateTimeOffset.Now.AddYears(-1)).ToList();
        var summary = full.Items.Count == 0
            ? "No large files found."
            : $"{Fmt.Count(full.Items.Count, "large file")}, {Fmt.Bytes(full.TotalBytes)}" + (old.Count > 0 ? $". {Fmt.Count(old.Count, "file")} not used for a year." : ".");
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "Large & Old Files", summary, full.TotalBytes, full.Items.Count);
    }, ct);
}
