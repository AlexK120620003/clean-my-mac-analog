using System.Windows;
using System.Windows.Media;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Modules.Monitor;

/// <summary>
/// The 60-second graph: one or two lines over a shared scale (network down/up use one scale), the
/// first with a soft fill. Values are oldest first; <see cref="Capacity"/> points span the width.
/// </summary>
public sealed class LineGraph : FrameworkElement
{
    static FrameworkPropertyMetadata Render(object? def) => new(def, FrameworkPropertyMetadataOptions.AffectsRender);

    public static readonly DependencyProperty ValuesProperty = DependencyProperty.Register(nameof(Values), typeof(IReadOnlyList<double>), typeof(LineGraph), Render(null));
    public static readonly DependencyProperty Values2Property = DependencyProperty.Register(nameof(Values2), typeof(IReadOnlyList<double>), typeof(LineGraph), Render(null));
    public static readonly DependencyProperty MaxProperty = DependencyProperty.Register(nameof(Max), typeof(double), typeof(LineGraph), Render(0.0));
    public static readonly DependencyProperty BrushKeyProperty = DependencyProperty.Register(nameof(BrushKey), typeof(string), typeof(LineGraph), Render("Accent"));
    public static readonly DependencyProperty Brush2KeyProperty = DependencyProperty.Register(nameof(Brush2Key), typeof(string), typeof(LineGraph), Render("Viz3"));
    public static readonly DependencyProperty CapacityProperty = DependencyProperty.Register(nameof(Capacity), typeof(int), typeof(LineGraph), Render(60));

    public IReadOnlyList<double>? Values { get => (IReadOnlyList<double>?)GetValue(ValuesProperty); set => SetValue(ValuesProperty, value); }
    public IReadOnlyList<double>? Values2 { get => (IReadOnlyList<double>?)GetValue(Values2Property); set => SetValue(Values2Property, value); }
    /// <summary>Top of the scale. 0 = the largest value (with some headroom).</summary>
    public double Max { get => (double)GetValue(MaxProperty); set => SetValue(MaxProperty, value); }
    public string BrushKey { get => (string)GetValue(BrushKeyProperty); set => SetValue(BrushKeyProperty, value); }
    public string Brush2Key { get => (string)GetValue(Brush2KeyProperty); set => SetValue(Brush2KeyProperty, value); }
    public int Capacity { get => (int)GetValue(CapacityProperty); set => SetValue(CapacityProperty, value); }

    public LineGraph()
    {
        Loaded += (_, _) => ThemeManager.Changed += InvalidateVisual;
        Unloaded += (_, _) => ThemeManager.Changed -= InvalidateVisual;
    }

    static Brush? Find(string key) => Application.Current.TryFindResource(key) as Brush;

    protected override void OnRender(DrawingContext dc)
    {
        double w = ActualWidth, h = ActualHeight;
        if (w < 4 || h < 4) return;
        if (Find("Separator") is { } grid)
        {
            var pen = new Pen(grid, 1);
            for (int i = 1; i < 4; i++) dc.DrawLine(pen, new Point(0, Math.Round(h * i / 4) + 0.5), new Point(w, Math.Round(h * i / 4) + 0.5));
        }
        var a = Values ?? [];
        var b = Values2 ?? [];
        double max = Max > 0 ? Max : Math.Max(1e-9, Math.Max(a.Count > 0 ? a.Max() : 0, b.Count > 0 ? b.Max() : 0) * 1.15);
        Draw(dc, a, max, w, h, BrushKey, fill: true);
        Draw(dc, b, max, w, h, Brush2Key, fill: false);
    }

    void Draw(DrawingContext dc, IReadOnlyList<double> values, double max, double w, double h, string key, bool fill)
    {
        if (values.Count < 2 || Find(key) is not SolidColorBrush brush) return;
        var cap = Math.Max(2, Capacity);
        double step = w / (cap - 1);
        double x0 = w - (values.Count - 1) * step;
        Point P(int i) => new(x0 + i * step, h - Math.Clamp(values[i] / max, 0, 1) * (h - 2) - 1);

        var line = new StreamGeometry();
        using (var ctx = line.Open())
        {
            ctx.BeginFigure(P(0), false, false);
            for (int i = 1; i < values.Count; i++) ctx.LineTo(P(i), true, true);
        }
        line.Freeze();
        if (fill)
        {
            var area = new StreamGeometry();
            using (var ctx = area.Open())
            {
                ctx.BeginFigure(new Point(P(0).X, h), true, true);
                for (int i = 0; i < values.Count; i++) ctx.LineTo(P(i), true, false);
                ctx.LineTo(new Point(P(values.Count - 1).X, h), true, false);
            }
            area.Freeze();
            var soft = new SolidColorBrush(Color.FromArgb(40, brush.Color.R, brush.Color.G, brush.Color.B));
            soft.Freeze();
            dc.DrawGeometry(soft, null, area);
        }
        dc.DrawGeometry(null, new Pen(brush, 1.6) { LineJoin = PenLineJoin.Round }, line);
    }
}

/// <summary>Per-core load as thin vertical bars.</summary>
public sealed class CoreBars : FrameworkElement
{
    public static readonly DependencyProperty LoadsProperty = DependencyProperty.Register(nameof(Loads), typeof(IReadOnlyList<double>), typeof(CoreBars),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

    public IReadOnlyList<double>? Loads { get => (IReadOnlyList<double>?)GetValue(LoadsProperty); set => SetValue(LoadsProperty, value); }

    public CoreBars()
    {
        Loaded += (_, _) => ThemeManager.Changed += InvalidateVisual;
        Unloaded += (_, _) => ThemeManager.Changed -= InvalidateVisual;
    }

    protected override void OnRender(DrawingContext dc)
    {
        var loads = Loads;
        if (loads == null || loads.Count == 0 || ActualWidth < 4) return;
        var track = Application.Current.TryFindResource("FillTrack") as Brush;
        var fill = Application.Current.TryFindResource("Accent") as Brush;
        double gap = loads.Count > 32 ? 1 : 3;
        double bw = Math.Max(1, (ActualWidth - gap * (loads.Count - 1)) / loads.Count);
        double h = ActualHeight;
        for (int i = 0; i < loads.Count; i++)
        {
            double x = i * (bw + gap);
            dc.DrawRoundedRectangle(track, null, new Rect(x, 0, bw, h), 2, 2);
            var bh = Math.Clamp(loads[i], 0, 1) * h;
            if (bh > 0.5) dc.DrawRoundedRectangle(fill, null, new Rect(x, h - bh, bw, bh), 2, 2);
        }
    }
}
