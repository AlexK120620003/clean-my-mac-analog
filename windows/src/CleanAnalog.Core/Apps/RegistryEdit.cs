namespace CleanAnalog.Core.Apps;

/// <summary>Registry value types as a .reg file writes them.</summary>
public enum RegKind { String, ExpandString, MultiString, DWord, QWord, Binary, None }

/// <summary>A raw registry value: environment variables not expanded, the type kept.</summary>
public sealed record RegValue(string Name, RegKind Kind, object? Data)
{
    /// <summary>The type a plain value read through <see cref="IRegistryReader"/> would have.</summary>
    public static RegKind KindOf(object? data) => data switch
    {
        string => RegKind.String,
        string[] => RegKind.MultiString,
        int => RegKind.DWord,
        long => RegKind.QWord,
        byte[] => RegKind.Binary,
        _ => RegKind.None,
    };
}

/// <summary>
/// Key-level registry edits for trace removal and Undo. CleanAnalog only uses it directly on
/// HKCU; machine-wide keys go through an elevated <c>reg import</c>.
/// </summary>
public interface IRegistryEditor : IRegistryReader
{
    /// <summary>Values with their types and without expanding %VARS%. Null when the key is missing.</summary>
    IReadOnlyList<RegValue>? RawValues(RegHive hive, string path, RegView view = RegView.Default);
    void CreateKey(RegHive hive, string path, RegView view = RegView.Default);
    void SetValue(RegHive hive, string path, RegValue value, RegView view = RegView.Default);
    /// <summary>Deletes a key with all its subkeys. Missing keys are ignored.</summary>
    void DeleteKeyTree(RegHive hive, string path, RegView view = RegView.Default);
    /// <summary>Deletes one value. A missing value or key is ignored.</summary>
    void DeleteValue(RegHive hive, string path, string name, RegView view = RegView.Default);
}

/// <summary>
/// One registry key. On HKLM the 32-bit view is written out with WOW6432Node in the path, so a
/// key has one canonical spelling that <c>reg.exe /reg:64</c> and .reg files understand.
/// </summary>
public sealed record RegKeyRef(RegHive Hive, string Path, RegView View = RegView.Default)
{
    const string Wow = "WOW6432Node";

    public static RegKeyRef Of(RegHive hive, string path, RegView view = RegView.Default)
    {
        path = path.Trim('\\');
        if (hive == RegHive.CurrentUser) return new RegKeyRef(hive, path, RegView.Default);
        if (view == RegView.Registry32) return new RegKeyRef(hive, path, RegView.Registry32);
        // An explicit WOW6432Node path is the 32-bit view.
        var parts = path.Split('\\');
        if (parts.Length >= 2 && parts[0].Equals("SOFTWARE", StringComparison.OrdinalIgnoreCase) && parts[1].Equals(Wow, StringComparison.OrdinalIgnoreCase))
            return new RegKeyRef(hive, string.Join('\\', new[] { parts[0] }.Concat(parts.Skip(2))), RegView.Registry32);
        return new RegKeyRef(hive, path, RegView.Registry64);
    }

    /// <summary>"HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Vendor" → the key in its own view.</summary>
    public static RegKeyRef? Parse(string full)
    {
        var s = full.Trim().Trim('[', ']').Trim('\\');
        var slash = s.IndexOf('\\');
        var root = slash < 0 ? s : s[..slash];
        var rest = slash < 0 ? "" : s[(slash + 1)..];
        RegHive? hive = root.ToUpperInvariant() switch
        {
            "HKEY_CURRENT_USER" or "HKCU" => RegHive.CurrentUser,
            "HKEY_LOCAL_MACHINE" or "HKLM" => RegHive.LocalMachine,
            _ => null,
        };
        return hive == null || rest.Length == 0 ? null : Of(hive.Value, rest);
    }

    /// <summary>The path as the 64-bit view sees it (WOW6432Node spelled out).</summary>
    public string CanonicalPath
    {
        get
        {
            if (Hive != RegHive.LocalMachine || View != RegView.Registry32) return Path;
            var parts = Path.Split('\\');
            if (!parts[0].Equals("SOFTWARE", StringComparison.OrdinalIgnoreCase)) return Path;
            if (parts.Length >= 2 && parts[1].Equals(Wow, StringComparison.OrdinalIgnoreCase)) return Path;
            return string.Join('\\', new[] { parts[0], Wow }.Concat(parts.Skip(1)));
        }
    }

    public string RootName => Hive == RegHive.CurrentUser ? "HKEY_CURRENT_USER" : "HKEY_LOCAL_MACHINE";
    public string RegFileName => RootName + "\\" + CanonicalPath;
    public string Display => RegistryExtensions.HiveLabel(Hive) + "\\" + CanonicalPath;
    public string Name => Path.Split('\\')[^1];

    public bool Equals(RegKeyRef? other) => other != null && other.Hive == Hive && string.Equals(other.CanonicalPath, CanonicalPath, StringComparison.OrdinalIgnoreCase);
    public override int GetHashCode() => HashCode.Combine(Hive, CanonicalPath.ToLowerInvariant());

    public RegKeyRef Child(string name) => this with { Path = Path + "\\" + name };

    /// <summary>True when <paramref name="other"/> is this key or below it.</summary>
    public bool Contains(RegKeyRef other) =>
        other.Hive == Hive && (other.CanonicalPath.Equals(CanonicalPath, StringComparison.OrdinalIgnoreCase)
                               || other.CanonicalPath.StartsWith(CanonicalPath + "\\", StringComparison.OrdinalIgnoreCase));
}
