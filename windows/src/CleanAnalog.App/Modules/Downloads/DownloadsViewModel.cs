using System.IO;
using CleanAnalog.App.Modules.AiClutter;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Downloads;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Platform.Downloads;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Downloads;

/// <summary>Downloads (spec 8): what you downloaded and from where, installers, mail attachment copies. Recycle Bin only.</summary>
public sealed partial class DownloadsViewModel : ReviewViewModel
{
    public static DownloadsViewModel Shared { get; } = new();

    public const int OldInstallerDays = 30;
    const string G = "\uE896";

    public override string ModuleId => DownloadsScanner.ModuleId;
    public override string Title => L.T("Downloads");
    public override string Subtitle => L.T("What you downloaded, where it came from, and installers you no longer need.");
    public override string EmptyMessage => L.T("Lists your Downloads folder with the site each file came from, installers of programs you already have, and copies of mail attachments. Nothing is selected for you.");
    public override string EmptyGlyph => G;
    public override string NothingFoundText => L.T("Your Downloads folder is empty.");
    public override bool ShowSelectSafe => false;

    DownloadsScanner? _scanner;

    internal static DownloadsScanner CreateScanner(AppServices s)
    {
        IInstalledPrograms programs = s.IsDemo ? DownloadsDemo.Programs : new RegistryInstalledPrograms();
        return new DownloadsScanner(s.Env, new WindowsZoneReader(), programs, s.Sizer);
    }

    protected override Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct)
    {
        DownloadsDemo.Ensure(S.Env);
        _scanner = CreateScanner(S);
        var r = _scanner.Scan(progress, ct);
        _unreadable = r.DownloadsUnreadable;
        return Task.FromResult(r.Result);
    }

    bool _unreadable;

    protected override string GroupKeyOf(ScanItem item) => item.CategoryId;

    protected override (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample) => key switch
    {
        DownloadKinds.Installer => (L.T("Installers"), L.T("Setup programs and packages in Downloads. Ones for programs you already have are marked Safe: you can download them again."), "\uE7B8"),
        DownloadKinds.Mail => (L.T("Mail Attachments"), L.T("Copies Outlook keeps of attachments you opened. The originals stay in your mail."), "\uE715"),
        _ => (L.T("Downloaded"), L.T("Everything else in your Downloads folder, one row per file or folder, with the site it came from."), G),
    };

    protected override IEnumerable<ReviewGroup> OrderGroups(IEnumerable<ReviewGroup> groups) =>
        groups.OrderBy(g => g.Key switch { DownloadKinds.Download => 0, DownloadKinds.Installer => 1, _ => 2 });

    protected override RemovalScope ScopeFor(IReadOnlyList<ScanItem> items) => (_scanner ?? CreateScanner(S)).Scope();

    protected override void OnScanned(ScanResult result)
    {
        if (_unreadable)
            InaccessibleText = L.T("The Downloads folder is not readable. Check that CleanAnalog may open it (Windows Security > Ransomware protection > Controlled folder access), then rescan.");
        var installed = result.Items.Count(i => i.Tag == "installed");
        S.Badges.Set(ModuleId, installed > 0 ? $"{installed}" : null);
    }

    [RelayCommand]
    void SelectInstalledInstallers()
    {
        foreach (var i in AllItems) i.IsChecked = i.Item.Tag == "installed" && i.CanSelect;
        SelectedGroup = Groups.FirstOrDefault(g => g.Key == DownloadKinds.Installer) ?? SelectedGroup;
    }

    [RelayCommand]
    void SelectOldInstallers()
    {
        var cutoff = DateTimeOffset.Now.AddDays(-OldInstallerDays);
        foreach (var i in AllItems)
            i.IsChecked = i.Item.CategoryId == DownloadKinds.Installer && i.CanSelect && i.Item.LastUsed is { } d && d < cutoff;
        SelectedGroup = Groups.FirstOrDefault(g => g.Key == DownloadKinds.Installer) ?? SelectedGroup;
    }
}

/// <summary>Downloads as a Smart Scan area (read-only).</summary>
public sealed class DownloadsSmartScan : ISmartScanSource
{
    public string ModuleId => DownloadsScanner.ModuleId;
    public int Order => 40;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        var s = AppServices.Current;
        DownloadsDemo.Ensure(s.Env);
        var r = DownloadsViewModel.CreateScanner(s).Scan(progress, ct);
        Ui.Post(() => DownloadsViewModel.Shared.LoadResult(r.Result));
        var installed = r.Installers.Where(i => i.Tag == "installed").ToList();
        var bytes = r.Result.TotalBytes;
        string summary = r.Result.Items.Count == 0 ? L.T("Your Downloads folder is empty.")
            : installed.Count > 0 ? L.F("{0} of programs you already have, {1}. {2} in Downloads in all.", Fmt.Count(installed.Count, "installer"), Fmt.Bytes(installed.Sum(i => i.SizeBytes)), Fmt.Bytes(bytes))
            : L.F("{0} in Downloads. Review what you still need.", Fmt.Bytes(bytes));
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "Downloads", summary, bytes, r.Result.Items.Count, [], installed.Count > 0);
    }, ct);
}

/// <summary>Demo files for Downloads, with real Zone.Identifier streams on the demo copies.</summary>
public sealed class DownloadsDemo : IDemoSeed
{
    public static readonly IInstalledPrograms Programs = new StaticInstalledPrograms(
        new InstalledProgram("Slack", "4.41.105"), new InstalledProgram("Docker Desktop", "4.50.0"), new InstalledProgram("Zoom Workplace", "6.2.11"),
        new InstalledProgram("Microsoft Visual Studio Code (User)", "1.95.3"), new InstalledProgram("7-Zip 24.08 (x64)", "24.08"),
        new InstalledProgram("Google Chrome", "131.0.6778.86"), new InstalledProgram("Discord", "1.0.9172"));

    public void Seed(PathEnvironment env) => Ensure(env);

    public static void Ensure(PathEnvironment env) => DemoOnce.Ensure(env, "downloads-1", e =>
    {
        const long MB = 1_000_000;
        var d = e.Downloads;
        void F(string name, long bytes, int age, string? host = null, string? referrer = null, string? writer = null)
        {
            var p = DemoSeeder.WriteFile(Path.Combine(d, name), bytes, age);
            if (host == null && writer == null) return;
            var text = "[ZoneTransfer]\r\nZoneId=3\r\n" + (referrer != null ? $"ReferrerUrl={referrer}\r\n" : "") + (host != null ? $"HostUrl={host}\r\n" : "") +
                       (writer != null ? $"LastWriterPackageFamilyName={writer}\r\n" : "");
            try { File.WriteAllText(p + ":Zone.Identifier", text); } catch { }
            var t = DateTime.Now.AddDays(-age);
            File.SetLastWriteTime(p, t); File.SetCreationTime(p, t);
        }
        F("SlackSetup-4.41.105-x64.exe", 92 * MB, 64, "https://downloads.slack-edge.com/desktop-releases/windows/x64/4.41.105/SlackSetup.exe", "https://slack.com/downloads/windows");
        F("Docker Desktop Installer.exe", 520 * MB, 120, "https://desktop.docker.com/win/main/amd64/Docker%20Desktop%20Installer.exe", "https://www.docker.com/products/docker-desktop/");
        F("VSCodeUserSetup-x64-1.95.3.exe", 96 * MB, 40, "https://vscode.download.prss.microsoft.com/dbazure/download/stable/VSCodeUserSetup-x64-1.95.3.exe", "https://code.visualstudio.com/");
        F("ZoomInstallerFull.exe", 78 * MB, 210, "https://cdn.zoom.us/prod/6.2.11/x64/ZoomInstallerFull.exe", "https://zoom.us/download");
        F("7z2408-x64.exe", 2 * MB, 300, "https://www.7-zip.org/a/7z2408-x64.exe", "https://www.7-zip.org/");
        F("blender-4.2.3-windows-x64.msi", 340 * MB, 18, "https://mirror.clarkson.edu/blender/release/Blender4.2/blender-4.2.3-windows-x64.msi", "https://www.blender.org/download/");
        F("Win11_24H2_English_x64.iso", 1400 * MB, 95, "https://software.download.prss.microsoft.com/dbazure/Win11_24H2_English_x64.iso", "https://www.microsoft.com/software-download/windows11");
        F("ollama-windows-amd64.zip", 1 * MB, 9, "https://objects.githubusercontent.com/github-production-release-asset/ollama-windows-amd64.zip", "https://github.com/ollama/ollama/releases");
        F("Quarterly report Q3.pdf", 4 * MB, 12, null, null, "Microsoft.OutlookForWindows_8wekyb3d8bbwe");
        F("IMG_2041.HEIC", 3 * MB, 5, null, null, "TelegramMessengerLLP.TelegramDesktop_t4vj0pshhgkwm");
        F("dataset-2026.csv", 210 * MB, 33, "https://huggingface.co/datasets/demo/resolve/main/dataset-2026.csv", "https://huggingface.co/datasets/demo");
        F("lecture-recording.mp4", 880 * MB, 70, "https://drive.usercontent.google.com/download?id=abc", "https://drive.google.com/");
        F("notes.txt", 20_000, 2);
        DemoSeeder.WriteFile(Path.Combine(d, "project-assets", "logo.png"), 2 * MB, 25);
        DemoSeeder.WriteFile(Path.Combine(d, "project-assets", "mockups.fig"), 46 * MB, 25);
        DemoSeeder.WriteFile(Path.Combine(d, "big-file.zip.crdownload"), 12 * MB, 0);
        var outlook = Path.Combine(e.LocalAppData, "Microsoft", "Windows", "INetCache", "Content.Outlook", "Q7X2LM3P");
        DemoSeeder.WriteFile(Path.Combine(outlook, "Contract draft (2).docx"), 1 * MB, 15);
        DemoSeeder.WriteFile(Path.Combine(outlook, "Site photos.zip"), 64 * MB, 48);
        DemoSeeder.WriteFile(Path.Combine(outlook, "Invoice 1042.pdf"), 300_000, 7);
    });
}
