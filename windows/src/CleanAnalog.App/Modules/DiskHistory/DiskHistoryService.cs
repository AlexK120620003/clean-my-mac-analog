using System.IO;
using System.Windows;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.Core.DiskHistory;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Platform.DiskMap;

namespace CleanAnalog.App.Modules.DiskHistory;

/// <summary>
/// Owns the Disk History store and recorder for the current environment. Samples live in
/// <c>DataDir\diskHistory\samples.jsonl</c> (the demo machine has its own, generated once).
/// </summary>
public sealed class DiskHistoryService
{
    public static DiskHistoryService Shared { get; } = new();
    public const string Id = "diskHistory";
    readonly object _lock = new();
    DiskHistoryRecorder? _recorder;

    DiskHistoryService()
    {
        AppServices.Current.EnvironmentChanged += () => { lock (_lock) _recorder = null; Changed?.Invoke(); };
    }

    /// <summary>Raised (on any thread) when samples were added.</summary>
    public event Action? Changed;

    public DiskHistoryRecorder Recorder
    {
        get
        {
            lock (_lock) return _recorder ??= Create();
        }
    }

    DiskHistoryRecorder Create()
    {
        var s = AppServices.Current;
        var file = Path.Combine(s.ModuleDataDir(Id), "samples.jsonl");
        var store = new JsonlDiskHistoryStore(file);
        IDiskSpace space = new DriveInfoDiskSpace();
        if (s.IsDemo)
        {
            // Demo files from older builds have no second drive, or a C: that differs from the demo drive list: make them again.
            var old = File.Exists(file) ? store.Load() : [];
            if (old.Count == 0 || !old.Any(x => x.Drives != null) || old[^1].Total != Core.Drives.DemoDriveList.SystemTotal)
                store.ReplaceAll(DiskHistoryDemo.Generate(s.Env, DateTimeOffset.Now));
            space = new LastSampleSpace(store);
        }
        var r = new DiskHistoryRecorder(store, space, new WindowsPowerSource(), DiskKit.Walker(s.Env.UserProfile), s.Env,
            () => s.Settings.Exclusions, () => s.Journal.ReadAll())
        {
            BackgroundMode = BackgroundPriority.Set,
            OtherDrives = OtherDriveReadings,
        };
        r.Changed += () => Changed?.Invoke();
        return r;
    }

    /// <summary>Free space of every fixed drive except the system drive, by name ("D:").</summary>
    public static IReadOnlyDictionary<string, DriveReading> OtherDriveReadings() =>
        AppDrives.Fixed(fresh: true).Where(d => !d.IsSystem).ToDictionary(d => d.Name, d => new DriveReading(d.Free, d.Total), StringComparer.OrdinalIgnoreCase);

    /// <summary>Background tick (real machine only).</summary>
    public Task<bool> TickAsync(CancellationToken ct) => AppServices.Current.IsDemo ? Task.FromResult(false) : Recorder.TickAsync(ct);

    /// <summary>"Check folders now". On the demo machine it repeats the last check instead of walking.</summary>
    public async Task CheckFoldersAsync(IProgress<DiskWalkProgress>? progress, CancellationToken ct)
    {
        var r = Recorder;
        if (AppServices.Current.IsDemo)
        {
            await Task.Delay(1200, ct);
            var samples = r.Store.Load();
            if (samples.LastOrDefault(x => x.HasFolders) is { } last)
                r.Store.Append(last with { Date = DateTimeOffset.Now, Source = "manual", Estimated = null });
            Changed?.Invoke();
            return;
        }
        await r.CheckFoldersAsync("manual", progress, ct);
    }

    /// <summary>A Space Map scan of the user folder or system drive counts as a folder check.</summary>
    public void RecordTree(DiskTree tree)
    {
        if (AppServices.Current.IsDemo) return;
        Recorder.RecordTree(tree);
    }

    /// <summary>Demo: free space as the last stored sample says.</summary>
    sealed class LastSampleSpace(IDiskHistoryStore store) : IDiskSpace
    {
        public (long Free, long Total)? Query(string path) =>
            store.Load().LastOrDefault() is { } s ? (s.Free, s.Total) : null;
    }
}

/// <summary>
/// Starts the Disk History sampler: a free-space reading about every hour and a low-priority folder
/// check about once a day (rules in <see cref="DiskHistoryPolicy"/>). Off on the demo machine.
/// </summary>
public sealed class DiskHistoryStartup : IStartupHook
{
    public int Order => 50;
    static Timer? _timer;
    static int _busy;

    public void OnStartup(StartupEventArgs e)
    {
        if (AppServices.Current.IsDemo) return;
        _timer = new Timer(_ => Tick(), null, TimeSpan.FromMinutes(2), TimeSpan.FromMinutes(10));
        Application.Current.Exit += (_, _) => _timer?.Dispose();
    }

    static async void Tick()
    {
        if (Interlocked.Exchange(ref _busy, 1) == 1) return;
        try { await DiskHistoryService.Shared.TickAsync(CancellationToken.None); }
        catch (Exception ex) { System.Diagnostics.Debug.WriteLine(ex); }
        finally { Interlocked.Exchange(ref _busy, 0); }
    }
}
