using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Shapes;

namespace CleanAnalog.App.Theme;

/// <summary>
/// Live theme brushes from a bound resource key: <c>t:Res.Foreground="{Binding GradeBrush}"</c>.
/// Each attached property calls SetResourceReference on the element's own property of the same name,
/// so the colour follows a light/dark switch like a DynamicResource does. A converter that looks the
/// brush up once would keep the old theme's colour on screens that are already open.
/// </summary>
public static class Res
{
    public static readonly DependencyProperty ForegroundProperty = Reg("Foreground");
    public static readonly DependencyProperty BackgroundProperty = Reg("Background");
    public static readonly DependencyProperty FillProperty = Reg("Fill");
    public static readonly DependencyProperty StrokeProperty = Reg("Stroke");
    public static readonly DependencyProperty BorderBrushProperty = Reg("BorderBrush");

    public static string? GetForeground(DependencyObject d) => (string?)d.GetValue(ForegroundProperty);
    public static void SetForeground(DependencyObject d, string? v) => d.SetValue(ForegroundProperty, v);
    public static string? GetBackground(DependencyObject d) => (string?)d.GetValue(BackgroundProperty);
    public static void SetBackground(DependencyObject d, string? v) => d.SetValue(BackgroundProperty, v);
    public static string? GetFill(DependencyObject d) => (string?)d.GetValue(FillProperty);
    public static void SetFill(DependencyObject d, string? v) => d.SetValue(FillProperty, v);
    public static string? GetStroke(DependencyObject d) => (string?)d.GetValue(StrokeProperty);
    public static void SetStroke(DependencyObject d, string? v) => d.SetValue(StrokeProperty, v);
    public static string? GetBorderBrush(DependencyObject d) => (string?)d.GetValue(BorderBrushProperty);
    public static void SetBorderBrush(DependencyObject d, string? v) => d.SetValue(BorderBrushProperty, v);

    static DependencyProperty Reg(string target) =>
        DependencyProperty.RegisterAttached(target, typeof(string), typeof(Res),
            new PropertyMetadata(null, (d, e) => Apply(d, Target(d, target), e.NewValue as string)));

    /// <summary>The element's own brush property for an attached one; null when the element has none.</summary>
    static DependencyProperty? Target(DependencyObject d, string name) => (name, d) switch
    {
        ("Foreground", TextBlock) => TextBlock.ForegroundProperty,
        ("Foreground", Control) => Control.ForegroundProperty,
        ("Foreground", TextElement) => TextElement.ForegroundProperty,
        ("Background", Border) => Border.BackgroundProperty,
        ("Background", Panel) => Panel.BackgroundProperty,
        ("Background", Control) => Control.BackgroundProperty,
        ("Background", TextBlock) => TextBlock.BackgroundProperty,
        ("BorderBrush", Border) => Border.BorderBrushProperty,
        ("BorderBrush", Control) => Control.BorderBrushProperty,
        ("Fill", Shape) => Shape.FillProperty,
        ("Stroke", Shape) => Shape.StrokeProperty,
        _ => null,
    };

    static void Apply(DependencyObject d, DependencyProperty? dp, string? key)
    {
        if (dp == null) return;
        if (string.IsNullOrEmpty(key)) { d.ClearValue(dp); return; }
        switch (d)
        {
            case FrameworkElement fe: fe.SetResourceReference(dp, key); break;
            case FrameworkContentElement fce: fce.SetResourceReference(dp, key); break;
        }
    }
}
