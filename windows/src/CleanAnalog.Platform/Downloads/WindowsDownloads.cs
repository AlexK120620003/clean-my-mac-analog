using CleanAnalog.Core.Downloads;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Downloads;

/// <summary>Reads the "Zone.Identifier" alternate data stream. Opening a stream for reading changes nothing.</summary>
public sealed class WindowsZoneReader : IZoneIdentifierReader
{
    public ZoneIdentifier? Read(string path)
    {
        try
        {
            using var fs = new FileStream(path + ":Zone.Identifier", FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (fs.Length > 64 * 1024) return null;
            using var r = new StreamReader(fs);
            return ZoneIdentifier.Parse(r.ReadToEnd());
        }
        catch { return null; }
    }
}

/// <summary>Programs from the Uninstall keys (machine 64/32-bit and the user's own). Read-only.</summary>
public sealed class RegistryInstalledPrograms : IInstalledPrograms
{
    IReadOnlyList<InstalledProgram>? _cache;

    public IReadOnlyList<InstalledProgram> List()
    {
        if (_cache != null) return _cache;
        var list = new List<InstalledProgram>();
        void Read(RegistryKey hive, RegistryView view, string path)
        {
            try
            {
                using var root = RegistryKey.OpenBaseKey(hive == Registry.LocalMachine ? RegistryHive.LocalMachine : RegistryHive.CurrentUser, view);
                using var key = root.OpenSubKey(path);
                if (key == null) return;
                foreach (var sub in key.GetSubKeyNames())
                {
                    try
                    {
                        using var k = key.OpenSubKey(sub);
                        if (k == null) continue;
                        if (k.GetValue("DisplayName") is not string name || string.IsNullOrWhiteSpace(name)) continue;
                        if (k.GetValue("SystemComponent") is int sc && sc == 1) continue;
                        if (k.GetValue("ParentKeyName") != null) continue; // updates and patches
                        list.Add(new InstalledProgram(name.Trim(), k.GetValue("DisplayVersion") as string, k.GetValue("Publisher") as string));
                    }
                    catch { }
                }
            }
            catch { }
        }
        const string uninstall = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";
        Read(Registry.LocalMachine, RegistryView.Registry64, uninstall);
        Read(Registry.LocalMachine, RegistryView.Registry32, uninstall);
        Read(Registry.CurrentUser, RegistryView.Default, uninstall);
        _cache = list.GroupBy(p => p.Name, StringComparer.OrdinalIgnoreCase).Select(g => g.First()).ToList();
        return _cache;
    }
}
