using System.Text.Json;
using CleanAnalog.Core.History;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Rules;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Tests;

public class HistoryTests
{
    static readonly DateTimeOffset Now = new(2026, 6, 20, 12, 0, 0, TimeSpan.Zero);

    static List<OperationRecord> Sample() =>
    [
        new() { Module = "junk", Date = Now.AddDays(-1), Mode = "trash", Succeeded = 3, EstimatedBytes = 300, Paths = [@"C:\Users\a\AppData\Local\Temp\x"] },
        new() { Module = "junk", Date = Now.AddDays(-2), Mode = "trash", DryRun = true, Succeeded = 5, EstimatedBytes = 5000 },
        new() { Module = "junk", Date = Now.AddDays(-3), Mode = "delete", Succeeded = 1, EstimatedBytes = 100, MeasuredBytes = 120, Title = "Rebuildable caches" },
        new() { Module = "email", Date = Now.AddDays(-4), Mode = "action", Succeeded = 400, EstimatedBytes = 9_000_000, Title = "Gmail · Archive · deals" },
        new() { Module = "largeFiles", Date = Now.AddDays(-40), Mode = "trash", Succeeded = 1, Failed = 1, EstimatedBytes = 1000, Paths = [@"C:\Users\a\Videos\big.mp4"] },
        new() { Module = "maintenance", Date = Now.AddDays(-5), Mode = "action", Succeeded = 1, Title = "Flush DNS cache" },
    ];

    [Fact]
    public void FiltersByModuleModeDryRunAndText()
    {
        var all = Sample();
        Assert.Equal(6, OperationHistory.Filter(all, new HistoryFilter()).Count);
        Assert.Equal(3, OperationHistory.Filter(all, new HistoryFilter { Module = "junk" }).Count);
        Assert.Equal(2, OperationHistory.Filter(all, new HistoryFilter { Module = "junk", IncludeDryRuns = false }).Count);
        Assert.Equal(3, OperationHistory.Filter(all, new HistoryFilter { Mode = HistoryModeFilter.Trash }).Count);
        Assert.Single(OperationHistory.Filter(all, new HistoryFilter { Mode = HistoryModeFilter.Deleted }));
        Assert.Equal(2, OperationHistory.Filter(all, new HistoryFilter { Mode = HistoryModeFilter.Actions }).Count);
        Assert.Single(OperationHistory.Filter(all, new HistoryFilter { Text = "big.MP4" }));
        Assert.Single(OperationHistory.Filter(all, new HistoryFilter { Text = "dns" }));
        var newestFirst = OperationHistory.Filter(all, new HistoryFilter());
        Assert.True(newestFirst.Zip(newestFirst.Skip(1)).All(p => p.First.Date >= p.Second.Date));
    }

    [Fact]
    public void TotalsCountRealDiskSpaceOnly()
    {
        var t = OperationHistory.Totals(Sample(), Now);
        // 300 + 120 (measured delete) + 1000; email never counts; dry runs are separate.
        Assert.Equal(1420, t.AllTime);
        Assert.Equal(420, t.ThisMonth);
        Assert.Equal(1, t.DryRuns);
        Assert.Equal(5000, t.DryRunBytes);
        Assert.Equal(8, t.Weekly.Count);
        Assert.Equal(420, t.Weekly[^1]);
        Assert.Equal(1000, t.Weekly[^6]);
    }

    [Fact]
    public void DestinationsStatusAndUndo()
    {
        var s = Sample();
        Assert.Equal("Recycle Bin", OperationHistory.Destination(s[0]));
        Assert.Equal("Dry run", OperationHistory.Destination(s[1]));
        Assert.Equal("Deleted", OperationHistory.Destination(s[2]));
        Assert.Equal("Gmail", OperationHistory.Destination(s[3]));
        Assert.Equal(HistoryStatusKind.Failed, OperationHistory.Status(s[4]).Kind);
        Assert.True(OperationHistory.CanUndo(s[0]));
        Assert.False(OperationHistory.CanUndo(s[1]));
        Assert.False(OperationHistory.CanUndo(s[2]));
        Assert.False(OperationHistory.CanUndo(s[3]));
        Assert.Equal(new[] { "junk", "largeFiles", "email", "maintenance" }, OperationHistory.Modules(s, ["junk", "largeFiles", "email"]).Take(3).Append("maintenance"));
    }

    [Fact]
    public void ExportsJsonLinesJsonAndCsv()
    {
        var s = Sample();
        var lines = HistoryExport.Render(s, HistoryExportFormat.JsonLines).Split('\n', StringSplitOptions.RemoveEmptyEntries);
        Assert.Equal(6, lines.Length);
        Assert.Equal("junk", JsonDocument.Parse(lines[0]).RootElement.GetProperty("module").GetString());
        Assert.Equal(6, JsonDocument.Parse(HistoryExport.Render(s, HistoryExportFormat.Json)).RootElement.GetArrayLength());
        var csv = HistoryExport.Render(s, HistoryExportFormat.Csv).Split("\r\n", StringSplitOptions.RemoveEmptyEntries);
        Assert.Equal(7, csv.Length);
        Assert.Equal(string.Join(',', HistoryExport.CsvColumns), csv[0]);
        Assert.Equal(HistoryExportFormat.Csv, HistoryExport.FormatFor(@"C:\x\h.CSV"));
        Assert.Equal(HistoryExportFormat.Json, HistoryExport.FormatFor("h.json"));
        Assert.Equal(HistoryExportFormat.JsonLines, HistoryExport.FormatFor("h.jsonl"));
    }

    [Theory]
    [InlineData("plain", "plain")]
    [InlineData("a,b", "\"a,b\"")]
    [InlineData("say \"hi\"", "\"say \"\"hi\"\"\"")]
    [InlineData("=HYPERLINK(\"x\")", "\"'=HYPERLINK(\"\"x\"\")\"")]
    [InlineData("-1+2", "'-1+2")]
    public void CsvEscaping(string input, string expected) => Assert.Equal(expected, HistoryExport.Escape(input));

    [Fact]
    public void ExportWritesFile()
    {
        using var m = new TempMachine();
        var path = Path.Combine(m.Root, "out.csv");
        HistoryExport.Write(path, Sample());
        Assert.StartsWith("date,module", File.ReadAllText(path));
    }

    [Fact]
    public void UndoFromHistoryRestoresFromBin()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Env.LocalAppData, "App");
        var cache = Path.Combine(root, "Cache");
        m.File(Path.Combine(cache, "a"));
        var binDir = Path.Combine(m.Root, "bin");
        var journal = new OperationJournal(Path.Combine(m.Root, "ops.jsonl"));
        var remover = new SafeRemover(new FolderRecycleBin(binDir), new FileDeleter(), new DriveVolumeInfo(), journal, () => new SafetyPolicy(m.Env));
        var items = new[] { new ScanItem { Path = cache, ModuleId = "junk", Root = root, SizeBytes = 5000 } };
        remover.Remove(items, new RemoveRequest { ModuleId = "junk", Scope = items.ScopeFromItems(), DryRun = false });
        Assert.False(Directory.Exists(cache));

        var record = journal.ReadAll().Single();
        Assert.True(OperationHistory.CanUndo(record));
        var plan = HistoryUndo.Plan(record, new FolderRecycleBinLocator(binDir));
        Assert.Single(plan.Found);
        Assert.Empty(plan.Missing);
        var restored = remover.Undo(HistoryUndo.ReportFor(record, plan.Found));
        Assert.Equal(1, restored.Restored);
        Assert.True(File.Exists(Path.Combine(cache, "a")));

        // A second plan finds nothing: the place is taken again.
        var again = HistoryUndo.Plan(record, new FolderRecycleBinLocator(binDir));
        Assert.Empty(again.Found);
    }

    [Fact]
    public void SeveralFoldersOfTheSameNameEachGoBackToTheirOwnPlace()
    {
        using var m = new TempMachine();
        var binDir = Path.Combine(m.Root, "bin");
        var bin = new FolderRecycleBin(binDir);
        var caches = new[] { "Alpha", "Beta", "Gamma" }.Select(app => Path.Combine(m.Env.LocalAppData, app, "Cache")).ToList();
        foreach (var c in caches) { m.File(Path.Combine(c, Path.GetFileName(Path.GetDirectoryName(c)!) + ".dat")); bin.Recycle(c); }
        Assert.Equal(3, Directory.GetFileSystemEntries(binDir).Length); // the index lives next to the bin, not in it

        var record = new OperationRecord { Module = "junk", Mode = "trash", Succeeded = 3, Paths = caches };
        var plan = HistoryUndo.Plan(record, new FolderRecycleBinLocator(binDir));
        Assert.Equal(3, plan.Found.Count);
        Assert.Equal(3, plan.Found.Select(f => f.BinDataPath).Distinct().Count());
        // Never an entry the index says came from somewhere else.
        Assert.Null(new FolderRecycleBinLocator(binDir).Find(Path.Combine(m.Env.LocalAppData, "Delta", "Cache"), DateTimeOffset.Now));
        foreach (var f in plan.Found)
        {
            Assert.True(bin.Restore(f));
            var app = Path.GetFileName(Path.GetDirectoryName(f.OriginalPath)!);
            Assert.True(File.Exists(Path.Combine(f.OriginalPath, app + ".dat")), f.OriginalPath);
        }

        // An entry from an older bin without index lines still matches by name.
        File.WriteAllText(Path.Combine(binDir, "abcdef123456_notes.txt"), "x");
        var notes = Path.Combine(m.Env.Documents, "notes.txt");
        Assert.NotNull(new FolderRecycleBinLocator(binDir).Find(notes, DateTimeOffset.Now));
    }

    [Fact]
    public void UndoNeverRestoresIntoProtectedPlaces()
    {
        using var m = new TempMachine();
        var binDir = Path.Combine(m.Root, "bin");
        Directory.CreateDirectory(binDir);
        File.WriteAllText(Path.Combine(binDir, "abcdef123456_win.ini"), "x");
        var target = Path.Combine(m.Env.Windows, "win.ini");
        var record = new OperationRecord { Module = "junk", Mode = "trash", Succeeded = 1, Paths = [target] };
        var plan = HistoryUndo.Plan(record, new FolderRecycleBinLocator(binDir));
        var journal = new OperationJournal(Path.Combine(m.Root, "ops.jsonl"));
        var remover = new SafeRemover(new FolderRecycleBin(binDir), new FileDeleter(), new DriveVolumeInfo(), journal, () => new SafetyPolicy(m.Env));
        var result = remover.Undo(HistoryUndo.ReportFor(record, plan.Found));
        Assert.Equal(0, result.Restored);
        Assert.False(File.Exists(target));
    }
}
