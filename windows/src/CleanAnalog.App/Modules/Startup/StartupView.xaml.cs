using System.ComponentModel;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.App.Modules.Startup;

public partial class StartupView : UserControl
{
    readonly StartupViewModel _vm = StartupViewModel.Shared;

    public StartupView()
    {
        InitializeComponent();
        DataContext = _vm;
        Loaded += (_, _) => { _vm.PropertyChanged += OnVmChanged; UpdateState(); };
        Unloaded += (_, _) => { _vm.PropertyChanged -= OnVmChanged; _vm.MarkSeen(); };
        UpdateState();
    }

    void OnVmChanged(object? s, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(StartupViewModel.State)) UpdateState();
    }

    void UpdateState()
    {
        Empty.Visibility = _vm.State == ScreenState.NotScanned ? Visibility.Visible : Visibility.Collapsed;
        Scanning.Visibility = _vm.State == ScreenState.Scanning ? Visibility.Visible : Visibility.Collapsed;
        Results.Visibility = _vm.State == ScreenState.Results ? Visibility.Visible : Visibility.Collapsed;
    }
}

/// <summary>Segoe Fluent glyph for each kind of startup entry.</summary>
public sealed class StartupGlyph : IValueConverter
{
    public static readonly StartupGlyph Instance = new();
    const string App = "\uE7E8", Folder = "\uE8B7", Task = "\uE823", Service = "\uE912", Once = "\uE8EE";

    public object Convert(object value, Type t, object p, CultureInfo c) => value switch
    {
        StartupKind.StartupFolder => Folder,
        StartupKind.ScheduledTask => Task,
        StartupKind.Service => Service,
        StartupKind.RunOnce => Once,
        _ => App,
    };

    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}
