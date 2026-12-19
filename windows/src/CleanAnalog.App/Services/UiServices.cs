using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Threading;
using CleanAnalog.Core.Localization;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Services;

// ---------------- Toasts ----------------

public sealed partial class Toast : ObservableObject
{
    public required string Message { get; init; }
    public string? ActionLabel { get; init; }
    public Action? Action { get; init; }
    public string? SecondaryLabel { get; init; }
    public Action? Secondary { get; init; }
    public bool IsError { get; init; }
    public IRelayCommand? ActionCommand { get; set; }
    public IRelayCommand? SecondaryCommand { get; set; }
    public IRelayCommand? CloseCommand { get; set; }
}

/// <summary>Messages at the bottom of the window, with Undo and a second button. They stay 8 seconds.</summary>
public sealed partial class ToastService : ObservableObject
{
    [ObservableProperty] Toast? _current;
    DispatcherTimer? _timer;

    public void Show(string message, string? actionLabel = null, Action? action = null, string? secondaryLabel = null,
        Action? secondary = null, bool isError = false, double seconds = 8)
    {
        void Do() => Application.Current.Dispatcher.Invoke(() =>
        {
            var toast = new Toast
            {
                Message = message, ActionLabel = actionLabel, Action = action,
                SecondaryLabel = secondaryLabel, Secondary = secondary, IsError = isError,
            };
            toast.ActionCommand = new RelayCommand(() => { Dismiss(toast); action?.Invoke(); });
            toast.SecondaryCommand = new RelayCommand(() => { Dismiss(toast); secondary?.Invoke(); });
            toast.CloseCommand = new RelayCommand(() => Dismiss(toast));
            Current = toast;
            _timer?.Stop();
            _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
            _timer.Tick += (_, _) => { _timer?.Stop(); Dismiss(toast); };
            _timer.Start();
        });
        Do();
    }

    public void Error(string message) => Show(message, isError: true);

    void Dismiss(Toast t)
    {
        if (ReferenceEquals(Current, t)) Current = null;
    }
}

// ---------------- Dialogs ----------------

public sealed class ConfirmRequest
{
    public required string Title { get; init; }
    public string Message { get; init; } = "";
    /// <summary>Extra lines shown as warnings (admin skipped, permanent, etc.).</summary>
    public IReadOnlyList<string> Notes { get; init; } = [];
    public string ConfirmText { get; init; } = L.T("OK");
    public string CancelText { get; init; } = L.T("Cancel");
    public bool Destructive { get; init; }
    /// <summary>Optional checkbox ("Don't ask again for Safe items").</summary>
    public string? CheckboxText { get; init; }
}

public sealed partial class DialogState : ObservableObject
{
    public required ConfirmRequest Request { get; init; }
    [ObservableProperty] bool _checkboxValue;
    public TaskCompletionSource<bool> Result { get; } = new();
    public IRelayCommand ConfirmCommand => new RelayCommand(() => Result.TrySetResult(true));
    public IRelayCommand CancelCommand => new RelayCommand(() => Result.TrySetResult(false));
}

/// <summary>In-window modal dialogs (styled like the rest of the app, not MessageBox).</summary>
public sealed partial class DialogService : ObservableObject
{
    [ObservableProperty] DialogState? _current;

    public async Task<bool> ConfirmAsync(ConfirmRequest request) => (await ConfirmWithCheckboxAsync(request)).Confirmed;

    public async Task<(bool Confirmed, bool Checkbox)> ConfirmWithCheckboxAsync(ConfirmRequest request)
    {
        var state = new DialogState { Request = request };
        Current = state;
        var ok = await state.Result.Task;
        Current = null;
        return (ok, state.CheckboxValue);
    }

    public string? ChooseFolder(string? title = null, string? initial = null)
    {
        var dlg = new Microsoft.Win32.OpenFolderDialog { Title = title ?? L.T("Choose a folder"), InitialDirectory = initial ?? "" };
        return dlg.ShowDialog(Application.Current.MainWindow) == true ? dlg.FolderName : null;
    }

    public string? SaveFile(string title, string fileName, string filter)
    {
        var dlg = new Microsoft.Win32.SaveFileDialog { Title = title, FileName = fileName, Filter = filter };
        return dlg.ShowDialog(Application.Current.MainWindow) == true ? dlg.FileName : null;
    }
}

// ---------------- Navigation & badges ----------------

public sealed partial class NavigationService : ObservableObject
{
    [ObservableProperty] string _currentId = "overview";

    public void Go(string moduleId) => CurrentId = moduleId;
}

/// <summary>Numbers shown next to modules in every navigation style ("61.8 GB", "3 new").</summary>
public sealed class BadgeStore : ObservableObject
{
    readonly Dictionary<string, string> _badges = [];
    public event Action? Changed;

    public string? Get(string moduleId) => _badges.TryGetValue(moduleId, out var v) ? v : null;

    public void Set(string moduleId, string? value)
    {
        Application.Current?.Dispatcher.Invoke(() =>
        {
            if (string.IsNullOrEmpty(value)) _badges.Remove(moduleId); else _badges[moduleId] = value;
            Changed?.Invoke();
        });
    }

    public void Clear() { _badges.Clear(); Changed?.Invoke(); }
}

// ---------------- Shell helpers ----------------

public static class ShellActions
{
    // Demo mode shows made-up data: nothing here may open, show or copy anything on the real PC.
    // Only paths inside the demo sandbox (DataDir\Demo) can still be revealed or opened.
    // message: a whole sentence with {0} for the shortened path or text.
    static bool DemoBlocks(string? path, string message, string what)
    {
        var s = AppServices.Current;
        if (s == null || !s.IsDemo) return false;
        if (path != null && InDemoSandbox(s, path)) return false;
        s.Toasts.Show(L.F(message, Short(what)));
        return true;
    }

    static bool InDemoSandbox(AppServices s, string path)
    {
        try
        {
            if (!Path.IsPathFullyQualified(path)) return false;
            var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.Combine(s.DataDir, "Demo"))) + Path.DirectorySeparatorChar;
            return Path.GetFullPath(path).StartsWith(root, StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    static string Short(string text) => text.Length > 70 ? text[..67] + "…" : text;

    public static void Reveal(string path)
    {
        if (DemoBlocks(path, "Demo: would show {0} in Explorer. Nothing on this PC was touched.", path)) return;
        try
        {
            if (File.Exists(path) || Directory.Exists(path))
                Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = true });
            else if (Path.GetDirectoryName(path) is { } dir && Directory.Exists(dir))
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"{dir}\"") { UseShellExecute = true });
        }
        catch { }
    }

    public static void Open(string pathOrUrl)
    {
        if (DemoBlocks(pathOrUrl, "Demo: would open {0}. Nothing on this PC was touched.", pathOrUrl)) return;
        try { Process.Start(new ProcessStartInfo(pathOrUrl) { UseShellExecute = true }); } catch { }
    }

    /// <summary>Opens a Settings page: "ms-settings:privacy-webcam".</summary>
    public static void OpenSettings(string uri)
    {
        if (DemoBlocks(null, "Demo: would open {0}. Nothing on this PC was touched.", uri)) return;
        Open(uri);
    }

    public static void CopyText(string text)
    {
        if (DemoBlocks(null, "Demo: would copy “{0}”. Nothing on this PC was touched.", text)) return;
        try { Clipboard.SetText(text); AppServices.Current.Toasts.Show(L.T("Copied.")); } catch { }
    }
}

public static class Ui
{
    /// <summary>Runs on the UI thread.</summary>
    public static void Post(Action a) => Application.Current?.Dispatcher.BeginInvoke(a);
}

/// <summary>Observable collection helper.</summary>
public static class CollectionExtensions
{
    public static void ReplaceWith<T>(this ObservableCollection<T> c, IEnumerable<T> items)
    {
        c.Clear();
        foreach (var i in items) c.Add(i);
    }
}
