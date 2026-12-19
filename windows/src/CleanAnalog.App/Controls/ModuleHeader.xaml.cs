using System.Windows;
using System.Windows.Controls;

namespace CleanAnalog.App.Controls;

public partial class ModuleHeader : UserControl
{
    bool _stacked;

    public ModuleHeader()
    {
        InitializeComponent();
        Layout.SizeChanged += (_, _) => Fit();
        Loaded += (_, _) => Fit();
    }

    public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(nameof(Title), typeof(string), typeof(ModuleHeader));
    public static readonly DependencyProperty SubtitleProperty = DependencyProperty.Register(nameof(Subtitle), typeof(string), typeof(ModuleHeader));
    public static readonly DependencyProperty StatusProperty = DependencyProperty.Register(nameof(Status), typeof(string), typeof(ModuleHeader),
        new PropertyMetadata(null, (d, _) => ((ModuleHeader)d).Dispatcher.BeginInvoke(((ModuleHeader)d).Fit)));
    public static readonly DependencyProperty ActionsProperty = DependencyProperty.Register(nameof(Actions), typeof(object), typeof(ModuleHeader));

    public string? Title { get => (string?)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    public string? Subtitle { get => (string?)GetValue(SubtitleProperty); set => SetValue(SubtitleProperty, value); }
    public string? Status { get => (string?)GetValue(StatusProperty); set => SetValue(StatusProperty, value); }
    public object? Actions { get => GetValue(ActionsProperty); set => SetValue(ActionsProperty, value); }

    /// <summary>
    /// Side by side when the whole title and the status + actions fit in one row; otherwise the status and
    /// actions go under the title, so neither the title nor the last button gets cut. Both widths are measured
    /// unconstrained, so the choice depends only on the header's width and does not flip back and forth.
    /// </summary>
    void Fit()
    {
        double width = Layout.ActualWidth;
        if (width <= 0) return;
        var inf = new Size(double.PositiveInfinity, double.PositiveInfinity);
        TitleBlock.Measure(inf);
        Side.Measure(inf);
        double need = TitleBlock.DesiredSize.Width + Side.DesiredSize.Width;
        bool stack = need > width;
        if (stack == _stacked) return;
        _stacked = stack;
        Grid.SetRow(Side, stack ? 1 : 0);
        Grid.SetColumn(Side, stack ? 0 : 1);
        Grid.SetColumnSpan(Side, stack ? 2 : 1);
        Side.HorizontalAlignment = stack ? HorizontalAlignment.Left : HorizontalAlignment.Stretch;
        Side.Margin = stack ? new Thickness(0, 12, 0, 0) : new Thickness(16, 0, 0, 0);
        StatusBlock.TextAlignment = stack ? TextAlignment.Left : TextAlignment.Right;
    }
}
