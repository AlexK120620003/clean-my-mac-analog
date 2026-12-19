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
        Loaded += (_, _) => { _vm.PropertyChanged += OnVmChanged; UpdateState(); if (_vm.Kind == "broken") BrokenSegment.IsChecked = true; };
        Unloaded += (_, _) => _vm.PropertyChanged -= OnVmChanged;
        UpdateState();
    }

    void OnVmChanged(object? s, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(UninstallerViewModel.State)) UpdateState();
        if (e.PropertyName == nameof(UninstallerViewModel.Kind) && _vm.Kind == "broken" && BrokenSegment.IsChecked != true) BrokenSegment.IsChecked = true;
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

    void Apps_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (sender is ListBox list) _vm.SetMultiSelection(list.SelectedItems.OfType<AppRow>());
    }

    void Sort_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (SortBox?.SelectedItem is ComboBoxItem { Tag: string sort }) _vm.Sort = sort;
    }
}
