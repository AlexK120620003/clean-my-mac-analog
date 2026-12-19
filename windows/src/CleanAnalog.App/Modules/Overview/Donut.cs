using System.Windows;
using System.Windows.Media;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Modules.Overview;

/// <summary>One coloured part of a ring. <see cref="BrushKey"/> names a theme brush (Viz1, RiskSafe…).</summary>
public sealed record DonutSegment(double Fraction, string BrushKey);

/// <summary>
/// A ring of segments drawn clockwise from 12 o'clock over a track (disk usage, health score).
/// Colours are looked up from the theme at render time and redrawn when the theme switches.
/// </summary>
public sealed class Donut : FrameworkElement
{
    public static readonly DependencyProperty SegmentsProperty = DependencyProperty.Register(nameof(Segments), typeof(IReadOnlyList<DonutSegment>),
        typeof(Donut), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty ThicknessProperty = DependencyProperty.Register(nameof(Thickness), typeof(double),
        typeof(Donut), new FrameworkPropertyMetadata(14.0, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty GapProperty = DependencyProperty.Register(nameof(Gap), typeof(double),
        typeof(Donut), new FrameworkPropertyMetadata(1.5, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty RoundCapsProperty = DependencyProperty.Register(nameof(RoundCaps), typeof(bool),
        typeof(Donut), new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsRender));

    public IReadOnlyList<DonutSegment>? Segments { get => (IReadOnlyList<DonutSegment>?)GetValue(SegmentsProperty); set => SetValue(SegmentsProperty, value); }
    public double Thickness { get => (double)GetValue(ThicknessProperty); set => SetValue(ThicknessProperty, value); }
    /// <summary>Gap between segments, degrees.</summary>
    public double Gap { get => (double)GetValue(GapProperty); set => SetValue(GapProperty, value); }
    public bool RoundCaps { get => (bool)GetValue(RoundCapsProperty); set => SetValue(RoundCapsProperty, value); }

    public Donut()
    {
        Loaded += (_, _) => ThemeManager.Changed += InvalidateVisual;
        Unloaded += (_, _) => ThemeManager.Changed -= InvalidateVisual;
    }

    static Brush? Find(string key) => Application.Current.TryFindResource(key) as Brush;

    protected override void OnRender(DrawingContext dc)
    {
        var size = Math.Min(ActualWidth, ActualHeight);
        if (size <= Thickness * 2) return;
        var center = new Point(ActualWidth / 2, ActualHeight / 2);
        var r = size / 2 - Thickness / 2;
        if (Find("FillTrack") is { } track) dc.DrawEllipse(null, new Pen(track, Thickness), center, r, r);

        var segments = Segments;
        if (segments == null || segments.Count == 0) return;
        double angle = 0;
        var gap = segments.Count(s => s.Fraction > 0) > 1 ? Gap : 0;
        foreach (var s in segments)
        {
            var sweep = Math.Clamp(s.Fraction, 0, 1) * 360;
            if (sweep <= 0.01) continue;
            var drawSweep = Math.Max(0.5, sweep - gap);
            if (Find(s.BrushKey) is { } brush)
            {
                var pen = new Pen(brush, Thickness);
                if (RoundCaps) { pen.StartLineCap = PenLineCap.Round; pen.EndLineCap = PenLineCap.Round; }
                if (drawSweep >= 359.9) dc.DrawEllipse(null, pen, center, r, r);
                else dc.DrawGeometry(null, pen, Arc(center, r, angle, drawSweep));
            }
            angle += sweep;
        }
    }

    static Geometry Arc(Point c, double r, double startDeg, double sweepDeg)
    {
        static Point At(Point c, double r, double deg)
        {
            var rad = (deg - 90) * Math.PI / 180;
            return new Point(c.X + r * Math.Cos(rad), c.Y + r * Math.Sin(rad));
        }
        var g = new StreamGeometry();
        using (var ctx = g.Open())
        {
            ctx.BeginFigure(At(c, r, startDeg), false, false);
            ctx.ArcTo(At(c, r, startDeg + sweepDeg), new Size(r, r), 0, sweepDeg > 180, SweepDirection.Clockwise, true, false);
        }
        g.Freeze();
        return g;
    }
}
