using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using CleanAnalog.App.Modules.Common;

namespace CleanAnalog.App.Modules.Updates;

public partial class UpdatesView : UserControl
{
    readonly UpdatesViewModel _vm = UpdatesViewModel.Shared;

    public UpdatesView()
    {
        InitializeComponent();
        DataContext = _vm;
        Loaded += (_, _) => { _vm.PropertyChanged += OnVmChanged; UpdateState(); };
        Unloaded += (_, _) => _vm.PropertyChanged -= OnVmChanged;
        UpdateState();
    }

    void OnVmChanged(object? s, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(UpdatesViewModel.State)) UpdateState();
    }

    void UpdateState()
    {
        Empty.Visibility = _vm.State == ScreenState.NotScanned ? Visibility.Visible : Visibility.Collapsed;
        Scanning.Visibility = _vm.State == ScreenState.Scanning ? Visibility.Visible : Visibility.Collapsed;
        Results.Visibility = _vm.State == ScreenState.Results ? Visibility.Visible : Visibility.Collapsed;
    }
}
