using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using CleanAnalog.Core.DiskHistory;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.App.Modules.DiskHistory;

/// <summary>
/// Free space over time, drawn in WPF. "Tide line": free space as a line with a soft area;
/// "Waterfall": one bar a day, down when space was taken, up when it came back. The estimated
/// (backfilled) part is dashed. Big days are dots; clicking one raises <see cref="EventClicked"/>.
/// </summary>
public sealed class HistoryChart : FrameworkElement
{
    public static readonly DependencyProperty TimelineProperty = Reg(nameof(Timeline), typeof(DiskTimeline));
    public static readonly DependencyProperty WaterfallProperty = Reg(nameof(Waterfall), typeof(bool));
    public static readonly DependencyProperty SelectedEventProperty = Reg(nameof(SelectedEvent), typeof(DiskEvent));
    public static readonly DependencyProperty LineBrushProperty = Reg(nameof(LineBrush), typeof(Brush));
    public static readonly DependencyProperty AreaBrushProperty = Reg(nameof(AreaBrush), typeof(Brush));
    public static readonly DependencyProperty LossBrushProperty = Reg(nameof(LossBrush), typeof(Brush));
    public static readonly DependencyProperty GainBrushProperty = Reg(nameof(GainBrush), typeof(Brush));
    public static readonly DependencyProperty GridBrushProperty = Reg(nameof(GridBrush), typeof(Brush));
    public static readonly DependencyProperty LabelBrushProperty = Reg(nameof(LabelBrush), typeof(Brush));
    public static readonly DependencyProperty DotFillBrushProperty = Reg(nameof(DotFillBrush), typeof(Brush));

    static DependencyProperty Reg(string name, Type t) =>
        DependencyProperty.Register(name, t, typeof(HistoryChart), new FrameworkPropertyMetadata(t == typeof(bool) ? false : null, FrameworkPropertyMetadataOptions.AffectsRender));

    public DiskTimeline? Timeline { get => (DiskTimeline?)GetValue(TimelineProperty); set => SetValue(TimelineProperty, value); }
    public bool Waterfall { get => (bool)GetValue(WaterfallProperty); set => SetValue(WaterfallProperty, value); }
    public DiskEvent? SelectedEvent { get => (DiskEvent?)GetValue(SelectedEventProperty); set => SetValue(SelectedEventProperty, value); }
    public Brush? LineBrush { get => (Brush?)GetValue(LineBrushProperty); set => SetValue(LineBrushProperty, value); }
    public Brush? AreaBrush { get => (Brush?)GetValue(AreaBrushProperty); set => SetValue(AreaBrushProperty, value); }
    public Brush? LossBrush { get => (Brush?)GetValue(LossBrushProperty); set => SetValue(LossBrushProperty, value); }
    public Brush? GainBrush { get => (Brush?)GetValue(GainBrushProperty); set => SetValue(GainBrushProperty, value); }
    public Brush? GridBrush { get => (Brush?)GetValue(GridBrushProperty); set => SetValue(GridBrushProperty, value); }
    public Brush? LabelBrush { get => (Brush?)GetValue(LabelBrushProperty); set => SetValue(LabelBrushProperty, value); }
    public Brush? DotFillBrush { get => (Brush?)GetValue(DotFillBrushProperty); set => SetValue(DotFillBrushProperty, value); }

    public event Action<DiskEvent>? EventClicked;

    readonly List<(Point P, DiskEvent E)> _dots = [];
    const double Left = 58, Right = 12, Top = 12, Bottom = 26;

    public HistoryChart() { ClipToBounds = true; }

    protected override void OnRender(DrawingContext dc)
    {
        _dots.Clear();
        dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, ActualWidth, ActualHeight));
        var t = Timeline;
        if (t == null || t.Points.Count == 0 || ActualWidth < 120 || ActualHeight < 80) return;
        var plot = new Rect(Left, Top, ActualWidth - Left - Right, ActualHeight - Top - Bottom);
        double x0 = t.Start.ToUnixTimeSeconds(), x1 = Math.Max(x0 + 3600, t.End.ToUnixTimeSeconds());
        double X(DateTimeOffset d) => plot.Left + (d.ToUnixTimeSeconds() - x0) / (x1 - x0) * plot.Width;

        DrawDayTicks(dc, t, plot, X);
        if (Waterfall) DrawWaterfall(dc, t, plot, X);
        else DrawTide(dc, t, plot, X);
    }

    void DrawDayTicks(DrawingContext dc, DiskTimeline t, Rect plot, Func<DateTimeOffset, double> X)
    {
        var days = (t.End - t.Start).TotalDays;
        int step = days <= 8 ? 1 : days <= 31 ? 7 : 14;
        var first = t.Start.LocalDateTime.Date.AddDays(1);
        for (var d = first; d <= t.End.LocalDateTime; d = d.AddDays(1))
        {
            int idx = (int)(d - first).TotalDays;
            if (idx % step != 0) continue;
            var x = X(new DateTimeOffset(d));
            Text(dc, DiskHistoryViewModel.When(d, "MMM d", "d MMM"), new Point(x, plot.Bottom + 6), 11, center: true);
        }
    }

    void DrawTide(DrawingContext dc, DiskTimeline t, Rect plot, Func<DateTimeOffset, double> X)
    {
        var pts = t.Points;
        long min = pts.Min(p => p.Free), max = pts.Max(p => p.Free);
        var pad = Math.Max((max - min) / 6, 2_000_000_000);
        double lo = Math.Max(0, min - pad), hi = max + pad;
        double Y(long free) => plot.Bottom - (free - lo) / (hi - lo) * plot.Height;

        // Grid: three free-space levels.
        var grid = GridBrush != null ? new Pen(GridBrush, 1) : null;
        for (int i = 0; i <= 2; i++)
        {
            var v = lo + (hi - lo) * i / 2;
            var y = plot.Bottom - plot.Height * i / 2;
            if (grid != null) dc.DrawLine(grid, new Point(plot.Left, y), new Point(plot.Right, y));
            Text(dc, Fmt.Bytes((long)v), new Point(plot.Left - 8, y - 7), 11, right: true);
        }

        // Step line: free space holds until the next reading.
        var line = new List<Point>();
        for (int i = 0; i < pts.Count; i++)
        {
            var p = new Point(X(pts[i].Date), Y(pts[i].Free));
            if (i > 0) line.Add(new Point(p.X, line[^1].Y));
            line.Add(p);
        }
        line.Add(new Point(plot.Right, line[^1].Y));

        if (AreaBrush != null)
        {
            var area = new StreamGeometry();
            using (var g = area.Open())
            {
                g.BeginFigure(new Point(line[0].X, plot.Bottom), true, true);
                g.PolyLineTo(line, true, true);
                g.LineTo(new Point(line[^1].X, plot.Bottom), true, true);
            }
            area.Freeze();
            dc.PushOpacity(0.18);
            dc.DrawGeometry(AreaBrush, null, area);
            dc.Pop();
        }

        if (LineBrush != null)
        {
            var solid = new Pen(LineBrush, 2) { LineJoin = PenLineJoin.Round };
            var dashed = new Pen(LineBrush, 2) { DashStyle = new DashStyle([2, 2], 0), LineJoin = PenLineJoin.Round };
            double estX = t.EstimatedUntil is { } eu ? X(eu) : double.MinValue;
            for (int i = 1; i < line.Count; i++)
            {
                var a = line[i - 1]; var b = line[i];
                dc.DrawLine(b.X <= estX + 0.5 ? dashed : solid, a, b);
            }
            if (t.EstimatedUntil is { } e2 && estX > plot.Left + 40)
                Text(dc, L.T("Estimated"), new Point(Math.Min(estX, plot.Right) - 6, plot.Top), 11, right: true);
        }

        // Event dots at the time of the biggest step.
        foreach (var ev in t.Events)
        {
            var x = X(ev.Time);
            var at = pts.LastOrDefault(p => p.Date <= ev.Time) ?? pts[0];
            var c = new Point(x, Y(at.Free));
            DrawDot(dc, c, ev);
        }
    }

    void DrawWaterfall(DrawingContext dc, DiskTimeline t, Rect plot, Func<DateTimeOffset, double> X)
    {
        var days = t.Days.Where(d => d.FreeChange != null).ToList();
        if (days.Count == 0) return;
        var maxAbs = Math.Max(1_000_000_000, days.Max(d => Math.Abs(d.FreeChange!.Value)));
        var mid = plot.Top + plot.Height / 2;
        double Y(long v) => mid - v / (double)maxAbs * (plot.Height / 2 - 4);
        if (GridBrush != null) dc.DrawLine(new Pen(GridBrush, 1), new Point(plot.Left, mid), new Point(plot.Right, mid));
        Text(dc, "+" + Fmt.Bytes(maxAbs), new Point(plot.Left - 8, plot.Top - 2), 11, right: true);
        Text(dc, "0", new Point(plot.Left - 8, mid - 7), 11, right: true);
        Text(dc, "−" + Fmt.Bytes(maxAbs), new Point(plot.Left - 8, plot.Bottom - 14), 11, right: true);

        double dayW = plot.Width / Math.Max(1, (t.End - t.Start).TotalDays);
        double w = Math.Max(2, Math.Min(26, dayW * 0.6));
        foreach (var d in days)
        {
            var v = d.FreeChange!.Value;
            var cx = X(new DateTimeOffset(d.Day.AddHours(12)));
            if (cx < plot.Left || cx > plot.Right) continue;
            var y = Y(v);
            var r = new Rect(cx - w / 2, Math.Min(y, mid), w, Math.Max(1, Math.Abs(y - mid)));
            var brush = v < 0 ? LossBrush : GainBrush;
            bool est = t.EstimatedUntil is { } eu && new DateTimeOffset(d.Day) < eu;
            dc.PushOpacity(est ? 0.45 : d.IsEvent ? 1 : 0.75);
            dc.DrawRoundedRectangle(brush, null, r, 2, 2);
            dc.Pop();
            var ev = t.Events.FirstOrDefault(e => e.Day == d.Day);
            if (ev != null) DrawDot(dc, new Point(cx, v < 0 ? r.Bottom + 8 : r.Top - 8), ev);
        }
    }

    void DrawDot(DrawingContext dc, Point c, DiskEvent ev)
    {
        var brush = ev.FreeChange < 0 ? LossBrush : GainBrush;
        bool sel = SelectedEvent != null && SelectedEvent.Time == ev.Time && SelectedEvent.FreeChange == ev.FreeChange;
        dc.DrawEllipse(DotFillBrush, brush != null ? new Pen(brush, sel ? 3 : 2) : null, c, sel ? 7 : 5, sel ? 7 : 5);
        _dots.Add((c, ev));
    }

    void Text(DrawingContext dc, string s, Point p, double size, bool right = false, bool center = false)
    {
        var ft = new FormattedText(s, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, new Typeface("Segoe UI"), size,
            LabelBrush ?? Brushes.Gray, VisualTreeHelper.GetDpi(this).PixelsPerDip);
        var x = right ? p.X - ft.Width : center ? p.X - ft.Width / 2 : p.X;
        dc.DrawText(ft, new Point(x, p.Y));
    }

    DiskEvent? DotAt(Point p)
    {
        foreach (var (c, e) in _dots)
            if ((c - p).Length <= 10) return e;
        return null;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        var ev = DotAt(e.GetPosition(this));
        Cursor = ev != null ? Cursors.Hand : null;
        ToolTip = ev == null ? null : L.F(ev.Estimated ? "{0}\n{1} · {2} free space (estimated)" : "{0}\n{1} · {2} free space", ev.Title,
            DiskHistoryViewModel.When(ev.Day, "MMM d", "d MMM"), (ev.FreeChange < 0 ? "−" : "+") + Fmt.Bytes(Math.Abs(ev.FreeChange)));
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (DotAt(e.GetPosition(this)) is { } ev) { EventClicked?.Invoke(ev); e.Handled = true; }
    }
}
