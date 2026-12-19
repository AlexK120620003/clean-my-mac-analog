namespace CleanAnalog.Core.Apps;

/// <summary>
/// The hard list of registry keys trace removal never deletes. Deny by default: a key is
/// removable only when it matches one of a few shapes that belong to one program
/// (Software\Vendor\App, its Uninstall entry, its App Paths entry, its own ProgID or COM class,
/// a context-menu verb it added). Everything under HKLM\SYSTEM, Microsoft and Windows keys,
/// file-extension keys and the shared class roots stays, whatever a scan says.
/// </summary>
public static class RegistryProtection
{
    /// <summary>Top-level Software keys of Windows or of many programs at once.</summary>
    static readonly HashSet<string> HardVendors = new(StringComparer.OrdinalIgnoreCase)
    {
        "Microsoft", "Windows", "Windows NT", "Classes", "Policies", "Clients", "RegisteredApplications", "WOW6432Node", "Wow6432Node",
        "ODBC", "Khronos", "Intel", "NVIDIA Corporation", "NVIDIA", "AMD", "ATI Technologies", "ATI", "Realtek", "Description",
        "Partner", "Setup", "Licenses", "DefaultUserEnvironment", "Volatile Environment", "AppDataLow", "Chromium", "Netscape",
        "MozillaPlugins", "Wow6432", "Dolby", "Waves Audio", "Synaptics", "Elantech", "Dell", "HP", "Hewlett-Packard", "Lenovo",
        "ASUS", "Acer", "Qualcomm", "Broadcom", "Conexant", "IDT", "CleanAnalog",
    };

    /// <summary>Publishers whose top key many products share: only Software\Vendor\Product may go.</summary>
    static readonly HashSet<string> SharedVendors = new(StringComparer.OrdinalIgnoreCase)
    {
        "Google", "Adobe", "Apple Inc.", "Apple Computer, Inc.", "Oracle", "JavaSoft", "Python", "Mozilla", "Valve", "Corel",
        "Autodesk", "JetBrains", "Logitech", "Razer", "Steam", "Epic Games", "Electronic Arts", "Ubisoft", "Unity Technologies",
        "Docker Inc.", "GitHub", "Kitware", "Blizzard Entertainment", "Rockstar Games", "Bethesda Softworks",
    };

    /// <summary>Class roots that many programs extend; only a verb or handler a program added below them may go.</summary>
    static readonly HashSet<string> SharedClassRoots = new(StringComparer.OrdinalIgnoreCase)
    {
        "*", "AllFilesystemObjects", "Directory", "Folder", "Drive", "DesktopBackground", "LibraryFolder", "Network", "Printers",
        "exefile", "lnkfile", "batfile", "cmdfile", "comfile", "dllfile", "txtfile", "inifile", "regfile", "Unknown",
        "SystemFileAssociations", "http", "https", "ftp", "mailto", "file", "InternetShortcut", "Msi.Package", "Msi.Patch",
        "zipfolder", "CompressedFolder", "htmlfile", "jpegfile", "pngfile", "giffile", "Paint.Picture", "VBSFile", "JSFile",
        "Microsoft.PowerShellScript.1", "ms-settings", "steam", "discord",
    };

    /// <summary>Class subtrees that are always shared registration data.</summary>
    static readonly HashSet<string> ClassTables = new(StringComparer.OrdinalIgnoreCase)
    {
        "Interface", "TypeLib", "AppID", "Record", "Installer", "Component Categories", "MIME", "PROTOCOLS", "Wow6432Node",
        "Local Settings", "ActivatableClasses", "Extensions", "PackagedCom", "CLSID", "DirectShow", "Media Type", "MediaFoundation",
        "Filter", "Theme", "Applications",
    };

    /// <summary>Verbs Windows itself registers on shared roots.</summary>
    static readonly HashSet<string> WindowsVerbs = new(StringComparer.OrdinalIgnoreCase)
    {
        "open", "opennew", "opennewwindow", "opennewtab", "openas", "openinsandbox", "edit", "print", "printto", "runas", "runasuser",
        "find", "explore", "cmd", "Powershell", "pintohome", "pintostartscreen", "UpdateEncryptionSettings", "UpdateEncryptionSettingsWork",
        "properties", "play", "preview", "compatibility", "taskbarpin", "WSL", "AnyCode", "Sharing", "copyaspath", "delete", "rename",
    };

    /// <summary>Null when the key may be removed, otherwise the reason it is protected.</summary>
    public static string? Check(RegKeyRef key) => Check(key.Hive, key.CanonicalPath);

    public static string? Check(RegHive hive, string canonicalPath)
    {
        var parts = canonicalPath.Trim('\\').Split('\\', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0) return "A registry root is never removed";
        if (parts.Any(p => p == "." || p == "..")) return "Not a valid key";
        if (!parts[0].Equals("Software", StringComparison.OrdinalIgnoreCase))
            return hive == RegHive.LocalMachine ? "System registry: Windows needs it" : "Outside Software: user settings of Windows";
        var rest = parts.Skip(1).ToArray();
        if (rest.Length > 0 && rest[0].Equals("WOW6432Node", StringComparison.OrdinalIgnoreCase)) rest = rest[1..];
        if (rest.Length == 0) return "Too broad: the whole Software key";

        var top = rest[0];
        if (top.Equals("Microsoft", StringComparison.OrdinalIgnoreCase)) return MicrosoftRule(rest);
        if (top.Equals("Classes", StringComparison.OrdinalIgnoreCase)) return ClassesRule(rest[1..]);
        if (HardVendors.Contains(top) || top.StartsWith("Microsoft", StringComparison.OrdinalIgnoreCase) || top.StartsWith("Windows", StringComparison.OrdinalIgnoreCase))
            return "Part of Windows or shared by many programs";
        if (rest.Length == 1)
        {
            if (SharedVendors.Contains(top)) return "A publisher key other products share; only a product key below it can go";
            if (AppNames.IsShared(top)) return "A key many programs share";
        }
        return null;
    }

    static string? MicrosoftRule(string[] rest)
    {
        // Software\Microsoft\Windows\CurrentVersion\{Uninstall|App Paths}\<one entry>
        if (rest.Length == 5 && rest[1].Equals("Windows", StringComparison.OrdinalIgnoreCase)
            && rest[2].Equals("CurrentVersion", StringComparison.OrdinalIgnoreCase)
            && (rest[3].Equals("Uninstall", StringComparison.OrdinalIgnoreCase) || rest[3].Equals("App Paths", StringComparison.OrdinalIgnoreCase)))
        {
            var entry = rest[4];
            if (entry.StartsWith("KB", StringComparison.OrdinalIgnoreCase) && entry.Length > 2 && char.IsDigit(entry[2])) return "A Windows update entry";
            if (rest[3].Equals("App Paths", StringComparison.OrdinalIgnoreCase) && IsWindowsExe(entry)) return "A Windows program";
            return null;
        }
        return "Windows or Microsoft key";
    }

    static readonly HashSet<string> WindowsExes = new(StringComparer.OrdinalIgnoreCase)
    {
        "cmd.exe", "explorer.exe", "msedge.exe", "iexplore.exe", "wordpad.exe", "mspaint.exe", "notepad.exe", "pbrush.exe",
        "powershell.exe", "pwsh.exe", "wmplayer.exe", "SnippingTool.exe", "wt.exe", "write.exe", "fsquirt.exe", "dfshim.dll",
        "control.exe", "excel.exe", "winword.exe", "outlook.exe", "powerpnt.exe", "msaccess.exe", "onenote.exe", "mspub.exe", "lync.exe",
    };
    static bool IsWindowsExe(string name) => WindowsExes.Contains(name);

    static string? ClassesRule(string[] c)
    {
        if (c.Length == 0) return "The whole Classes key";
        var first = c[0];
        if (first.StartsWith('.')) return "A file type other programs use too";
        if (first.Equals("CLSID", StringComparison.OrdinalIgnoreCase))
            return c.Length == 2 && CommandLine.IsGuid(c[1]) && !KnownClsids.Contains(c[1]) ? null : "Shared COM registration";
        if (first.Equals("Applications", StringComparison.OrdinalIgnoreCase))
            return c.Length == 2 && c[1].EndsWith(".exe", StringComparison.OrdinalIgnoreCase) && !IsWindowsExe(c[1]) ? null : "Shared program registration";
        if (ClassTables.Contains(first)) return "Shared registration data";
        if (SharedClassRoots.Contains(first) || first.StartsWith("AppX", StringComparison.OrdinalIgnoreCase)
            || first.StartsWith("Microsoft.", StringComparison.OrdinalIgnoreCase) || first.StartsWith("Windows.", StringComparison.OrdinalIgnoreCase)
            || first.StartsWith("ms-", StringComparison.OrdinalIgnoreCase))
        {
            if (!SharedClassRoots.Contains(first)) return "A Windows file type";
            // Only a verb or handler below a shared root: *\shell\Verb, Directory\Background\shell\Verb,
            // *\shellex\ContextMenuHandlers\Name.
            var tail = c.Skip(1).ToArray();
            if (tail.Length >= 1 && tail[0].Equals("Background", StringComparison.OrdinalIgnoreCase)) tail = tail[1..];
            if (tail.Length == 2 && tail[0].Equals("shell", StringComparison.OrdinalIgnoreCase))
                return WindowsVerbs.Contains(tail[1]) ? "A Windows menu command" : null;
            if (tail.Length == 3 && tail[0].Equals("shellex", StringComparison.OrdinalIgnoreCase)
                && (tail[1].Equals("ContextMenuHandlers", StringComparison.OrdinalIgnoreCase) || tail[1].Equals("DragDropHandlers", StringComparison.OrdinalIgnoreCase)
                    || tail[1].Equals("PropertySheetHandlers", StringComparison.OrdinalIgnoreCase)))
                return KnownHandlers.Contains(tail[2]) ? "A Windows menu handler" : null;
            return "A file type many programs share";
        }
        // A program's own ProgID ("VLC.mp4", "ZoomLauncher"): the whole key.
        return c.Length == 1 ? null : "Part of a file type";
    }

    static readonly HashSet<string> KnownHandlers = new(StringComparer.OrdinalIgnoreCase)
    {
        "Open With", "Open With EncryptionMenu", "Sharing", "EncryptionMenu", "WorkFolders", " FileSyncEx", "FileSyncEx", "EPP",
        "ModernSharing", "SendTo", "CopyAsPathMenu", "PintoStartScreen", "Compatibility", "Library Location", "PlayTo",
        "{90AA3A4E-1CBA-4233-B8BB-535773D48449}", "{a2a9545d-a0c2-42b4-9708-a0b2badd77c8}",
    };

    /// <summary>Shell and system COM classes that a buggy scan could tie to a program.</summary>
    static readonly HashSet<string> KnownClsids = new(StringComparer.OrdinalIgnoreCase)
    {
        "{00021401-0000-0000-C000-000000000046}", "{20D04FE0-3AEA-1069-A2D8-08002B30309D}", "{645FF040-5081-101B-9F08-00AA002F954E}",
        "{450D8FBA-AD25-11D0-98A8-0800361B1103}", "{09799AFB-AD67-11d1-ABCD-00C04FC30936}", "{1d27f844-3a1f-4410-85ac-14651078412d}",
    };
}
