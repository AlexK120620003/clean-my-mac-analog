using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Apps;

public enum ForcedReason
{
    /// <summary>The registered uninstaller file is gone.</summary>
    UninstallerMissing,
    /// <summary>The entry registers no uninstaller at all.</summary>
    NoUninstaller,
    /// <summary>The uninstaller ran but the program is still listed.</summary>
    UninstallerFailed,
    /// <summary>The user chose it for a program whose uninstaller works.</summary>
    UserChoice,
}

/// <summary>What Forced removal will do, shown before it scans.</summary>
public sealed record ForcedUninstallPlan(
    InstalledApp App,
    bool Allowed,
    string? Refusal,
    ForcedReason Reason,
    string? Folder,
    bool RunsUninstaller,
    IReadOnlyList<string> Steps,
    IReadOnlyList<string> Warnings);

/// <summary>
/// Forced removal: for programs whose uninstaller is missing or broken. It never runs an
/// uninstaller; it scans for every trace (install folder, data, registry, services, tasks,
/// firewall rules, the stale Installed apps entry) and lets the user review them.
/// </summary>
public static class ForcedUninstall
{
    public static ForcedUninstallPlan Plan(InstalledApp app, PathEnvironment env, Func<string, bool?> fileExists, bool uninstallerFailed = false)
    {
        var warnings = new List<string>();
        string? refusal = null;
        // Texts are shown as they are, so they are translated here; ProtectedReason and Warning stay English on the app (compared).
        if (app.Source == AppSource.Store) refusal = L.T("Store apps are removed in Settings > Apps.");
        else if (app.Source == AppSource.System || AppProtection.IsMicrosoft(app.Publisher) && app.Warning != null)
            refusal = L.T("Part of Windows or a shared component. Forced removal could break Windows or other programs.");
        else if (app.ProtectedReason != null && app.ProtectedReason.StartsWith("Part of Windows", StringComparison.Ordinal)) refusal = L.T(app.ProtectedReason);
        else if (app.Warning != null) warnings.Add(L.T(app.Warning));

        var cmd = UninstallCommandBuilder.For(app with { ProtectedReason = null }, env);
        ForcedReason reason;
        if (uninstallerFailed) reason = ForcedReason.UninstallerFailed;
        else if (app.UninstallString == null && app.QuietUninstallString == null && app.ProductCode == null) reason = ForcedReason.NoUninstaller;
        else if (cmd != null && !CommandLine.IsMsiExec(cmd.FileName) && fileExists(cmd.FileName) == false) reason = ForcedReason.UninstallerMissing;
        else reason = ForcedReason.UserChoice;

        if (reason == ForcedReason.UserChoice)
            warnings.Add(L.T("Its uninstaller still works. The uninstaller can undo things a scan cannot find, such as drivers. Use Uninstall first if you can."));
        if (app.Source == AppSource.Msi)
            warnings.Add(L.T("Windows Installer still keeps its own record of this package. Settings > Apps may offer a repair or removal later."));

        var folder = AppFolder.Of(app, env);
        if (folder == null) warnings.Add(L.T("Its install folder is unknown, so the scan relies on names. Check every item."));

        var steps = new List<string>
        {
            L.T("Does not run any uninstaller."),
            folder != null ? L.F("Looks in its install folder ({0}), AppData, ProgramData, the Start menu and desktop.", env.Pretty(folder)) : L.T("Looks in AppData, ProgramData, the Start menu and desktop."),
            L.T("Looks for its registry keys, file types, menu commands, services, scheduled tasks and firewall rules."),
            L.T("Includes its entry in Installed apps."),
            L.T("Shows everything for review. Registry keys are backed up to .reg files; files go to the Recycle Bin."),
        };
        return new ForcedUninstallPlan(app, refusal == null, refusal, reason, folder, false, steps, warnings);
    }

    public static string Describe(ForcedReason r) => L.T(r switch
    {
        ForcedReason.UninstallerMissing => "Its uninstaller is missing.",
        ForcedReason.NoUninstaller => "It has no uninstaller.",
        ForcedReason.UninstallerFailed => "Its uninstaller did not remove it.",
        _ => "Removes it without its uninstaller.",
    });
}
