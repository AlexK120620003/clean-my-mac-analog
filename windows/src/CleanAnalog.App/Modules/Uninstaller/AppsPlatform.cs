using System.IO;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Startup;
using CleanAnalog.Core.Updates;
using CleanAnalog.Platform.Apps;
using CleanAnalog.Platform.Startup;
using CleanAnalog.Platform.Updates;

namespace CleanAnalog.App.Modules.Uninstaller;

/// <summary>
/// OS access for Uninstaller, Updates, Leftovers and Startup Items: the real registry, Store,
/// shell and tools, or the demo machine's fakes when demo data is on. Rebuilt when demo mode
/// switches, so no module ever reaches the real system in demo mode.
/// </summary>
public sealed class AppsPlatform
{
    static AppsPlatform? _current;
    static readonly object Lock = new();

    public static AppsPlatform Current
    {
        get
        {
            lock (Lock)
            {
                var demo = AppServices.Current.IsDemo;
                if (_current == null || _current.IsDemo != demo || (demo && _current._demoRoot != AppServices.Current.Env.SystemDrive))
                    _current = demo ? CreateDemo() : CreateReal();
                return _current;
            }
        }
    }

    string? _demoRoot;
    public bool IsDemo { get; private init; }
    public required IRegistryReader Registry { get; init; }
    public required IRegistryWriter RegistryWriter { get; init; }
    /// <summary>Key-level edits for trace removal (HKCU only in-process) and Undo.</summary>
    public required IRegistryEditor RegistryEditor { get; init; }
    /// <summary>Every service, for trace scans.</summary>
    public required IServiceCatalog ServiceCatalog { get; init; }
    /// <summary>Runs a setup program for Install and track, and waits for it.</summary>
    public required IUninstallLauncher Installer { get; init; }
    /// <summary>Moves a Program Files install folder to the Recycle Bin with administrator rights. Returns an error or null.</summary>
    public required Func<string, CancellationToken, Task<string?>> RecycleProgramFolder { get; init; }
    /// <summary>%VARS% in registry and service paths.</summary>
    public required Func<string, string> Expand { get; init; }
    public required IStorePackages Store { get; init; }
    public required IShortcutResolver Shortcuts { get; init; }
    public required IUninstallLauncher Uninstaller { get; init; }
    public required ISignatureChecker Signatures { get; init; }
    public required IServiceSource Services { get; init; }
    public required ICommandRunner Commands { get; init; }
    public required IElevatedRunner Elevated { get; init; }
    public required IPackageUpdater Updater { get; init; }
    public required UpdateTools Tools { get; init; }

    static AppsPlatform CreateReal()
    {
        var s = AppServices.Current;
        var reg = new WindowsRegistry();
        return new AppsPlatform
        {
            Registry = reg,
            RegistryWriter = reg,
            RegistryEditor = reg,
            ServiceCatalog = new WmiServiceCatalog(),
            Installer = new WindowsUninstallLauncher(),
            RecycleProgramFolder = async (folder, ct) =>
            {
                try
                {
                    var r = await s.Elevated.RunAsync(PrivilegedCommand.RecycleProgramFolder(folder), ct);
                    return r.ExitCode == 1223 ? "The administrator prompt was cancelled" : r.Ok ? null : $"Could not move it (exit code {r.ExitCode})";
                }
                catch (ArgumentException ex) { return ex.Message; }
            },
            Expand = Environment.ExpandEnvironmentVariables,
            Store = new WindowsStorePackages(),
            Shortcuts = new WindowsShortcutResolver(),
            Uninstaller = new WindowsUninstallLauncher(),
            Signatures = new WindowsSignatureChecker(),
            Services = new WmiServiceSource(),
            Commands = s.Commands,
            Elevated = s.Elevated,
            Updater = new ConsoleUpdater(),
            Tools = RealTools(),
        };
    }

    static UpdateTools RealTools()
    {
        string? choco = null, scoop = null;
        var chocoRoot = Environment.GetEnvironmentVariable("ChocolateyInstall");
        foreach (var c in new[] { chocoRoot, Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "chocolatey") })
        {
            if (string.IsNullOrEmpty(c)) continue;
            var exe = Path.Combine(c, "bin", "choco.exe");
            if (File.Exists(exe)) { choco = exe; break; }
        }
        var scoopRoot = Environment.GetEnvironmentVariable("SCOOP");
        foreach (var c in new[] { scoopRoot, Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "scoop") })
        {
            if (string.IsNullOrEmpty(c)) continue;
            var cmd = Path.Combine(c, "shims", "scoop.cmd");
            if (File.Exists(cmd)) { scoop = cmd; break; }
        }
        var cmdExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
        return new UpdateTools("winget", choco, scoop, cmdExe);
    }

    static AppsPlatform CreateDemo()
    {
        var env = AppServices.Current.Env;
        AppsDemoSeed.EnsureSeeded(env);
        var reg = AppsDemo.BuildRegistry(env);
        var services = new AppsDemo.DemoServices(env);
        var runner = new AppsDemo.DemoRunner(env);
        return new AppsPlatform
        {
            IsDemo = true,
            _demoRoot = env.SystemDrive,
            Registry = reg,
            RegistryWriter = reg,
            RegistryEditor = reg,
            ServiceCatalog = new AppsDemo.DemoServiceCatalog(services),
            Installer = new AppsDemo.DemoInstaller(reg, env),
            RecycleProgramFolder = (folder, ct) => Task.Run(() => AppsDemo.RecycleDemoFolder(folder, env), ct),
            Expand = p => env.Expand(p) ?? p,
            Store = new AppsDemo.DemoStore(),
            Shortcuts = new AppsDemo.DemoShortcuts(),
            Uninstaller = new AppsDemo.DemoUninstaller(reg, env),
            Signatures = new AppsDemo.DemoSignatures(),
            Services = services,
            Commands = runner,
            Elevated = new AppsDemo.DemoElevated(services, reg, runner),
            Updater = new AppsDemo.DemoUpdater(runner),
            Tools = new UpdateTools("winget", "choco", null, "cmd.exe"),
        };
    }
}

/// <summary>Shared toast for removals done outside ReviewViewModel (Uninstaller, Startup Items).</summary>
public static class RemovalToasts
{
    public static void Show(RemoveReport report, Func<Task>? afterUndo = null)
    {
        var S = AppServices.Current;
        var bytes = Fmt.Bytes(report.EstimatedBytes);
        string extra = "";
        if (report.SkippedAdmin.Count > 0) extra += $", {report.SkippedAdmin.Count} skipped (need admin rights)";
        if (report.Failed.Count > 0) extra += $", {report.Failed.Count} could not be removed ({report.Failed[0].Message.TrimEnd('.')})";
        if (report.DryRun)
        {
            S.Toasts.Show($"Dry run: {Fmt.Count(report.Removed.Count, "item")} would go to the Recycle Bin, about {bytes}{extra}. Nothing changed.",
                "Turn off dry run", () => S.Navigation.Go("settings"));
            return;
        }
        var msg = $"Moved {Fmt.Count(report.Removed.Count, "item")} to the Recycle Bin, {bytes}{extra}.";
        if (report.CanUndo)
            S.Toasts.Show(msg, "Undo", () => _ = Undo(report, afterUndo), "Reveal in Recycle Bin", () => S.RecycleBin.Reveal());
        else
            S.Toasts.Show(msg, isError: report.Removed.Count == 0 && report.Failed.Count > 0);
    }

    static async Task Undo(RemoveReport report, Func<Task>? after)
    {
        var S = AppServices.Current;
        var r = await Task.Run(() => S.Remover.Undo(report));
        S.Toasts.Show(r.NotRestored == 0 ? $"Restored {Fmt.Count(r.Restored, "item")}." : $"Restored {r.Restored}, {r.NotRestored} could not be put back.");
        if (after != null) await after();
    }
}
