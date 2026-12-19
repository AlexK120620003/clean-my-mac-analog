using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Tests;

public class StartupApprovedTests
{
    [Fact]
    public void EncodesLikeTaskManager()
    {
        var on = StartupApproved.Encode(true);
        Assert.Equal(new byte[] { 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, on);
        var at = new DateTimeOffset(2026, 5, 1, 10, 0, 0, TimeSpan.Zero);
        var off = StartupApproved.Encode(false, at);
        Assert.Equal(12, off.Length);
        Assert.Equal(3, off[0]);
        Assert.Equal(at.ToFileTime(), BitConverter.ToInt64(off, 4));
        Assert.False(StartupApproved.IsEnabled(off));
        Assert.Equal(at, StartupApproved.DisabledAt(off));
        Assert.True(StartupApproved.IsEnabled(on));
        Assert.Null(StartupApproved.DisabledAt(on));
    }

    [Theory]
    [InlineData(new byte[] { 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, true)]
    [InlineData(new byte[] { 0x06, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, true)]
    [InlineData(new byte[] { 0x03, 0, 0, 0, 0x9C, 0x35, 0xEC, 0x49, 0xED, 0x34, 0xDB, 0x01 }, false)]
    [InlineData(new byte[] { 0x01, 0, 0, 0, 0x20, 0x78, 0x1F, 0x60, 0x48, 0xB2, 0xDC, 0x01 }, false)]
    [InlineData(new byte[] { 0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, false)]
    public void DecodesRealValues(byte[] value, bool enabled)
    {
        Assert.Equal(enabled, StartupApproved.IsEnabled(value));
        if (!enabled && BitConverter.ToInt64(value, 4) == 0) Assert.Null(StartupApproved.DisabledAt(value));
    }

    [Fact]
    public void MissingValueMeansOn()
    {
        Assert.True(StartupApproved.IsEnabled(null));
        Assert.True(StartupApproved.IsEnabled([]));
    }

    [Fact]
    public void ToggleAndRevertRestoreTheExactPreviousValue()
    {
        var reg = new MemoryRegistry();
        var original = new byte[] { 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        reg.SetBinary(RegHive.CurrentUser, StartupApproved.Run, "Spotify", original);
        var item = new StartupItem
        {
            Id = "x", Name = "Spotify", Location = "HKCU", Kind = StartupKind.RunKey, ApprovedValue = original,
            Slot = new ApprovedSlot(RegHive.CurrentUser, StartupApproved.Run, "Spotify"),
        };
        var change = StartupToggle.Plan(item, enable: false)!;
        StartupToggle.Apply(reg, change);
        Assert.False(StartupApproved.IsEnabled(reg.Values(RegHive.CurrentUser, StartupApproved.Run)!.Bin("Spotify")));
        StartupToggle.Revert(reg, change);
        Assert.Equal(original, reg.Values(RegHive.CurrentUser, StartupApproved.Run)!.Bin("Spotify"));

        // No value before: revert deletes it again.
        var fresh = item with { ApprovedValue = null, Slot = new ApprovedSlot(RegHive.CurrentUser, StartupApproved.Run, "New") };
        var c2 = StartupToggle.Plan(fresh, false)!;
        StartupToggle.Apply(reg, c2);
        Assert.NotNull(reg.Values(RegHive.CurrentUser, StartupApproved.Run)!.Bin("New"));
        StartupToggle.Revert(reg, c2);
        Assert.Null(reg.Values(RegHive.CurrentUser, StartupApproved.Run)!.Bin("New"));

        Assert.Null(StartupToggle.DecodePrevious(StartupToggle.EncodePrevious(null)));
        Assert.Equal(original, StartupToggle.DecodePrevious(StartupToggle.EncodePrevious(original)));
        // Tasks, services and RunOnce are not switched through StartupApproved.
        Assert.Null(StartupToggle.Plan(item with { Kind = StartupKind.Service }, false));
    }
}

public class ScheduledTaskXmlTests
{
    internal const string Sample = "\r\n<Tasks>\r\n\r\n\r\n<!-- \\Launch Helper -->\r\n<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n" +
        "<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">" +
        "<RegistrationInfo><Author>Vendor</Author><Description>Starts the helper</Description></RegistrationInfo>" +
        "<Principals><Principal id=\"Author\"><UserId>S-1-5-21-1</UserId></Principal></Principals>" +
        "<Settings><Enabled>false</Enabled></Settings>" +
        "<Triggers><LogonTrigger><Enabled>true</Enabled></LogonTrigger></Triggers>" +
        "<Actions Context=\"Author\"><Exec><Command>\"C:\\Program Files\\Vendor\\helper.exe\"</Command><Arguments>--tray</Arguments></Exec></Actions></Task>\r\n\r\n" +
        "<!-- \\Microsoft\\Windows\\Defrag\\ScheduledDefrag -->\r\n<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n" +
        "<Task version=\"1.4\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\"><Triggers><BootTrigger /></Triggers>" +
        "<Actions><Exec><Command>%windir%\\system32\\defrag.exe</Command></Exec></Actions></Task>\r\n\r\n" +
        "<!-- \\Daily -->\r\n<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\"><Triggers><CalendarTrigger /></Triggers></Task>\r\n" +
        "<!-- \\Broken -->\r\n<Task><not closed\r\n</Tasks>\r\n";

    [Fact]
    public void ParsesTasks()
    {
        var tasks = ScheduledTaskXml.Parse(Sample);
        Assert.Equal(3, tasks.Count);
        var t = tasks[0];
        Assert.Equal("\\Launch Helper", t.Path);
        Assert.False(t.Enabled);
        Assert.True(t.AtLogon);
        Assert.False(t.AtBoot);
        Assert.Equal("C:\\Program Files\\Vendor\\helper.exe", t.Command);
        Assert.Equal("--tray", t.Arguments);
        Assert.Equal("Vendor", t.Author);
        Assert.True(tasks[1].AtBoot);
        Assert.False(tasks[2].AtLogon);
    }
}

public class StartupScannerTests
{
    sealed class Runner(string tasksXml) : ICommandRunner
    {
        public Task<CommandResult> RunAsync(string fileName, IReadOnlyList<string> args, TimeSpan? timeout = null, CancellationToken ct = default) =>
            Task.FromResult(new CommandResult(0, tasksXml, ""));
    }
    sealed class Sigs : ISignatureChecker
    {
        public SignatureInfo Check(string path) => path.Contains("Vendor") ? new SignatureInfo(SignatureStatus.Signed, "Vendor Inc") : new SignatureInfo(SignatureStatus.Unsigned, null);
    }
    sealed class Links(string target) : IShortcutResolver
    {
        public ShortcutInfo? Resolve(string lnkPath) => new(target, "--min");
    }
    sealed class Services(string windows) : IServiceSource
    {
        public IReadOnlyList<ServiceInfo> AutoStart() =>
        [
            new("VendorSvc", "Vendor Service", "Auto", true, "Running", "\"C:\\Nowhere\\Vendor\\svc.exe\" -k", "Keeps it fresh"),
            new("Spooler", "Print Spooler", "Auto", false, "Running", Path.Combine(windows, "System32", "spoolsv.exe"), null),
        ];
    }

    [Fact]
    public async Task ReadsRunKeysFoldersTasksAndServices()
    {
        using var m = new TempMachine();
        var env = m.Env;
        var exe = m.File(Path.Combine(env.ProgramFiles, "Vendor", "app.exe"));
        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, StartupScanner.RunPath, values: new Dictionary<string, object?>
        {
            ["Vendor App"] = $"\"{exe}\" --background",
            ["Gone"] = Path.Combine(env.ProgramFiles, "Gone", "gone.exe") + " /tray",
        });
        reg.SetBinary(RegHive.CurrentUser, StartupApproved.Run, "Gone", StartupApproved.Encode(false));
        reg.Key(RegHive.LocalMachine, StartupScanner.RunPath, RegView.Registry32, new Dictionary<string, object?> { ["Legacy"] = exe });
        reg.Key(RegHive.CurrentUser, StartupScanner.RunOncePath, values: new Dictionary<string, object?> { ["!Finish"] = exe });
        var lnk = m.File(Path.Combine(StartupScanner.UserStartupFolder(env), "Tray.lnk"), 10);
        m.File(Path.Combine(StartupScanner.UserStartupFolder(env), "desktop.ini"), 10);

        var scanner = new StartupScanner(env, reg, new Links(exe), new Sigs(), new Runner(ScheduledTaskXmlTests.Sample), new Services(env.Windows));
        var r = await scanner.ScanAsync();

        var vendor = r.Items.Single(i => i.Name == "Vendor App");
        Assert.True(vendor.Enabled);
        Assert.Equal(exe, vendor.Executable);
        Assert.Equal("--background", vendor.Arguments);
        Assert.Equal(SignatureStatus.Signed, vendor.Signature.Status);
        Assert.False(vendor.NeedsAdmin);

        var gone = r.Items.Single(i => i.Name == "Gone");
        Assert.True(gone.ProgramMissing);
        Assert.False(gone.Enabled);
        Assert.NotNull(gone.DisabledAt);

        var legacy = r.Items.Single(i => i.Name == "Legacy");
        Assert.True(legacy.AllUsers);
        Assert.True(legacy.NeedsAdmin);
        Assert.Equal(StartupApproved.Run32, legacy.Slot!.KeyPath);

        Assert.Equal(StartupKind.RunOnce, r.Items.Single(i => i.Name == "Finish").Kind);

        var tray = r.Items.Single(i => i.Kind == StartupKind.StartupFolder);
        Assert.Equal("Tray", tray.Name);
        Assert.Equal(lnk, tray.FilePath);
        Assert.Equal("Tray.lnk", tray.Slot!.ValueName);
        Assert.Equal(StartupApproved.StartupFolder, tray.Slot.KeyPath);

        var task = r.Items.Single(i => i.Kind == StartupKind.ScheduledTask);
        Assert.Equal("Launch Helper", task.Name);
        Assert.False(task.Enabled);
        Assert.Equal("At sign-in", task.When);
        Assert.Equal(1, r.HiddenWindowsTasks);

        var svc = r.Items.Single(i => i.Kind == StartupKind.Service);
        Assert.Equal("VendorSvc", svc.ServiceName);
        Assert.True(svc.DelayedStart);
        Assert.True(svc.NeedsAdmin);
        Assert.Equal(1, r.HiddenWindowsServices);
        Assert.Empty(r.Problems);
    }
}
