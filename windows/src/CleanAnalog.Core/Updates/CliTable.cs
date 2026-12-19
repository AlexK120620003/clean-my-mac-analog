using System.Text;
using System.Text.RegularExpressions;

namespace CleanAnalog.Core.Updates;

/// <summary>A table printed by a console tool: headers and the cells of each row.</summary>
public sealed record TextTable(IReadOnlyList<string> Headers, IReadOnlyList<int> ColumnStarts, IReadOnlyList<IReadOnlyList<string>> Rows, IReadOnlyList<string> RawRows);

/// <summary>
/// Reads fixed-width tables from console output (winget, scoop): a header line, a line of
/// dashes, then rows. Column positions come from the dash line when it is split per column
/// (PowerShell), otherwise from where header words start (winget, any locale). Widths are
/// measured in terminal cells, so wide (CJK) characters do not shift the columns.
/// </summary>
public static partial class CliTable
{
    [GeneratedRegex(@"\x1B\[[0-9;?]*[A-Za-z]")]
    private static partial Regex AnsiRx();

    /// <summary>Removes progress spinners and bars (text before the last carriage return), ANSI codes and the BOM.</summary>
    public static IReadOnlyList<string> CleanLines(string text)
    {
        var lines = new List<string>();
        foreach (var raw in text.Replace("\r\n", "\n").Split('\n'))
        {
            var line = raw;
            var cr = line.LastIndexOf('\r');
            if (cr >= 0) line = line[(cr + 1)..];
            line = AnsiRx().Replace(line, "").Replace("\uFEFF", "");
            lines.Add(line.TrimEnd());
        }
        return lines;
    }

    static bool IsDashLine(string line)
    {
        var t = line.Trim();
        return t.Length >= 3 && t.All(c => c is '-' or ' ' or '─') && t.Count(c => c is '-' or '─') >= 3;
    }

    public static IReadOnlyList<TextTable> Parse(string text)
    {
        var lines = CleanLines(text);
        var tables = new List<TextTable>();
        for (int i = 1; i < lines.Count; i++)
        {
            if (!IsDashLine(lines[i]) || string.IsNullOrWhiteSpace(lines[i - 1])) continue;
            var header = lines[i - 1];
            var dashes = lines[i];
            var starts = dashes.Trim().Contains(' ') ? StartsFromDashes(dashes) : StartsFromHeader(header);
            if (starts.Count < 2) continue;
            var headers = Cut(header, starts);
            var rows = new List<IReadOnlyList<string>>();
            var raws = new List<string>();
            int j = i + 1;
            for (; j < lines.Count; j++)
            {
                var row = lines[j];
                if (string.IsNullOrWhiteSpace(row)) break;
                if (j + 1 < lines.Count && IsDashLine(lines[j + 1])) break; // the next table's header
                if (Width(row) <= starts[1]) break; // a footer line, too short to be a row
                rows.Add(Cut(row, starts));
                raws.Add(row);
            }
            tables.Add(new TextTable(headers, starts, rows, raws));
            i = j;
        }
        return tables;
    }

    static List<int> StartsFromDashes(string dashes)
    {
        var starts = new List<int>();
        int col = 0;
        bool prevDash = false;
        foreach (var c in dashes)
        {
            bool dash = c is '-' or '─';
            if (dash && !prevDash) starts.Add(col);
            prevDash = dash;
            col++;
        }
        return starts;
    }

    static List<int> StartsFromHeader(string header)
    {
        var starts = new List<int>();
        int col = 0;
        bool prevSpace = true;
        foreach (var r in header.EnumerateRunes())
        {
            bool space = Rune.IsWhiteSpace(r);
            if (!space && prevSpace) starts.Add(col);
            prevSpace = space;
            col += CellWidth(r);
        }
        return starts;
    }

    /// <summary>Cuts a line at terminal-cell positions.</summary>
    public static IReadOnlyList<string> Cut(string line, IReadOnlyList<int> starts)
    {
        var cells = new StringBuilder[starts.Count];
        for (int k = 0; k < cells.Length; k++) cells[k] = new StringBuilder();
        int col = 0, cell = 0;
        foreach (var r in line.EnumerateRunes())
        {
            while (cell + 1 < starts.Count && col >= starts[cell + 1]) cell++;
            cells[cell].Append(r.ToString());
            col += CellWidth(r);
        }
        return cells.Select(c => c.ToString().Trim()).ToList();
    }

    public static int Width(string s)
    {
        int w = 0;
        foreach (var r in s.EnumerateRunes()) w += CellWidth(r);
        return w;
    }

    /// <summary>Terminal cells a character takes: 2 for East Asian wide and emoji, 0 for combining marks.</summary>
    public static int CellWidth(Rune r)
    {
        var v = r.Value;
        if (v == 0) return 0;
        var cat = Rune.GetUnicodeCategory(r);
        if (cat is System.Globalization.UnicodeCategory.NonSpacingMark or System.Globalization.UnicodeCategory.EnclosingMark or System.Globalization.UnicodeCategory.Format) return 0;
        if (v is >= 0x1100 and <= 0x115F or >= 0x2E80 and <= 0x303E or >= 0x3041 and <= 0x33FF or >= 0x3400 and <= 0x4DBF
            or >= 0x4E00 and <= 0x9FFF or >= 0xA000 and <= 0xA4CF or >= 0xAC00 and <= 0xD7A3 or >= 0xF900 and <= 0xFAFF
            or >= 0xFE30 and <= 0xFE4F or >= 0xFF00 and <= 0xFF60 or >= 0xFFE0 and <= 0xFFE6 or >= 0x1F300 and <= 0x1F64F
            or >= 0x1F900 and <= 0x1F9FF or >= 0x20000 and <= 0x3FFFD)
            return 2;
        return 1;
    }
}
