using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Safety;

/// <summary>Which places a module may delete in.</summary>
public sealed record RemovalScope
{
    /// <summary>Deletion is allowed only strictly inside one of these.</summary>
    public IReadOnlyList<string> AllowedRoots { get; init; } = [];
    /// <summary>
    /// Modules that work with the user's own files (large files, duplicates, downloads) may
    /// reach into Documents, Desktop etc., but only to the Recycle Bin and never the top folder.
    /// </summary>
    public bool AllowsUserData { get; init; }
    /// <summary>Uninstaller may delete an app's own folder under Program Files.</summary>
    public IReadOnlyList<string> AllowedProgramFolders { get; init; } = [];
    /// <summary>Emptying the Recycle Bin is the only thing allowed inside $Recycle.Bin.</summary>
    public bool AllowsRecycleBin { get; init; }
    /// <summary>
    /// The user's own folders on other drives (top folders such as D:\Movies, never a drive root).
    /// Inside them removal is allowed to the Recycle Bin only, like personal files.
    /// </summary>
    public IReadOnlyList<string> UserFileRoots { get; init; } = [];

    public static RemovalScope Roots(params string[] roots) => new() { AllowedRoots = roots };
}

public sealed record PolicyDecision(bool Allowed, string? Reason)
{
    public static readonly PolicyDecision Ok = new(true, null);
    public static PolicyDecision Deny(string reason) => new(false, reason);
}

/// <summary>
/// The rules every path must pass before anything removes it. The blacklist always beats the
/// whitelist. Used both before showing an item (so we never offer what we would refuse) and
/// again right before removal and Undo.
/// </summary>
public sealed class SafetyPolicy
{
    readonly PathEnvironment _env;
    readonly IReadOnlyList<string> _exclusions;
    readonly string[] _systemBlacklist;
    readonly string[] _userData;
    readonly string[] _tooShallowRoots;

    static readonly string[] NameBlacklist =
    [
        "*.pst", "*.ost", "NTUSER.DAT*", "ntuser.ini", "*.kdbx", "UsrClass.dat*",
    ];

    public SafetyPolicy(PathEnvironment env, IEnumerable<string>? userExclusions = null)
    {
        _env = env;
        _exclusions = (userExclusions ?? []).Where(e => !string.IsNullOrWhiteSpace(e)).Select(PathUtil.Normalize).ToList();
        var sys = env.SystemDrive.TrimEnd('\\');
        _systemBlacklist =
        [
            env.Windows,
            env.ProgramFiles,
            env.ProgramFilesX86,
            Path.Combine(env.ProgramData, "Microsoft"),
            Path.Combine(env.ProgramData, "Packages"),
            sys + "\\Boot",
            sys + "\\Recovery",
            sys + "\\System Volume Information",
            sys + "\\$Recycle.Bin",
            sys + "\\$WinREAgent",
            sys + "\\EFI",
            Path.Combine(env.RoamingAppData, "Microsoft", "Credentials"),
            Path.Combine(env.LocalAppData, "Microsoft", "Credentials"),
            Path.Combine(env.RoamingAppData, "Microsoft", "Protect"),
            Path.Combine(env.RoamingAppData, "Microsoft", "Crypto"),
            Path.Combine(env.RoamingAppData, "Microsoft", "SystemCertificates"),
            Path.Combine(env.LocalAppData, "Microsoft", "Outlook"),
        ];
        _userData = new[] { env.Documents, env.Desktop, env.Pictures, env.Videos, env.Music, env.OneDrive, env.Downloads }
            .Where(p => !string.IsNullOrEmpty(p)).Select(p => p!).ToArray();
        _tooShallowRoots =
        [
            env.UserProfile,
            Path.Combine(env.UserProfile, "AppData"),
            env.LocalAppData,
            env.RoamingAppData,
            Path.Combine(env.UserProfile, "AppData", "LocalLow"),
            env.ProgramData,
            sys + "\\",
            env.Windows,
            Path.GetDirectoryName(env.UserProfile) ?? env.UserProfile,
        ];
    }

    public PathEnvironment Environment => _env;
    public IReadOnlyList<string> Exclusions => _exclusions;

    /// <summary>Checks one path against the policy for a module's scope.</summary>
    public PolicyDecision Check(string path, RemovalScope scope, bool permanent = false)
    {
        if (!PathUtil.IsCleanAbsolute(path)) return PolicyDecision.Deny("Not an absolute path");
        var p = PathUtil.Normalize(path);
        if (PathUtil.IsDriveRoot(p)) return PolicyDecision.Deny("A drive root is never removed");
        if (PathUtil.PathEquals(p, _env.UserProfile)) return PolicyDecision.Deny("The home folder itself is never removed");

        foreach (var pattern in NameBlacklist)
        {
            if (PathUtil.GlobMatch(Path.GetFileName(p), pattern)) return PolicyDecision.Deny("Protected file type");
        }
        // Other users' profiles.
        var usersRoot = Path.GetDirectoryName(_env.UserProfile);
        if (usersRoot != null && PathUtil.IsStrictlyInside(p, usersRoot) && !PathUtil.IsSameOrInside(p, _env.UserProfile))
            return PolicyDecision.Deny("Belongs to another user");

        foreach (var ex in _exclusions)
        {
            if (PathUtil.IsSameOrInside(p, ex)) return PolicyDecision.Deny("In your exclusions");
        }

        foreach (var b in _systemBlacklist)
        {
            if (!PathUtil.IsSameOrInside(p, b)) continue;
            if (scope.AllowsRecycleBin && b.EndsWith("$Recycle.Bin", StringComparison.OrdinalIgnoreCase) && PathUtil.IsStrictlyInside(p, b))
                continue;
            if (scope.AllowedProgramFolders.Any(f => PathUtil.IsSameOrInside(p, f) && !IsShallow(f)))
                continue;
            return PolicyDecision.Deny("System location");
        }

        foreach (var u in _userData)
        {
            if (PathUtil.PathEquals(p, u)) return PolicyDecision.Deny("A top-level personal folder is never removed");
            if (PathUtil.IsStrictlyInside(p, u))
            {
                if (!scope.AllowsUserData) return PolicyDecision.Deny("Personal files are outside this module");
                if (permanent) return PolicyDecision.Deny("Personal files only go to the Recycle Bin");
            }
        }

        // Whitelist: strictly inside one of the module's own roots.
        var roots = scope.AllowedRoots.Concat(scope.AllowedProgramFolders).Where(r => !IsShallow(r)).ToList();
        if (scope.AllowsUserData)
        {
            roots.AddRange(_userData);
        }
        if (scope.AllowsUserData && PathUtil.IsStrictlyInside(p, _env.UserProfile))
        {
            // User-file modules work across the home folder, but never on an item sitting
            // directly in it, and never inside AppData (that is the junk modules' ground).
            var parent = Path.GetDirectoryName(p);
            var appData = Path.Combine(_env.UserProfile, "AppData");
            if (parent != null && !PathUtil.PathEquals(parent, _env.UserProfile) && !PathUtil.IsSameOrInside(p, appData))
                return PolicyDecision.Ok;
        }
        // The user's folders on other drives: strictly inside, never past a system folder, bin only.
        foreach (var r in scope.UserFileRoots)
        {
            if (!IsUsableUserFileRoot(r) || !PathUtil.IsStrictlyInside(p, r)) continue;
            if (Drives.DriveFolders.HasProtectedSegment(p)) return PolicyDecision.Deny("System location");
            if (permanent) return PolicyDecision.Deny("Personal files only go to the Recycle Bin");
            return PolicyDecision.Ok;
        }
        if (roots.Count == 0) return PolicyDecision.Deny(scope.UserFileRoots.Count > 0 ? "Outside the folders this module cleans" : "This module has no place it may remove from");
        foreach (var r in roots)
        {
            if (PathUtil.IsStrictlyInside(p, r)) return PolicyDecision.Ok;
            if (scope.AllowedProgramFolders.Any(f => PathUtil.PathEquals(f, p))) return PolicyDecision.Ok;
        }
        return PolicyDecision.Deny("Outside the folders this module cleans");
    }

    /// <summary>
    /// A user-file root must be a real folder below a drive root: not shallow, not a system or app
    /// folder by name, not inside the system blacklist or another user's profile.
    /// </summary>
    public bool IsUsableUserFileRoot(string root)
    {
        if (!PathUtil.IsCleanAbsolute(root)) return false;
        var r = PathUtil.Normalize(root);
        if (IsShallow(r) || PathUtil.IsDriveRoot(r)) return false;
        if (Drives.DriveFolders.HasProtectedSegment(r)) return false;
        var parent = Path.GetDirectoryName(r);
        if (parent != null && PathUtil.IsDriveRoot(parent) && Drives.DriveFolders.IsSkippedTopFolder(Path.GetFileName(r))) return false;
        if (_systemBlacklist.Any(b => PathUtil.IsSameOrInside(r, b) || PathUtil.IsStrictlyInside(b, r))) return false;
        if (PathUtil.IsSameOrInside(_env.UserProfile, r)) return false;
        var usersRoot = Path.GetDirectoryName(_env.UserProfile);
        if (usersRoot != null && PathUtil.IsSameOrInside(r, usersRoot)) return false;
        return true;
    }

    /// <summary>Roots like the home folder or AppData itself are too broad to be a module's root.</summary>
    public bool IsShallow(string root)
    {
        var r = PathUtil.Normalize(root);
        if (PathUtil.IsDriveRoot(r)) return true;
        return _tooShallowRoots.Any(s => PathUtil.PathEquals(s, r));
    }
}
