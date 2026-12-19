using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using CleanAnalog.App.Modules.Common;

namespace CleanAnalog.App.Modules.Uninstaller;

public partial class UninstallerView : UserControl
{
    readonly UninstallerViewModel _vm = UninstallerViewModel.Shared;

    public UninstallerView()
    {
        InitializeComponent();
        DataContext = _vm;
        Loaded += (_, _) => { _vm.PropertyChanged += OnVmChanged; UpdateState(); };
        Unloaded += (_, _) => _vm.PropertyChanged -= OnVmChanged;
        UpdateState();
    }

    void OnVmChanged(object? s, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(UninstallerViewModel.State)) UpdateState();
    }

    void UpdateState()
    {
        Empty.Visibility = _vm.State == ScreenState.NotScanned ? Visibility.Visible : Visibility.Collapsed;
        Scanning.Visibility = _vm.State == ScreenState.Scanning ? Visibility.Visible : Visibility.Collapsed;
        Results.Visibility = _vm.State == ScreenState.Results ? Visibility.Visible : Visibility.Collapsed;
    }

    void Kind_Checked(object sender, RoutedEventArgs e)
    {
        if (sender is RadioButton { Tag: string kind }) _vm.Kind = kind;
    }

    void Sort_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (SortBox?.SelectedItem is ComboBoxItem { Tag: string sort }) _vm.Sort = sort;
    }
}
