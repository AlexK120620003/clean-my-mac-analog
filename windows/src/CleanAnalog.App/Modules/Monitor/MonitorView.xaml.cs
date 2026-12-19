using System.Windows;
using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Monitor;

public partial class MonitorView : UserControl
{
    Window? _window;

    public MonitorView()
    {
        InitializeComponent();
        DataContext = MonitorViewModel.Shared;
        // Sample only while the screen is on screen: visible, and its window not minimized.
        IsVisibleChanged += (_, _) => Update();
        Loaded += (_, _) =>
        {
            _window = Window.GetWindow(this);
            if (_window != null) { _window.StateChanged += OnState; _window.Closed += OnClosed; }
            Update();
        };
        Unloaded += (_, _) => MonitorViewModel.Shared.Stop();
    }

    void OnState(object? s, EventArgs e) => Update();
    void OnClosed(object? s, EventArgs e) { MonitorViewModel.Shared.Stop(); if (_window != null) { _window.StateChanged -= OnState; _window.Closed -= OnClosed; } }

    void Update()
    {
        var on = IsVisible && _window is not { WindowState: WindowState.Minimized };
        if (on) MonitorViewModel.Shared.Start(); else MonitorViewModel.Shared.Stop();
    }
}
