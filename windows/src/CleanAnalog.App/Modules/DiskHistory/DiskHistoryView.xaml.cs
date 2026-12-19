using System.Globalization;
using System.Windows.Controls;
using System.Windows.Data;

namespace CleanAnalog.App.Modules.DiskHistory;

public partial class DiskHistoryView : UserControl
{
    public DiskHistoryView()
    {
        InitializeComponent();
        DataContext = DiskHistoryViewModel.Shared;
        Chart.EventClicked += e => DiskHistoryViewModel.Shared.SelectEventCommand.Execute(e);
        Loaded += (_, _) => _ = DiskHistoryViewModel.Shared.LoadAsync();
    }
}

/// <summary>A big day's date in the app language: "Mon, Mar 3" / "пн, 3 мар".</summary>
public sealed class DayText : IValueConverter
{
    public static DayText Instance { get; } = new();
    public object Convert(object value, Type targetType, object parameter, CultureInfo culture) =>
        value is DateTime d ? DiskHistoryViewModel.When(d, "ddd, MMM d", "ddd, d MMM") : "";
    public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) => Binding.DoNothing;
}
