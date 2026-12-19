using System.Collections.Concurrent;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.LargeFiles;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Duplicates;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Duplicates;

/// <summary>Reads what Similar Photos needs from a picture with WPF imaging: a 64-px grey copy, size and date taken.</summary>
internal static class PhotoAnalyzer
{
    public static PhotoSignature? Analyze(string path, long length, long allocated, DateTime modifiedUtc)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var dec = BitmapDecoder.Create(fs, BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None);
            var frame = dec.Frames[0];
            long pixels = (long)frame.PixelWidth * frame.PixelHeight;
            DateTime? taken = null;
            try
            {
                if (frame.Metadata is BitmapMetadata md && md.DateTaken is { } dt &&
                    DateTime.TryParse(dt, CultureInfo.CurrentCulture, DateTimeStyles.AssumeLocal, out var t)) taken = t.ToUniversalTime();
            }
            catch { }

            fs.Position = 0;
            var small = new BitmapImage();
            small.BeginInit();
            small.StreamSource = fs;
            small.DecodePixelWidth = 64;
            small.CacheOption = BitmapCacheOption.OnLoad;
            small.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            small.EndInit();
            var gray = new FormatConvertedBitmap(small, PixelFormats.Gray8, null, 0);
            int w = gray.PixelWidth, h = gray.PixelHeight;
            var buf = new byte[w * h];
            gray.CopyPixels(buf, w, 0);
            var (hash, sharp) = ImageHash.FromGray(buf, w, h);
            if (hash == UInt128.Zero) return null;
            return new PhotoSignature(path, hash, sharp, pixels, taken, modifiedUtc, length, allocated, ImageHash.LooksLikeScreenshot(path, taken));
        }
        catch { return null; }
    }

    public static ImageSource? Thumbnail(string path, int width = 220)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bi = new BitmapImage();
            bi.BeginInit();
            bi.StreamSource = fs;
            bi.DecodePixelWidth = width;
            bi.CacheOption = BitmapCacheOption.OnLoad;
            bi.EndInit();
            bi.Freeze();
            return bi;
        }
        catch { return null; }
    }
}

public sealed partial class PhotoItem : ObservableObject
{
    public PhotoItem(PhotoSignature sig, PhotoGroup group, bool isBest, string? protectedReason)
    {
        Sig = sig; Group = group; IsBest = isBest; ProtectedReason = protectedReason;
    }

    public PhotoSignature Sig { get; }
    public PhotoGroup Group { get; }
    public bool IsBest { get; }
    public string? ProtectedReason { get; }
    public bool CanSelect => ProtectedReason == null;
    public string Path => Sig.Path;
    public string Name => System.IO.Path.GetFileName(Sig.Path);
    public string Info => L.F("{0}K px · {1}", Fmt.Number(Sig.Pixels / 1000), Fmt.Bytes(Sig.Allocated));
    internal bool Silent;

    ImageSource? _thumb;
    bool _loading;
    public ImageSource? Thumb
    {
        get
        {
            if (_thumb == null && !_loading)
            {
                _loading = true;
                Task.Run(() => PhotoAnalyzer.Thumbnail(Sig.Path)).ContinueWith(t => Ui.Post(() => { _thumb = t.Result; OnPropertyChanged(nameof(Thumb)); }));
            }
            return _thumb;
        }
    }

    [ObservableProperty] bool _isChecked;

    partial void OnIsCheckedChanged(bool value)
    {
        if (Silent) return;
        if (value && (!CanSelect || Group.Photos.All(p => p.IsChecked)))
        {
            Silent = true; IsChecked = false; Silent = false;
            if (CanSelect) AppServices.Current.Toasts.Show(L.T("Every photo of a group is never removed. Deselect another one first."));
            return;
        }
        Group.Changed();
    }
}

public sealed partial class PhotoGroup : ObservableObject
{
    readonly SimilarPhotosViewModel _owner;

    public PhotoGroup(SimilarPhotosViewModel owner, List<PhotoSignature> photos)
    {
        _owner = owner;
        var best = SimilarPhotoGrouper.BestIndex(photos);
        var policy = AppServices.Current.Policy;
        for (int i = 0; i < photos.Count; i++)
        {
            var d = policy.Check(photos[i].Path, owner.Scope);
            Photos.Add(new PhotoItem(photos[i], this, i == best, d.Allowed ? null : d.Reason));
        }
        Best = Photos[best];
    }

    public ObservableCollection<PhotoItem> Photos { get; } = [];
    public PhotoItem Best { get; }
    public string Title => $"{Best.Name}, {Fmt.Count(Photos.Count, "photo")}";
    public string Subtitle => L.F("{0} · best: {1}", Fmt.Bytes(Photos.Sum(p => p.Sig.Allocated)), Best.Name);
    public long Bytes => Photos.Sum(p => p.Sig.Allocated);
    public int SelectedCount => Photos.Count(p => p.IsChecked);

    [RelayCommand]
    public void SelectAllButBest()
    {
        foreach (var p in Photos) { p.Silent = true; p.IsChecked = !p.IsBest && p.CanSelect; p.Silent = false; }
        Changed();
    }

    internal void Clear()
    {
        foreach (var p in Photos) { p.Silent = true; p.IsChecked = false; p.Silent = false; }
        Changed();
    }

    internal void Changed()
    {
        OnPropertyChanged(nameof(SelectedCount));
        _owner.SelectionChanged();
    }
}

/// <summary>
/// Similar Photos (spec 7.4): pictures that look alike (bursts, edits, smaller exports), found
/// with a perceptual hash on this PC. Nothing is pre-selected; the best photo and the last photo
/// of a group are never removed unless the user picks them.
/// </summary>
public sealed partial class SimilarPhotosViewModel : ObservableObject
{
    readonly DuplicatesViewModel _owner;
    CancellationTokenSource? _cts;
    List<PhotoSignature> _signatures = [];
    AppServices S => AppServices.Current;

    public SimilarPhotosViewModel(DuplicatesViewModel owner) { _owner = owner; }

    /// <summary>What removal may touch: the same as Duplicates (user folder plus searched drive folders).</summary>
    internal CleanAnalog.Core.Safety.RemovalScope Scope => _owner.Scope;

    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] double _progressValue;
    [ObservableProperty] bool _progressIndeterminate = true;
    [ObservableProperty] int _levelIndex = 1;
    [ObservableProperty] PhotoGroup? _selectedGroup;
    public DateTimeOffset? Scanned { get; private set; }
    public ObservableCollection<PhotoGroup> Groups { get; } = [];
    public IReadOnlyList<string> LevelOptions => [L.T(SimilarityLevel.NearlyIdentical.Title()), L.T(SimilarityLevel.Similar.Title()), L.T(SimilarityLevel.Loose.Title())];
    public bool HasResults => Groups.Count > 0;
    public bool IsEmptyVisible => State == ScreenState.NotScanned || (State == ScreenState.Results && !HasResults);
    public bool IsScanningVisible => State == ScreenState.Scanning;
    public bool IsResultsVisible => State == ScreenState.Results && HasResults;
    public string EmptyTitle => State == ScreenState.Results ? L.T("No similar photos found") : L.T("Not scanned yet");
    public string EmptyMessage => State == ScreenState.Results
        ? L.T("Try a looser level, or another folder.")
        : L.T("Finds bursts, edits and smaller exports of the same picture. Pictures are analysed on this PC only. Nothing is selected for you.");
    partial void OnStateChanged(ScreenState value) => NotifyState();
    void NotifyState()
    {
        foreach (var p in new[] { nameof(IsEmptyVisible), nameof(IsScanningVisible), nameof(IsResultsVisible), nameof(EmptyTitle), nameof(EmptyMessage) })
            OnPropertyChanged(p);
    }
    public int SelectedCount => Groups.Sum(g => g.SelectedCount);
    public long SelectedBytes => Groups.SelectMany(g => g.Photos).Where(p => p.IsChecked).Sum(p => p.Sig.Allocated);
    public string SelectionText => SelectedCount == 0 ? L.T("Nothing selected") : L.F("Selected {0}, about {1}", Fmt.Count(SelectedCount, "photo"), Fmt.Bytes(SelectedBytes));
    public string SummaryText => $"{Fmt.Count(Groups.Count, "group")} · {Fmt.Count(Groups.Sum(g => g.Photos.Count), "photo")} · {Fmt.Bytes(Groups.Sum(g => g.Bytes))}";

    partial void OnLevelIndexChanged(int value) => Regroup();

    internal void Reset()
    {
        _cts?.Cancel();
        _signatures = [];
        Groups.Clear();
        State = ScreenState.NotScanned;
        SelectionChanged();
    }

    internal void CancelScan() => _cts?.Cancel();

    internal void SelectionChanged()
    {
        OnPropertyChanged(nameof(SelectedCount));
        OnPropertyChanged(nameof(SelectedBytes));
        OnPropertyChanged(nameof(SelectionText));
        RemoveCommand.NotifyCanExecuteChanged();
    }

    [RelayCommand]
    public async Task ScanAsync()
    {
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        var previous = State == ScreenState.Results ? ScreenState.Results : ScreenState.NotScanned;
        State = ScreenState.Scanning;
        ProgressIndeterminate = true;
        ProgressText = L.T("Finding photos…");
        var progress = new Progress<(string Text, double? Fraction)>(p =>
        {
            ProgressText = p.Text;
            if (p.Fraction is { } f) { ProgressIndeterminate = false; ProgressValue = f; }
        });
        var area = _owner.SearchArea();
        try
        {
            var (signatures, driveRoots) = await Task.Run(() =>
            {
                var plan = DuplicatesViewModel.Plan(area);
                return (Analyse(plan.Walk, progress, ct), plan.DriveRoots);
            }, ct);
            _owner.AddDriveRoots(driveRoots);
            _signatures = signatures;
            Scanned = DateTimeOffset.Now;
            Regroup();
            State = ScreenState.Results;
        }
        catch (OperationCanceledException) { State = previous; }
        catch (Exception ex) { State = previous; S.Toasts.Error(L.F("Scan failed: {0}", ex.Message)); }
    }

    static List<PhotoSignature> Analyse(IReadOnlyList<string> roots, IProgress<(string, double?)> progress, CancellationToken ct)
    {
        DiskKit.EnsureDemo(new DuplicatesDemoSeed(), "duplicates");
        var walkProgress = new Progress<ScanProgress>(p => progress.Report((L.F("Finding photos, {0:N0} so far", p.ItemsFound), null)));
        var (files, _) = DuplicatesViewModel.WalkAll(roots, new DuplicateWalkOptions { MinBytes = 50 * 1024, Extensions = ImageHash.Extensions }, walkProgress, ct);
        var bag = new ConcurrentBag<PhotoSignature>();
        int done = 0;
        Parallel.ForEach(files, new ParallelOptions { MaxDegreeOfParallelism = 4, CancellationToken = ct }, f =>
        {
            if (PhotoAnalyzer.Analyze(f.Path, f.Length, f.Allocated, f.ModifiedUtc) is { } sig) bag.Add(sig);
            var d = Interlocked.Increment(ref done);
            if (d % 8 == 0 || d == files.Count) progress.Report((L.F("Analysing {0:N0} of {1:N0}", d, files.Count), (double)d / Math.Max(1, files.Count)));
        });
        return bag.ToList();
    }

    void Regroup()
    {
        var keep = Groups.SelectMany(g => g.Photos).Where(p => p.IsChecked).Select(p => p.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        Groups.Clear();
        foreach (var g in SimilarPhotoGrouper.Group(_signatures, (SimilarityLevel)LevelIndex))
        {
            var vm = new PhotoGroup(this, g);
            foreach (var p in vm.Photos) { p.Silent = true; p.IsChecked = keep.Contains(p.Path) && p.CanSelect; p.Silent = false; }
            if (vm.Photos.All(p => p.IsChecked)) vm.Clear();
            Groups.Add(vm);
        }
        SelectedGroup = Groups.FirstOrDefault();
        OnPropertyChanged(nameof(HasResults));
        OnPropertyChanged(nameof(SummaryText));
        NotifyState();
        SelectionChanged();
    }

    [RelayCommand]
    void SelectAllButBestEverywhere()
    {
        foreach (var g in Groups) g.SelectAllButBest();
    }

    [RelayCommand] void ClearSelection() { foreach (var g in Groups) g.Clear(); }
    [RelayCommand] void Reveal(PhotoItem? p) { if (p != null) ShellActions.Reveal(p.Path); }
    [RelayCommand] void Open(PhotoItem? p) { if (p != null) ShellActions.Open(p.Path); }

    bool CanRemove() => SelectedCount > 0 && !_owner.IsBusy;

    [RelayCommand(CanExecute = nameof(CanRemove))]
    async Task RemoveAsync()
    {
        var items = new List<ScanItem>();
        foreach (var g in Groups)
        {
            var chosen = g.Photos.Where(p => p.IsChecked).ToList();
            if (chosen.Count == 0 || chosen.Count == g.Photos.Count) continue;
            var kept = g.Photos.First(p => !p.IsChecked);
            items.AddRange(chosen.Select(p => new ScanItem
            {
                Path = p.Path, SizeBytes = p.Sig.Allocated, ModuleId = DuplicatesViewModel.Id, CategoryId = "similar-photo",
                Risk = Risk.Review, Reason = "Looks like " + kept.Name, Mode = RemovalMode.Trash,
                ModifiedAtScan = new DateTimeOffset(p.Sig.ModifiedUtc, TimeSpan.Zero),
            }.Normalized()));
        }
        if (items.Count == 0) return;
        var removed = await _owner.ConfirmAndRemoveAsync(items, DuplicatesViewModel.Id, "photo", "photos", 0, () => _ = ScanAsync());
        if (removed is not { Count: > 0 }) return;
        _signatures = _signatures.Where(s => !removed.Contains(s.Path)).ToList();
        Regroup();
    }
}
