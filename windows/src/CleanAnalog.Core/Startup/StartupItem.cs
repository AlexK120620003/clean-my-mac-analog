using CleanAnalog.Core.Apps;

namespace CleanAnalog.Core.Startup;

public enum StartupKind { RunKey, RunOnce, StartupFolder, ScheduledTask, Service }

public enum SignatureStatus { Unknown, Microsoft, Signed, Unsigned, Invalid }

/// <summary>Authenticode result for one file.</summary>
public sealed record SignatureInfo(SignatureStatus Status, string? Publisher)
{
    public static readonly SignatureInfo Unknown = new(SignatureStatus.Unknown, null);
    public bool Suspicious => Status is SignatureStatus.Unsigned or SignatureStatus.Invalid;
}

public interface ISignatureChecker
{
    SignatureInfo Check(string path);
}

/// <summary>Where an item's on/off state lives, the way Task Manager keeps it.</summary>
public sealed record ApprovedSlot(RegHive Hive, string KeyPath, string ValueName);

/// <summary>Something that starts by itself.</summary>
public sealed record StartupItem
{
    /// <summary>Stable id (kind + location + name), used for "new since last visit" and undo state.</summary>
    public required string Id { get; init; }
    public required string Name { get; init; }
    public StartupKind Kind { get; init; }
    /// <summary>For all users (HKLM, common Startup folder, machine tasks and services).</summary>
    public bool AllUsers { get; init; }
    /// <summary>"HKCU\...\Run", the Startup folder, a task path.</summary>
    public required string Location { get; init; }
    public string? Command { get; init; }
    public string? Executable { get; init; }
    public string? Arguments { get; init; }
    public bool Enabled { get; init; } = true;
    public DateTimeOffset? DisabledAt { get; init; }
    /// <summary>The command points at a program that does not exist.</summary>
    public bool ProgramMissing { get; init; }
    public SignatureInfo Signature { get; init; } = SignatureInfo.Unknown;
    /// <summary>StartupApproved slot (Run keys, Startup folders). Null: switched elsewhere.</summary>
    public ApprovedSlot? Slot { get; init; }
    /// <summary>The raw StartupApproved value when read (for undo).</summary>
    public byte[]? ApprovedValue { get; init; }
    /// <summary>The .lnk or file in a Startup folder.</summary>
    public string? FilePath { get; init; }
    public string? TaskPath { get; init; }
    public string? ServiceName { get; init; }
    /// <summary>Service start mode as WMI reports it ("Auto", "Manual"...); delayed-start marked.</summary>
    public string? StartMode { get; init; }
    public bool DelayedStart { get; init; }
    public string? Description { get; init; }
    /// <summary>A trigger summary for tasks ("At sign-in", "At startup").</summary>
    public string? When { get; init; }

    /// <summary>Changing it needs administrator rights (HKLM keys, common Startup folder, services).</summary>
    public bool NeedsAdmin => Kind == StartupKind.Service || (AllUsers && Kind is StartupKind.RunKey or StartupKind.StartupFolder);

    public string KindLabel => Kind switch
    {
        StartupKind.RunKey => "Registry Run key",
        StartupKind.RunOnce => "Runs once at next sign-in",
        StartupKind.StartupFolder => "Startup folder",
        StartupKind.ScheduledTask => "Scheduled task",
        _ => "Service",
    };

    public static string MakeId(StartupKind kind, string location, string name) =>
        $"{kind}|{location}|{name}".ToLowerInvariant();
}

/// <summary>
/// StartupApproved values (Explorer\StartupApproved\Run, Run32, StartupFolder), written by Task
/// Manager and Settings > Apps > Startup: a DWORD whose low bit means "turned off", then the
/// FILETIME when it was turned off. A missing value means "on".
/// </summary>
public static class StartupApproved
{
    public const string Base = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved";
    public const string Run = Base + @"\Run";
    public const string Run32 = Base + @"\Run32";
    public const string StartupFolder = Base + @"\StartupFolder";

    public static bool IsEnabled(byte[]? value) => value is not { Length: > 0 } || (value[0] & 0x01) == 0;

    public static DateTimeOffset? DisabledAt(byte[]? value)
    {
        if (IsEnabled(value) || value!.Length < 12) return null;
        return UserAssist.FromFileTime(BitConverter.ToInt64(value, 4));
    }

    /// <summary>02 00 00 00 + 8 zero bytes (on), or 03 00 00 00 + FILETIME (off), like Task Manager.</summary>
    public static byte[] Encode(bool enabled, DateTimeOffset? at = null)
    {
        var b = new byte[12];
        b[0] = enabled ? (byte)0x02 : (byte)0x03;
        if (!enabled) BitConverter.GetBytes((at ?? DateTimeOffset.Now).ToFileTime()).CopyTo(b, 4);
        return b;
    }
}
