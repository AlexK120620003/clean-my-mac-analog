using System.Collections.Concurrent;
using System.Diagnostics;
using System.Security.Principal;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Rules;
using CleanAnalog.Core.Services;
using CleanAnalog.Platform.Interop;

namespace CleanAnalog.Platform.Services;

/// <summary>Real paths, with the Downloads known folder resolved (it can be moved).</summary>
public static class PlatformPaths
{
    public static PathEnvironment Real()
    {
        var env = PathEnvironment.Real();
        var dl = Native.KnownFolder(Native.FOLDERID_Downloads);
        if (string.IsNullOrEmpty(dl)) return env;
        return new PathEnvironment
        {
            UserProfile = env.UserProfile, LocalAppData = env.LocalAppData, RoamingAppData = env.RoamingAppData,
            Temp = env.Temp, ProgramData = env.ProgramData, Windows = env.Windows, ProgramFiles = env.ProgramFiles,
            ProgramFilesX86 = env.ProgramFilesX86, SystemDrive = env.SystemDrive, Documents = env.Documents,
            Desktop = env.Desktop, Downloads = dl, Pictures = env.Pictures, Videos = env.Videos, Music = env.Music,
            OneDrive = env.OneDrive,
        };
    }

    public static bool IsElevated()
    {
        using var id = WindowsIdentity.GetCurrent();
        return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
    }
}

/// <summary>Size on disk via GetCompressedFileSize (NTFS compression, sparse files), rounded to the cluster.</summary>
public sealed class WindowsAllocatedSize : IAllocatedSize
{
    readonly ConcurrentDictionary<string, long> _cluster = new(StringComparer.OrdinalIgnoreCase);

    public long OfFile(string path, long logicalLength)
    {
        uint low = Native.GetCompressedFileSizeW(path, out uint high);
        long size = low == 0xFFFFFFFF && global::System.Runtime.InteropServices.Marshal.GetLastWin32Error() != 0
            ? logicalLength
            : ((long)high << 32) | low;
        var root = Path.GetPathRoot(path) ?? "C:\\";
        var cluster = _cluster.GetOrAdd(root, r =>
            Native.GetDiskFreeSpaceW(r, out var spc, out var bps, out _, out _) ? (long)spc * bps : 4096);
        if (size <= 0) return 0;
        return (size + cluster - 1) / cluster * cluster;
    }
}

public sealed class WindowsProcessNames : IProcessNames
{
    public IReadOnlySet<string> Running()
    {
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var p in Process.GetProcesses())
        {
            try { set.Add(p.ProcessName.ToLowerInvariant() + ".exe"); } catch { }
            finally { p.Dispose(); }
        }
        return set;
    }
}

public sealed class WindowsVolumeInfo : IVolumeInfo
{
    public long? FreeBytes(string path)
    {
        var root = Path.GetPathRoot(path);
        if (root == null) return null;
        return Native.GetDiskFreeSpaceExW(root, out var free, out _, out _) ? (long)free : null;
    }
}

/// <summary>Runs a console command without a window and captures its output.</summary>
public sealed class CommandRunner : ICommandRunner
{
    static readonly global::System.Text.Encoding StrictUtf8 = new global::System.Text.UTF8Encoding(false, throwOnInvalidBytes: true);

    /// <summary>
    /// Console tools write UTF-8 (winget, and every tool when Windows uses UTF-8 system-wide) or the
    /// OEM code page (e.g. 866 on Russian Windows). Valid UTF-8 wins; otherwise the OEM page is used.
    /// </summary>
    public static string Decode(byte[] bytes)
    {
        if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) return global::System.Text.Encoding.Unicode.GetString(bytes, 2, bytes.Length - 2);
        try { return StrictUtf8.GetString(bytes).TrimStart('\uFEFF'); }
        catch (global::System.Text.DecoderFallbackException) { }
        try
        {
            global::System.Text.Encoding.RegisterProvider(global::System.Text.CodePagesEncodingProvider.Instance);
            return global::System.Text.Encoding.GetEncoding(global::System.Globalization.CultureInfo.CurrentCulture.TextInfo.OEMCodePage).GetString(bytes);
        }
        catch { return global::System.Text.Encoding.UTF8.GetString(bytes); }
    }

    static async Task<string> ReadAllAsync(Stream s, CancellationToken ct)
    {
        using var ms = new MemoryStream();
        await s.CopyToAsync(ms, ct);
        return Decode(ms.ToArray());
    }

    public async Task<CommandResult> RunAsync(string fileName, IReadOnlyList<string> args, TimeSpan? timeout = null, CancellationToken ct = default)
    {
        var psi = new ProcessStartInfo(fileName)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        foreach (var a in args) psi.ArgumentList.Add(a);
        using var p = new Process { StartInfo = psi };
        try { p.Start(); }
        catch (Exception ex) { return new CommandResult(-1, "", ex.Message); }
        var outTask = ReadAllAsync(p.StandardOutput.BaseStream, ct);
        var errTask = ReadAllAsync(p.StandardError.BaseStream, ct);
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(timeout ?? TimeSpan.FromMinutes(2));
        try { await p.WaitForExitAsync(cts.Token); }
        catch (OperationCanceledException)
        {
            try { p.Kill(true); } catch { }
            return new CommandResult(-1, "", "", TimedOut: true);
        }
        return new CommandResult(p.ExitCode, await outTask, await errTask);
    }
}

/// <summary>
/// Runs one command from the fixed <see cref="PrivilegedCommand"/> list with a UAC prompt each time.
/// Output cannot be captured through the elevation boundary; the exit code is reported.
/// </summary>
public sealed class ElevatedRunner : IElevatedRunner
{
    public async Task<CommandResult> RunAsync(PrivilegedCommand command, CancellationToken ct = default)
    {
        var psi = new ProcessStartInfo(command.FileName)
        {
            UseShellExecute = true,
            Verb = "runas",
            WindowStyle = ProcessWindowStyle.Hidden,
            Arguments = string.Join(' ', command.Args.Select(Quote)),
        };
        try
        {
            using var p = Process.Start(psi);
            if (p == null) return new CommandResult(-1, "", "Could not start");
            await p.WaitForExitAsync(ct);
            return new CommandResult(p.ExitCode, "", "");
        }
        catch (global::System.ComponentModel.Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            return new CommandResult(1223, "", "Cancelled");
        }
        catch (Exception ex) { return new CommandResult(-1, "", ex.Message); }
    }

    static string Quote(string a) => a.Length == 0 || a.Any(char.IsWhiteSpace) || a.Contains('"') ? "\"" + a.Replace("\"", "\\\"") + "\"" : a;
}

/// <summary>Junk rule "recycle-bin": one item per fixed drive with a non-empty bin.</summary>
public sealed class RecycleBinRuleHandler(IRecycleBinEmptier bins) : ISpecialRuleHandler
{
    public string Special => "recycle-bin";

    public IEnumerable<ScanItem> Scan(CleanupRule rule, PathEnvironment env, CancellationToken ct)
    {
        if (env.IsDemo) yield break;
        foreach (var d in DriveInfo.GetDrives())
        {
            if (d.DriveType != DriveType.Fixed && d.DriveType != DriveType.Removable) continue;
            if (!d.IsReady) continue;
            var q = bins.Query(d.RootDirectory.FullName);
            if (q is not { } r || r.Bytes <= 0) continue;
            yield return new ScanItem
            {
                Path = Path.Combine(d.RootDirectory.FullName, "$Recycle.Bin"),
                Name = Core.Localization.L.F("Recycle Bin ({0})", d.Name.TrimEnd('\\')),
                SizeBytes = r.Bytes,
                IsDirectory = true,
                ModuleId = rule.Module,
                CategoryId = rule.Id,
                Risk = rule.Risk,
                Reason = Core.Localization.L.T(rule.Reason),
                Mode = RemovalMode.Delete,
                Tag = "recycle-bin",
                Detail = Core.Format.Fmt.Count(r.Items, "item"),
            };
        }
    }
}
