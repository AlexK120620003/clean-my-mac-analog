using System.Diagnostics;
using System.Management;
using CleanAnalog.Core.Browsers;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Browsers;

/// <summary>Browser processes with command lines from WMI Win32_Process (needed to tell renderers from the GPU process).</summary>
public sealed class WmiProcessSnapshot : IProcessSnapshotSource
{
    public IReadOnlyList<ProcessSnapshot> Snapshot()
    {
        var names = BrowserCatalog.All.Select(b => b.Process).Distinct().ToList();
        var where = string.Join(" OR ", names.Select(n => $"Name='{n}'"));
        var list = new List<ProcessSnapshot>();
        try
        {
            using var searcher = new ManagementObjectSearcher(
                $"SELECT ProcessId, ParentProcessId, Name, ExecutablePath, CommandLine, PrivatePageCount, WorkingSetSize, KernelModeTime, UserModeTime FROM Win32_Process WHERE {where}");
            foreach (ManagementObject o in searcher.Get())
            {
                using (o)
                {
                    long mem = ToLong(o["PrivatePageCount"]);
                    if (mem == 0) mem = ToLong(o["WorkingSetSize"]);
                    var cpu = TimeSpan.FromTicks(ToLong(o["KernelModeTime"]) + ToLong(o["UserModeTime"]));
                    list.Add(new ProcessSnapshot((int)ToLong(o["ProcessId"]), o["Name"] as string ?? "", o["ExecutablePath"] as string,
                        o["CommandLine"] as string, mem, cpu, (int)ToLong(o["ParentProcessId"])));
                }
            }
        }
        catch
        {
            // WMI unavailable: fall back to names and memory only (no process kinds).
            foreach (var n in names)
                foreach (var p in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(n)))
                    using (p)
                        try { list.Add(new ProcessSnapshot(p.Id, n, null, null, p.PrivateMemorySize64, p.TotalProcessorTime)); } catch { }
        }
        return list;
    }

    static long ToLong(object? o)
    {
        try { return o == null ? 0 : Convert.ToInt64(o); } catch { return 0; }
    }
}

public sealed class WindowsProcessTerminator : IProcessTerminator
{
    public string? Kill(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            p.Kill();
            return null;
        }
        catch (ArgumentException) { return null; } // already gone
        catch (Exception ex) { return ex.Message; }
    }

    public int CloseWindows(IEnumerable<int> pids)
    {
        int n = 0;
        foreach (var pid in pids)
        {
            try
            {
                using var p = Process.GetProcessById(pid);
                if (p.MainWindowHandle != IntPtr.Zero && p.CloseMainWindow()) n++;
            }
            catch { }
        }
        return n;
    }
}

/// <summary>ExtensionInstallForcelist under HKLM and HKCU\SOFTWARE\Policies\&lt;browser&gt;. Values look like "id;update-url".</summary>
public sealed class RegistryExtensionPolicies : IExtensionPolicyReader
{
    public IReadOnlySet<string> ForcedIds(BrowserInfo browser)
    {
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (browser.PolicyKey == null || browser.Family != BrowserFamily.Chromium) return set;
        foreach (var hive in new[] { Registry.LocalMachine, Registry.CurrentUser })
        {
            try
            {
                using var k = hive.OpenSubKey($@"SOFTWARE\Policies\{browser.PolicyKey}\ExtensionInstallForcelist");
                if (k == null) continue;
                foreach (var v in k.GetValueNames())
                    if (k.GetValue(v) is string s && s.Split(';')[0].Trim() is { Length: 32 } id) set.Add(id);
            }
            catch { }
        }
        return set;
    }
}
