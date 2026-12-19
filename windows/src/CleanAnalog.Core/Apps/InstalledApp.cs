using System.Globalization;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Apps;

/// <summary>How a program got onto this PC (the Mac app's App Store / Homebrew / Direct / Apple).</summary>
public enum AppSource
{
    /// <summary>A setup program (EXE installer) registered in the Uninstall keys.</summary>
    Installer,
    /// <summary>Windows Installer package (the key is its ProductCode).</summary>
    Msi,
    /// <summary>Microsoft Store / MSIX package.</summary>
    Store,
    /// <summary>Part of Windows or a shared Microsoft component.</summary>
    System,
}

/// <summary>One installed program: an Uninstall registry entry or a Store package.</summary>
public sealed record InstalledApp
{
    /// <summary>Stable id: "HKLM64\{key}", "HKCU\{key}" or "store\{family name}".</summary>
    public required string Id { get; init; }
    public required string Name { get; init; }
    public string? Version { get; init; }
    public string? Publisher { get; init; }
    public string? InstallLocation { get; init; }
    public DateTimeOffset? InstallDate { get; init; }
    /// <summary>EstimatedSize from the registry (KB × 1024), 0 if unknown.</summary>
    public long EstimatedBytes { get; init; }
    public string? UninstallString { get; init; }
    public string? QuietUninstallString { get; init; }
    public string? DisplayIcon { get; init; }
    public string? ProductCode { get; init; }
    public AppSource Source { get; init; }
    /// <summary>Registry location of the entry ("HKLM\SOFTWARE\...\Uninstall\{key}"), null for Store apps.</summary>
    public string? RegistryKey { get; init; }
    public RegHive? Hive { get; init; }
    public RegView? View { get; init; }
    public string? KeyName { get; init; }
    public string? PackageFamilyName { get; init; }
    public string? PackageFullName { get; init; }
    /// <summary>Set when CleanAnalog will not uninstall it (part of Windows, no uninstaller).</summary>
    public string? ProtectedReason { get; init; }
    /// <summary>Shown above the Uninstall button (shared runtimes, drivers).</summary>
    public string? Warning { get; init; }
    /// <summary>Installed for the current user only (HKCU or a Store package).</summary>
    public bool PerUser => Hive == RegHive.CurrentUser || Source == AppSource.Store;
    public bool IsProtected => ProtectedReason != null;

    public string SourceLabel => Source switch
    {
        AppSource.Store => "Microsoft Store",
        AppSource.Msi => "Windows Installer",
        AppSource.System => "Windows",
        _ => "Installer",
    };

    /// <summary>The main program file, when the entry points at one (DisplayIcon or install folder).</summary>
    public string? MainExecutable
    {
        get
        {
            if (DisplayIcon is { Length: > 0 } icon)
            {
                var (p, _) = CommandLine.SplitIcon(icon);
                if (p.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) && !Path.GetFileName(p).StartsWith("unins", StringComparison.OrdinalIgnoreCase)
                    && !CommandLine.IsMsiExec(p))
                    return p;
            }
            return null;
        }
    }
}

/// <summary>Turns Uninstall registry values into an <see cref="InstalledApp"/>, or null for entries Windows hides too.</summary>
public static class UninstallEntryParser
{
    public const string UninstallPath = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";

    static readonly string[] HiddenReleaseTypes = ["Update", "Hotfix", "Security Update", "Service Pack", "Update Rollup"];

    public static InstalledApp? Parse(string keyName, IReadOnlyDictionary<string, object?> v, RegHive hive, RegView view)
    {
        var name = v.Str("DisplayName")?.Trim();
        if (string.IsNullOrEmpty(name)) return null;
        if (v.Num("SystemComponent") == 1) return null;
        if (!string.IsNullOrEmpty(v.Str("ParentKeyName"))) return null;
        var releaseType = v.Str("ReleaseType");
        if (releaseType != null && HiddenReleaseTypes.Any(t => t.Equals(releaseType, StringComparison.OrdinalIgnoreCase))) return null;
        if (keyName.StartsWith("KB", StringComparison.OrdinalIgnoreCase) && keyName.Length > 2 && char.IsDigit(keyName[2])) return null;

        var uninstall = NullIfEmpty(v.Str("UninstallString"));
        var quiet = NullIfEmpty(v.Str("QuietUninstallString"));
        bool msi = v.Num("WindowsInstaller") == 1
                   || (CommandLine.IsGuid(keyName) && uninstall != null && CommandLine.Split(uninstall) is { } sp && CommandLine.IsMsiExec(sp.FileName));
        var productCode = msi ? (CommandLine.IsGuid(keyName) ? keyName.ToUpperInvariant() : CommandLine.FindGuid(uninstall)) : null;

        var hiveTag = hive == RegHive.CurrentUser ? "HKCU" : view == RegView.Registry32 ? "HKLM32" : "HKLM64";
        var regRoot = hive == RegHive.CurrentUser ? @"HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall"
            : view == RegView.Registry32 ? @"HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall" : @"HKLM\" + UninstallPath;

        var app = new InstalledApp
        {
            Id = hiveTag + "\\" + keyName,
            Name = name,
            Version = NullIfEmpty(v.Str("DisplayVersion")?.Trim()),
            Publisher = NullIfEmpty(v.Str("Publisher")?.Trim()),
            InstallLocation = CleanFolder(v.Str("InstallLocation")),
            InstallDate = ParseDate(v.Str("InstallDate")),
            EstimatedBytes = Math.Max(0, (v.Num("EstimatedSize") ?? 0) * 1024),
            UninstallString = uninstall,
            QuietUninstallString = quiet,
            DisplayIcon = NullIfEmpty(v.Str("DisplayIcon")?.Trim()),
            ProductCode = productCode,
            Source = msi ? AppSource.Msi : AppSource.Installer,
            RegistryKey = regRoot + "\\" + keyName,
            Hive = hive,
            View = view,
            KeyName = keyName,
        };
        var noRemove = v.Num("NoRemove") == 1;
        return AppProtection.Apply(app, noRemove);
    }

    public static DateTimeOffset? ParseDate(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        s = s.Trim();
        string[] formats = ["yyyyMMdd", "yyyy-MM-dd", "M/d/yyyy", "d.M.yyyy", "dd.MM.yyyy", "yyyy/MM/dd"];
        if (DateTime.TryParseExact(s, formats, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var d) && d.Year > 1990)
            return new DateTimeOffset(d);
        return null;
    }

    static string? NullIfEmpty(string? s) => string.IsNullOrWhiteSpace(s) ? null : s;

    public static string? CleanFolder(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        var p = s.Trim().Trim('"').Trim();
        if (p.Length > 3) p = p.TrimEnd('\\', '/');
        return Path.IsPathFullyQualified(p) ? p : null;
    }
}

/// <summary>What CleanAnalog refuses to uninstall, and what it warns about.</summary>
public static class AppProtection
{
    static readonly string[] ProtectedExact =
    [
        "Microsoft Edge", "Microsoft Edge Update", "Microsoft Edge WebView2 Runtime", "Microsoft Update Health Tools",
        "Windows PC Health Check",
    ];
    static readonly string[] ProtectedPrefixes = ["Update for Windows", "Security Update for Windows", "Windows Malicious Software Removal Tool"];
    static readonly string[] SharedMarkers =
    [
        "Redistributable", "Visual C++", ".NET Runtime", "Desktop Runtime", "ASP.NET Core", ".NET Framework", "Windows Desktop Runtime",
        "DirectX", "Windows Driver Package", "Windows SDK", "Windows Software Development Kit", "Runtime", "Driver",
    ];

    public static bool IsMicrosoft(string? publisher) =>
        publisher != null && publisher.Contains("Microsoft", StringComparison.OrdinalIgnoreCase);

    public static InstalledApp Apply(InstalledApp app, bool noRemove = false)
    {
        var name = app.Name;
        var ms = IsMicrosoft(app.Publisher);
        if (ms && (ProtectedExact.Any(p => p.Equals(name, StringComparison.OrdinalIgnoreCase))
                   || ProtectedPrefixes.Any(p => name.StartsWith(p, StringComparison.OrdinalIgnoreCase))))
            return app with { Source = AppSource.System, ProtectedReason = "Part of Windows. Windows keeps it up to date and other programs rely on it." };
        if (noRemove)
            return app with { ProtectedReason = "Its installer does not allow removal here. Use Settings > Apps." };
        if (app.UninstallString == null && app.QuietUninstallString == null && app.ProductCode == null)
            return app with { ProtectedReason = "It has no uninstaller registered. Remove it with its own setup program." };
        if (SharedMarkers.Any(m => name.Contains(m, StringComparison.OrdinalIgnoreCase)))
            return app with
            {
                Source = ms ? AppSource.System : app.Source,
                Warning = "A shared component. Other programs may stop working without it.",
            };
        return app;
    }
}

/// <summary>An MSIX / Store package as the package manager reports it.</summary>
public sealed record StorePackage(
    string Name,
    string FamilyName,
    string FullName,
    string DisplayName,
    string? Publisher,
    string? Version,
    string? InstalledLocation,
    DateTimeOffset? InstalledDate,
    bool IsFramework,
    bool IsResource,
    bool IsSystem,
    bool NonRemovable);

/// <summary>Lists Store packages for the current user. Throws when the list cannot be read.</summary>
public interface IStorePackages
{
    IReadOnlyList<StorePackage> List();
}

/// <summary>Reads both Uninstall views of HKLM, HKCU, and the Store packages.</summary>
public sealed class AppInventory(IRegistryReader registry, IStorePackages? store)
{
    public sealed record Result(IReadOnlyList<InstalledApp> Apps, IReadOnlyList<StorePackage>? Packages, string? StoreProblem);

    public Result Read(CancellationToken ct = default)
    {
        var apps = new List<InstalledApp>();
        foreach (var (hive, view) in new[] { (RegHive.LocalMachine, RegView.Registry64), (RegHive.LocalMachine, RegView.Registry32), (RegHive.CurrentUser, RegView.Default) })
        {
            ct.ThrowIfCancellationRequested();
            var path = hive == RegHive.CurrentUser ? @"Software\Microsoft\Windows\CurrentVersion\Uninstall" : UninstallEntryParser.UninstallPath;
            foreach (var key in registry.SubKeyNames(hive, path, view) ?? [])
            {
                var values = registry.Values(hive, path + "\\" + key, view);
                if (values == null) continue;
                var app = UninstallEntryParser.Parse(key, values, hive, view);
                if (app != null) apps.Add(app);
            }
        }
        // The same product registered in both views (rare) shows once.
        apps = apps.GroupBy(a => (a.Name.ToLowerInvariant(), a.Version, a.InstallLocation?.ToLowerInvariant(), a.Hive))
            .Select(g => g.First()).ToList();

        IReadOnlyList<StorePackage>? packages = null;
        string? problem = null;
        if (store != null)
        {
            try
            {
                packages = store.List();
                foreach (var p in packages)
                {
                    if (p.IsFramework || p.IsResource || string.IsNullOrWhiteSpace(p.DisplayName)) continue;
                    if (p.DisplayName.StartsWith("ms-resource:", StringComparison.OrdinalIgnoreCase)) continue;
                    var app = new InstalledApp
                    {
                        Id = "store\\" + p.FamilyName,
                        Name = p.DisplayName,
                        Version = p.Version,
                        Publisher = p.Publisher,
                        InstallLocation = p.InstalledLocation,
                        InstallDate = p.InstalledDate,
                        Source = AppSource.Store,
                        PackageFamilyName = p.FamilyName,
                        PackageFullName = p.FullName,
                        ProtectedReason = p.IsSystem ? "Part of Windows. Store system apps are managed by Windows."
                            : p.NonRemovable ? "Windows does not allow removing this package."
                            : "Store apps are removed in Settings > Apps. CleanAnalog lists them read-only.",
                    };
                    if (p.IsSystem) app = app with { Source = AppSource.System };
                    apps.Add(app);
                }
            }
            catch (Exception ex) { problem = ex.Message; }
        }
        return new Result(apps, packages, problem);
    }
}

/// <summary>What exactly runs when the user uninstalls a program.</summary>
public static class UninstallCommandBuilder
{
    /// <summary>
    /// The program's own uninstaller: UninstallString (interactive, the user sees it), falling
    /// back to QuietUninstallString. MSI entries go through msiexec /x with the product code.
    /// </summary>
    public static CommandParts? For(InstalledApp app, PathEnvironment env)
    {
        if (app.IsProtected || app.Source == AppSource.Store) return null;
        var msiexec = Path.Combine(env.Windows, "System32", "msiexec.exe");
        if (app.Source == AppSource.Msi && app.ProductCode != null)
            return new CommandParts(msiexec, "/x " + app.ProductCode);
        var cmd = CommandLine.Split(app.UninstallString ?? app.QuietUninstallString);
        if (cmd == null) return null;
        if (CommandLine.IsMsiExec(cmd.FileName))
        {
            var guid = CommandLine.FindGuid(cmd.Arguments);
            return guid == null ? null : new CommandParts(msiexec, "/x " + guid);
        }
        if (!Path.IsPathFullyQualified(cmd.FileName)) return null;
        return cmd;
    }
}
