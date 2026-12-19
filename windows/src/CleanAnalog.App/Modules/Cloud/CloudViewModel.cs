using System.Collections.ObjectModel;
using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Cloud;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Paths;
using CleanAnalog.Platform.Cloud;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Cloud;

public sealed partial class CloudProviderRow : ObservableObject
{
    public CloudProviderRow(CloudProviderSummary s) { Summary = s; }
    public CloudProviderSummary Summary { get; }
    public string Title => Summary.Root.Title;
    public string Path => Summary.Root.Path;
    public string OnDevice => Summary.Missing ? "Folder not found" : Fmt.Bytes(Summary.OnDeviceBytes);
    public string OnDeviceDetail => Fmt.Count(Summary.OnDeviceFiles, "file") + (Summary.PinnedFiles > 0 ? $", {Summary.PinnedFiles} always kept" : "");
    public string OnlineOnly => Summary.Root.UsesPlaceholders ? Fmt.Bytes(Summary.OnlineOnlyBytes) : "—";
    public string OnlineOnlyDetail => Summary.Root.UsesPlaceholders ? Fmt.Count(Summary.OnlineOnlyFiles, "file") : "Not measured";
    public string Notes
    {
        get
        {
            var n = new List<string>();
            if (Summary.Root.Note != null) n.Add(Summary.Root.Note);
            if (Summary.UnlistedFolders > 0) n.Add($"{Fmt.Count(Summary.UnlistedFolders, "folder")} not listed on this PC yet; what is inside is unknown without going online.");
            if (Summary.UnreadableFolders > 0) n.Add($"{Fmt.Count(Summary.UnreadableFolders, "folder")} could not be read.");
            return string.Join(" ", n);
        }
    }
}

public sealed partial class CloudFileRow : ObservableObject
{
    public CloudFileRow(CloudFile f, PathEnvironment env) { File = f; Location = env.Pretty(System.IO.Path.GetDirectoryName(f.Path) ?? ""); }
    public CloudFile File { get; }
    public string Name => System.IO.Path.GetFileName(File.Path);
    public string Location { get; }
    public string Provider => File.Provider;
    public long Size => File.Bytes;
    public string StateText => File.State == CloudFileState.Pinned ? "Always kept on this PC" : "Downloaded";
    [ObservableProperty] bool _busy;
}

/// <summary>
/// Cloud (spec 10): how much of each cloud folder is downloaded to this PC, and "Free up space"
/// for big files (Files On-Demand: clear Pinned, set Unpinned). Cloud files are never deleted.
/// </summary>
public sealed partial class CloudViewModel : ObservableObject
{
    public static CloudViewModel Shared { get; } = new();
    AppServices S => AppServices.Current;
    CancellationTokenSource? _cts;

    CloudViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { Providers.Clear(); Files.Clear(); State = ScreenState.NotScanned; });
        S.SettingsChanged += () => OnPropertyChanged(nameof(DryRunNote));
    }

    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] string _statusText = "";
    [ObservableProperty] string _totalsText = "";
    public bool IsNotScanned => State == ScreenState.NotScanned;
    public bool IsScanning => State == ScreenState.Scanning;
    public bool IsResults => State == ScreenState.Results;
    partial void OnStateChanged(ScreenState value)
    {
        OnPropertyChanged(nameof(IsNotScanned)); OnPropertyChanged(nameof(IsScanning)); OnPropertyChanged(nameof(IsResults)); OnPropertyChanged(nameof(NoProviders)); OnPropertyChanged(nameof(HasProviders));
    }

    public ObservableCollection<CloudProviderRow> Providers { get; } = [];
    public ObservableCollection<CloudFileRow> Files { get; } = [];
    public bool HasFiles => Files.Count > 0;
    public bool NoProviders => State == ScreenState.Results && Providers.Count == 0;
    public bool HasProviders => State == ScreenState.Results && Providers.Count > 0;
    public string DryRunNote => S.Settings.DryRun ? "Dry run is on: Free up space only reports what it would do." : "Free up space keeps the file in the cloud and removes the local copy. It downloads again when you open it.";

    internal (ICloudRootSource Roots, ICloudFileSystem Fs, ICloudFileActions Actions) Services() =>
        S.IsDemo ? (CloudDemo.Roots(S.Env), CloudDemo.FileSystem(S.Env), CloudDemo.Actions)
                 : (new WindowsCloudRoots(), new WindowsCloudFileSystem(), new WindowsCloudActions());

    [RelayCommand]
    public async Task ScanAsync()
    {
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        var previous = State == ScreenState.Results ? ScreenState.Results : ScreenState.NotScanned;
        State = ScreenState.Scanning;
        ProgressText = "Looking for cloud folders…";
        var (rootsSource, fs, _) = Services();
        var progress = new Progress<(string Path, long Bytes)>(p => ProgressText = $"{S.Env.Pretty(p.Path)}\n{Fmt.Bytes(p.Bytes)} on this PC so far");
        try
        {
            var result = await Task.Run(() =>
            {
                var roots = rootsSource.Roots();
                return new CloudScanner(fs).Scan(roots, progress, ct);
            }, ct);
            Apply(result);
        }
        catch (OperationCanceledException) { State = previous; }
        catch (Exception ex) { State = previous; S.Toasts.Error("Measuring failed: " + ex.Message); }
    }

    [RelayCommand] void Cancel() => _cts?.Cancel();

    internal void Apply(CloudScanResult r)
    {
        Providers.ReplaceWith(r.Providers.Select(p => new CloudProviderRow(p)));
        Files.ReplaceWith(r.LargestDownloaded.Select(f => new CloudFileRow(f, S.Env)));
        TotalsText = r.Providers.Count == 0 ? "" : $"{Fmt.Bytes(r.OnDeviceBytes)} on this PC · {Fmt.Bytes(r.OnlineOnlyBytes)} online only";
        StatusText = $"Measured {Fmt.Ago(r.Finished)}" + (S.IsDemo ? " · demo data" : "");
        State = ScreenState.Results;
        OnPropertyChanged(nameof(HasFiles));
        OnPropertyChanged(nameof(NoProviders));
        OnPropertyChanged(nameof(HasProviders));
        S.Badges.Set("cloud", r.OnDeviceBytes > 0 ? Fmt.Bytes(r.OnDeviceBytes) : null);
    }

    [RelayCommand]
    async Task FreeUpAsync(CloudFileRow? row)
    {
        if (row == null || row.Busy) return;
        var dry = S.Settings.DryRun;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? $"Simulate freeing up {row.Name}?" : $"Free up {Fmt.Bytes(row.Size)}?",
            Message = $"{(dry ? "Would free" : "Frees")} {Fmt.Bytes(row.Size)} on this PC. The file stays in {row.Provider} and downloads again when you open it.",
            Notes = dry ? ["Dry run is on, so nothing will change. You get the same report."] :
                row.File.State == CloudFileState.Pinned ? ["The file is set to always stay on this PC; that setting is removed."] : [],
            ConfirmText = dry ? "Run dry run" : "Free up space",
        });
        if (!ok) return;
        row.Busy = true;
        var (_, _, actions) = Services();
        var (success, message) = await Task.Run(() => CloudScanner.FreeUp(actions, row.File, dry));
        row.Busy = false;
        S.Journal.Append(new OperationRecord
        {
            Module = "cloud", Mode = "action", DryRun = dry, Succeeded = success ? 1 : 0, Failed = success ? 0 : 1,
            EstimatedBytes = success ? row.Size : 0, Paths = [row.File.Path], Title = $"Cloud · Free up space · {row.Name}",
            Errors = success ? [] : [new OperationError(row.File.Path, message)],
        });
        // A refusal (e.g. the file has not finished uploading) would be refused for real too: no "Turn off dry run" then.
        if (dry && success) { S.Toasts.Show(message, "Turn off dry run", () => S.Navigation.Go("settings")); return; }
        if (dry) { S.Toasts.Show(message, isError: true); return; }
        S.Toasts.Show(message, isError: !success);
        if (success)
        {
            Files.Remove(row);
            var p = Providers.FirstOrDefault(x => x.Title == row.Provider);
            if (p != null)
            {
                p.Summary.OnDeviceBytes -= row.Size; p.Summary.OnDeviceFiles--;
                p.Summary.OnlineOnlyBytes += row.Size; p.Summary.OnlineOnlyFiles++;
                var i = Providers.IndexOf(p);
                Providers[i] = new CloudProviderRow(p.Summary);
            }
            var on = Providers.Sum(x => x.Summary.OnDeviceBytes);
            var off = Providers.Sum(x => x.Summary.OnlineOnlyBytes);
            TotalsText = $"{Fmt.Bytes(on)} on this PC · {Fmt.Bytes(off)} online only";
            S.Badges.Set("cloud", on > 0 ? Fmt.Bytes(on) : null);
            OnPropertyChanged(nameof(HasFiles));
        }
    }

    [RelayCommand] void Reveal(CloudFileRow? row) { if (row != null) ShellActions.Reveal(row.File.Path); }
    [RelayCommand] void OpenFolder(CloudProviderRow? row) { if (row != null) ShellActions.Open(row.Path); }
}

/// <summary>Demo clouds: a virtual OneDrive and Dropbox, nothing on disk.</summary>
public static class CloudDemo
{
    sealed record Node(string Name, bool Dir, uint Attrs, long Size, List<Node> Children);

    sealed class VirtualFs(Dictionary<string, Node> roots) : IVirtualCloudFileSystem
    {
        public IEnumerable<CloudEntry> List(string directory)
        {
            foreach (var (rootPath, root) in roots)
            {
                if (!PathUtil.IsSameOrInside(directory, rootPath)) continue;
                var node = root;
                var rel = directory.Length > rootPath.Length ? directory[(rootPath.Length + 1)..] : "";
                foreach (var seg in rel.Split('\\', StringSplitOptions.RemoveEmptyEntries))
                    node = node.Children.FirstOrDefault(c => c.Name == seg) ?? throw new DirectoryNotFoundException(directory);
                return node.Children.Select(c => new CloudEntry(Path.Combine(directory, c.Name), c.Dir, c.Attrs | (c.Dir ? CloudAttributes.Directory : 0) | CloudAttributes.ReparsePoint,
                    c.Size, (c.Attrs & (CloudAttributes.RecallOnDataAccess | CloudAttributes.Offline)) != 0 || c.Dir ? 0 : c.Size)).ToList();
            }
            throw new DirectoryNotFoundException(directory);
        }
    }

    sealed class FakeActions : ICloudFileActions
    {
        public string? FreeUp(string path) => null;
        public uint? Attributes(string path) => CloudAttributes.Unpinned;
        public bool? IsInSync(string path) => !path.Contains("Unsynced", StringComparison.OrdinalIgnoreCase);
    }

    public static readonly ICloudFileActions Actions = new FakeActions();

    const long MB = 1_000_000;
    static Node D(string n, params Node[] c) => new(n, true, 0, 0, c.ToList());
    static Node Local(string n, long mb) => new(n, false, 0, mb * MB, []);
    static Node Pinned(string n, long mb) => new(n, false, CloudAttributes.Pinned, mb * MB, []);
    static Node Online(string n, long mb) => new(n, false, CloudAttributes.RecallOnDataAccess | CloudAttributes.Unpinned, mb * MB, []);

    static Dictionary<string, Node> Tree(PathEnvironment env) => new()
    {
        [Path.Combine(env.UserProfile, "OneDrive")] = D("OneDrive",
            D("Documents", Local("Thesis final.docx", 3), Online("Old taxes 2019.pdf", 2), Pinned("Passport scan.pdf", 1)),
            D("Pictures", D("Camera Roll", Local("VID_20260812.mp4", 1450), Local("VID_20260904.mp4", 820), Online("VID_20250101.mp4", 2300)),
                Online("Wedding album.zip", 4200)),
            D("Videos", Local("Screen recording 2026-10-02.mp4", 640), Pinned("Course lecture 1.mkv", 930)),
            D("Backups", Local("Unsynced phone backup.zip", 380)),
            new Node("Shared with me", true, CloudAttributes.RecallOnOpen, 0, [])),
        [Path.Combine(env.UserProfile, "Dropbox")] = D("Dropbox",
            D("Design", Local("Brand kit.fig", 260), Online("Archive 2023.zip", 3100), Local("Promo video master.mov", 2100)),
            D("Music", Online("Stems.zip", 900), Local("Demo mix.wav", 85))),
    };

    public static ICloudRootSource Roots(PathEnvironment env) => new StaticRoots(
    [
        new CloudRoot("OneDrive", "Personal", Path.Combine(env.UserProfile, "OneDrive")),
        new CloudRoot("Dropbox", "Personal", Path.Combine(env.UserProfile, "Dropbox")),
    ]);

    public static ICloudFileSystem FileSystem(PathEnvironment env) => new VirtualFs(Tree(env));

    sealed class StaticRoots(IReadOnlyList<CloudRoot> roots) : ICloudRootSource
    {
        public IReadOnlyList<CloudRoot> Roots() => roots;
    }
}
