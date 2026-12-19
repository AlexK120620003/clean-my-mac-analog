using System.IO.Compression;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Downloads;

public static class DownloadKinds
{
    public const string Download = "download";
    public const string Installer = "installer";
    public const string Mail = "mail";
}

public sealed record DownloadsScanResult(ScanResult Result, bool DownloadsUnreadable, IReadOnlyList<string> MailRoots)
{
    public IEnumerable<ScanItem> Installers => Result.Items.Where(i => i.CategoryId == DownloadKinds.Installer);
}

/// <summary>
/// Reads the Downloads folder (top level: every file or folder you downloaded is one row), the
/// installers among them, and temporary copies of mail attachments. Read-only. Nothing is
/// pre-selected: these are the user's own files.
/// </summary>
public sealed class DownloadsScanner
{
    readonly PathEnvironment _env;
    readonly IZoneIdentifierReader _zones;
    readonly IInstalledPrograms _programs;
    readonly DirectorySizer _sizer;
    readonly Func<DateTime> _now;

    public const string ModuleId = "downloads";

    public DownloadsScanner(PathEnvironment env, IZoneIdentifierReader zones, IInstalledPrograms programs, DirectorySizer sizer, Func<DateTime>? now = null)
    {
        _env = env; _zones = zones; _programs = programs; _sizer = sizer; _now = now ?? (() => DateTime.UtcNow);
    }

    /// <summary>Downloads in progress (Chrome, Edge, Firefox) and system files are skipped.</summary>
    public static bool IsSkipped(string name, FileAttributes attrs)
    {
        if (name.StartsWith('.') || name.StartsWith("~$")) return true;
        if ((attrs & (FileAttributes.Hidden | FileAttributes.System)) != 0) return true;
        var lower = name.ToLowerInvariant();
        if (lower is "desktop.ini" or "thumbs.db") return true;
        return lower.EndsWith(".crdownload") || lower.EndsWith(".part") || lower.EndsWith(".partial") || lower.EndsWith(".download") ||
               lower.EndsWith(".tmp") && lower.StartsWith("unconfirmed");
    }

    /// <summary>Places where mail apps keep temporary copies of attachments you opened.</summary>
    public IReadOnlyList<(string Root, string App)> MailRoots() =>
    [
        (Path.Combine(_env.LocalAppData, "Microsoft", "Windows", "INetCache", "Content.Outlook"), "Outlook"),
        (Path.Combine(_env.LocalAppData, "Microsoft", "Olk", "Attachments"), "New Outlook"),
    ];

    public DownloadsScanResult Scan(IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var started = DateTimeOffset.Now;
        var items = new List<ScanItem>();
        var inaccessible = new List<string>();
        bool unreadable = false;
        var programs = _programs.List();

        List<FileSystemInfo> children = [];
        try
        {
            if (Directory.Exists(_env.Downloads)) children = new DirectoryInfo(_env.Downloads).EnumerateFileSystemInfos().ToList();
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { unreadable = true; inaccessible.Add(_env.Downloads); }

        long bytes = 0;
        for (int i = 0; i < children.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            var e = children[i];
            if (IsSkipped(e.Name, e.Attributes)) continue;
            if ((e.Attributes & FileAttributes.ReparsePoint) != 0) continue;
            progress?.Report(new ScanProgress(e.FullName, items.Count, bytes, (double)i / Math.Max(1, children.Count), L.T("Downloads")));
            var item = Entry(e, programs, ct);
            if (item == null) continue;
            items.Add(item);
            bytes += item.SizeBytes;
        }

        var mailRoots = new List<string>();
        foreach (var (root, app) in MailRoots())
        {
            ct.ThrowIfCancellationRequested();
            if (!Directory.Exists(root)) continue;
            mailRoots.Add(root);
            IEnumerable<FileInfo> files;
            try { files = new DirectoryInfo(root).EnumerateFiles("*", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.System }).ToList(); }
            catch (Exception ex) when (ex is UnauthorizedAccessException or IOException) { inaccessible.Add(root); continue; }
            foreach (var f in files)
            {
                ct.ThrowIfCancellationRequested();
                if (f.Name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) continue;
                var size = _sizer.Measure(f.FullName, ct).Bytes;
                if (size <= 0) continue;
                var item = new ScanItem
                {
                    Path = f.FullName,
                    SizeBytes = size,
                    ModuleId = ModuleId,
                    CategoryId = DownloadKinds.Mail,
                    Risk = Risk.Safe,
                    SelectedByDefault = false,
                    Reason = L.F("Copy {0} made when you opened the attachment. The original stays in the message.", app),
                    LastUsed = Utc(f.LastWriteTimeUtc),
                    ModifiedAtScan = Utc(f.LastWriteTimeUtc),
                    Root = root,
                    Detail = app,
                    Tag = app,
                }.Normalized();
                items.Add(item);
                bytes += size;
            }
        }

        items.Sort((a, b) => b.SizeBytes.CompareTo(a.SizeBytes));
        return new DownloadsScanResult(new ScanResult(items, started, DateTimeOffset.Now, inaccessible), unreadable, mailRoots);
    }

    ScanItem? Entry(FileSystemInfo e, IReadOnlyList<InstalledProgram> programs, CancellationToken ct)
    {
        bool isDir = e is DirectoryInfo;
        long size;
        try { size = _sizer.Measure(e.FullName, ct).Bytes; } catch { size = 0; }
        if (size <= 0 && !isDir) size = 0;

        bool isInstaller = !isDir && InstallerMatcher.IsInstallerExtension(e.Name);
        if (!isDir && !isInstaller && e.Name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) isInstaller = ZipIsInstaller(e.FullName);
        var program = isInstaller ? InstallerMatcher.Match(e.Name, programs) : null;

        var zone = isDir ? null : SafeRead(e.FullName);
        var host = zone == null ? null : DownloadSource.Host(zone.WhereFroms);
        var savedBy = host == null ? zone?.SavingApp : null;
        var source = host ?? savedBy;
        var date = Utc(e is FileInfo fi ? Max(fi.LastWriteTimeUtc, fi.CreationTimeUtc) : e.LastWriteTimeUtc);

        // An installer newer than what is installed is the update the user has not run yet: never Safe.
        var age = program != null ? InstallerMatcher.CompareToInstalled(e.Name, program.Version) : InstallerVersion.NoVersion;
        bool safe = program != null && age is InstallerVersion.NoVersion or InstallerVersion.Same or InstallerVersion.Older;
        // Whole sentences per case (no glued pieces), so a translation can reorder them.
        var iv = program?.Version;

        string reason;
        if (program != null && age == InstallerVersion.Newer)
            reason = iv != null
                ? L.F("Installer for a newer {0} than the installed {1}. Keep it if you still plan to update.", program.Name, iv)
                : L.F("Installer for a newer {0} than the installed version. Keep it if you still plan to update.", program.Name);
        else if (program != null && age == InstallerVersion.Unknown)
            reason = iv != null
                ? L.F("Installer for {0}, which is installed, but its version could not be compared with the installed {1}. Check before removing it.", program.Name, iv)
                : L.F("Installer for {0}, which is installed, but its version could not be compared with the installed version. Check before removing it.", program.Name);
        else if (program != null)
            reason = L.F("Installer for {0}, which is already installed. You can download it again if needed.", program.Name);
        else if (isInstaller)
            reason = L.T("Installer for a program that is not installed. Keep it if you still plan to install it.");
        else
            reason = host != null ? L.F("Downloaded from {0}.", host) : savedBy != null ? L.F("Saved by {0}.", savedBy) : L.T("In your Downloads folder.");

        string? detail;
        if (isInstaller)
            detail = (program == null ? L.T("Not installed")
                      : age == InstallerVersion.Newer ? L.F("Newer than installed {0}", program.Version)
                      : age == InstallerVersion.Unknown ? (iv != null ? L.F("Version not compared with the installed {0}", iv) : L.T("Version not compared with the installed version"))
                      : L.F("Already installed: {0}", program.Name + (program.Version is { } v ? " " + v : ""))) +
                     (source != null ? " · " + L.F("from {0}", source) : "");
        else detail = zone?.ZoneId is 3 or 4 && source == null ? L.T("From the internet") : null;

        return new ScanItem
        {
            Path = e.FullName,
            SizeBytes = size,
            IsDirectory = isDir,
            ModuleId = ModuleId,
            CategoryId = isInstaller ? DownloadKinds.Installer : DownloadKinds.Download,
            Risk = safe ? Risk.Safe : Risk.Review,
            SelectedByDefault = false,
            Reason = reason,
            LastUsed = date,
            ModifiedAtScan = isDir ? null : Utc(e.LastWriteTimeUtc),
            Detail = detail,
            Tag = safe ? "installed" : program != null && age == InstallerVersion.Newer ? "newer" : null,
        }.Normalized();
    }

    ZoneIdentifier? SafeRead(string path)
    {
        try { return _zones.Read(path); } catch { return null; }
    }

    static bool ZipIsInstaller(string path)
    {
        try
        {
            using var zip = ZipFile.OpenRead(path);
            return InstallerMatcher.ZipLooksLikeInstaller(zip.Entries.Select(x => x.FullName));
        }
        catch { return false; }
    }

    static DateTime Max(DateTime a, DateTime b) => a > b ? a : b;
    static DateTimeOffset Utc(DateTime d) => new(DateTime.SpecifyKind(d, DateTimeKind.Utc));

    /// <summary>Scope for removing what this scanner found: personal files to the Recycle Bin, plus the mail attachment folders.</summary>
    public RemovalScope Scope() => new() { AllowsUserData = true, AllowedRoots = MailRoots().Select(m => m.Root).ToList() };
}
