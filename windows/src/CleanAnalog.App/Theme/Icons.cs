namespace CleanAnalog.App.Theme;

/// <summary>Segoe Fluent Icons glyphs (fall back to Segoe MDL2 Assets on Windows 10).</summary>
public static class Icons
{
    public const string Overview = "\uE80F";      // Home
    public const string Sparkle = "\uE945";       // LightningBolt-ish (Smart Scan)
    public const string Junk = "\uE74D";          // Delete / broom stand-in
    public const string LargeFiles = "\uE8B7";    // Folder
    public const string Duplicates = "\uE8C8";    // Copy
    public const string Downloads = "\uE896";     // Download
    public const string Ai = "\uE99A";            // Robot
    public const string Cloud = "\uE753";         // Cloud
    public const string Mail = "\uE715";          // Mail
    public const string SpaceMap = "\uF0E2";      // GridView
    public const string History = "\uE81C";       // History
    public const string Apps = "\uE71D";          // AllApps
    public const string Updates = "\uE895";       // Sync
    public const string Leftovers = "\uE8F1";     // Library
    public const string Startup = "\uE7E8";       // PowerButton
    public const string Maintenance = "\uE90F";   // Repair
    public const string Monitor = "\uE9D9";       // Diagnostic
    public const string Browsers = "\uE774";      // Globe
    public const string Privacy = "\uE72E";       // Lock
    public const string Permissions = "\uE8D7";   // Permissions
    public const string Security = "\uE83D";      // Shield (Defender)
    public const string ScreenClean = "\uE7F4";   // TVMonitor
    public const string Log = "\uE7C3";           // Page
    public const string Settings = "\uE713";      // Settings
    public const string Disk = "\uEDA2";          // HardDrive
    public const string Check = "\uE73E";
    public const string Eye = "\uE7B3";
    public const string Warning = "\uE7BA";
    public const string LockIcon = "\uE72E";
    public const string Refresh = "\uE72C";
    public const string Search = "\uE721";
    public const string Close = "\uE711";
    public const string Trash = "\uE74D";
    public const string ChevronRight = "\uE76C";
    public const string ArrowRight = "\uE72A";
    public const string Info = "\uE946";
    public const string Folder = "\uE8B7";
    public const string File = "\uE8A5";
    public const string Archive = "\uE7B8";
    public const string Doc = "\uE8A5";
    public const string Image = "\uEB9F";
    public const string Code = "\uE943";
    public const string Phone = "\uE8EA";
    public const string Shield = "\uEA18";
    public const string Windows = "\uE782";
    public const string Hourglass = "\uE916";
    public const string Cpu = "\uE950";
    public const string Memory = "\uE964";
    public const string Battery = "\uE83F";
    public const string Network = "\uE968";
    public const string SidebarToggle = "\uE700";

    /// <summary>Maps symbol names used in rules and module code to glyphs.</summary>
    public static string For(string? name) => name switch
    {
        "hourglass" => Hourglass,
        "archive" => Archive,
        "globe" => Browsers,
        "doc" => Doc,
        "image" => Image,
        "code" => Code,
        "phone" => Phone,
        "update" => Updates,
        "shield" => Shield,
        "windows" => Windows,
        "trash" => Trash,
        "folder" => Folder,
        "file" => File,
        "disk" => Disk,
        "ai" => Ai,
        "cloud" => Cloud,
        "mail" => Mail,
        "lock" => LockIcon,
        null or "" => Folder,
        _ => name.Length == 1 ? name : Folder,
    };
}
