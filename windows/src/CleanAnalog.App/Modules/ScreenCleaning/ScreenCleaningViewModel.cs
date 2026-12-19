using CleanAnalog.App.Services;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.ScreenCleaning;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.ScreenCleaning;

/// <summary>One duration segment; checking it selects the duration.</summary>
public sealed partial class DurationOption(ScreenCleaningDuration value, Action<ScreenCleaningDuration> select) : ObservableObject
{
    public ScreenCleaningDuration Value { get; } = value;
    public string Title => Value.Title();
    [ObservableProperty] bool _isSelected;
    partial void OnIsSelectedChanged(bool value) { if (value) select(Value); }
}

/// <summary>Screen Cleaning (spec 24): black screens and locked keys so the screen and keyboard can be wiped.</summary>
public sealed partial class ScreenCleaningViewModel : ObservableObject
{
    public static ScreenCleaningViewModel Shared { get; } = new();

    const string DurationKey = "screenCleaning.duration";
    const string MouseKey = "screenCleaning.lockMouse";
    static AppServices S => AppServices.Current;

    ScreenCleaningViewModel()
    {
        _duration = Enum.TryParse<ScreenCleaningDuration>(S.GetState(DurationKey), out var d) && Enum.IsDefined(d) ? d : ScreenCleaningDurations.Default;
        _lockMouse = S.GetState(MouseKey) == "1";
        Durations = ScreenCleaningDurations.All.Select(x => new DurationOption(x, v => Duration = v)).ToList();
        foreach (var o in Durations) o.IsSelected = o.Value == _duration;
    }

    public IReadOnlyList<DurationOption> Durations { get; }

    [ObservableProperty] ScreenCleaningDuration _duration;
    [ObservableProperty] bool _lockMouse;
    [ObservableProperty] bool _isRunning;
    [ObservableProperty] string? _lastResult;

    partial void OnDurationChanged(ScreenCleaningDuration value)
    {
        S.SetState(DurationKey, value.ToString());
        foreach (var o in Durations) o.IsSelected = o.Value == value;
    }

    partial void OnLockMouseChanged(bool value)
    {
        S.SetState(MouseKey, value ? "1" : "0");
        OnPropertyChanged(nameof(ExitText));
    }

    public string ExitText => LockMouse
        ? L.T("The mouse is locked too. To stop early, hold Esc for 2 seconds.")
        : L.T("To stop early, hold Esc for 2 seconds or click Finish.");
    partial void OnLastResultChanged(string? value) => OnPropertyChanged(nameof(HasResult));
    public bool HasResult => LastResult != null;

    [RelayCommand]
    async Task StartAsync()
    {
        if (IsRunning) return;
        IsRunning = true;
        LastResult = null;
        try
        {
            var reason = await CleaningOverlay.RunAsync(Duration, LockMouse);
            LastResult = ScreenCleaningSession.EndText(reason);
        }
        catch (Exception ex)
        {
            LastResult = L.F("Screen Cleaning stopped: {0}", ex.Message);
        }
        finally { IsRunning = false; }
    }
}
