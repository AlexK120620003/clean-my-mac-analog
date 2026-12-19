using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Apps;

/// <summary>A Windows Firewall rule as the firewall service stores it in the registry.</summary>
public sealed record FirewallRule(string Id, string Name, string? Program, string Direction, string Action, bool Active,
    string? Protocol, string? LocalPorts, string? Group)
{
    public const string RulesPath = @"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules";

    /// <summary>"v2.30|Action=Allow|Active=TRUE|Dir=In|Protocol=6|App=C:\x.exe|Name=X|" → a rule; null when it is not one.</summary>
    public static FirewallRule? Parse(string id, string? data)
    {
        if (string.IsNullOrEmpty(data) || !data.StartsWith('v')) return null;
        var fields = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var part in data.Split('|'))
        {
            var eq = part.IndexOf('=');
            if (eq <= 0) continue;
            fields.TryAdd(part[..eq], part[(eq + 1)..]);
        }
        string? F(string k) => fields.TryGetValue(k, out var v) && v.Length > 0 ? v : null;
        var proto = F("Protocol") switch { "6" => "TCP", "17" => "UDP", null => null, var p => p };
        return new FirewallRule(id, F("Name") ?? id, F("App"), F("Dir") ?? "In", F("Action") ?? "Allow",
            !string.Equals(F("Active"), "FALSE", StringComparison.OrdinalIgnoreCase), proto, F("LPort"), F("EmbedCtxt"));
    }

    /// <summary>All rules from the registry (read-only). Empty when the key cannot be read.</summary>
    public static IReadOnlyList<FirewallRule> Read(IRegistryReader reg)
    {
        var values = reg.Values(RegHive.LocalMachine, RulesPath, RegView.Registry64);
        if (values == null) return [];
        var list = new List<FirewallRule>();
        foreach (var kv in values)
            if (Parse(kv.Key, kv.Value as string) is { } r) list.Add(r);
        return list;
    }

    /// <summary>Rules Windows ships ("@FirewallAPI.dll,-…", a system group) are never removed.</summary>
    public bool IsSystem =>
        Name.StartsWith('@') || (Group?.StartsWith('@') ?? false) || (Program != null && Program.Contains("\\Windows\\", StringComparison.OrdinalIgnoreCase))
        || Program?.StartsWith("%SystemRoot%", StringComparison.OrdinalIgnoreCase) == true || Program?.Equals("System", StringComparison.OrdinalIgnoreCase) == true;
}

/// <summary>Every Windows service, not only the automatic ones (WMI Win32_Service; read-only).</summary>
public interface IServiceCatalog
{
    /// <summary>Throws when the list cannot be read.</summary>
    IReadOnlyList<ServiceInfo> All();
}

/// <summary>A service, a task or a rule that points into a folder.</summary>
public static class PathPointer
{
    /// <summary>
    /// The program a command line runs, with %VARS% expanded and quotes removed. Service paths
    /// like <c>"C:\A\svc.exe" -k</c> and <c>C:\A\svc.exe -k</c> both work.
    /// </summary>
    public static string? Program(string? commandLine, Func<string, string>? expand = null)
    {
        if (string.IsNullOrWhiteSpace(commandLine)) return null;
        var c = (expand ?? Environment.ExpandEnvironmentVariables)(commandLine.Trim());
        if (c.StartsWith(@"\??\", StringComparison.Ordinal)) c = c[4..];
        // A bare module path with spaces and no arguments (COM servers, drivers): "C:\Program Files\X\x.dll".
        if (!c.StartsWith('"') && Path.IsPathFullyQualified(c) && ModuleExtensions.Any(e => c.EndsWith(e, StringComparison.OrdinalIgnoreCase)))
            return c;
        var parts = CommandLine.Split(c);
        var file = parts?.FileName.Trim().Trim('"');
        if (string.IsNullOrEmpty(file) || !Path.IsPathFullyQualified(file)) return null;
        return file;
    }

    static readonly string[] ModuleExtensions = [".dll", ".ocx", ".sys", ".cpl", ".ax", ".exe"];

    public static bool PointsInto(string? commandLine, string folder, Func<string, string>? expand = null) =>
        Program(commandLine, expand) is { } p && Paths.PathUtil.IsStrictlyInside(p, folder);
}
