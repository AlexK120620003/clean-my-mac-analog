using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Format;

namespace CleanAnalog.App.Modules.SpaceMap;

/// <summary>
/// Squarified treemap of one folder, two levels deep. Colours come from theme brushes bound in
/// XAML (DynamicResource), so the map follows light and dark mode.
/// </summary>
public sealed class TreemapControl : FrameworkElement
{
    public static readonly DependencyProperty NodeProperty = Reg(nameof(Node), typeof(DiskNode));
    public static readonly DependencyProperty Brush1Property = Reg(nameof(Brush1), typeof(Brush));
    public static readonly DependencyProperty Brush2Property = Reg(nameof(Brush2), typeof(Brush));
    public static readonly DependencyProperty Brush3Property = Reg(nameof(Brush3), typeof(Brush));
    public static readonly DependencyProperty Brush4Property = Reg(nameof(Brush4), typeof(Brush));
    public static readonly DependencyProperty FileBrushProperty = Reg(nameof(FileBrush), typeof(Brush));
    public static readonly DependencyProperty SmallBrushProperty = Reg(nameof(SmallBrush), typeof(Brush));
    public static readonly DependencyProperty TextBrushProperty = Reg(nameof(TextBrush), typeof(Brush));
    public static readonly DependencyProperty SubtleTextBrushProperty = Reg(nameof(SubtleTextBrush), typeof(Brush));
    public static readonly DependencyProperty HoverBrushProperty = Reg(nameof(HoverBrush), typeof(Brush));

    static DependencyProperty Reg(string name, Type t) =>
        DependencyProperty.Register(name, t, typeof(TreemapControl), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

    public DiskNode? Node { get => (DiskNode?)GetValue(NodeProperty); set => SetValue(NodeProperty, value); }
    public Brush? Brush1 { get => (Brush?)GetValue(Brush1Property); set => SetValue(Brush1Property, value); }
    public Brush? Brush2 { get => (Brush?)GetValue(Brush2Property); set => SetValue(Brush2Property, value); }
    public Brush? Brush3 { get => (Brush?)GetValue(Brush3Property); set => SetValue(Brush3Property, value); }
    public Brush? Brush4 { get => (Brush?)GetValue(Brush4Property); set => SetValue(Brush4Property, value); }
    public Brush? FileBrush { get => (Brush?)GetValue(FileBrushProperty); set => SetValue(FileBrushProperty, value); }
    public Brush? SmallBrush { get => (Brush?)GetValue(SmallBrushProperty); set => SetValue(SmallBrushProperty, value); }
    public Brush? TextBrush { get => (Brush?)GetValue(TextBrushProperty); set => SetValue(TextBrushProperty, value); }
    public Brush? SubtleTextBrush { get => (Brush?)GetValue(SubtleTextBrushProperty); set => SetValue(SubtleTextBrushProperty, value); }
    public Brush? HoverBrush { get => (Brush?)GetValue(HoverBrushProperty); set => SetValue(HoverBrushProperty, value); }

    /// <summary>A block was clicked: open it (folder) or reveal it (file).</summary>
    public event Action<DiskNode>? NodeActivated;
    /// <summary>The block under the mouse changed (null when outside).</summary>
    public event Action<DiskNode?>? HoverChanged;

    readonly List<(Rect Rect, DiskNode Node, int Depth)> _hits = [];
    DiskNode? _hover;
    Rect _hoverRect;
    const double Gap = 2, Header = 18;

    public TreemapControl()
    {
        ClipToBounds = true;
        Focusable = false;
        Cursor = Cursors.Hand;
        System.Windows.Controls.ToolTipService.SetInitialShowDelay(this, 350);
    }

    /// <summary>The deepest block at a point.</summary>
    public DiskNode? NodeAt(Point p)
    {
        for (int i = _hits.Count - 1; i >= 0; i--)
            if (_hits[i].Rect.Contains(p)) return _hits[i].Node;
        return null;
    }

    /// <summary>The top-level block at a point (what a click opens).</summary>
    public DiskNode? TopAt(Point p)
    {
        foreach (var h in _hits)
            if (h.Depth == 0 && h.Rect.Contains(p)) return h.Node;
        return null;
    }

    protected override void OnRender(DrawingContext dc)
    {
        _hits.Clear();
        var size = new Rect(0, 0, ActualWidth, ActualHeight);
        dc.DrawRectangle(Brushes.Transparent, null, size);
        var node = Node;
        if (node == null || node.Children.Count == 0 || size.Width < 10 || size.Height < 10) return;

        var palette = new[] { Brush1, Brush2, Brush3, Brush4 };
        var kids = Visible(node.Children);
        var rects = Treemap.Layout(kids.Select(k => (double)Math.Max(1, k.Size)).ToList(), new TreeRect(0, 0, size.Width, size.Height));
        int colour = 0;
        for (int i = 0; i < kids.Count; i++)
        {
            var r = ToRect(rects[i]);
            if (r.Width < 1 || r.Height < 1) continue;
            var k = kids[i];
            Brush? fill = k.Kind switch
            {
                DiskNodeKind.Directory => palette[colour++ % palette.Length],
                DiskNodeKind.NoAccess => SmallBrush,
                DiskNodeKind.SmallFiles => SmallBrush,
                _ => FileBrush,
            };
            DrawBlock(dc, k, r, fill, 0);
        }
        if (_hover != null && HoverBrush != null)
            dc.DrawRoundedRectangle(null, new Pen(HoverBrush, 2), _hoverRect, 4, 4);
    }

    /// <summary>Children worth drawing: very thin slivers are left out (they still count in the parent's size).</summary>
    static List<DiskNode> Visible(IReadOnlyList<DiskNode> children)
    {
        var total = children.Sum(c => c.Size);
        var list = children.Where(c => c.Size > 0 && (total == 0 || c.Size >= total / 4000)).Take(400).ToList();
        return list.Count == 0 ? children.Take(1).ToList() : list;
    }

    static Rect ToRect(TreeRect t)
    {
        var r = new Rect(t.X + Gap / 2, t.Y + Gap / 2, Math.Max(0, t.Width - Gap), Math.Max(0, t.Height - Gap));
        return r;
    }

    void DrawBlock(DrawingContext dc, DiskNode n, Rect r, Brush? brush, int depth)
    {
        _hits.Add((r, n, depth));
        if (brush != null)
        {
            dc.PushOpacity(depth == 0 ? (n.Kind == DiskNodeKind.Directory ? 0.30 : 0.85) : 0.42);
            dc.DrawRoundedRectangle(brush, null, r, 4, 4);
            dc.Pop();
            if (depth == 0 && n.Kind == DiskNodeKind.Directory)
                dc.DrawRoundedRectangle(null, new Pen(brush, 1), r, 4, 4);
        }
        if (n.Kind == DiskNodeKind.NoAccess) DrawHatch(dc, r);

        bool roomy = r.Width > 70 && r.Height > 34;
        bool labelled = depth == 0 ? r.Width > 46 && r.Height > 22 : r.Width > 60 && r.Height > 26;
        if (labelled) DrawLabel(dc, n, r, depth, roomy);

        // Second level inside big folders.
        if (depth == 0 && n.CanOpen && r.Width > 90 && r.Height > 70)
        {
            var inner = new Rect(r.X + 4, r.Y + Header + 6, r.Width - 8, r.Height - Header - 10);
            if (inner.Width > 20 && inner.Height > 20)
            {
                var kids = Visible(n.Children);
                var rects = Treemap.Layout(kids.Select(k => (double)Math.Max(1, k.Size)).ToList(), new TreeRect(inner.X, inner.Y, inner.Width, inner.Height));
                for (int i = 0; i < kids.Count; i++)
                {
                    var cr = ToRect(rects[i]);
                    if (cr.Width < 2 || cr.Height < 2) continue;
                    var k = kids[i];
                    var b = k.Kind is DiskNodeKind.SmallFiles or DiskNodeKind.NoAccess ? SmallBrush : brush;
                    DrawBlock(dc, k, cr, b, 1);
                }
            }
        }
    }

    void DrawLabel(DrawingContext dc, DiskNode n, Rect r, int depth, bool roomy)
    {
        var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        var face = new Typeface(new FontFamily("Segoe UI Variable Text, Segoe UI"), FontStyles.Normal, depth == 0 ? FontWeights.SemiBold : FontWeights.Normal, FontStretches.Normal);
        var name = new FormattedText(n.DisplayName, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, face, depth == 0 ? 12 : 11, TextBrush ?? Brushes.Black, dpi)
        {
            MaxTextWidth = Math.Max(1, r.Width - 10), MaxLineCount = 1, Trimming = TextTrimming.CharacterEllipsis,
        };
        dc.DrawText(name, new Point(r.X + 6, r.Y + 3));
        bool sizeOnSameLine = depth == 0 && n.CanOpen;
        if (!roomy && !sizeOnSameLine) return;
        var sizeText = new FormattedText(Fmt.Bytes(n.Size), CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
            new Typeface("Segoe UI"), 11, SubtleTextBrush ?? Brushes.Gray, dpi)
        { MaxTextWidth = Math.Max(1, r.Width - 10), MaxLineCount = 1, Trimming = TextTrimming.CharacterEllipsis };
        if (sizeOnSameLine)
        {
            var x = r.X + 6 + Math.Min(name.Width, r.Width - 10) + 8;
            if (x + sizeText.Width < r.Right - 4) dc.DrawText(sizeText, new Point(x, r.Y + 4));
        }
        else dc.DrawText(sizeText, new Point(r.X + 6, r.Y + 19));
    }

    void DrawHatch(DrawingContext dc, Rect r)
    {
        if (SubtleTextBrush == null) return;
        var pen = new Pen(SubtleTextBrush, 1) { DashCap = PenLineCap.Flat };
        dc.PushClip(new RectangleGeometry(r, 4, 4));
        dc.PushOpacity(0.35);
        for (double d = -r.Height; d < r.Width; d += 8)
            dc.DrawLine(pen, new Point(r.X + d, r.Bottom), new Point(r.X + d + r.Height, r.Y));
        dc.Pop();
        dc.Pop();
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        var p = e.GetPosition(this);
        var n = NodeAt(p);
        if (n == _hover) return;
        _hover = n;
        _hoverRect = default;
        foreach (var h in _hits) if (h.Node == n) { _hoverRect = h.Rect; break; }
        ToolTip = n == null ? null : $"{n.DisplayName}\n{Fmt.Bytes(n.Size)} В· {n.KindText}";
        HoverChanged?.Invoke(n);
        InvalidateVisual();
    }

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        base.OnMouseLeave(e);
        if (_hover == null) return;
        _hover = null;
        HoverChanged?.Invoke(null);
        InvalidateVisual();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        var p = e.GetPosition(this);
        // Open the deepest folder that can open; otherwise the block itself.
        var n = NodeAt(p);
        if (n == null) return;
        if (!n.CanOpen && n.Kind != DiskNodeKind.File && TopAt(p) is { CanOpen: true } top) n = top;
        NodeActivated?.Invoke(n);
        e.Handled = true;
    }
}
