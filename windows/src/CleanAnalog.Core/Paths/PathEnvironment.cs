namespace CleanAnalog.Core.Paths;

/// <summary>
/// The well-known folders of this machine (or of the demo sandbox). Everything that
/// builds a path goes through here, so demo mode swaps all of them at once.
/// </summary>
public sealed class PathEnvironment
{
    public required string UserProfile { get; init; }
    public required string LocalAppData { get; init; }
    public required string RoamingAppData { get; init; }
    public required string Temp { get; init; }
    public required string ProgramData { get; init; }
    public required string Windows { get; init; }
    public required string ProgramFiles { get; init; }
    public required string ProgramFilesX86 { get; init; }
    public required string SystemDrive { get; init; }
    public required string Documents { get; init; }
    public required string Desktop { get; init; }
    public required string Downloads { get; init; }
    public required string Pictures { get; init; }
    public required string Videos { get; init; }
    public required string Music { get; init; }
    public string? OneDrive { get; init; }
    /// <summary>True when this is the fake demo home.</summary>
    public bool IsDemo { get; init; }

    public static PathEnvironment Real()
    {
        string Sf(Environment.SpecialFolder f) => Environment.GetFolderPath(f, Environment.SpecialFolderOption.DoNotVerify);
        var profile = Sf(Environment.SpecialFolder.UserProfile);
        var sysDrive = Path.GetPathRoot(Sf(Environment.SpecialFolder.Windows)) ?? "C:\\";
        var temp = Path.GetTempPath().TrimEnd('\\');
        return new PathEnvironment
        {
            UserProfile = profile,
            LocalAppData = Sf(Environment.SpecialFolder.LocalApplicationData),
            RoamingAppData = Sf(Environment.SpecialFolder.ApplicationData),
            Temp = temp,
            ProgramData = Sf(Environment.SpecialFolder.CommonApplicationData),
            Windows = Sf(Environment.SpecialFolder.Windows),
            ProgramFiles = Sf(Environment.SpecialFolder.ProgramFiles),
            ProgramFilesX86 = Sf(Environment.SpecialFolder.ProgramFilesX86),
            SystemDrive = sysDrive,
            Documents = Sf(Environment.SpecialFolder.MyDocuments),
            Desktop = Sf(Environment.SpecialFolder.DesktopDirectory),
            Downloads = KnownDownloads(profile),
            Pictures = Sf(Environment.SpecialFolder.MyPictures),
            Videos = Sf(Environment.SpecialFolder.MyVideos),
            Music = Sf(Environment.SpecialFolder.MyMusic),
            OneDrive = Environment.GetEnvironmentVariable("OneDrive"),
        };
    }

    /// <summary>A fake machine rooted at <paramref name="root"/>: home, AppData, Program Files and Windows all live inside it.</summary>
    public static PathEnvironment Demo(string root)
    {
        var home = Path.Combine(root, "Users", "demo");
        return new PathEnvironment
        {
            UserProfile = home,
            LocalAppData = Path.Combine(home, "AppData", "Local"),
            RoamingAppData = Path.Combine(home, "AppData", "Roaming"),
            Temp = Path.Combine(home, "AppData", "Local", "Temp"),
            ProgramData = Path.Combine(root, "ProgramData"),
            Windows = Path.Combine(root, "Windows"),
            ProgramFiles = Path.Combine(root, "Program Files"),
            ProgramFilesX86 = Path.Combine(root, "Program Files (x86)"),
            SystemDrive = root,
            Documents = Path.Combine(home, "Documents"),
            Desktop = Path.Combine(home, "Desktop"),
            Downloads = Path.Combine(home, "Downloads"),
            Pictures = Path.Combine(home, "Pictures"),
            Videos = Path.Combine(home, "Videos"),
            Music = Path.Combine(home, "Music"),
            OneDrive = Path.Combine(home, "OneDrive"),
            IsDemo = true,
        };
    }

    static string KnownDownloads(string profile)
    {
        // The Downloads known folder can be moved; the registry holds the real location.
        try
        {
            var p = Environment.GetEnvironmentVariable("USERPROFILE");
            if (!string.IsNullOrEmpty(p)) profile = p;
        }
        catch { }
        return Path.Combine(profile, "Downloads");
    }

    /// <summary>
    /// Expands %VAR% tokens against this environment (not the process), so demo mode works.
    /// Returns null when a token is unknown or resolves to a suspiciously short path.
    /// </summary>
    public string? Expand(string pattern)
    {
        var result = pattern;
        foreach (var (token, value) in Tokens())
        {
            if (result.Contains(token, StringComparison.OrdinalIgnoreCase))
            {
                if (string.IsNullOrEmpty(value) || value.Length < 4) return null;
                result = result.Replace(token, value.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
            }
        }
        if (result.StartsWith("~\\", StringComparison.Ordinal) || result == "~")
            result = UserProfile + result[1..];
        if (result.Contains('%')) return null;
        return result;
    }

    IEnumerable<(string, string?)> Tokens()
    {
        yield return ("%LOCALAPPDATA%", LocalAppData);
        yield return ("%APPDATA%", RoamingAppData);
        yield return ("%TEMP%", Temp);
        yield return ("%TMP%", Temp);
        yield return ("%PROGRAMDATA%", ProgramData);
        yield return ("%USERPROFILE%", UserProfile);
        yield return ("%WINDIR%", Windows);
        yield return ("%SYSTEMROOT%", Windows);
        yield return ("%PROGRAMFILES%", ProgramFiles);
        yield return ("%PROGRAMFILES(X86)%", ProgramFilesX86);
        yield return ("%SYSTEMDRIVE%", SystemDrive.TrimEnd('\\'));
        yield return ("%ONEDRIVE%", OneDrive);
        yield return ("%DOWNLOADS%", Downloads);
    }

    /// <summary>Shows a path with the home folder shortened to ~ (like the Mac app does).</summary>
    public string Pretty(string path)
    {
        if (path.StartsWith(UserProfile, StringComparison.OrdinalIgnoreCase))
            return "~" + path[UserProfile.Length..];
        return path;
    }
}
