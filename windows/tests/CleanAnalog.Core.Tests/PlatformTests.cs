using System.Text;
using CleanAnalog.Core.Privacy;
using CleanAnalog.Platform.FileSystem;
using CleanAnalog.Platform.Services;

namespace CleanAnalog.Core.Tests;

public class CommandOutputTests
{
    const string Russian = "Профили интерфейса Беспроводная сеть:";

    [Fact]
    public void Utf8OutputIsKept() => Assert.Equal(Russian, CommandRunner.Decode(Encoding.UTF8.GetBytes(Russian)));

    [Fact]
    public void OemOutputFallsBackToTheOemCodePage()
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        var oem = Encoding.GetEncoding(System.Globalization.CultureInfo.CurrentCulture.TextInfo.OEMCodePage);
        var bytes = oem.GetBytes("Disk C: " + (oem.CodePage == 866 ? "свободно" : "free"));
        Assert.Equal(oem.GetString(bytes), CommandRunner.Decode(bytes));
    }

    [Fact]
    public void WifiNoneMarkerInAnyLanguageIsNotAProfile()
    {
        var output = "Profiles on interface Wi-Fi:\n\nGroup policy profiles (read only)\n---------------------------------\n    <Нет>\n\nUser profiles\n-------------\n    Все профили пользователей : Дом\n";
        var list = WifiParser.ParseProfiles(output);
        Assert.Equal(["Дом"], list.Select(p => p.Name));
    }

    [Fact]
    public void OnlyLocalFixedDrivesHaveARecycleBin()
    {
        Assert.True(WindowsRecycleBin.HasRecycleBin(Path.Combine(Path.GetTempPath(), "x.txt")));
        Assert.False(WindowsRecycleBin.HasRecycleBin(@"\\server\share\file.txt"));
        Assert.False(WindowsRecycleBin.HasRecycleBin("relative.txt"));
    }
}
