using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using CleanAnalog.Core.Apps;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Apps;

/// <summary>The real registry. Reads never throw; missing or unreadable keys are null.</summary>
public sealed class WindowsRegistry : IRegistryReader, IRegistryWriter
{
    static RegistryKey Base(RegHive hive, RegView view) => RegistryKey.OpenBaseKey(
        hive == RegHive.CurrentUser ? RegistryHive.CurrentUser : RegistryHive.LocalMachine,
        view switch { RegView.Registry32 => Microsoft.Win32.RegistryView.Registry32, RegView.Registry64 => Microsoft.Win32.RegistryView.Registry64, _ => Microsoft.Win32.RegistryView.Default });

    public IReadOnlyList<string>? SubKeyNames(RegHive hive, string path, RegView view = RegView.Default)
    {
        try
        {
            using var b = Base(hive, view);
            using var k = b.OpenSubKey(path, false);
            return k?.GetSubKeyNames();
        }
        catch { return null; }
    }

    public IReadOnlyDictionary<string, object?>? Values(RegHive hive, string path, RegView view = RegView.Default)
    {
        try
        {
            using var b = Base(hive, view);
            using var k = b.OpenSubKey(path, false);
            if (k == null) return null;
            var d = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase);
            foreach (var n in k.GetValueNames())
            {
                try { d[n] = k.GetValue(n); } catch { }
            }
            return d;
        }
        catch { return null; }
    }

    public void SetBinary(RegHive hive, string path, string name, byte[] value, RegView view = RegView.Default)
    {
        using var b = Base(hive, view);
        using var k = b.CreateSubKey(path, true);
        k.SetValue(name, value, RegistryValueKind.Binary);
    }

    public void DeleteValue(RegHive hive, string path, string name, RegView view = RegView.Default)
    {
        using var b = Base(hive, view);
        using var k = b.OpenSubKey(path, true);
        k?.DeleteValue(name, false);
    }
}

/// <summary>Store / MSIX packages of the current user (PackageManager, no admin needed). Read-only.</summary>
public sealed class WindowsStorePackages : IStorePackages
{
    public IReadOnlyList<StorePackage> List()
    {
        var pm = new Windows.Management.Deployment.PackageManager();
        var list = new List<StorePackage>();
        foreach (var p in pm.FindPackagesForUser(string.Empty))
        {
            try
            {
                var id = p.Id;
                string display = "", publisher = "";
                try { display = p.DisplayName; } catch { }
                try { publisher = p.PublisherDisplayName; } catch { }
                string? location = null;
                try { location = p.InstalledLocation?.Path; } catch { }
                DateTimeOffset? installed = null;
                try { installed = p.InstalledDate; } catch { }
                bool system = false, nonRemovable = false;
                try { system = p.SignatureKind == Windows.ApplicationModel.PackageSignatureKind.System; } catch { }
                try { nonRemovable = p.IsStub; } catch { }
                list.Add(new StorePackage(id.Name, id.FamilyName, id.FullName, display, publisher.Length > 0 ? publisher : null,
                    $"{id.Version.Major}.{id.Version.Minor}.{id.Version.Build}.{id.Version.Revision}", location,
                    installed is { Year: > 2000 } ? installed : null, p.IsFramework, p.IsResourcePackage, system, nonRemovable));
            }
            catch { }
        }
        return list;
    }
}

/// <summary>Reads .lnk files with IShellLinkW. Only reads the stored target; never resolves or repairs links.</summary>
public sealed class WindowsShortcutResolver : IShortcutResolver
{
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    class ShellLink { }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
    interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cch, IntPtr pfd, uint fFlags);
        void GetIDList(out IntPtr ppidl);
        void SetIDList(IntPtr pidl);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cch);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cch);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cch);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
        void GetHotkey(out short pwHotkey);
        void SetHotkey(short wHotkey);
        void GetShowCmd(out int piShowCmd);
        void SetShowCmd(int iShowCmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cch, out int piIcon);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, uint dwReserved);
        void Resolve(IntPtr hwnd, uint fFlags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
    }

    const uint SLGP_RAWPATH = 0x4;
    const int STGM_READ = 0;

    public ShortcutInfo? Resolve(string lnkPath)
    {
        object? obj = null;
        try
        {
            obj = new ShellLink();
            var link = (IShellLinkW)obj;
            ((IPersistFile)obj).Load(lnkPath, STGM_READ);
            var sb = new StringBuilder(1024);
            link.GetPath(sb, sb.Capacity, IntPtr.Zero, SLGP_RAWPATH);
            var target = sb.ToString();
            var args = new StringBuilder(2048);
            link.GetArguments(args, args.Capacity);
            return new ShortcutInfo(target.Length > 0 ? target : null, args.Length > 0 ? args.ToString() : null);
        }
        catch { return null; }
        finally
        {
            if (obj != null) Marshal.FinalReleaseComObject(obj);
        }
    }
}

/// <summary>
/// Runs a program's own uninstaller through the shell (it may ask for administrator rights
/// itself) and waits for it to close. Only called after the user confirmed, never in dry run.
/// </summary>
public sealed class WindowsUninstallLauncher : IUninstallLauncher
{
    public async Task<(int? ExitCode, string? Error)> RunAsync(CommandParts command, CancellationToken ct = default)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(command.FileName, command.Arguments) { UseShellExecute = true });
            if (p == null) return (null, "The uninstaller did not start.");
            await p.WaitForExitAsync(ct);
            return (p.ExitCode, null);
        }
        catch (System.ComponentModel.Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            return (null, "The administrator prompt was cancelled.");
        }
        catch (Exception ex) { return (null, ex.Message); }
    }
}
