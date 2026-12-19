using System.Windows;
using CleanAnalog.App.Modules;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Shell;

/// <summary>One screen of the app.</summary>
public sealed record ModuleDescriptor(
    string Id,
    string Title,
    string Section,
    string Glyph,
    Func<FrameworkElement> CreateView,
    string? Subtitle = null);

/// <summary>Navigation sections, in order. Section "" = no heading.</summary>
public sealed record NavSection(string Id, string Title, string ShortTitle, string Glyph, IReadOnlyList<string> ModuleIds, bool ShowHeading = true);

/// <summary>
/// Every screen, grouped like the Mac app (spec 3.1). Views are created once and cached by the
/// shell, so scan results live while you visit other screens.
/// </summary>
public static class ModuleRegistry
{
    public static readonly IReadOnlyList<ModuleDescriptor> All =
    [
        new("overview", "Overview", "overview", Icons.Overview, () => new Modules.Overview.OverviewView(), "Disk usage, findings from the last scan, and live health."),

        new("junk", "System Junk", "cleanup", Icons.Junk, () => new Modules.Junk.JunkView(), "Caches, logs and temporary files that apps and Windows rebuild on their own."),
        new("largeFiles", "Large & Old Files", "cleanup", Icons.LargeFiles, () => new Modules.LargeFiles.LargeFilesView(), "Big files in your user folder, and when you last opened them."),
        new("duplicates", "Duplicates", "cleanup", Icons.Duplicates, () => new Modules.Duplicates.DuplicatesView(), "Identical files and photos that look alike."),
        new("downloads", "Downloads", "cleanup", Icons.Downloads, () => new Modules.Downloads.DownloadsView(), "What you downloaded, where it came from, and installers you no longer need."),
        new("aiClutter", "AI Clutter", "cleanup", Icons.Ai, () => new Modules.AiClutter.AiClutterView(), "Local models, caches and old versions of AI tools."),
        new("cloud", "Cloud", "cleanup", Icons.Cloud, () => new Modules.Cloud.CloudView(), "Cloud files kept on this PC, and how to free that space."),
        new("email", "Email Cleanup", "cleanup", Icons.Mail, () => new Modules.Email.EmailView(), "Subscriptions, promotions and heavy mail in Gmail."),

        new("spaceMap", "Space Map", "space", Icons.SpaceMap, () => new Modules.SpaceMap.SpaceMapView(), "What takes up the disk, as blocks you can open."),
        new("diskHistory", "Disk History", "space", Icons.History, () => new Modules.DiskHistory.DiskHistoryView(), "How free space changed, and which folders took it."),

        new("uninstaller", "Uninstaller", "apps", Icons.Apps, () => new Modules.Uninstaller.UninstallerView(), "Remove programs together with what they leave behind."),
        new("updates", "Updates", "apps", Icons.Updates, () => new Modules.Updates.UpdatesView(), "Newer versions of your programs. Nothing updates without you."),
        new("leftovers", "Leftovers", "apps", Icons.Leftovers, () => new Modules.Leftovers.LeftoversView(), "Data of programs that are no longer installed."),

        new("startup", "Startup Items", "performance", Icons.Startup, () => new Modules.Startup.StartupView(), "What starts by itself: at sign-in, in the background, as a service."),
        new("maintenance", "Maintenance", "performance", Icons.Maintenance, () => new Modules.Maintenance.MaintenanceView(), "Standard Windows maintenance, explained. Run them only when they help."),
        new("monitor", "Monitor", "performance", Icons.Monitor, () => new Modules.Monitor.MonitorView(), "CPU, memory, disk, network and battery, live."),
        new("browsers", "Browsers", "performance", Icons.Browsers, () => new Modules.Browsers.BrowsersView(), "Processes and extensions of your browsers."),

        new("privacy", "Privacy", "protection", Icons.Privacy, () => new Modules.Privacy.PrivacyView(), "Browser data, recent items and saved Wi-Fi networks."),
        new("permissions", "App Permissions", "protection", Icons.Permissions, () => new Modules.Permissions.PermissionsView(), "Which apps may use the camera, microphone, location and more."),
        new("security", "Security", "protection", Icons.Security, () => new Modules.Security.SecurityView(), "An audit of protection settings and of what runs by itself. Not an antivirus."),

        new("screenCleaning", "Screen Cleaning", "tools", Icons.ScreenClean, () => new Modules.ScreenCleaning.ScreenCleaningView(), "Black out the screens and lock the keyboard while you wipe them."),

        new("history", "History", "bottom", Icons.Log, () => new Modules.History.HistoryView(), "Everything CleanAnalog did, including dry runs."),
        new("settings", "Settings", "bottom", Icons.Settings, () => new Modules.Settings.SettingsView(), "Preferences."),
    ];

    public static readonly IReadOnlyList<NavSection> Sections =
    [
        new("overview", "", "Overview", Icons.Overview, ["overview"], ShowHeading: false),
        new("cleanup", "Cleanup", "Cleanup", Icons.Junk, ["junk", "largeFiles", "duplicates", "downloads", "aiClutter", "cloud", "email"]),
        new("space", "", "Space", Icons.SpaceMap, ["spaceMap", "diskHistory"], ShowHeading: false),
        new("apps", "Applications", "Apps", Icons.Apps, ["uninstaller", "updates", "leftovers"]),
        new("performance", "Performance", "Speed", Icons.Startup, ["startup", "maintenance", "monitor", "browsers"]),
        new("protection", "Protection", "Protect", Icons.Security, ["privacy", "permissions", "security"]),
        new("tools", "Tools", "Tools", Icons.ScreenClean, ["screenCleaning"]),
        new("bottom", "", "", Icons.Settings, ["history", "settings"], ShowHeading: false),
    ];

    public static ModuleDescriptor Get(string id) => All.First(m => m.Id == id);
    public static NavSection SectionOf(string moduleId) => Sections.First(s => s.ModuleIds.Contains(moduleId));
}
