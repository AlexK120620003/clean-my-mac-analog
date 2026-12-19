using System.Collections.Concurrent;
using System.Globalization;
using System.Reflection;
using System.Text.Json;

namespace CleanAnalog.Core.Localization;

/// <summary>UI language. System follows Windows: Russian when Windows shows Russian, otherwise English.</summary>
public enum AppLanguage { System, English, Russian }

/// <summary>
/// Translations keyed by the English text itself, so English needs no table and a missing
/// translation simply shows English.
/// <list type="bullet">
/// <item><c>L.T("Move to Trash")</c> for fixed text.</item>
/// <item><c>L.F("Moved {0} to the Recycle Bin, {1}.", Fmt.Count(n, "item"), bytes)</c> for text with values.
/// The key keeps the numbered placeholders; the translation may reorder them.</item>
/// <item><c>Fmt.Count(n, "item")</c> picks the Russian plural form from the noun table
/// (<c>"item": "элемент|элемента|элементов"</c>).</item>
/// </list>
/// Tables are embedded JSON files in <c>Localization/ru/*.json</c>, one per area, merged at start.
/// </summary>
public static class L
{
    static Dictionary<string, string> _ru = new(StringComparer.Ordinal);
    static Dictionary<string, string[]> _nounsRu = new(StringComparer.Ordinal);
    static bool _loaded;
    static readonly object Gate = new();

    /// <summary>The language in use right now (never System).</summary>
    public static AppLanguage Current { get; private set; } = AppLanguage.English;
    public static bool IsRussian => Current == AppLanguage.Russian;

    /// <summary>Culture for numbers and dates in the current language.</summary>
    public static CultureInfo Culture => IsRussian ? CultureInfo.GetCultureInfo("ru-RU") : CultureInfo.GetCultureInfo("en-US");

    /// <summary>Raised after the language changes (on the caller's thread).</summary>
    public static event Action? Changed;

    /// <summary>English texts asked for in Russian that have no translation (for QA runs; capped).</summary>
    public static readonly ConcurrentDictionary<string, byte> Missing = new(StringComparer.Ordinal);

    public static AppLanguage Resolve(AppLanguage wanted, CultureInfo? system = null) => wanted switch
    {
        AppLanguage.System => (system ?? CultureInfo.InstalledUICulture).TwoLetterISOLanguageName == "ru" ? AppLanguage.Russian : AppLanguage.English,
        _ => wanted,
    };

    /// <summary>Switches the language. Returns true when it really changed.</summary>
    public static bool Set(AppLanguage wanted)
    {
        var lang = Resolve(wanted);
        if (lang == AppLanguage.Russian) EnsureLoaded();
        if (lang == Current) return false;
        Current = lang;
        Changed?.Invoke();
        return true;
    }

    /// <summary>The text in the current language.</summary>
    public static string T(string english)
    {
        if (!IsRussian || string.IsNullOrEmpty(english)) return english;
        if (_ru.TryGetValue(english, out var ru)) return ru;
        if (Missing.Count < 5000) Missing.TryAdd(english, 0);
        return english;
    }

    /// <summary>
    /// Text whose English word means different things on different screens ("Read" as an email state vs disk reads).
    /// Looks up "context|english" first, then the plain key; English stays as is.
    /// </summary>
    public static string T(string english, string context)
    {
        if (!IsRussian || string.IsNullOrEmpty(english)) return english;
        return _ru.TryGetValue(context + "|" + english, out var ru) ? ru : T(english);
    }

    /// <summary>Formatted text: the key has numbered placeholders, like string.Format.</summary>
    public static string F(string englishFormat, params object?[] args)
    {
        var format = T(englishFormat);
        try { return string.Format(Culture, format, args); }
        catch (FormatException) { return string.Format(CultureInfo.InvariantCulture, englishFormat, args); }
    }

    /// <summary>A count with its noun in the right form: "3 items", "3 элемента", "5 элементов".</summary>
    public static string Count(long n, string singular, string? plural = null) =>
        $"{n.ToString("N0", Culture)} {Noun(n, singular, plural)}";

    /// <summary>Only the noun in the right form for n (no number).</summary>
    public static string Noun(long n, string singular, string? plural = null)
    {
        if (IsRussian)
        {
            if (_nounsRu.TryGetValue(singular, out var forms)) return forms[RussianForm(n)];
            if (Missing.Count < 5000) Missing.TryAdd("noun:" + singular, 0);
        }
        return n == 1 ? singular : plural ?? singular + "s";
    }

    /// <summary>0 = one (1, 21, 101), 1 = few (2-4, 22-24), 2 = many (0, 5-20, 11-14, 25-30).</summary>
    public static int RussianForm(long n)
    {
        n = Math.Abs(n);
        long d = n % 10, h = n % 100;
        if (d == 1 && h != 11) return 0;
        if (d >= 2 && d <= 4 && (h < 12 || h > 14)) return 1;
        return 2;
    }

    static void EnsureLoaded()
    {
        if (_loaded) return;
        lock (Gate)
        {
            if (_loaded) return;
            var (texts, nouns, _) = LoadEmbedded(typeof(L).Assembly);
            _ru = texts; _nounsRu = nouns;
            _loaded = true;
        }
    }

    /// <summary>Reads every embedded Localization/ru/*.json. Errors name the file (tests check them).</summary>
    public static (Dictionary<string, string> Texts, Dictionary<string, string[]> Nouns, List<string> Errors) LoadEmbedded(Assembly asm)
    {
        var texts = new Dictionary<string, string>(StringComparer.Ordinal);
        var nouns = new Dictionary<string, string[]>(StringComparer.Ordinal);
        var errors = new List<string>();
        var names = asm.GetManifestResourceNames()
            .Where(n => n.Contains(".Localization.ru.", StringComparison.Ordinal) && n.EndsWith(".json", StringComparison.Ordinal))
            .Order(StringComparer.Ordinal);
        foreach (var name in names)
        {
            try
            {
                using var s = asm.GetManifestResourceStream(name)!;
                using var doc = JsonDocument.Parse(s, new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
                foreach (var section in doc.RootElement.EnumerateObject())
                {
                    if (section.Name == "nouns")
                    {
                        foreach (var p in section.Value.EnumerateObject())
                        {
                            var forms = (p.Value.GetString() ?? "").Split('|');
                            if (forms.Length != 3) { errors.Add($"{name}: noun '{p.Name}' needs 3 forms one|few|many"); continue; }
                            if (nouns.TryGetValue(p.Name, out var old) && !old.SequenceEqual(forms)) errors.Add($"{name}: noun '{p.Name}' defined twice differently");
                            nouns[p.Name] = forms;
                        }
                    }
                    else if (section.Name == "texts")
                    {
                        foreach (var p in section.Value.EnumerateObject())
                        {
                            var v = p.Value.GetString() ?? "";
                            if (texts.TryGetValue(p.Name, out var old) && old != v) errors.Add($"{name}: '{p.Name}' translated twice differently");
                            texts[p.Name] = v;
                        }
                    }
                }
            }
            catch (Exception ex) { errors.Add($"{name}: {ex.Message}"); }
        }
        return (texts, nouns, errors);
    }
}
