namespace CleanAnalog.Core.Browsers;

/// <summary>A running process as the OS reports it.</summary>
public sealed record ProcessSnapshot(int Pid, string Name, string? ExecutablePath, string? CommandLine, long MemoryBytes, TimeSpan CpuTime, int? ParentPid = null);

/// <summary>Running processes with command lines (WMI Win32_Process on Windows).</summary>
public interface IProcessSnapshotSource
{
    IReadOnlyList<ProcessSnapshot> Snapshot();
}

/// <summary>Ends processes. Windows: CloseMainWindow for a graceful quit, Kill for one helper process.</summary>
public interface IProcessTerminator
{
    /// <summary>Returns null on success, else a reason.</summary>
    string? Kill(int pid);
    /// <summary>Asks the browser to close its windows (like clicking X). Returns how many windows were asked.</summary>
    int CloseWindows(IEnumerable<int> pids);
}

public enum BrowserProcessKind { Browser, Pages, Graphics, Plugins, Network, Storage, Audio, Utility, CrashReporter }

public sealed record BrowserProcess(ProcessSnapshot Process, BrowserProcessKind Kind)
{
    public string KindLabel => BrowserProcesses.Label(Kind);
    public string KindExplanation => BrowserProcesses.Explain(Kind);
}

public sealed record BrowserProcessGroup(BrowserInfo Browser, IReadOnlyList<BrowserProcess> Processes)
{
    public long MemoryBytes => Processes.Sum(p => p.Process.MemoryBytes);
    public TimeSpan CpuTime => TimeSpan.FromTicks(Processes.Sum(p => p.Process.CpuTime.Ticks));
    public IEnumerable<int> MainPids => Processes.Where(p => p.Kind == BrowserProcessKind.Browser).Select(p => p.Process.Pid);
}

/// <summary>Sorts running processes into browsers and kinds, from the executable and the command line.</summary>
public static class BrowserProcesses
{
    /// <summary>Chromium: --type=renderer / gpu-process / utility (+ --utility-sub-type) / crashpad-handler. Firefox: -contentproc ... tab|gpu|socket|rdd|utility.</summary>
    public static BrowserProcessKind Classify(BrowserFamily family, string? commandLine)
    {
        var cl = commandLine ?? "";
        if (family == BrowserFamily.Firefox)
        {
            if (!cl.Contains("-contentproc", StringComparison.OrdinalIgnoreCase)) return BrowserProcessKind.Browser;
            var lastWord = cl.TrimEnd().Split(' ', StringSplitOptions.RemoveEmptyEntries).LastOrDefault()?.Trim('"').ToLowerInvariant();
            // The process type is the last argument in current Firefox builds; older ones put it earlier.
            foreach (var w in new[] { lastWord }.Concat(cl.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries)))
            {
                switch (w)
                {
                    case "tab": return BrowserProcessKind.Pages;
                    case "gpu": return BrowserProcessKind.Graphics;
                    case "socket": return BrowserProcessKind.Network;
                    case "rdd": return BrowserProcessKind.Plugins;
                    case "utility": return BrowserProcessKind.Utility;
                    case "gmplugin": return BrowserProcessKind.Plugins;
                }
            }
            return BrowserProcessKind.Pages;
        }
        var type = Arg(cl, "--type");
        if (type == null) return BrowserProcessKind.Browser;
        switch (type)
        {
            case "renderer": return BrowserProcessKind.Pages;
            case "gpu-process": return BrowserProcessKind.Graphics;
            case "ppapi": case "ppapi-broker": return BrowserProcessKind.Plugins;
            case "crashpad-handler": return BrowserProcessKind.CrashReporter;
            case "utility":
                var sub = Arg(cl, "--utility-sub-type") ?? "";
                if (sub.Contains("network", StringComparison.OrdinalIgnoreCase)) return BrowserProcessKind.Network;
                if (sub.Contains("storage", StringComparison.OrdinalIgnoreCase)) return BrowserProcessKind.Storage;
                if (sub.Contains("audio", StringComparison.OrdinalIgnoreCase)) return BrowserProcessKind.Audio;
                if (sub.Contains("video", StringComparison.OrdinalIgnoreCase) || sub.Contains("media", StringComparison.OrdinalIgnoreCase) ||
                    sub.Contains("cdm", StringComparison.OrdinalIgnoreCase)) return BrowserProcessKind.Plugins;
                return BrowserProcessKind.Utility;
            default: return BrowserProcessKind.Utility;
        }
    }

    /// <summary>Value of "--name=value" (or "--name value") in a command line.</summary>
    public static string? Arg(string commandLine, string name)
    {
        var i = commandLine.IndexOf(name + "=", StringComparison.OrdinalIgnoreCase);
        if (i < 0) return null;
        var start = i + name.Length + 1;
        var end = start;
        bool quoted = start < commandLine.Length && commandLine[start] == '"';
        if (quoted) { start++; end = commandLine.IndexOf('"', start); if (end < 0) end = commandLine.Length; }
        else { while (end < commandLine.Length && !char.IsWhiteSpace(commandLine[end])) end++; }
        return commandLine[start..end];
    }

    public static string Label(BrowserProcessKind k) => k switch
    {
        BrowserProcessKind.Browser => "Browser",
        BrowserProcessKind.Pages => "Pages and extensions",
        BrowserProcessKind.Graphics => "Graphics",
        BrowserProcessKind.Plugins => "Plug-ins and media",
        BrowserProcessKind.Network => "Network service",
        BrowserProcessKind.Storage => "Storage service",
        BrowserProcessKind.Audio => "Audio service",
        BrowserProcessKind.CrashReporter => "Crash reporter",
        _ => "Helper service",
    };

    public static string Explain(BrowserProcessKind k) => k switch
    {
        BrowserProcessKind.Browser => "The browser itself. Ending it closes every window.",
        BrowserProcessKind.Pages => "Usually one site or extension. Ending it shows \"Aw, Snap\" or a crashed tab; reload to get it back.",
        BrowserProcessKind.Graphics => "Draws pages. The browser starts it again, the screen may flicker.",
        BrowserProcessKind.Plugins => "Plays video and other media. Playing media stops.",
        BrowserProcessKind.Network => "Handles downloads and page loads. Downloads in progress may fail; it restarts.",
        BrowserProcessKind.Storage => "Saves site data. The browser restarts it.",
        BrowserProcessKind.Audio => "Plays sound. Sound stops until the browser restarts it.",
        BrowserProcessKind.CrashReporter => "Sends crash reports. Harmless to end.",
        _ => "A helper the browser starts again when needed.",
    };

    /// <summary>Which known browser a process belongs to, by executable name (and folder, to tell Opera from Opera GX).</summary>
    public static BrowserInfo? BrowserOf(ProcessSnapshot p)
    {
        var name = p.Name.ToLowerInvariant();
        if (!name.EndsWith(".exe")) name += ".exe";
        var matches = BrowserCatalog.All.Where(b => b.Process == name).ToList();
        if (matches.Count == 0) return null;
        if (matches.Count == 1) return matches[0];
        var path = p.ExecutablePath ?? "";
        if (path.Contains("Opera GX", StringComparison.OrdinalIgnoreCase)) return BrowserCatalog.ById("operagx");
        return matches[0];
    }

    public static IReadOnlyList<BrowserProcessGroup> Group(IEnumerable<ProcessSnapshot> processes)
    {
        var groups = new Dictionary<string, (BrowserInfo B, List<BrowserProcess> L)>();
        foreach (var p in processes)
        {
            var b = BrowserOf(p);
            if (b == null) continue;
            if (!groups.TryGetValue(b.Id, out var g)) groups[b.Id] = g = (b, []);
            g.L.Add(new BrowserProcess(p, Classify(b.Family, p.CommandLine)));
        }
        return groups.Values
            .Select(g => new BrowserProcessGroup(g.B, g.L.OrderBy(x => x.Kind).ThenByDescending(x => x.Process.MemoryBytes).ToList()))
            .OrderByDescending(g => g.MemoryBytes).ToList();
    }
}
