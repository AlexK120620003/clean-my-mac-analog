using CleanAnalog.Core.Cli;

namespace CleanAnalog.Core.Tests;

public class CliTests
{
    static CliArgs P(params string[] a) => CliArgs.Parse(a, CleanctlCommands.All);

    [Fact]
    public void NoArgumentsOrHelpFlagsShowHelp()
    {
        Assert.Equal("help", P().Command);
        Assert.Equal("help", P("--help").Command);
        Assert.Equal("help", P("-h").Command);
        Assert.Equal("help", P("/?").Command);
        Assert.True(P("scan", "--help").Has("--help"));
    }

    [Fact]
    public void ParsesFlagsAndOptions()
    {
        var a = P("clean", "--category", "chrome-cache", "--execute", "--yes");
        Assert.Empty(a.Errors);
        Assert.Equal("clean", a.Command);
        Assert.Equal("chrome-cache", a.Option("--category"));
        Assert.True(a.Has("--execute"));
        Assert.True(a.Has("--yes"));
        Assert.False(a.Has("--all"));

        var h = P("HISTORY", "--limit=5", "--module", "junk", "--demo");
        Assert.Equal("history", h.Command);
        Assert.Equal(5, h.IntOption("--limit", 20, 1, 100));
        Assert.Equal("junk", h.Option("--module"));
        Assert.Equal(20, P("history", "--limit", "abc").IntOption("--limit", 20, 1, 100));
        Assert.Equal(100, P("history", "--limit", "5000").IntOption("--limit", 20, 1, 100));
    }

    [Fact]
    public void ABadNumberIsAnErrorNotIgnored()
    {
        Assert.True(P("history").TryIntOption("--limit", 20, 1, 100, out var v, out var e));
        Assert.Equal(20, v);
        Assert.Null(e);
        Assert.True(P("history", "--limit", "7").TryIntOption("--limit", 20, 1, 100, out v, out _));
        Assert.Equal(7, v);
        Assert.False(P("history", "--limit", "abc").TryIntOption("--limit", 20, 1, 100, out _, out e));
        Assert.Contains("whole number", e);
        Assert.False(P("history", "--limit", "0").TryIntOption("--limit", 20, 1, 100, out _, out e));
        Assert.Contains("from 1 to 100", e);
    }

    [Fact]
    public void HistoryJsonKeepsNonLatinTextReadable()
    {
        var json = CleanAnalog.Core.History.HistoryExport.Render(
            [new CleanAnalog.Core.Journal.OperationRecord { Module = "junk", Mode = "trash", Title = "Очистка · кэш", Paths = [@"C:\Users\Иван\AppData\Local\Temp\x"] }],
            CleanAnalog.Core.History.HistoryExportFormat.Json);
        Assert.Contains("Очистка · кэш", json);
        Assert.Contains("Иван", json);
        Assert.DoesNotContain(@"\u04", json);
    }

    [Fact]
    public void CleanIsADryRunUnlessExecuteIsGiven()
    {
        var a = P("clean", "--all");
        Assert.Empty(a.Errors);
        Assert.False(a.Has("--execute"));
    }

    [Theory]
    [InlineData(new[] { "frobnicate" }, "Unknown command")]
    [InlineData(new[] { "scan", "--execute" }, "Unknown option")]
    [InlineData(new[] { "scan", "--category" }, "needs a value")]
    [InlineData(new[] { "scan", "--category", "--json" }, "needs a value")]
    [InlineData(new[] { "clean", "--execute=yes" }, "takes no value")]
    [InlineData(new[] { "rules", "extra" }, "Unexpected argument")]
    public void ReportsMistakes(string[] args, string error) => Assert.Contains(P(args).Errors, e => e.Contains(error));

    [Fact]
    public void UsageListsEveryCommand()
    {
        var text = CleanctlCommands.Usage();
        foreach (var c in CleanctlCommands.All) Assert.Contains(c.Usage, text);
        Assert.Contains("dry run", text);
    }
}
