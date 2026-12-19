using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Modules.Common;

/// <summary>
/// Shared review screen. Set DataContext to a <see cref="ReviewViewModel"/>. Optional slots:
/// <see cref="Toolbar"/> (filters above the lists), <see cref="HeaderActions"/>, <see cref="BottomActions"/>.
/// </summary>
public partial class ReviewPage : UserControl
{
    public ReviewPage()
    {
        InitializeComponent();
        DataContextChanged += (_, e) =>
        {
            if (e.OldValue is INotifyPropertyChanged o) o.PropertyChanged -= OnVmChanged;
            if (e.NewValue is INotifyPropertyChanged n) n.PropertyChanged += OnVmChanged;
            UpdateState();
        };
    }

    public static readonly DependencyProperty ToolbarProperty = DependencyProperty.Register(nameof(Toolbar), typeof(object), typeof(ReviewPage));
    public static readonly DependencyProperty HeaderActionsProperty = DependencyProperty.Register(nameof(HeaderActions), typeof(object), typeof(ReviewPage));
    public static readonly DependencyProperty BottomActionsProperty = DependencyProperty.Register(nameof(BottomActions), typeof(object), typeof(ReviewPage));
    public object? Toolbar { get => GetValue(ToolbarProperty); set => SetValue(ToolbarProperty, value); }
    public object? HeaderActions { get => GetValue(HeaderActionsProperty); set => SetValue(HeaderActionsProperty, value); }
    public object? BottomActions { get => GetValue(BottomActionsProperty); set => SetValue(BottomActionsProperty, value); }

    void OnVmChanged(object? s, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ReviewViewModel.State) or nameof(ReviewViewModel.HasResults)) UpdateState();
    }

    void UpdateState()
    {
        if (DataContext is not ReviewViewModel vm) return;
        // Cross-fade between states (instant on first show and when Windows animations are off).
        Motion.Show(Empty, vm.State == ScreenState.NotScanned || (vm.State == ScreenState.Results && !vm.HasResults));
        Motion.Show(Scanning, vm.State == ScreenState.Scanning);
        Motion.Show(Results, vm.State == ScreenState.Results && vm.HasResults, ShowStyle.Rise);
        if (vm.State == ScreenState.Results && !vm.HasResults)
        {
            Empty.Title = vm.NothingFoundText;
            Empty.Message = Core.Localization.L.T("Scan again any time.");
        }
        else
        {
            Empty.Title = vm.EmptyTitle;
            Empty.Message = vm.EmptyMessage;
        }
    }

    void Items_KeyDown(object sender, KeyEventArgs e)
    {
        // Space toggles the row, like Quick Look's key on the Mac; Enter opens it.
        if (sender is ListBox lb && lb.SelectedItem is ReviewItem item)
        {
            if (e.Key == Key.Space) { item.IsChecked = !item.IsChecked; e.Handled = true; }
            else if (e.Key == Key.Enter) { ((ReviewViewModel)DataContext).OpenCommand.Execute(item); e.Handled = true; }
        }
    }

    void Items_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (sender is ListBox lb && lb.SelectedItem is ReviewItem item) ((ReviewViewModel)DataContext).RevealCommand.Execute(item);
    }
}
