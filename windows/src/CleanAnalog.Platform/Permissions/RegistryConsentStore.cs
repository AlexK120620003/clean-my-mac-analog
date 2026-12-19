using CleanAnalog.Core.Permissions;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Permissions;

/// <summary>Reads HKCU (and HKLM for the machine-wide switches) ...\CapabilityAccessManager\ConsentStore. Read-only.</summary>
public sealed class RegistryConsentStore : IConsentStoreReader
{
    const string Path = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore";

    public IReadOnlyList<ConsentKey> Read()
    {
        var list = new List<ConsentKey>();
        try
        {
            using var store = Registry.CurrentUser.OpenSubKey(Path);
            if (store == null) return list;
            foreach (var cap in store.GetSubKeyNames())
            {
                using var ck = store.OpenSubKey(cap);
                if (ck == null) continue;
                list.Add(Key(cap, null, false, ck));
                foreach (var app in ck.GetSubKeyNames())
                {
                    using var ak = ck.OpenSubKey(app);
                    if (ak == null) continue;
                    if (app.Equals("NonPackaged", StringComparison.OrdinalIgnoreCase))
                    {
                        list.Add(Key(cap, null, true, ak));
                        foreach (var exe in ak.GetSubKeyNames())
                        {
                            using var ek = ak.OpenSubKey(exe);
                            if (ek != null) list.Add(Key(cap, exe, true, ek));
                        }
                        continue;
                    }
                    list.Add(Key(cap, app, false, ak));
                }
            }
        }
        catch { }
        return list;
    }

    static ConsentKey Key(string cap, string? app, bool nonPackaged, RegistryKey k) =>
        new(cap, app, nonPackaged, k.GetValue("Value") as string, ToLong(k.GetValue("LastUsedTimeStart")), ToLong(k.GetValue("LastUsedTimeStop")));

    static long? ToLong(object? o) => o switch
    {
        long l => l,
        int i => i,
        byte[] b when b.Length >= 8 => BitConverter.ToInt64(b, 0),
        _ => null,
    };
}
