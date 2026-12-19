using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Privacy;

public sealed record WifiProfile(string Name, bool Connected, bool GroupPolicy = false);

/// <summary>Parses "netsh wlan show profiles" and "netsh wlan show interfaces". Output is localized, so only the layout is relied on.</summary>
public static class WifiParser
{
    /// <summary>
    /// <code>
    /// Profiles on interface Wi-Fi:
    ///
    /// Group policy profiles (read only)
    /// ---------------------------------
    ///     &lt;None&gt;
    ///
    /// User profiles
    /// -------------
    ///     All User Profile     : HomeNet
    /// </code>
    /// The first dashed section is group policy (read only), the second the user's own profiles.
    /// Profile names may contain " : ", so only the first separator counts.
    /// </summary>
    public static IReadOnlyList<WifiProfile> ParseProfiles(string output)
    {
        var list = new List<WifiProfile>();
        int section = 0;
        foreach (var raw in output.Replace("\r", "").Split('\n'))
        {
            var line = raw.TrimEnd();
            if (line.Trim().Length > 3 && line.Trim().All(c => c == '-'))
            {
                section++;
                continue;
            }
            if (section == 0 || !(line.StartsWith("    ") || line.StartsWith("\t"))) continue;
            var sep = line.IndexOf(" : ", StringComparison.Ordinal);
            if (sep < 0) continue;
            var name = line[(sep + 3)..].Trim();
            if (name.Length == 0 || (name.StartsWith('<') && name.EndsWith('>'))) continue; // "<None>" in any language
            list.Add(new WifiProfile(name, false, GroupPolicy: section == 1 && CountSections(output) > 1));
        }
        return list.GroupBy(p => p.Name).Select(g => g.First()).ToList();
    }

    static int CountSections(string output) =>
        output.Replace("\r", "").Split('\n').Count(l => l.Trim().Length > 3 && l.Trim().All(c => c == '-'));

    /// <summary>SSIDs of connected interfaces: the line whose key is exactly "SSID" (BSSID and others are skipped).</summary>
    public static IReadOnlyList<string> ParseConnected(string output)
    {
        var list = new List<string>();
        foreach (var raw in output.Replace("\r", "").Split('\n'))
        {
            var sep = raw.IndexOf(':');
            if (sep < 0) continue;
            var key = raw[..sep].Trim();
            if (!key.Equals("SSID", StringComparison.OrdinalIgnoreCase)) continue;
            var v = raw[(sep + 1)..].Trim();
            if (v.Length > 0) list.Add(v);
        }
        return list;
    }

    public static IReadOnlyList<WifiProfile> Merge(IReadOnlyList<WifiProfile> profiles, IReadOnlyList<string> connected) =>
        profiles.Select(p => p with { Connected = connected.Contains(p.Name) })
                .OrderByDescending(p => p.Connected).ThenBy(p => p.Name, StringComparer.OrdinalIgnoreCase).ToList();

    /// <summary>The command "Forget" runs for one network, from the fixed privileged list (validates the name).</summary>
    public static PrivilegedCommand ForgetCommand(string name) => PrivilegedCommand.ForgetWifiAllUsers(name);
}
