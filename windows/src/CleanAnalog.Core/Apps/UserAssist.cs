using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Apps;

/// <summary>One program launch Windows remembered (Start menu, taskbar, Explorer).</summary>
public sealed record LaunchRecord(string Path, int RunCount, DateTimeOffset? LastRun);

/// <summary>
/// Reads "last used" from UserAssist (HKCU\...\Explorer\UserAssist\{GUID}\Count): value names
/// are ROT13-encoded paths, often starting with a known-folder GUID; the 72-byte value holds
/// the run count (offset 4) and the last run as a FILETIME (offset 60).
/// </summary>
public static class UserAssist
{
    public const string KeyPath = @"Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist";

    public static string Rot13(string s)
    {
        var a = s.ToCharArray();
        for (int i = 0; i < a.Length; i++)
        {
            var c = a[i];
            if (c is >= 'a' and <= 'z') a[i] = (char)('a' + (c - 'a' + 13) % 26);
            else if (c is >= 'A' and <= 'Z') a[i] = (char)('A' + (c - 'A' + 13) % 26);
        }
        return new string(a);
    }

    /// <summary>Known folder GUIDs that UserAssist uses as path prefixes.</summary>
    public static string? KnownFolder(string guid, PathEnvironment env) => guid.ToUpperInvariant() switch
    {
        "{6D809377-6AF0-444B-8957-A3773F02200E}" => env.ProgramFiles,
        "{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}" => env.ProgramFilesX86,
        "{905E63B6-C1BF-494E-B29C-65B732D3D21A}" => env.ProgramFiles,
        "{F7F1ED05-9F6D-47A2-AAAE-29D317C6F066}" => Path.Combine(env.ProgramFiles, "Common Files"),
        "{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}" => Path.Combine(env.Windows, "System32"),
        "{D65231B0-B2F1-4857-A4CE-A8E7C6EA7D27}" => Path.Combine(env.Windows, "SysWOW64"),
        "{F38BF404-1D43-42F2-9305-67DE0B28FC23}" => env.Windows,
        "{5CD7AEE2-2219-4A67-B85D-6C9CE15660CB}" => Path.Combine(env.LocalAppData, "Programs"),
        "{F1B32785-6FBA-4FCF-9D55-7B8E7F157091}" => env.LocalAppData,
        "{3EB685DB-65F9-4CF6-A03A-E3EF65729F3D}" => env.RoamingAppData,
        "{62AB5D82-FDC1-4DC3-A9DD-070D1D495D97}" => env.ProgramData,
        "{B4BFCC3A-DB2C-424C-B029-7FE99A87C641}" => env.Desktop,
        "{374DE290-123F-4565-9164-39C4925E467B}" => env.Downloads,
        "{FDD39AD0-238F-46AF-ADB4-6C85480369C7}" => env.Documents,
        "{0762D272-C50A-4BB0-A382-697DCD729B80}" => env.UserProfile,
        _ => null,
    };

    /// <summary>Decoded value name → a full path (or the raw name when it is an app id).</summary>
    public static string ExpandName(string decoded, PathEnvironment env)
    {
        if (decoded.StartsWith('{') && decoded.IndexOf('}') is var close and > 0)
        {
            var folder = KnownFolder(decoded[..(close + 1)], env);
            if (folder != null) return Path.Combine(folder, decoded[(close + 1)..].TrimStart('\\'));
        }
        return decoded;
    }

    public static LaunchRecord? ParseValue(string encodedName, byte[]? data, PathEnvironment env)
    {
        if (data == null) return null;
        var path = ExpandName(Rot13(encodedName), env);
        int count = 0;
        DateTimeOffset? last = null;
        if (data.Length >= 68)
        {
            count = BitConverter.ToInt32(data, 4);
            last = FromFileTime(BitConverter.ToInt64(data, 60));
        }
        else if (data.Length >= 16)
        {
            count = Math.Max(0, BitConverter.ToInt32(data, 4) - 5);
            last = FromFileTime(BitConverter.ToInt64(data, 8));
        }
        if (count <= 0 && last == null) return null;
        return new LaunchRecord(path, count, last);
    }

    public static DateTimeOffset? FromFileTime(long ft)
    {
        if (ft <= 0) return null;
        try
        {
            var d = DateTimeOffset.FromFileTime(ft);
            return d.Year is > 1995 and < 2200 ? d : null;
        }
        catch { return null; }
    }

    /// <summary>Encodes a value the way Windows does (tests and demo data).</summary>
    public static byte[] EncodeValue(int runCount, DateTimeOffset lastRun)
    {
        var b = new byte[72];
        BitConverter.GetBytes(runCount).CopyTo(b, 4);
        BitConverter.GetBytes(lastRun.ToFileTime()).CopyTo(b, 60);
        return b;
    }

    public static IReadOnlyList<LaunchRecord> Read(IRegistryReader reg, PathEnvironment env)
    {
        var list = new List<LaunchRecord>();
        foreach (var guid in reg.SubKeyNames(RegHive.CurrentUser, KeyPath) ?? [])
        {
            var values = reg.Values(RegHive.CurrentUser, KeyPath + "\\" + guid + "\\Count");
            if (values == null) continue;
            foreach (var (name, data) in values)
            {
                var rec = ParseValue(name, data as byte[], env);
                if (rec != null) list.Add(rec);
            }
        }
        return list;
    }
}

/// <summary>Finds when an installed program was last opened, from launch records.</summary>
public sealed class LastUsedIndex
{
    readonly List<LaunchRecord> _records;

    public LastUsedIndex(IEnumerable<LaunchRecord> records) { _records = records.Where(r => r.LastRun != null).ToList(); }

    public DateTimeOffset? For(InstalledApp app)
    {
        DateTimeOffset? best = null;
        void Take(DateTimeOffset? d) { if (d is { } v && (best == null || v > best)) best = v; }
        var exe = app.MainExecutable;
        foreach (var r in _records)
        {
            if (app.PackageFamilyName is { } pfn)
            {
                if (r.Path.StartsWith(pfn + "!", StringComparison.OrdinalIgnoreCase)) Take(r.LastRun);
                continue;
            }
            if (!r.Path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) continue;
            if (Path.GetFileName(r.Path).StartsWith("unins", StringComparison.OrdinalIgnoreCase)) continue;
            if (exe != null && PathUtil.PathEquals(r.Path, exe)) { Take(r.LastRun); continue; }
            if (app.InstallLocation is { } loc && !IsTooBroad(loc) && PathUtil.IsStrictlyInside(r.Path, loc)) Take(r.LastRun);
        }
        return best;
    }

    static bool IsTooBroad(string loc)
    {
        var name = Path.GetFileName(loc.TrimEnd('\\'));
        return PathUtil.IsDriveRoot(loc) || name.Equals("Program Files", StringComparison.OrdinalIgnoreCase)
            || name.Equals("Program Files (x86)", StringComparison.OrdinalIgnoreCase) || name.Equals("Windows", StringComparison.OrdinalIgnoreCase);
    }
}
