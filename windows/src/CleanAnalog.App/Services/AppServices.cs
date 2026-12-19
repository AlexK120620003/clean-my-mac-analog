using System.IO;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Rules;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Settings;
using CleanAnalog.Platform.FileSystem;
using CleanAnalog.Platform.Services;

namespace CleanAnalog.App.Services;

/// <summary>
/// The app's environment: one place that wires Core interfaces to Windows implementations,
/// or to the demo sandbox when Settings > Advanced > Demo data is on. Modules read everything
/// from <see cref="Current"/>.
/// </summary>
public sealed class AppServices
{
    public static AppServices Current { get; private set; } = null!;

    public SettingsStore SettingsStore { get; }
    /// <summary>
    /// The one live settings object. It is never replaced: reloads copy into it. Read values when you
    /// need them (do not keep copies) and refresh computed text on <see cref="SettingsChanged"/>.
    /// </summary>
    public AppSettings Settings { get; }
    /// <summary>
    /// Raised on the UI thread after any setting changes: a change in Settings, <see cref="SaveSettings"/>
    /// anywhere, or another CleanAnalog process saving settings.json. Modules raise PropertyChanged for
    /// whatever they show that depends on settings.
    /// </summary>
    public event Action? SettingsChanged;
    /// <summary>Raised after demo mode switches and services are rebuilt. Modules should drop results.</summary>
    public event Action? EnvironmentChanged;

    public PathEnvironment Env { get; private set; } = null!;
    public OperationJournal Journal { get; private set; } = null!;
    public SafeRemover Remover { get; private set; } = null!;
    public IRecycleBin RecycleBin { get; private set; } = null!;
    public IRecycleBinEmptier BinEmptier { get; }
    /// <summary>Size on disk. Demo files are sparse, so demo mode counts their logical size instead.</summary>
    public IAllocatedSize Alloc { get; private set; } = null!;
    public DirectorySizer Sizer { get; private set; } = null!;
    public IProcessNames Processes { get; }
    public ICommandRunner Commands { get; }
    public IElevatedRunner Elevated { get; }
    public RuleSet Rules { get; }
    public IVolumeInfo Volume { get; }

    public ToastService Toasts { get; } = new();
    public DialogService Dialogs { get; } = new();
    public NavigationService Navigation { get; } = new();
    public BadgeStore Badges { get; } = new();

    /// <summary>%LOCALAPPDATA%\CleanAnalog (real, even in demo mode).</summary>
    public string DataDir { get; }
    public bool IsDemo => Env.IsDemo;

    /// <summary>A fresh policy with the current exclusions.</summary>
    public SafetyPolicy Policy => new(Env, Settings.Exclusions);

    /// <summary>True when started with --demo: demo data, and settings are never written to disk.</summary>
    public bool SessionOnly { get; }

    readonly SettingsFileWatcher? _settingsWatcher;

    public AppServices(bool demoSession = false)
    {
        Current = this;
        SessionOnly = demoSession;
        var real = PlatformPaths.Real();
        DataDir = Path.Combine(real.LocalAppData, "CleanAnalog");
        SettingsStore = new SettingsStore(SettingsStore.DefaultPath(real.RoamingAppData));
        Settings = SettingsStore.Load();
        if (demoSession) Settings.DemoData = true;
        var bin = new WindowsRecycleBin();
        BinEmptier = bin;
        Processes = new WindowsProcessNames();
        Commands = new CommandRunner();
        Elevated = new ElevatedRunner();
        Volume = new WindowsVolumeInfo();
        Rules = RuleSet.LoadBuiltIn();
        BuildEnvironment(real, bin);
        // Another CleanAnalog process (a scheduled cleanup run, an older copy) may save settings.json:
        // pick that up instead of overwriting it later. --demo sessions never read or write the file again.
        if (!demoSession) _settingsWatcher = new SettingsFileWatcher(SettingsStore.FilePath, () => Ui.Post(ReloadSettings));
    }

    void BuildEnvironment(PathEnvironment real, WindowsRecycleBin realBin)
    {
        Alloc = Settings.DemoData ? new RoundedAllocatedSize() : new WindowsAllocatedSize();
        Sizer = new DirectorySizer(Alloc);
        if (Settings.DemoData)
        {
            var root = Path.Combine(DataDir, "Demo");
            Env = PathEnvironment.Demo(Path.Combine(root, "machine"));
            DemoSeeder.EnsureSeeded(Env);
            RecycleBin = new FolderRecycleBin(Path.Combine(root, "RecycleBin"));
            Journal = new OperationJournal(Path.Combine(root, "operations.jsonl"));
        }
        else
        {
            Env = real;
            RecycleBin = realBin;
            Journal = new OperationJournal(OperationJournal.DefaultPath(real.LocalAppData));
        }
        Remover = new SafeRemover(RecycleBin, new FileDeleter(), Volume, Journal, () => Policy);
    }

    /// <summary>Saves the settings (not in a --demo session) and raises <see cref="SettingsChanged"/>.</summary>
    public void SaveSettings()
    {
        if (!SessionOnly) SettingsStore.Save(Settings);
        NotifySettingsChanged();
    }

    /// <summary>Raises <see cref="SettingsChanged"/> on the UI thread. Every handler runs even if one fails.</summary>
    public void NotifySettingsChanged()
    {
        var d = System.Windows.Application.Current?.Dispatcher;
        if (d != null && !d.CheckAccess()) { d.BeginInvoke(NotifySettingsChanged); return; }
        foreach (var h in SettingsChanged?.GetInvocationList() ?? [])
        {
            try { ((Action)h)(); }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine("[settings] " + ex); }
        }
    }

    /// <summary>Applies what another process saved to settings.json. Call on the UI thread.</summary>
    public void ReloadSettings()
    {
        if (SessionOnly) return;
        var demo = Settings.DemoData;
        bool changed;
        try { changed = SettingsStore.Reload(Settings); }
        catch (Exception ex) { System.Diagnostics.Debug.WriteLine("[settings] reload: " + ex); return; }
        if (!changed) return;
        if (demo != Settings.DemoData) RebuildEnvironment();
        NotifySettingsChanged();
    }

    /// <summary>Switches demo mode on or off and rebuilds the environment.</summary>
    public void SetDemo(bool on)
    {
        if (Settings.DemoData == on) return;
        Settings.DemoData = on;
        if (!SessionOnly) SettingsStore.Save(Settings);
        RebuildEnvironment();
        NotifySettingsChanged();
    }

    void RebuildEnvironment()
    {
        BuildEnvironment(PlatformPaths.Real(), (WindowsRecycleBin)BinEmptier);
        Badges.Clear();
        EnvironmentChanged?.Invoke();
    }

    /// <summary>Module scratch state that survives restarts (last visit, last run...).</summary>
    public string? GetState(string key) => Settings.ModuleState.TryGetValue(key, out var v) ? v : null;

    public void SetState(string key, string? value)
    {
        if (value == null) Settings.ModuleState.Remove(key); else Settings.ModuleState[key] = value;
        // A save that merged in another process's changes is a settings change too.
        if (!SessionOnly && SettingsStore.Save(Settings)) NotifySettingsChanged();
    }

    /// <summary>Per-module data folder under %LOCALAPPDATA%\CleanAnalog (or the demo folder).</summary>
    public string ModuleDataDir(string moduleId)
    {
        var dir = IsDemo ? Path.Combine(DataDir, "Demo", "data", moduleId) : Path.Combine(DataDir, moduleId);
        Directory.CreateDirectory(dir);
        return dir;
    }
}
