using CleanAnalog.Core.Downloads;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Models;
using CleanAnalog.Platform.Downloads;

namespace CleanAnalog.Core.Tests;

public class ZoneIdentifierTests
{
    [Fact]
    public void ParsesEdgeStyleStream()
    {
        var z = ZoneIdentifier.Parse("\uFEFF[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=https://www.blender.org/download/\r\nHostUrl=https://mirror.example.edu/blender.msi\r\n");
        Assert.NotNull(z);
        Assert.Equal(3, z!.ZoneId);
        Assert.Equal("https://mirror.example.edu/blender.msi", z.HostUrl);
        Assert.Equal("https://www.blender.org/download/", z.ReferrerUrl);
        Assert.Equal(["https://mirror.example.edu/blender.msi", "https://www.blender.org/download/"], z.WhereFroms);
    }

    [Fact]
    public void KeysAreCaseInsensitiveAndEmptyValuesIgnored()
    {
        var z = ZoneIdentifier.Parse("[zonetransfer]\nzoneid=3\nhosturl=\nLastWriterPackageFamilyName=TelegramMessengerLLP.TelegramDesktop_t4vj0pshhgkwm");
        Assert.NotNull(z);
        Assert.Null(z!.HostUrl);
        Assert.Equal("Telegram", z.SavingApp);
        Assert.Empty(z.WhereFroms);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("garbage without equals")]
    [InlineData("[ZoneTransfer]\r\n")]
    public void NothingUsefulIsNull(string? text) => Assert.Null(ZoneIdentifier.Parse(text));

    [Fact]
    public void ZoneIdOnlyStillParses()
    {
        var z = ZoneIdentifier.Parse("[ZoneTransfer]\r\nZoneId=3");
        Assert.Equal(3, z?.ZoneId);
    }

    [Fact]
    public void HostPrefersReferrerWhenFileComesFromCdn()
    {
        Assert.Equal("github.com", DownloadSource.Host(["https://objects.githubusercontent.com/x/ollama.zip", "https://github.com/ollama/ollama/releases"]));
        Assert.Equal("slack.com", DownloadSource.Host(["https://downloads.slack-edge.com/x.exe", "https://slack.com/downloads"]));
        Assert.Equal("7-zip.org", DownloadSource.Host(["https://www.7-zip.org/a/7z2408-x64.exe", "https://www.7-zip.org/"]));
        Assert.Equal("cdn.zoom.us", DownloadSource.Host(["https://cdn.zoom.us/prod/ZoomInstallerFull.exe"]));
        Assert.Null(DownloadSource.Host(["about:internet", "file:///C:/x"]));
    }

    [Theory]
    [InlineData("TelegramMessengerLLP.TelegramDesktop_t4vj0pshhgkwm", "Telegram")]
    [InlineData("Microsoft.OutlookForWindows_8wekyb3d8bbwe", "Outlook")]
    [InlineData("SomePublisher.CoolApp_abc123", "CoolApp")]
    public void AppFromPackageFamily(string family, string app) => Assert.Equal(app, DownloadSource.AppFromPackageFamily(family));

    [Fact]
    public void WindowsReaderReadsAlternateStream()
    {
        using var m = new TempMachine();
        var f = m.File(Path.Combine(m.Env.Downloads, "setup.exe"));
        File.WriteAllText(f + ":Zone.Identifier", "[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.com/setup.exe\r\n");
        var z = new WindowsZoneReader().Read(f);
        Assert.Equal("https://example.com/setup.exe", z?.HostUrl);
        Assert.Null(new WindowsZoneReader().Read(m.File(Path.Combine(m.Env.Downloads, "plain.txt"))));
    }
}

public class InstallerMatcherTests
{
    static readonly InstalledProgram[] Programs =
    [
        new("Slack", "4.41.105"), new("Docker Desktop", "4.50.0"), new("Zoom Workplace", "6.2.11"),
        new("Microsoft Visual Studio Code (User)", "1.95.3"), new("7-Zip 24.08 (x64)", "24.08"), new("Google Chrome"),
    ];

    [Theory]
    [InlineData("SlackSetup-4.41.105-x64.exe", "Slack")]
    [InlineData("Docker Desktop Installer.exe", "Docker Desktop")]
    [InlineData("VSCodeUserSetup-x64-1.95.3.exe", "Microsoft Visual Studio Code (User)")]
    [InlineData("ChromeSetup.exe", "Google Chrome")]
    [InlineData("7z2408-x64.exe", "7-Zip 24.08 (x64)")]
    public void MatchesInstalledPrograms(string file, string program) => Assert.Equal(program, InstallerMatcher.Match(file, Programs)?.Name);

    [Theory]
    [InlineData("blender-4.2.3-windows-x64.msi")]
    [InlineData("Win11_24H2_English_x64.iso")]
    [InlineData("setup.exe")]
    public void UnknownInstallersDoNotMatch(string file) => Assert.Null(InstallerMatcher.Match(file, Programs));

    [Theory]
    [InlineData("1.95.3", new long[] { 1, 95, 3 })]
    [InlineData("1.96.0.1", new long[] { 1, 96, 0, 1 })]
    [InlineData("v2", new long[] { 2 })]
    [InlineData("24.08", new long[] { 24, 8 })]
    [InlineData(" 6.2.11 (52434)", new long[] { 6, 2, 11 })]
    [InlineData("4.50.0-beta", new long[] { 4, 50, 0 })]
    public void ParsesVersions(string text, long[] parts) => Assert.Equal(parts, InstallerMatcher.ParseVersion(text)!);

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("latest")]
    [InlineData("1.0rc1")]
    [InlineData("24H2")]
    [InlineData("v")]
    [InlineData("1.2.3.4.5.6.7")]
    [InlineData("12345678901")]
    public void JunkIsNoVersion(string? text) => Assert.Null(InstallerMatcher.ParseVersion(text));

    [Theory]
    [InlineData("VSCodeUserSetup-x64-1.96.0.exe", "1.95.3", InstallerVersion.Newer)]
    [InlineData("VSCodeUserSetup-x64-1.95.3.exe", "1.95.3", InstallerVersion.Same)]
    [InlineData("VSCodeUserSetup-x64-1.96.exe", "1.96.0.0", InstallerVersion.Same)]
    [InlineData("SlackSetup-4.40.0-x64.exe", "4.41.105", InstallerVersion.Older)]
    [InlineData("Tool_v2_setup.exe", "1.9", InstallerVersion.Newer)]
    [InlineData("ChromeSetup.exe", "131.0", InstallerVersion.NoVersion)]
    [InlineData("Setup-64bit.exe", "1.0", InstallerVersion.NoVersion)]
    [InlineData("App-1.0rc1.exe", "1.0", InstallerVersion.Unknown)]
    [InlineData("App-2.0.exe", null, InstallerVersion.Unknown)]
    [InlineData("App-2.0.exe", "build 7", InstallerVersion.Unknown)]
    public void ComparesInstallerWithInstalledVersion(string file, string? installed, InstallerVersion expected) =>
        Assert.Equal(expected, InstallerMatcher.CompareToInstalled(file, installed));

    [Fact]
    public void ExtensionsAndZips()
    {
        Assert.True(InstallerMatcher.IsInstallerExtension("a.MSI"));
        Assert.True(InstallerMatcher.IsInstallerExtension("a.msixbundle"));
        Assert.False(InstallerMatcher.IsInstallerExtension("a.pdf"));
        Assert.True(InstallerMatcher.ZipLooksLikeInstaller(["tool/ToolSetup.exe", "readme.txt"]));
        Assert.False(InstallerMatcher.ZipLooksLikeInstaller(["photos/1.jpg", "photos/2.jpg"]));
        Assert.False(InstallerMatcher.ZipLooksLikeInstaller(["portable/app.exe"]));
    }
}

public class DownloadsScannerTests
{
    [Fact]
    public void ListsDownloadsWithSourceAndInstallers()
    {
        using var m = new TempMachine();
        var dl = m.Env.Downloads;
        var setup = m.File(Path.Combine(dl, "SlackSetup.exe"), 9000, 60);
        var other = m.File(Path.Combine(dl, "blender-4.2.msi"), 9000, 5);
        var pdf = m.File(Path.Combine(dl, "report.pdf"), 4000, 2);
        m.File(Path.Combine(dl, "big.zip.crdownload"), 4000);
        m.File(Path.Combine(dl, "folder", "inside.txt"), 100);
        var zones = new StaticZoneReader(new Dictionary<string, string>
        {
            [setup] = "[ZoneTransfer]\nZoneId=3\nHostUrl=https://downloads.slack-edge.com/SlackSetup.exe\nReferrerUrl=https://slack.com/downloads",
            [pdf] = "[ZoneTransfer]\nZoneId=3\nLastWriterPackageFamilyName=Microsoft.OutlookForWindows_8wekyb3d8bbwe",
        });
        var mail = m.File(Path.Combine(m.Env.LocalAppData, "Microsoft", "Windows", "INetCache", "Content.Outlook", "AB12CD34", "invoice.pdf"), 3000, 10);

        var scanner = new DownloadsScanner(m.Env, zones, new StaticInstalledPrograms(new InstalledProgram("Slack", "4.41")), new DirectorySizer(new RoundedAllocatedSize()));
        var r = scanner.Scan();

        Assert.False(r.DownloadsUnreadable);
        var items = r.Result.Items.ToDictionary(i => Path.GetFileName(i.Path));
        Assert.DoesNotContain("big.zip.crdownload", items.Keys);
        Assert.True(items["folder"].IsDirectory);

        var s = items["SlackSetup.exe"];
        Assert.Equal(DownloadKinds.Installer, s.CategoryId);
        Assert.Equal(Risk.Safe, s.Risk);
        Assert.Equal("installed", s.Tag);
        Assert.Contains("slack.com", s.Detail);
        Assert.Equal(Risk.Review, items["blender-4.2.msi"].Risk);
        Assert.Contains("Outlook", items["report.pdf"].Reason);
        Assert.All(r.Result.Items, i => Assert.False(i.SelectedByDefault));

        var mailItem = Assert.Single(r.Result.Items, i => i.CategoryId == DownloadKinds.Mail);
        Assert.Equal(mail, mailItem.Path);

        // Scope: user data via the Recycle Bin, plus the mail cache roots only.
        var scope = scanner.Scope();
        Assert.True(scope.AllowsUserData);
        var policy = new Safety.SafetyPolicy(m.Env);
        Assert.True(policy.Check(setup, scope).Allowed);
        Assert.True(policy.Check(mail, scope).Allowed);
        Assert.False(policy.Check(Path.Combine(m.Env.LocalAppData, "Other", "x.txt"), scope).Allowed);
    }

    [Fact]
    public void AnInstallerNewerThanTheInstalledVersionIsForReview()
    {
        using var m = new TempMachine();
        var dl = m.Env.Downloads;
        m.File(Path.Combine(dl, "VSCodeUserSetup-x64-1.96.0.exe"), 9000, 3);
        m.File(Path.Combine(dl, "VSCodeUserSetup-x64-1.95.3.exe"), 9000, 30);
        m.File(Path.Combine(dl, "VSCodeUserSetup-x64-1.94.0.exe"), 9000, 60);
        var programs = new StaticInstalledPrograms(new InstalledProgram("Microsoft Visual Studio Code (User)", "1.95.3"));
        var r = new DownloadsScanner(m.Env, new StaticZoneReader(new Dictionary<string, string>()), programs, new DirectorySizer(new RoundedAllocatedSize())).Scan();
        var items = r.Result.Items.ToDictionary(i => Path.GetFileName(i.Path));

        var newer = items["VSCodeUserSetup-x64-1.96.0.exe"];
        Assert.Equal(Risk.Review, newer.Risk);
        Assert.NotEqual("installed", newer.Tag);
        Assert.False(newer.SelectedByDefault);
        Assert.StartsWith("Newer than installed 1.95.3", newer.Detail);
        Assert.Equal(Risk.Safe, items["VSCodeUserSetup-x64-1.95.3.exe"].Risk);
        Assert.Equal("installed", items["VSCodeUserSetup-x64-1.94.0.exe"].Tag);
    }
}
