using System.Globalization;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Cloud;

/// <summary>A cloud folder on this PC (a Cloud Files sync root, or a provider's known folder).</summary>
public sealed record CloudRoot(string Provider, string? Account, string Path, bool UsesPlaceholders = true, string? Note = null)
{
    /// <summary>"OneDrive · Personal". Also the provider key of <see cref="CloudFile"/>: always English.</summary>
    public string Title => Account is { Length: > 0 } a ? $"{Provider} · {a}" : Provider;

    static readonly HashSet<string> KnownAccounts = new(StringComparer.Ordinal) { "Personal", "Work or school", "Business", "Local cache" };

    /// <summary>A <see cref="Title"/> as shown: the known account words ("Personal") in the UI language.</summary>
    public static string Shown(string title)
    {
        var i = title.LastIndexOf(" · ", StringComparison.Ordinal);
        if (i < 0) return title;
        var account = title[(i + 3)..];
        return KnownAccounts.Contains(account) ? title[..(i + 3)] + L.T(account) : title;
    }
}

/// <summary>What "free up space" did to one file: English for the journal, <see cref="Text"/> for the screen.</summary>
public sealed record CloudFreeUpOutcome(bool Ok, string Format, object?[] Args, object?[] ShownArgs)
{
    public string English => Args.Length == 0 ? Format : string.Format(CultureInfo.InvariantCulture, Format, Args);
    public string Text => ShownArgs.Length == 0 ? L.T(Format) : L.F(Format, ShownArgs);
}

/// <summary>Where sync roots come from: HKCU\...\Explorer\SyncRootManager on Windows, a list in tests and demo.</summary>
public interface ICloudRootSource
{
    IReadOnlyList<CloudRoot> Roots();
}

/// <summary>One directory entry as the cloud scan sees it: attributes and sizes only, never the file's data.</summary>
public sealed record CloudEntry(string Path, bool IsDirectory, uint Attributes, long LogicalBytes, long AllocatedBytes);

/// <summary>
/// Lists folders without opening files, so nothing is downloaded. The Windows version enumerates
/// with FindFirstFile (attributes, length) and GetCompressedFileSize (bytes on disk).
/// </summary>
public interface ICloudFileSystem
{
    IEnumerable<CloudEntry> List(string directory);
}

/// <summary>What "free up space" does to one file. The Windows version clears Pinned and sets Unpinned (attrib -P +U).</summary>
public interface ICloudFileActions
{
    /// <summary>Asks the provider to keep the file online only. Returns null on success, else a reason.</summary>
    string? FreeUp(string path);
    /// <summary>Fresh attributes of one file (to check the result).</summary>
    uint? Attributes(string path);
    /// <summary>True when the provider reports the file as fully uploaded (in sync). Null when unknown.</summary>
    bool? IsInSync(string path);
}

public enum CloudFileState
{
    /// <summary>Not a cloud placeholder: a plain local file (or a provider without Files On-Demand).</summary>
    Local,
    /// <summary>Downloaded, may be freed by the provider when space runs low.</summary>
    Downloaded,
    /// <summary>"Always keep on this device".</summary>
    Pinned,
    /// <summary>Online only: nothing on disk until opened.</summary>
    OnlineOnly,
}

/// <summary>File attribute flags of the Cloud Files API (winnt.h).</summary>
public static class CloudAttributes
{
    public const uint ReadOnly = 0x1;
    public const uint Directory = 0x10;
    public const uint Offline = 0x1000;
    public const uint ReparsePoint = 0x400;
    public const uint RecallOnOpen = 0x40000;
    public const uint Pinned = 0x80000;
    public const uint Unpinned = 0x100000;
    public const uint RecallOnDataAccess = 0x400000;

    public static bool Has(uint attrs, uint flag) => (attrs & flag) != 0;

    /// <summary>
    /// Online only when the data comes back on access (RECALL_ON_DATA_ACCESS) or the file is
    /// marked OFFLINE; Pinned wins over the rest for files that are on disk.
    /// </summary>
    public static CloudFileState Classify(uint attrs, long allocatedBytes, bool providerUsesPlaceholders = true)
    {
        if (Has(attrs, RecallOnDataAccess) || Has(attrs, Offline)) return CloudFileState.OnlineOnly;
        if (Has(attrs, Pinned)) return CloudFileState.Pinned;
        if (!providerUsesPlaceholders) return CloudFileState.Local;
        // A placeholder whose data is fully on disk: hydrated. Unpinned + no data would be online only.
        if (Has(attrs, Unpinned) && allocatedBytes == 0) return CloudFileState.OnlineOnly;
        return CloudFileState.Downloaded;
    }

    /// <summary>A folder whose contents the provider has not listed yet: enumerating it would go to the network.</summary>
    public static bool IsUnpopulatedFolder(uint attrs) => Has(attrs, Directory) && Has(attrs, RecallOnOpen);

    /// <summary>The attribute change "free up space" asks for: clear Pinned, set Unpinned.</summary>
    public static uint FreeUpAttributes(uint attrs) => (attrs & ~Pinned) | Unpinned;
}

public sealed record CloudFile(string Path, string Provider, long Bytes, CloudFileState State, DateTimeOffset? Modified = null);

public sealed record CloudProviderSummary(CloudRoot Root)
{
    public long OnDeviceBytes { get; set; }
    public long OnlineOnlyBytes { get; set; }
    public int OnDeviceFiles { get; set; }
    public int OnlineOnlyFiles { get; set; }
    public int PinnedFiles { get; set; }
    public long PinnedBytes { get; set; }
    /// <summary>Folders the provider has not listed yet (unknown contents without going online).</summary>
    public int UnlistedFolders { get; set; }
    /// <summary>Folders that could not be read.</summary>
    public int UnreadableFolders { get; set; }
    public bool Missing { get; set; }
}

public sealed record CloudScanResult(IReadOnlyList<CloudProviderSummary> Providers, IReadOnlyList<CloudFile> LargestDownloaded, DateTimeOffset Finished)
{
    public long OnDeviceBytes => Providers.Sum(p => p.OnDeviceBytes);
    public long OnlineOnlyBytes => Providers.Sum(p => p.OnlineOnlyBytes);
}

/// <summary>
/// Measures cloud folders without downloading anything: bytes on this PC vs online only, plus
/// the largest downloaded files (top N, over a threshold). Folders the provider has not listed
/// yet are counted, not opened.
/// </summary>
public sealed class CloudScanner
{
    readonly ICloudFileSystem _fs;
    public long LargeFileThreshold { get; init; } = 20_000_000;
    public int TopCount { get; init; } = 200;

    public CloudScanner(ICloudFileSystem fs) { _fs = fs; }

    public CloudScanResult Scan(IReadOnlyList<CloudRoot> roots, IProgress<(string Path, long Bytes)>? progress = null, CancellationToken ct = default)
    {
        var summaries = new List<CloudProviderSummary>();
        var top = new PriorityQueue<CloudFile, long>();
        foreach (var root in roots)
        {
            var s = new CloudProviderSummary(root);
            summaries.Add(s);
            if (!System.IO.Directory.Exists(root.Path) && _fs is not IVirtualCloudFileSystem) { s.Missing = true; continue; }
            var stack = new Stack<string>();
            stack.Push(root.Path);
            int visited = 0;
            while (stack.Count > 0)
            {
                ct.ThrowIfCancellationRequested();
                var dir = stack.Pop();
                List<CloudEntry> entries;
                try { entries = _fs.List(dir).ToList(); }
                catch (Exception e) when (e is UnauthorizedAccessException or IOException) { s.UnreadableFolders++; continue; }
                if (++visited % 200 == 0) progress?.Report((dir, s.OnDeviceBytes));
                foreach (var e in entries)
                {
                    if (CloudAttributes.Has(e.Attributes, CloudAttributes.ReparsePoint) && !root.UsesPlaceholders) continue;
                    if (e.IsDirectory)
                    {
                        if (CloudAttributes.IsUnpopulatedFolder(e.Attributes)) { s.UnlistedFolders++; continue; }
                        stack.Push(e.Path);
                        continue;
                    }
                    var state = CloudAttributes.Classify(e.Attributes, e.AllocatedBytes, root.UsesPlaceholders);
                    if (state == CloudFileState.OnlineOnly)
                    {
                        s.OnlineOnlyBytes += e.LogicalBytes;
                        s.OnlineOnlyFiles++;
                        continue;
                    }
                    s.OnDeviceBytes += e.AllocatedBytes;
                    s.OnDeviceFiles++;
                    if (state == CloudFileState.Pinned) { s.PinnedFiles++; s.PinnedBytes += e.AllocatedBytes; }
                    if (root.UsesPlaceholders && e.AllocatedBytes >= LargeFileThreshold)
                    {
                        top.Enqueue(new CloudFile(e.Path, root.Title, e.AllocatedBytes, state), e.AllocatedBytes);
                        if (top.Count > TopCount) top.Dequeue();
                    }
                }
            }
        }
        var largest = new List<CloudFile>();
        while (top.Count > 0) largest.Add(top.Dequeue());
        largest.Reverse();
        return new CloudScanResult(summaries, largest, DateTimeOffset.Now);
    }

    /// <summary>
    /// "free up space" for one file, with the safety checks: the file must be a placeholder that
    /// is fully uploaded. Returns (ok, message).
    /// </summary>
    public static (bool Ok, string Message) FreeUp(ICloudFileActions actions, CloudFile file, bool dryRun)
    {
        var r = FreeUpOutcome(actions, file, dryRun);
        return (r.Ok, r.English);
    }

    /// <summary><see cref="FreeUp"/> with the message both in English (journal) and in the UI language (toast).</summary>
    public static CloudFreeUpOutcome FreeUpOutcome(ICloudFileActions actions, CloudFile file, bool dryRun)
    {
        var name = System.IO.Path.GetFileName(file.Path);
        CloudFreeUpOutcome R(bool ok, string format) => new(ok, format, [name, file.Provider], [name, CloudRoot.Shown(file.Provider)]);
        if (file.State == CloudFileState.Local) return R(false, "{0} is not managed by {1}'s Files On-Demand. Nothing changed.");
        var inSync = actions.IsInSync(file.Path);
        if (inSync == false) return R(false, "{0} has not finished uploading to {1}, so this copy may be the only one. Nothing changed.");
        if (inSync == null) return R(false, "{1} did not say whether {0} is fully uploaded. Nothing changed.");
        if (dryRun) return R(true, "Dry run: {0} would be set to online only. Nothing changed.");
        var error = actions.FreeUp(file.Path);
        if (error != null) return new(false, error, [], []);
        var after = actions.Attributes(file.Path);
        if (after is { } a && CloudAttributes.Has(a, CloudAttributes.Pinned))
            return R(false, "{1} kept {0} on this PC. Right-click it in File Explorer and choose Free up space.");
        return R(true, "{0} is now online only. {1} frees its space shortly; it downloads again when you open it.");
    }

    /// <summary>Parses the SyncRootManager key name: "OneDrive!S-1-5-21-...!Personal|...", "GoogleDrive!S-1-5...!user@gmail.com".</summary>
    public static (string Provider, string? Account) ParseSyncRootId(string keyName)
    {
        var parts = keyName.Split('!');
        var provider = parts[0];
        string? account = parts.Length >= 3 ? parts[2] : null;
        if (account != null)
        {
            var bar = account.IndexOf('|');
            if (bar >= 0) account = account[..bar];
            if (account.Length == 0) account = null;
        }
        provider = provider switch
        {
            var p when p.StartsWith("OneDrive", StringComparison.OrdinalIgnoreCase) => "OneDrive",
            var p when p.StartsWith("GoogleDrive", StringComparison.OrdinalIgnoreCase) || p.StartsWith("DriveFS", StringComparison.OrdinalIgnoreCase) => "Google Drive",
            var p when p.StartsWith("Dropbox", StringComparison.OrdinalIgnoreCase) => "Dropbox",
            var p when p.StartsWith("iCloud", StringComparison.OrdinalIgnoreCase) => "iCloud Drive",
            var p when p.StartsWith("Box", StringComparison.OrdinalIgnoreCase) => "Box",
            var p when p.StartsWith("ProtonDrive", StringComparison.OrdinalIgnoreCase) => "Proton Drive",
            var p when p.StartsWith("MEGA", StringComparison.OrdinalIgnoreCase) => "MEGA",
            var p => p,
        };
        if (account is "Personal") account = "Personal";
        else if (account != null && account.StartsWith("Business", StringComparison.OrdinalIgnoreCase)) account = "Work or school";
        return (provider, account);
    }

    /// <summary>Same folder registered twice (env var and sync root): keep the first.</summary>
    public static IReadOnlyList<CloudRoot> Distinct(IEnumerable<CloudRoot> roots)
    {
        var seen = new List<CloudRoot>();
        foreach (var r in roots)
        {
            if (string.IsNullOrWhiteSpace(r.Path)) continue;
            if (seen.Any(s => PathUtil.IsSameOrInside(r.Path, s.Path) || PathUtil.IsSameOrInside(s.Path, r.Path))) continue;
            seen.Add(r);
        }
        return seen;
    }
}

/// <summary>Marker for file systems that do not live on disk (demo): the scanner does not check Directory.Exists.</summary>
public interface IVirtualCloudFileSystem : ICloudFileSystem { }
