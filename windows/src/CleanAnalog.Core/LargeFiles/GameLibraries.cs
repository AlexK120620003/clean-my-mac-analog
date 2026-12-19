using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.LargeFiles;

/// <summary>
/// Game library folders. Their big files are game data that the launcher manages (and that is
/// often not "opened" for months while the game is still played), so Large &amp; Old Files does not
/// offer them. Launcher folder names count anywhere; plain names like "Games" only at the top of a
/// drive or of the user folder, where they are a library and not, say, a folder of downloads.
/// </summary>
public static class GameLibraries
{
    static readonly HashSet<string> LauncherNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "SteamLibrary", "Steam Library", "steamapps", "Epic Games", "GOG Galaxy", "GOG Games", "GOG.com",
        "XboxGames", "ModifiableWindowsApps", "Riot Games", "Battle.net", "Blizzard Entertainment", "Blizzard",
        "Ubisoft", "Ubisoft Game Launcher", "EA Games", "Electronic Arts", "Origin Games", "Rockstar Games",
        "Amazon Games", "Bethesda.net Launcher", "itch", "Wargaming.net", "Games Library",
    };

    static readonly HashSet<string> PlainNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "Games", "Steam",
    };

    /// <summary>True for a launcher library folder name (SteamLibrary, Epic Games, Battle.net…).</summary>
    public static bool IsLauncherName(string name) => LauncherNames.Contains(name);

    /// <summary>
    /// True when <paramref name="folder"/> is a game library: a launcher folder name anywhere, or a
    /// plain name (Games, Steam) right inside one of <paramref name="tops"/> (drive roots, the user folder)
    /// or inside its own volume root.
    /// </summary>
    public static bool IsGameFolder(string folder, params string?[] tops)
    {
        var path = PathUtil.Normalize(folder);
        var name = Path.GetFileName(path);
        if (string.IsNullOrEmpty(name)) return false;
        if (IsLauncherName(name)) return true;
        if (!PlainNames.Contains(name)) return false;
        var parent = Path.GetDirectoryName(path);
        if (parent == null) return false;
        if (Path.GetPathRoot(path) is { Length: > 0 } volume && PathUtil.PathEquals(parent, volume)) return true;
        return tops.Any(t => !string.IsNullOrEmpty(t) && PathUtil.PathEquals(parent, t));
    }
}
