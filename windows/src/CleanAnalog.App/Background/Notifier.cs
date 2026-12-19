using System.Diagnostics;
using System.Windows;
using CleanAnalog.App.Services;
using Microsoft.Toolkit.Uwp.Notifications;

namespace CleanAnalog.App.Background;

/// <summary>
/// Windows toast notifications (spec 27.5). A click opens the screen named by the "open" argument.
/// In a --demo session nothing is posted: the notification library registers the app in the
/// registry on first use, and demo runs must not change this PC.
/// </summary>
public static class Notifier
{
    static bool _initialized;

    public static bool Available => AppServices.Current is { SessionOnly: false };

    /// <summary>Last notification text, also in demo sessions (shown in the tray for checking).</summary>
    public static string? LastPosted { get; private set; }

    public static void Initialize()
    {
        if (!Available || _initialized) return;
        _initialized = true;
        try
        {
            ToastNotificationManagerCompat.OnActivated += e =>
            {
                var args = ToastArguments.Parse(e.Argument);
                var module = args.TryGetValue("open", out var m) ? m : "overview";
                Application.Current?.Dispatcher.BeginInvoke(() => App.Instance.ShowMainWindow(module));
            };
        }
        catch (Exception ex) { Debug.WriteLine(ex); }
    }

    public static void Show(string title, string body, string moduleId = "overview")
    {
        LastPosted = $"{title}: {body}";
        if (!Available) { Debug.WriteLine("[notification, demo] " + LastPosted); return; }
        try
        {
            Initialize();
            new ToastContentBuilder().AddArgument("open", moduleId).AddText(title).AddText(body).Show();
        }
        catch (Exception ex) { Debug.WriteLine(ex); }
    }
}
