using CleanAnalog.Core.Services;
using CleanAnalog.Core.Updates;

namespace CleanAnalog.Core.Tests;

public class WingetParserTests
{
    // Same layout as real `winget upgrade` output (English), including a spinner line and the footer.
    const string English = "   - \r   \\ \r   | \r" +
        "Name                                   Id                         Version          Available        Source\r\n" +
        "------------------------------------------------------------------------------------------------------------\r\n" +
        "Git                                    Git.Git                    2.48.1           2.56.1.2         winget\r\n" +
        "Microsoft Visual Studio Code (User)    Microsoft.VisualStudioCode 1.131.0          1.151.1          winget\r\n" +
        "Python Launcher                        Python.Launcher            < 3.14.7         3.15.3           winget\r\n" +
        "WinLibs (POSIX threads, UCRT runtime)  BrechtSanders.WinLibs.POSIX 15.2.0-13.0.0-r1 16.2.0-14.0.0-r3 winget\r\n" +
        "3 upgrades available.\r\n";

    [Fact]
    public void ParsesEnglishTableWithSpinnerAndFooter()
    {
        var list = WingetParser.ParseUpgrade(English);
        Assert.Equal(4, list.Count);
        Assert.Equal("Git", list[0].Name);
        Assert.Equal("Git.Git", list[0].Id);
        Assert.Equal("2.48.1", list[0].CurrentVersion);
        Assert.Equal("2.56.1.2", list[0].AvailableVersion);
        Assert.Equal("winget", list[0].SourceName);
        Assert.Equal("Microsoft Visual Studio Code (User)", list[1].Name);
        Assert.Equal("< 3.14.7", list[2].CurrentVersion);
        Assert.All(list, u => Assert.False(u.Explicit));
    }

    [Fact]
    public void ParsesOtherLocalesByPosition()
    {
        // Russian headers, Cyrillic names, BOM, no blank line before the footer.
        static string Row(params string[] cells) => cells[0].PadRight(28) + cells[1].PadRight(27) + cells[2].PadRight(12) + cells[3].PadRight(12) + cells[4];
        var ru = "\uFEFF" + Row("Имя", "ИД", "Версия", "Доступно", "Источник") + "\r\n" +
                 new string('-', 90) + "\r\n" +
                 Row("Терминал Windows", "Microsoft.WindowsTerminal", "1.25.3131.0", "1.25.3521.0", "winget") + "\r\n" +
                 Row("WinRAR 6.24 (64-разрядная)", "RARLab.WinRAR", "6.24.0", "7.30.0", "winget") + "\r\n" +
                 "Доступны обновления: 2.\r\n";
        var list = WingetParser.ParseUpgrade(ru);
        Assert.Equal(2, list.Count);
        Assert.Equal("Microsoft.WindowsTerminal", list[0].Id);
        Assert.Equal("1.25.3521.0", list[0].AvailableVersion);
        Assert.Equal("WinRAR 6.24 (64-разрядная)", list[1].Name);
        Assert.Equal("7.30.0", list[1].AvailableVersion);
    }

    [Fact]
    public void WideCharactersDoNotShiftColumns()
    {
        // Japanese names take two terminal cells per character; winget pads by cells.
        var ja = "名前              ID              バージョン 利用可能 ソース\n" +
                 "----------------------------------------------------------\n" +
                 "秀丸エディタ      Hidemaru.Editor 9.1        9.2      winget\n" +
                 "7-Zip             7zip.7zip       23.01      24.08    winget\n";
        var list = WingetParser.ParseUpgrade(ja);
        Assert.Equal(2, list.Count);
        Assert.Equal("秀丸エディタ", list[0].Name);
        Assert.Equal("Hidemaru.Editor", list[0].Id);
        Assert.Equal("9.2", list[0].AvailableVersion);
        Assert.Equal("7zip.7zip", list[1].Id);
    }

    [Fact]
    public void SecondTableIsExplicitAndStoreRowsAreStore()
    {
        var text = "Name   Id                Version Available Source\n" +
                   "-------------------------------------------------\n" +
                   "Zoom   Zoom.Zoom         5.1     6.0       winget\n" +
                   "Notes  9NBLGGH4QGHW      1.0     1.1       msstore\n" +
                   "2 upgrades available.\n\n" +
                   "The following packages have an upgrade available, but require explicit targeting for upgrade:\n" +
                   "Name   Id                Version Available Source\n" +
                   "-------------------------------------------------\n" +
                   "Pinned Some.Pinned       1.0     2.0       winget\n";
        var list = WingetParser.ParseUpgrade(text);
        Assert.Equal(3, list.Count);
        Assert.Equal(UpdateSource.Store, list[1].Source);
        Assert.True(list[2].Explicit);
        Assert.Equal("ms-windows-store://pdp/?productid=9NBLGGH4QGHW", UpdateCommands.StorePage(list[1]));
    }

    [Fact]
    public void NoTableMeansNoUpdates()
    {
        Assert.Empty(WingetParser.ParseUpgrade("No installed package found matching input criteria.\r\n"));
        Assert.Empty(WingetParser.ParseUpgrade(""));
    }

    [Fact]
    public void MisalignedRowFallsBackToTokens()
    {
        // A name with an unexpected character pushed the row one cell right.
        var text = "Name     Id        Version Available Source\n" +
                   "-------------------------------------------\n" +
                   "Foo Bar Baz Qux Foo.Bar 1.0 2.0 winget\n";
        var u = Assert.Single(WingetParser.ParseUpgrade(text));
        Assert.Equal("Foo.Bar", u.Id);
        Assert.Equal("Foo Bar Baz Qux", u.Name);
        Assert.Equal("2.0", u.AvailableVersion);
    }

    [Fact]
    public void TruncatedIdsAreNotPassedBack()
    {
        var u = new AppUpdate { Name = "X", Id = "Microsoft.VisualStudio.2022.Commu…", AvailableVersion = "2", Source = UpdateSource.Winget };
        Assert.True(u.IdTruncated);
        Assert.Null(UpdateCommands.For(u));
    }

    [Fact]
    public void CommandsOnlyForSafeIds()
    {
        var ok = new AppUpdate { Name = "Git", Id = "Git.Git", AvailableVersion = "2", Source = UpdateSource.Winget, SourceName = "winget" };
        Assert.Equal("upgrade --id Git.Git --exact --source winget", UpdateCommands.For(ok)!.Arguments);
        var bad = ok with { Id = "Git.Git && del x" };
        Assert.Null(UpdateCommands.For(bad));
        Assert.Null(UpdateCommands.For(ok with { Id = "--all" }));
        var choco = new AppUpdate { Name = "git", Id = "git", AvailableVersion = "2", Source = UpdateSource.Chocolatey };
        Assert.Null(UpdateCommands.For(choco));
        Assert.Equal("choco upgrade git -y", UpdateCommands.CopyText(choco));
    }
}

public class ChocoScoopTests
{
    [Fact]
    public void ChocoLimitOutput()
    {
        var list = ChocoParser.ParseOutdated("Chocolatey v2.2.2\ngit|2.40.0|2.44.0|false\n7zip|23.1.0|23.1.0|false\nnodejs|20.0.0|22.1.0|true\n");
        Assert.Equal(2, list.Count);
        Assert.Equal("git", list[0].Id);
        Assert.True(list[1].Pinned);
    }

    [Fact]
    public void ScoopStatusTable()
    {
        var text = "Scoop is up to date.\n\n" +
                   "Name    Installed Version Latest Version Missing Dependencies Info\n" +
                   "----    ----------------- -------------- -------------------- ----\n" +
                   "nodejs  20.1.0            22.3.0\n" +
                   "python  3.12.0            3.12.4                              \n";
        var list = ScoopParser.ParseStatus(text);
        Assert.Equal(2, list.Count);
        Assert.Equal("nodejs", list[0].Id);
        Assert.Equal("20.1.0", list[0].CurrentVersion);
        Assert.Equal("22.3.0", list[0].AvailableVersion);
    }
}

public class UpdateCheckerTests
{
    sealed class FakeRunner(Func<string, IReadOnlyList<string>, CommandResult> f) : ICommandRunner
    {
        public Task<CommandResult> RunAsync(string fileName, IReadOnlyList<string> args, TimeSpan? timeout = null, CancellationToken ct = default) =>
            Task.FromResult(f(fileName, args));
    }

    [Fact]
    public async Task ManagedSourcesWinOverWinget()
    {
        var runner = new FakeRunner((file, args) => file switch
        {
            "winget" => new CommandResult(0, "Name Id Version Available Source\n----------------------------------\nGit  Git.Git 2.0 2.5 winget\nZoom Zoom.Zoom 5 6 winget\n", ""),
            "choco" => new CommandResult(0, "git|2.0|2.5|false\n", ""),
            _ => new CommandResult(-1, "", "not found"),
        });
        var r = await new UpdateChecker(runner, new UpdateTools("winget", "choco", null, "cmd.exe")).CheckAsync();
        Assert.Equal(2, r.Updates.Count);
        Assert.Contains(r.Updates, u => u.Source == UpdateSource.Chocolatey && u.Id == "git");
        Assert.Contains(r.Updates, u => u.Id == "Zoom.Zoom");
        Assert.False(r.AnyProblem);
        Assert.Equal("1 via Chocolatey, 1 via winget.", UpdateChecker.Summary(r));
    }

    [Fact]
    public async Task FailingSourceIsReportedNotUpToDate()
    {
        var runner = new FakeRunner((_, _) => new CommandResult(unchecked((int)0x8A150001), "Something broke", ""));
        var r = await new UpdateChecker(runner, new UpdateTools("winget", null, null, "cmd.exe")).CheckAsync();
        Assert.Empty(r.Updates);
        Assert.True(r.AnyProblem);
        Assert.Equal("Some sources could not be checked.", UpdateChecker.Summary(r));
    }

    [Fact]
    public async Task NothingToUpgradeCodeIsFine()
    {
        var runner = new FakeRunner((_, _) => new CommandResult(unchecked((int)0x8A15002B), "No applicable upgrade found.", ""));
        var r = await new UpdateChecker(runner, new UpdateTools("winget", null, null, "cmd.exe")).CheckAsync();
        Assert.False(r.AnyProblem);
        Assert.Equal("Up to date.", UpdateChecker.Summary(r));
    }
}
