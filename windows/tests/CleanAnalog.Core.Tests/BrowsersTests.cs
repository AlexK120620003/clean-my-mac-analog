using CleanAnalog.Core.Browsers;

namespace CleanAnalog.Core.Tests;

public class ExtensionManifestTests
{
    [Fact]
    public void ParsesChromiumManifestWithAllSitesAccess()
    {
        var p = ExtensionManifest.ParseChromium("""{"name":"uBlock Origin","version":"1.60.0","description":"Blocker","permissions":["storage"],"host_permissions":["<all_urls>"],}""");
        Assert.NotNull(p);
        Assert.Equal("uBlock Origin", p!.Name);
        Assert.Equal("1.60.0", p.Version);
        Assert.True(p.AllSites);
        Assert.False(p.IsTheme);
    }

    [Fact]
    public void ContentScriptsOnEverySiteCountAsAllSites()
    {
        var p = ExtensionManifest.ParseChromium("""{"name":"X","content_scripts":[{"matches":["https://*/*"]}]}""");
        Assert.True(p!.AllSites);
        var narrow = ExtensionManifest.ParseChromium("""{"name":"Y","permissions":["https://example.com/*"],"optional_host_permissions":["<all_urls>"]}""");
        Assert.False(narrow!.AllSites);
    }

    [Fact]
    public void ResolvesLocalizedNames()
    {
        const string messages = """{"appName":{"message":"Bitwarden Password Manager"},"appDesc":{"message":"Secure"}}""";
        var p = ExtensionManifest.ParseChromium("""{"name":"__MSG_appName__","description":"__MSG_APPDESC__","default_locale":"en"}""",
            key => ExtensionManifest.Message(messages, key));
        Assert.Equal("Bitwarden Password Manager", p!.Name);
        Assert.Equal("Secure", p.Description);
        Assert.Equal("en", p.DefaultLocale);
        Assert.Null(ExtensionManifest.ParseChromium("""{"name":"__MSG_missing__"}""", _ => null));
        Assert.Null(ExtensionManifest.ParseChromium("not json"));
        Assert.True(ExtensionManifest.ParseChromium("""{"name":"Dark","theme":{}}""")!.IsTheme);
    }

    [Fact]
    public void ReadsEnabledStatesFromPreferences()
    {
        var s = ExtensionManifest.ChromiumEnabledStates("""
            {"extensions":{"settings":{
              "a":{"state":1},
              "b":{"state":0},
              "c":{"disable_reasons":[1]},
              "d":{"disable_reasons":0},
              "e":{"path":"x"}
            }}}
            """);
        Assert.True(s["a"]);
        Assert.False(s["b"]);
        Assert.False(s["c"]);
        Assert.True(s["d"]);
        Assert.False(s.ContainsKey("e"));
        Assert.Empty(ExtensionManifest.ChromiumEnabledStates("{}"));
    }

    [Fact]
    public void ParsesFirefoxExtensionsJson()
    {
        var list = ExtensionManifest.ParseFirefox("""
            {"addons":[
              {"id":"uBlock0@raymondhill.net","type":"extension","location":"app-profile","version":"1.60.0","active":true,"defaultLocale":{"name":"uBlock Origin"},"userPermissions":{"origins":["<all_urls>"]}},
              {"id":"off@x","type":"extension","location":"profile","active":false,"userDisabled":true,"defaultLocale":{"name":"Turned off"}},
              {"id":"theme@x","type":"theme","location":"profile","active":true},
              {"id":"formautofill@mozilla.org","type":"extension","location":"app-builtin","active":true}
            ]}
            """);
        Assert.Equal(2, list.Count);
        var ub = list[0];
        Assert.Equal("uBlock Origin", ub.Name);
        Assert.True(ub.Active);
        Assert.True(ub.AllSites);
        Assert.False(list[1].Active);
    }

    [Fact]
    public void ScannerGroupsProfilesAndMarksPolicyExtensions()
    {
        using var m = new TempMachine();
        var ud = Path.Combine(m.Env.LocalAppData, "Google", "Chrome", "User Data");
        void Ext(string profile, string id, string ver, string manifest)
        {
            var d = Path.Combine(ud, profile, "Extensions", id, ver);
            Directory.CreateDirectory(d);
            File.WriteAllText(Path.Combine(d, "manifest.json"), manifest);
        }
        const string id = "cjpalhdlnbpafiamejdnhcphjbkeiagm";
        Ext("Default", id, "1.59.0_0", """{"name":"uBlock Origin","version":"1.59.0"}""");
        Ext("Default", id, "1.60.0_0", """{"name":"uBlock Origin","version":"1.60.0","host_permissions":["<all_urls>"]}""");
        Ext("Profile 1", id, "1.60.0_0", """{"name":"uBlock Origin","version":"1.60.0","host_permissions":["<all_urls>"]}""");
        Ext("Default", "aaaabbbbccccddddeeeeffffgggghhhh", "1.0_0", """{"name":"Forced","version":"1.0"}""");
        File.WriteAllText(Path.Combine(ud, "Default", "Preferences"), """{"extensions":{"settings":{"aaaabbbbccccddddeeeeffffgggghhhh":{"state":0}}}}""");

        var list = new ExtensionScanner(m.Env, new ForcedPolicy("aaaabbbbccccddddeeeeffffgggghhhh")).Scan();
        var ub = Assert.Single(list, e => e.Id == id);
        Assert.Equal("1.60.0", ub.Version);
        Assert.True(ub.AllSites);
        Assert.Equal(2, ub.Profiles.Count);
        var forced = Assert.Single(list, e => e.Name == "Forced");
        Assert.True(forced.ForcedByPolicy);
        Assert.False(forced.Enabled);
    }

    sealed class ForcedPolicy(string id) : IExtensionPolicyReader
    {
        public IReadOnlySet<string> ForcedIds(BrowserInfo browser) => browser.Id == "chrome" ? new HashSet<string> { id } : new HashSet<string>();
    }
}

public class BrowserProcessTests
{
    [Theory]
    [InlineData("\"chrome.exe\"", BrowserProcessKind.Browser)]
    [InlineData("chrome.exe --type=renderer --renderer-client-id=5", BrowserProcessKind.Pages)]
    [InlineData("chrome.exe --type=gpu-process", BrowserProcessKind.Graphics)]
    [InlineData("chrome.exe --type=utility --utility-sub-type=network.mojom.NetworkService", BrowserProcessKind.Network)]
    [InlineData("chrome.exe --type=utility --utility-sub-type=storage.mojom.StorageService", BrowserProcessKind.Storage)]
    [InlineData("chrome.exe --type=utility --utility-sub-type=audio.mojom.AudioService", BrowserProcessKind.Audio)]
    [InlineData("chrome.exe --type=crashpad-handler", BrowserProcessKind.CrashReporter)]
    public void ClassifiesChromium(string cmd, BrowserProcessKind kind) => Assert.Equal(kind, BrowserProcesses.Classify(BrowserFamily.Chromium, cmd));

    [Theory]
    [InlineData("firefox.exe", BrowserProcessKind.Browser)]
    [InlineData("firefox.exe -contentproc -childID 3 -isForBrowser 12 tab", BrowserProcessKind.Pages)]
    [InlineData("firefox.exe -contentproc 8 gpu", BrowserProcessKind.Graphics)]
    [InlineData("firefox.exe -contentproc 9 socket", BrowserProcessKind.Network)]
    [InlineData("firefox.exe -contentproc 9 rdd", BrowserProcessKind.Plugins)]
    public void ClassifiesFirefox(string cmd, BrowserProcessKind kind) => Assert.Equal(kind, BrowserProcesses.Classify(BrowserFamily.Firefox, cmd));

    [Fact]
    public void GroupsByBrowserAndSumsMemory()
    {
        var groups = BrowserProcesses.Group(
        [
            new ProcessSnapshot(1, "chrome.exe", @"C:\Program Files\Google\Chrome\Application\chrome.exe", "chrome.exe", 100, TimeSpan.FromSeconds(1)),
            new ProcessSnapshot(2, "chrome.exe", @"C:\Program Files\Google\Chrome\Application\chrome.exe", "chrome.exe --type=renderer", 50, TimeSpan.FromSeconds(2)),
            new ProcessSnapshot(3, "msedge.exe", @"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe", "msedge.exe", 70, TimeSpan.Zero),
            new ProcessSnapshot(4, "notepad.exe", @"C:\Windows\notepad.exe", "notepad.exe", 10, TimeSpan.Zero),
        ]);
        Assert.Equal(2, groups.Count);
        var chrome = Assert.Single(groups, g => g.Browser.Id == "chrome");
        Assert.Equal(150, chrome.MemoryBytes);
        Assert.Equal([1], chrome.MainPids);
        Assert.Equal(TimeSpan.FromSeconds(3), chrome.CpuTime);
    }
}
