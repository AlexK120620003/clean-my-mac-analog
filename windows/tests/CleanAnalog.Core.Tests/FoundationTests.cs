using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Rules;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Tests;

/// <summary>A throwaway fake machine under %TEMP% (same layout as demo mode).</summary>
public sealed class TempMachine : IDisposable
{
    public string Root { get; } = Path.Combine(Path.GetTempPath(), "ca-test-" + Guid.NewGuid().ToString("N")[..8]);
    public PathEnvironment Env { get; }
    public TempMachine()
    {
        Env = PathEnvironment.Demo(Root);
        foreach (var d in new[] { Env.LocalAppData, Env.RoamingAppData, Env.Temp, Env.Documents, Env.Downloads, Env.Windows, Env.ProgramFiles })
            Directory.CreateDirectory(d);
    }
    public string File(string path, int bytes = 5000, int ageDays = 0)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        System.IO.File.WriteAllBytes(path, new byte[bytes]);
        if (ageDays > 0) System.IO.File.SetLastWriteTime(path, DateTime.Now.AddDays(-ageDays));
        return path;
    }
    public void Dispose() { try { Directory.Delete(Root, true); } catch { } }
}

public class SafetyPolicyTests
{
    [Fact]
    public void BlocksSystemRootsAndHome()
    {
        using var m = new TempMachine();
        var p = new SafetyPolicy(m.Env);
        var scope = RemovalScope.Roots(m.Env.LocalAppData);
        Assert.False(p.Check(m.Env.UserProfile, scope).Allowed);
        Assert.False(p.Check(Path.Combine(m.Env.Windows, "Temp", "x"), scope).Allowed);
        Assert.False(p.Check(Path.Combine(m.Env.ProgramFiles, "App"), scope).Allowed);
        Assert.False(p.Check("relative\\path", scope).Allowed);
        Assert.False(p.Check(Path.Combine(m.Env.LocalAppData, "..", "x"), scope).Allowed);
    }

    [Fact]
    public void ShallowRootsAreNotRoots()
    {
        using var m = new TempMachine();
        var p = new SafetyPolicy(m.Env);
        // %LOCALAPPDATA% itself is too broad to be a whitelist root.
        Assert.False(p.Check(Path.Combine(m.Env.LocalAppData, "App", "Cache"), RemovalScope.Roots(m.Env.LocalAppData)).Allowed);
        Assert.True(p.Check(Path.Combine(m.Env.LocalAppData, "App", "Cache"), RemovalScope.Roots(Path.Combine(m.Env.LocalAppData, "App"))).Allowed);
        // The root folder itself is never removed.
        Assert.False(p.Check(Path.Combine(m.Env.LocalAppData, "App"), RemovalScope.Roots(Path.Combine(m.Env.LocalAppData, "App"))).Allowed);
    }

    [Fact]
    public void UserDataOnlyForUserFileModulesAndOnlyToBin()
    {
        using var m = new TempMachine();
        var p = new SafetyPolicy(m.Env);
        var doc = Path.Combine(m.Env.Documents, "big.iso");
        Assert.False(p.Check(doc, RemovalScope.Roots(m.Env.Documents)).Allowed);
        var user = new RemovalScope { AllowsUserData = true };
        Assert.True(p.Check(doc, user).Allowed);
        Assert.False(p.Check(doc, user, permanent: true).Allowed);
        Assert.False(p.Check(m.Env.Documents, user).Allowed);
        Assert.False(p.Check(Path.Combine(m.Env.UserProfile, "loose.bin"), user).Allowed);
        Assert.True(p.Check(Path.Combine(m.Env.UserProfile, "source", "vm.vhdx"), user).Allowed);
    }

    [Fact]
    public void ExclusionsAndBlacklistBeatWhitelist()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Env.LocalAppData, "App");
        var p = new SafetyPolicy(m.Env, [Path.Combine(root, "Keep")]);
        Assert.False(p.Check(Path.Combine(root, "Keep", "a"), RemovalScope.Roots(root)).Allowed);
        Assert.False(p.Check(Path.Combine(root, "mail.pst"), RemovalScope.Roots(root)).Allowed);
        Assert.True(p.Check(Path.Combine(root, "Cache"), RemovalScope.Roots(root)).Allowed);
    }

    [Theory]
    [InlineData("thumbcache_256.db", "thumbcache_*.db", true)]
    [InlineData("Thumbcache_x.DB", "thumbcache_*.db", true)]
    [InlineData("iconcache.db", "thumbcache_*.db", false)]
    [InlineData("a.sock", "*.sock", true)]
    [InlineData("abc", "a?c", true)]
    public void Glob(string name, string pattern, bool expected) => Assert.Equal(expected, PathUtil.GlobMatch(name, pattern));
}

public class RuleScannerTests
{
    static RuleScanner Scanner(TempMachine m, params string[] running) =>
        new(m.Env, new SafetyPolicy(m.Env), new StaticProcessNames(running), new DirectorySizer(new RoundedAllocatedSize()));

    [Fact]
    public void FindsAppCachesWithAppFolderAsRoot()
    {
        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.RoamingAppData, "Slack", "Cache", "data"));
        m.File(Path.Combine(m.Env.RoamingAppData, "Slack", "settings.json"));
        var rule = new CleanupRule { Id = "c", Title = "c", Paths = ["%APPDATA%\\*\\Cache"], Kind = "dir", Label = "{0}", Reason = "r", Risk = Risk.Safe };
        var r = Scanner(m).Scan([rule]);
        var item = Assert.Single(r.Items);
        Assert.Equal("Slack", item.Name);
        Assert.Equal(Path.Combine(m.Env.RoamingAppData, "Slack"), item.Root);
        Assert.True(item.SelectedByDefault);
    }

    [Fact]
    public void SkipsRunningAppsYoungFilesExclusionsAndEmpty()
    {
        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.RoamingAppData, "Slack", "Cache", "data"));
        m.File(Path.Combine(m.Env.Temp, "old.tmp"), ageDays: 10);
        m.File(Path.Combine(m.Env.Temp, "new.tmp"));
        m.File(Path.Combine(m.Env.Temp, "CleanAnalog-x.tmp"), ageDays: 10);
        Directory.CreateDirectory(Path.Combine(m.Env.Temp, "emptydir"));
        var cache = new CleanupRule { Id = "c", Title = "c", Paths = ["%APPDATA%\\*\\Cache"], SkipIfCaptureRunning = true, Reason = "r" };
        var temp = new CleanupRule { Id = "t", Title = "t", Paths = ["%TEMP%\\*"], MinAgeDays = 3, Exclude = ["CleanAnalog*"], Reason = "r" };
        var r = Scanner(m, "slack.exe").Scan([cache, temp]);
        var item = Assert.Single(r.Items);
        Assert.EndsWith("old.tmp", item.Path);
    }

    [Fact]
    public void BuiltInRulesParseAndEachPathShownOnce()
    {
        var set = RuleSet.LoadBuiltIn();
        Assert.True(set.Rules.Count > 30);
        Assert.All(set.Rules, r => Assert.False(string.IsNullOrWhiteSpace(r.Reason)));
        Assert.All(set.Rules.Select(r => r.GroupName), g => Assert.NotNull(set.GroupInfo(g)));

        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.LocalAppData, "npm-cache", "_cacache", "x"));
        var r = Scanner(m).Scan(set.Rules.Where(x => x.Special == null));
        Assert.Single(r.Items, i => i.CategoryId == "npm-cache");
        Assert.Equal(r.Items.Count, r.Items.Select(i => i.Path).Distinct(StringComparer.OrdinalIgnoreCase).Count());
    }
}

public class SafeRemoverTests
{
    static (SafeRemover, OperationJournal, string) Make(TempMachine m)
    {
        var journal = new OperationJournal(Path.Combine(m.Root, "ops.jsonl"));
        var bin = new FolderRecycleBin(Path.Combine(m.Root, "bin"));
        return (new SafeRemover(bin, new FileDeleter(), new DriveVolumeInfo(), journal, () => new SafetyPolicy(m.Env)), journal, bin.GetType().Name);
    }

    static ScanItem Item(string path, string root, bool admin = false) => new()
    {
        Path = path, ModuleId = "junk", Root = root, SizeBytes = 4096, RequiresAdmin = admin,
    };

    [Fact]
    public void DryRunChangesNothingButReports()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Env.LocalAppData, "App");
        var f = m.File(Path.Combine(root, "Cache", "a"));
        var (remover, journal, _) = Make(m);
        var items = new[] { Item(Path.Combine(root, "Cache"), root) };
        var rep = remover.Remove(items, new RemoveRequest { ModuleId = "junk", Scope = items.ScopeFromItems(), DryRun = true });
        Assert.True(File.Exists(f));
        Assert.Single(rep.Removed);
        Assert.True(journal.ReadAll().Single().DryRun);
    }

    [Fact]
    public void TrashThenUndoRestores()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Env.LocalAppData, "App");
        var f = m.File(Path.Combine(root, "Cache", "a"));
        var (remover, _, _) = Make(m);
        var items = new[] { Item(Path.Combine(root, "Cache"), root) };
        var rep = remover.Remove(items, new RemoveRequest { ModuleId = "junk", Scope = items.ScopeFromItems(), DryRun = false });
        Assert.False(File.Exists(f));
        Assert.True(rep.CanUndo);
        var undo = remover.Undo(rep);
        Assert.Equal(1, undo.Restored);
        Assert.True(File.Exists(f));
    }

    [Fact]
    public void RefusesOutsideScopeAdminAndMissing()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Env.LocalAppData, "App");
        var doc = m.File(Path.Combine(m.Env.Documents, "keep.docx"));
        var (remover, _, _) = Make(m);
        var items = new[]
        {
            Item(doc, root),
            Item(Path.Combine(root, "gone"), root),
            Item(Path.Combine(root, "admin"), root, admin: true),
        };
        var rep = remover.Remove(items, new RemoveRequest { ModuleId = "junk", Scope = RemovalScope.Roots(root), DryRun = false });
        Assert.True(File.Exists(doc));
        Assert.Equal(2, rep.Failed.Count);
        Assert.Single(rep.SkippedAdmin);
        Assert.Contains(rep.Failed, f => f.Message == "No longer exists");
    }

    [Fact]
    public void JournalSkipsDamagedLines()
    {
        using var m = new TempMachine();
        var path = Path.Combine(m.Root, "j.jsonl");
        var j = new OperationJournal(path);
        j.Append(new OperationRecord { Module = "junk", Succeeded = 1 });
        File.AppendAllText(path, "{not json\n");
        j.Append(new OperationRecord { Module = "junk", Succeeded = 2 });
        Assert.Equal(2, j.ReadAll().Count);
    }
}
