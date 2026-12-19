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
    public AppSettings Settings { get; private set; }
    /// <summary>Raised after <see cref="SaveSettings"/>.</summary>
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

    public void SaveSettings()
    {
        if (!SessionOnly) SettingsStore.Save(Settings);
        SettingsChanged?.Invoke();
    }

    /// <summary>Switches demo mode on or off and rebuilds the environment.</summary>
    public void SetDemo(bool on)
    {
        if (Settings.DemoData == on) return;
        Settings.DemoData = on;
        SaveSettings();
        BuildEnvironment(PlatformPaths.Real(), (WindowsRecycleBin)BinEmptier);
        Badges.Clear();
        EnvironmentChanged?.Invoke();
    }

    /// <summary>Module scratch state that survives restarts (last visit, last run...).</summary>
    public string? GetState(string key) => Settings.ModuleState.TryGetValue(key, out var v) ? v : null;

    public void SetState(string key, string? value)
    {
        if (value == null) Settings.ModuleState.Remove(key); else Settings.ModuleState[key] = value;
        if (!SessionOnly) SettingsStore.Save(Settings);
    }

    /// <summary>Per-module data folder under %LOCALAPPDATA%\CleanAnalog (or the demo folder).</summary>
    public string ModuleDataDir(string moduleId)
    {
        var dir = IsDemo ? Path.Combine(DataDir, "Demo", "data", moduleId) : Path.Combine(DataDir, moduleId);
        Directory.CreateDirectory(dir);
        return dir;
    }
}
