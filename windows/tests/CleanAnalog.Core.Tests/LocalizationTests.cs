using System.Text.RegularExpressions;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.Tests;

/// <summary>Checks the Russian tables without switching the process-wide language (tests run in parallel).</summary>
public sealed class LocalizationTests
{
    static readonly Regex Placeholder = new(@"\{(\d+)(?:[,:][^}]*)?\}");

    [Fact]
    public void Russian_tables_load_without_errors()
    {
        var (texts, nouns, errors) = L.LoadEmbedded(typeof(L).Assembly);
        Assert.True(errors.Count == 0, "\n" + string.Join("\n", errors));
        Assert.NotEmpty(texts);
        Assert.True(nouns.ContainsKey("item"));
    }

    [Fact]
    public void Every_translation_keeps_the_placeholders_of_its_key()
    {
        var (texts, _, _) = L.LoadEmbedded(typeof(L).Assembly);
        var bad = new List<string>();
        foreach (var (key, value) in texts)
        {
            var want = Placeholder.Matches(key).Select(m => m.Groups[1].Value).Distinct().Order().ToList();
            var got = Placeholder.Matches(value).Select(m => m.Groups[1].Value).Distinct().Order().ToList();
            if (!want.SequenceEqual(got)) bad.Add($"{key} => {value}");
            if (string.IsNullOrWhiteSpace(value)) bad.Add($"{key} => (empty)");
            try { string.Format(value, new object[10]); } catch (FormatException) { bad.Add($"{key} => {value} (bad braces)"); }
        }
        Assert.True(bad.Count == 0, string.Join("\n", bad));
    }

    [Theory]
    [InlineData(1, 0)] [InlineData(21, 0)] [InlineData(101, 0)]
    [InlineData(2, 1)] [InlineData(4, 1)] [InlineData(23, 1)]
    [InlineData(0, 2)] [InlineData(5, 2)] [InlineData(11, 2)] [InlineData(12, 2)] [InlineData(14, 2)] [InlineData(111, 2)] [InlineData(25, 2)]
    public void Russian_plural_forms(long n, int form) => Assert.Equal(form, L.RussianForm(n));

    [Fact]
    public void System_language_follows_windows()
    {
        Assert.Equal(AppLanguage.Russian, L.Resolve(AppLanguage.System, System.Globalization.CultureInfo.GetCultureInfo("ru-RU")));
        Assert.Equal(AppLanguage.English, L.Resolve(AppLanguage.System, System.Globalization.CultureInfo.GetCultureInfo("uk-UA")));
        Assert.Equal(AppLanguage.Russian, L.Resolve(AppLanguage.Russian, System.Globalization.CultureInfo.GetCultureInfo("en-US")));
    }
}
