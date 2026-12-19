using System.Globalization;
using System.Text;

namespace CleanAnalog.Core.Apps;

/// <summary>One [key] block of a .reg file.</summary>
public sealed record RegFileKey(RegKeyRef Key, bool Delete, IReadOnlyList<RegValue> Values, IReadOnlyList<string> DeletedValues);

/// <summary>
/// Writes and reads Windows Registry Editor 5.00 files, the format regedit and <c>reg import</c>
/// use. Backups made before removing a key are plain .reg files, so a user can also restore one
/// by double-clicking it.
/// </summary>
public static class RegFile
{
    public const string Header = "Windows Registry Editor Version 5.00";
    public const int MaxKeys = 20_000;

    /// <summary>Exports a key with all its subkeys. Null when the key does not exist.</summary>
    public static string? Export(IRegistryEditor reg, RegKeyRef key) => Export(reg, [key]);

    public static string? Export(IRegistryEditor reg, IEnumerable<RegKeyRef> keys)
    {
        var sb = new StringBuilder();
        sb.Append(Header).Append("\r\n");
        int count = 0;
        bool any = false;
        foreach (var key in keys)
        {
            if (reg.RawValues(key.Hive, key.Path, key.View) == null) continue;
            any = true;
            Walk(reg, key, sb, ref count);
        }
        return any ? sb.ToString() : null;
    }

    static void Walk(IRegistryEditor reg, RegKeyRef key, StringBuilder sb, ref int count)
    {
        if (++count > MaxKeys) throw new InvalidOperationException("The key is too large to back up.");
        var values = reg.RawValues(key.Hive, key.Path, key.View);
        if (values == null) return;
        sb.Append("\r\n[").Append(key.RegFileName).Append("]\r\n");
        foreach (var v in values.OrderBy(v => v.Name.Length == 0 ? 0 : 1).ThenBy(v => v.Name, StringComparer.OrdinalIgnoreCase))
            sb.Append(ValueLine(v)).Append("\r\n");
        foreach (var sub in (reg.SubKeyNames(key.Hive, key.Path, key.View) ?? []).OrderBy(n => n, StringComparer.OrdinalIgnoreCase))
            Walk(reg, key.Child(sub), sb, ref count);
    }

    /// <summary>
    /// Exports only the named values (no subkeys, no other values), so restoring the backup puts
    /// back exactly what was removed. Null when none of them exists.
    /// </summary>
    public static string? ExportValues(IRegistryEditor reg, IEnumerable<(RegKeyRef Key, string Name)> values)
    {
        var sb = new StringBuilder();
        sb.Append(Header).Append("\r\n");
        bool any = false;
        foreach (var group in values.GroupBy(v => v.Key))
        {
            var raw = reg.RawValues(group.Key.Hive, group.Key.Path, group.Key.View);
            if (raw == null) continue;
            var lines = new List<string>();
            foreach (var name in group.Select(g => g.Name).Distinct(StringComparer.OrdinalIgnoreCase))
                if (raw.FirstOrDefault(r => r.Name.Equals(name, StringComparison.OrdinalIgnoreCase)) is { } v) lines.Add(ValueLine(v));
            if (lines.Count == 0) continue;
            any = true;
            sb.Append("\r\n[").Append(group.Key.RegFileName).Append("]\r\n");
            foreach (var l in lines) sb.Append(l).Append("\r\n");
        }
        return any ? sb.ToString() : null;
    }

    /// <summary>A .reg file that deletes single values (<c>"name"=-</c>) and leaves the keys.</summary>
    public static string DeleteValuesScript(IEnumerable<(RegKeyRef Key, string Name)> values)
    {
        var sb = new StringBuilder(Header).Append("\r\n");
        foreach (var group in values.GroupBy(v => v.Key))
        {
            sb.Append("\r\n[").Append(group.Key.RegFileName).Append("]\r\n");
            foreach (var name in group.Select(g => g.Name).Distinct(StringComparer.OrdinalIgnoreCase))
                sb.Append(name.Length == 0 ? "@" : "\"" + Escape(name) + "\"").Append("=-\r\n");
        }
        return sb.ToString();
    }

    /// <summary>A .reg file that deletes the keys (<c>[-HKEY_...]</c>).</summary>
    public static string DeleteScript(IEnumerable<RegKeyRef> keys)
    {
        var sb = new StringBuilder(Header).Append("\r\n");
        foreach (var k in keys) sb.Append("\r\n[-").Append(k.RegFileName).Append("]\r\n");
        return sb.ToString();
    }

    public static string ValueLine(RegValue v)
    {
        var name = v.Name.Length == 0 ? "@" : "\"" + Escape(v.Name) + "\"";
        return name + "=" + v.Kind switch
        {
            RegKind.String when v.Data is string s && !s.Contains('\r') && !s.Contains('\n') && !s.Contains('\0') => "\"" + Escape(s) + "\"",
            RegKind.String => "hex(1):" + Hex(Utf16Z(v.Data as string ?? "")),
            RegKind.DWord => "dword:" + unchecked((uint)Convert.ToInt32(v.Data ?? 0, CultureInfo.InvariantCulture)).ToString("x8"),
            RegKind.QWord => "hex(b):" + Hex(BitConverter.GetBytes(Convert.ToInt64(v.Data ?? 0L, CultureInfo.InvariantCulture))),
            RegKind.ExpandString => "hex(2):" + Hex(Utf16Z(v.Data as string ?? "")),
            RegKind.MultiString => "hex(7):" + Hex(Multi(v.Data as string[] ?? [])),
            RegKind.Binary => "hex:" + Hex(v.Data as byte[] ?? []),
            _ => "hex(0):" + Hex(v.Data as byte[] ?? []),
        };
    }

    static string Escape(string s) => s.Replace("\\", "\\\\").Replace("\"", "\\\"");
    static byte[] Utf16Z(string s) => Encoding.Unicode.GetBytes(s + "\0");
    static byte[] Multi(string[] a) => Encoding.Unicode.GetBytes(string.Concat(a.Select(x => x + "\0")) + "\0");
    static string Hex(byte[] b) => string.Join(',', b.Select(x => x.ToString("x2")));

    /// <summary>Saves as UTF-16 LE with a byte order mark, as regedit does.</summary>
    public static void Save(string path, string content)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
        File.WriteAllText(path, content, new UnicodeEncoding(false, true));
    }

    public static IReadOnlyList<RegFileKey> Parse(string text)
    {
        var lines = Join(text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'));
        if (lines.Count == 0 || (lines[0].Trim().TrimStart('\uFEFF') is var h && h != Header && h != "REGEDIT4"))
            throw new FormatException("Not a registry file.");
        var list = new List<RegFileKey>();
        RegKeyRef? key = null;
        bool del = false;
        var values = new List<RegValue>();
        var deleted = new List<string>();
        void Flush()
        {
            if (key != null) list.Add(new RegFileKey(key, del, values.ToList(), deleted.ToList()));
            values.Clear(); deleted.Clear();
        }
        foreach (var raw in lines.Skip(1))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.StartsWith(';')) continue;
            if (line.StartsWith('[') && line.EndsWith(']'))
            {
                Flush();
                var inner = line[1..^1];
                del = inner.StartsWith('-');
                key = RegKeyRef.Parse(del ? inner[1..] : inner) ?? throw new FormatException("Unknown registry root: " + inner);
                continue;
            }
            if (key == null) throw new FormatException("A value outside a key.");
            var (name, rest) = SplitName(line);
            if (rest == "-") { deleted.Add(name); continue; }
            values.Add(ParseValue(name, rest));
        }
        Flush();
        return list;
    }

    // Only hex data continues on the next line, with a trailing backslash ("hex:00,01,\").
    static List<string> Join(string[] lines)
    {
        var list = new List<string>();
        var sb = new StringBuilder();
        foreach (var l in lines)
        {
            var t = sb.Length > 0 ? l.Trim() : l.TrimEnd();
            var joined = sb + t;
            if (t.EndsWith('\\') && joined.Contains("=hex", StringComparison.OrdinalIgnoreCase))
            {
                sb.Append(t[..^1]);
                continue;
            }
            list.Add(joined);
            sb.Clear();
        }
        if (sb.Length > 0) list.Add(sb.ToString());
        return list;
    }

    static (string Name, string Data) SplitName(string line)
    {
        if (line.StartsWith('@'))
        {
            var eq = line.IndexOf('=');
            return ("", line[(eq + 1)..].Trim());
        }
        if (!line.StartsWith('"')) throw new FormatException("Bad value line: " + line);
        var sb = new StringBuilder();
        int i = 1;
        for (; i < line.Length; i++)
        {
            var c = line[i];
            if (c == '\\' && i + 1 < line.Length) { sb.Append(line[++i]); continue; }
            if (c == '"') break;
            sb.Append(c);
        }
        var after = line[(i + 1)..].TrimStart();
        if (!after.StartsWith('=')) throw new FormatException("Bad value line: " + line);
        return (sb.ToString(), after[1..].Trim());
    }

    static RegValue ParseValue(string name, string data)
    {
        if (data.StartsWith('"'))
        {
            var sb = new StringBuilder();
            for (int i = 1; i < data.Length; i++)
            {
                var c = data[i];
                if (c == '\\' && i + 1 < data.Length) { sb.Append(data[++i]); continue; }
                if (c == '"') break;
                sb.Append(c);
            }
            return new RegValue(name, RegKind.String, sb.ToString());
        }
        if (data.StartsWith("dword:", StringComparison.OrdinalIgnoreCase))
            return new RegValue(name, RegKind.DWord, unchecked((int)uint.Parse(data[6..], NumberStyles.HexNumber, CultureInfo.InvariantCulture)));
        if (!data.StartsWith("hex", StringComparison.OrdinalIgnoreCase)) throw new FormatException("Unknown value type: " + data);
        var colon = data.IndexOf(':');
        var type = data[3..colon].Trim('(', ')');
        var bytes = ParseHex(data[(colon + 1)..]);
        return type.ToLowerInvariant() switch
        {
            "" => new RegValue(name, RegKind.Binary, bytes),
            "1" => new RegValue(name, RegKind.String, FromUtf16Z(bytes)),
            "2" => new RegValue(name, RegKind.ExpandString, FromUtf16Z(bytes)),
            "7" => new RegValue(name, RegKind.MultiString, FromMulti(bytes)),
            "b" => new RegValue(name, RegKind.QWord, bytes.Length >= 8 ? BitConverter.ToInt64(bytes, 0) : 0L),
            "4" => new RegValue(name, RegKind.DWord, bytes.Length >= 4 ? BitConverter.ToInt32(bytes, 0) : 0),
            _ => new RegValue(name, RegKind.None, bytes),
        };
    }

    static byte[] ParseHex(string s) =>
        s.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
         .Select(x => byte.Parse(x, NumberStyles.HexNumber, CultureInfo.InvariantCulture)).ToArray();

    static string FromUtf16Z(byte[] b) => Encoding.Unicode.GetString(b).TrimEnd('\0');

    static string[] FromMulti(byte[] b)
    {
        var s = Encoding.Unicode.GetString(b);
        var parts = s.Split('\0').ToList();
        while (parts.Count > 0 && parts[^1].Length == 0) parts.RemoveAt(parts.Count - 1);
        return parts.ToArray();
    }

    /// <summary>
    /// Applies a parsed file to <paramref name="editor"/>: deletes [-key] blocks, creates the
    /// others and writes their values. Keys outside <paramref name="allow"/> are refused.
    /// </summary>
    public static int Apply(IRegistryEditor editor, IReadOnlyList<RegFileKey> blocks, Func<RegKeyRef, bool> allow)
    {
        int n = 0;
        foreach (var b in blocks)
        {
            if (!allow(b.Key)) throw new UnauthorizedAccessException("Refused to write " + b.Key.Display);
            if (b.Delete) { editor.DeleteKeyTree(b.Key.Hive, b.Key.Path, b.Key.View); n++; continue; }
            if (b.Values.Count == 0 && b.DeletedValues.Count > 0)
            {
                // Only value deletions: the key stays as it is (and is not created when missing).
                foreach (var name in b.DeletedValues) editor.DeleteValue(b.Key.Hive, b.Key.Path, name, b.Key.View);
                n++;
                continue;
            }
            editor.CreateKey(b.Key.Hive, b.Key.Path, b.Key.View);
            foreach (var v in b.Values) editor.SetValue(b.Key.Hive, b.Key.Path, v, b.Key.View);
            foreach (var name in b.DeletedValues) editor.DeleteValue(b.Key.Hive, b.Key.Path, name, b.Key.View);
            n++;
        }
        return n;
    }
}
