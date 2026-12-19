using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.ScreenCleaning;

/// <summary>How long a session lasts. Capped at five minutes on purpose: the timer is the exit that always works.</summary>
public enum ScreenCleaningDuration
{
    HalfMinute = 30,
    OneMinute = 60,
    TwoMinutes = 120,
    FiveMinutes = 300,
}

public static class ScreenCleaningDurations
{
    public const ScreenCleaningDuration Default = ScreenCleaningDuration.OneMinute;
    public static IReadOnlyList<ScreenCleaningDuration> All { get; } = Enum.GetValues<ScreenCleaningDuration>();
    public static string Title(this ScreenCleaningDuration d) => (int)d < 60 ? L.F("{0} sec", (int)d) : L.F("{0} min", (int)d / 60);
}

public enum ScreenCleaningEndReason
{
    /// <summary>The countdown reached zero.</summary>
    Timer,
    /// <summary>Esc was held for the hold-to-exit time.</summary>
    ExitKeyHeld,
    /// <summary>The Finish button (only usable while the pointer is free).</summary>
    FinishButton,
    /// <summary>Windows removed the keyboard hook (it stopped answering in time), so the overlay closes too.</summary>
    InputLockLost,
    /// <summary>Displays changed, the PC is going to sleep, the user switched, or the app is closing.</summary>
    SystemEvent,
}

/// <summary>
/// Pure state of one Screen Cleaning session (spec 24): the countdown and the hold-to-exit key.
/// Fed with key events and clock ticks, so the exit rules are unit tested. The first end reason wins.
/// </summary>
public sealed class ScreenCleaningSession
{
    public const double DefaultHoldToExit = 2;
    /// <summary>Virtual-key code of Escape.</summary>
    public const int VkEscape = 0x1B;

    public DateTimeOffset StartedAt { get; }
    public double Duration { get; }
    public double HoldToExit { get; }
    public ScreenCleaningEndReason? EndReason { get; private set; }

    DateTimeOffset? _holdStartedAt;

    public ScreenCleaningSession(DateTimeOffset startedAt, double durationSeconds, double holdToExit = DefaultHoldToExit)
    {
        StartedAt = startedAt;
        Duration = Math.Clamp(durationSeconds, 1, (int)ScreenCleaningDuration.FiveMinutes);
        HoldToExit = Math.Max(0.1, holdToExit);
    }

    public bool IsFinished => EndReason != null;
    public bool IsHoldingExitKey => _holdStartedAt != null;

    /// <summary>A key went down. Key repeat sends this again while held; the hold keeps its start time.</summary>
    public void KeyDown(int vk, DateTimeOffset at)
    {
        if (IsFinished) return;
        if (vk == VkEscape) _holdStartedAt ??= at;
        Tick(at);
    }

    public void KeyUp(int vk, DateTimeOffset at)
    {
        if (IsFinished) return;
        if (vk == VkEscape) _holdStartedAt = null;
        Tick(at);
    }

    /// <summary>Advances the session. Returns the end reason once it is over.</summary>
    public ScreenCleaningEndReason? Tick(DateTimeOffset at)
    {
        if (EndReason != null) return EndReason;
        if (_holdStartedAt is { } h && (at - h).TotalSeconds >= HoldToExit) EndReason = ScreenCleaningEndReason.ExitKeyHeld;
        else if ((at - StartedAt).TotalSeconds >= Duration) EndReason = ScreenCleaningEndReason.Timer;
        return EndReason;
    }

    /// <summary>Ends for a reason outside the key and the timer. The first reason wins.</summary>
    public void End(ScreenCleaningEndReason reason) => EndReason ??= reason;

    public double Remaining(DateTimeOffset at) => Math.Max(0, Duration - (at - StartedAt).TotalSeconds);

    /// <summary>0..1 progress of the hold-to-exit ring.</summary>
    public double ExitProgress(DateTimeOffset at)
    {
        if (_holdStartedAt is not { } h) return EndReason == ScreenCleaningEndReason.ExitKeyHeld ? 1 : 0;
        return Math.Clamp((at - h).TotalSeconds / HoldToExit, 0, 1);
    }

    /// <summary>"0:42".</summary>
    public static string CountdownText(double seconds)
    {
        var whole = (int)Math.Ceiling(Math.Max(0, seconds));
        return $"{whole / 60}:{whole % 60:00}";
    }

    /// <summary>How the last session ended, for the screen afterwards.</summary>
    public static string EndText(ScreenCleaningEndReason r) => r switch
    {
        ScreenCleaningEndReason.Timer => L.T("The last session ended when the timer ran out."),
        ScreenCleaningEndReason.ExitKeyHeld => L.T("The last session ended when you held Esc."),
        ScreenCleaningEndReason.FinishButton => L.T("The last session ended with the Finish button."),
        ScreenCleaningEndReason.InputLockLost => L.T("The last session ended because Windows released the keyboard lock."),
        _ => L.T("The last session ended because the displays, sleep or the user session changed."),
    };
}
