namespace CleanAnalog.Core.Apps;

public enum RegHive { CurrentUser, LocalMachine }

/// <summary>Which registry view to open on 64-bit Windows. HKCU\Software is shared by both views.</summary>
public enum RegView { Default, Registry64, Registry32 }

/// <summary>Read-only registry access. Missing or unreadable keys return null, never throw.</summary>
public interface IRegistryReader
{
    IReadOnlyList<string>? SubKeyNames(RegHive hive, string path, RegView view = RegView.Default);
    /// <summary>Values of a key: string, int (DWORD), long (QWORD), byte[] (binary), string[] (multi-string).</summary>
    IReadOnlyDictionary<string, object?>? Values(RegHive hive, string path, RegView view = RegView.Default);
}

/// <summary>The few registry writes CleanAnalog makes (StartupApproved toggles).</summary>
public interface IRegistryWriter
{
    void SetBinary(RegHive hive, string path, string name, byte[] value, RegView view = RegView.Default);
    void DeleteValue(RegHive hive, string path, string name, RegView view = RegView.Default);
}

public static class RegistryExtensions
{
    public static string? Str(this IReadOnlyDictionary<string, object?> v, string name) =>
        v.TryGetValue(name, out var o) ? o switch
        {
            string s => s,
            string[] a => string.Join(" ", a),
            int i => i.ToString(System.Globalization.CultureInfo.InvariantCulture),
            long l => l.ToString(System.Globalization.CultureInfo.InvariantCulture),
            _ => null,
        } : null;

    public static long? Num(this IReadOnlyDictionary<string, object?> v, string name)
    {
        if (!v.TryGetValue(name, out var o)) return null;
        return o switch
        {
            int i => (uint)i,
            long l => l,
            string s when long.TryParse(s, out var n) => n,
            _ => null,
        };
    }

    public static byte[]? Bin(this IReadOnlyDictionary<string, object?> v, string name) =>
        v.TryGetValue(name, out var o) ? o as byte[] : null;

    public static string HiveLabel(RegHive hive) => hive == RegHive.CurrentUser ? "HKCU" : "HKLM";
}

/// <summary>
/// An in-memory registry for tests and demo mode. HKCU ignores views (it is shared), HKLM
/// keeps the 64-bit and 32-bit (WOW6432Node) views apart. Thread-safe.
/// </summary>
public sealed class MemoryRegistry : IRegistryReader, IRegistryWriter, IRegistryEditor
{
    readonly object _lock = new();
    // key id + "|" + value name -> type, when it is not the one the data implies (REG_EXPAND_SZ).
    readonly Dictionary<string, RegKind> _kinds = new(StringComparer.OrdinalIgnoreCase);
    // key id -> (original path, values)
    readonly Dictionary<string, (string Path, Dictionary<string, object?> Values)> _keys = new(StringComparer.OrdinalIgnoreCase);

    static string View(RegHive hive, RegView view) =>
        hive == RegHive.CurrentUser ? "u" : view == RegView.Registry32 ? "m32" : "m64";

    static string Id(RegHive hive, RegView view, string path) => View(hive, view) + "|" + path.Trim('\\');

    public MemoryRegistry Key(RegHive hive, string path, RegView view = RegView.Default, IDictionary<string, object?>? values = null)
    {
        lock (_lock)
        {
            // Create parents so SubKeyNames sees them.
            var parts = path.Trim('\\').Split('\\');
            for (int i = 1; i <= parts.Length; i++)
            {
                var p = string.Join('\\', parts.Take(i));
                var id = Id(hive, view, p);
                if (!_keys.ContainsKey(id)) _keys[id] = (p, new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase));
            }
            if (values != null)
            {
                var dict = _keys[Id(hive, view, path)].Values;
                foreach (var kv in values) dict[kv.Key] = kv.Value;
            }
        }
        return this;
    }

    public void DeleteKey(RegHive hive, string path, RegView view = RegView.Default)
    {
        lock (_lock)
        {
            var prefix = Id(hive, view, path);
            foreach (var k in _keys.Keys.Where(k => k.Equals(prefix, StringComparison.OrdinalIgnoreCase) || k.StartsWith(prefix + "\\", StringComparison.OrdinalIgnoreCase)).ToList())
                _keys.Remove(k);
        }
    }

    public IReadOnlyList<string>? SubKeyNames(RegHive hive, string path, RegView view = RegView.Default)
    {
        lock (_lock)
        {
            var id = Id(hive, view, path);
            if (!_keys.ContainsKey(id)) return null;
            var prefix = id + "\\";
            return _keys.Where(k => k.Key.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) && k.Key.IndexOf('\\', prefix.Length) < 0)
                .Select(k => k.Value.Path.Split('\\')[^1]).ToList();
        }
    }

    public IReadOnlyDictionary<string, object?>? Values(RegHive hive, string path, RegView view = RegView.Default)
    {
        lock (_lock)
        {
            return _keys.TryGetValue(Id(hive, view, path), out var k)
                ? new Dictionary<string, object?>(k.Values, StringComparer.OrdinalIgnoreCase)
                : null;
        }
    }

    public void SetBinary(RegHive hive, string path, string name, byte[] value, RegView view = RegView.Default) =>
        Key(hive, path, view, new Dictionary<string, object?> { [name] = value.ToArray() });

    public void DeleteValue(RegHive hive, string path, string name, RegView view = RegView.Default)
    {
        lock (_lock)
        {
            if (_keys.TryGetValue(Id(hive, view, path), out var k)) k.Values.Remove(name);
        }
    }

    public bool KeyExists(RegHive hive, string path, RegView view = RegView.Default)
    {
        lock (_lock) return _keys.ContainsKey(Id(hive, view, path));
    }

    public IReadOnlyList<RegValue>? RawValues(RegHive hive, string path, RegView view = RegView.Default)
    {
        lock (_lock)
        {
            var id = Id(hive, view, path);
            if (!_keys.TryGetValue(id, out var k)) return null;
            return k.Values.Select(v => new RegValue(v.Key, _kinds.TryGetValue(id + "|" + v.Key, out var kind) ? kind : RegValue.KindOf(v.Value), v.Value)).ToList();
        }
    }

    public void CreateKey(RegHive hive, string path, RegView view = RegView.Default) => Key(hive, path, view);

    public void SetValue(RegHive hive, string path, RegValue value, RegView view = RegView.Default)
    {
        lock (_lock)
        {
            Key(hive, path, view, new Dictionary<string, object?> { [value.Name] = value.Data });
            var id = Id(hive, view, path) + "|" + value.Name;
            if (value.Kind != RegValue.KindOf(value.Data)) _kinds[id] = value.Kind; else _kinds.Remove(id);
        }
    }

    public void DeleteKeyTree(RegHive hive, string path, RegView view = RegView.Default) => DeleteKey(hive, path, view);
}
