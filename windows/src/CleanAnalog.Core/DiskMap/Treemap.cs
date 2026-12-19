namespace CleanAnalog.Core.DiskMap;

public readonly record struct TreeRect(double X, double Y, double Width, double Height)
{
    public double Area => Width * Height;
    public bool Contains(double x, double y) => x >= X && y >= Y && x < X + Width && y < Y + Height;
    public TreeRect Inset(double d) => new(X + d, Y + d, Math.Max(0, Width - 2 * d), Math.Max(0, Height - 2 * d));
}

/// <summary>
/// Squarified treemap (Bruls, Huizing, van Wijk): blocks with areas proportional to their
/// sizes and aspect ratios close to 1. Pure layout, tested without a UI.
/// </summary>
public static class Treemap
{
    /// <summary>
    /// Rectangles for <paramref name="sizes"/> (any order; the result keeps the input order).
    /// Zero or negative sizes get an empty rectangle.
    /// </summary>
    public static TreeRect[] Layout(IReadOnlyList<double> sizes, TreeRect bounds)
    {
        var result = new TreeRect[sizes.Count];
        double total = 0;
        foreach (var s in sizes) if (s > 0) total += s;
        if (total <= 0 || bounds.Width <= 0 || bounds.Height <= 0) return result;

        // Biggest first; areas scaled to the bounds.
        var order = Enumerable.Range(0, sizes.Count).Where(i => sizes[i] > 0).OrderByDescending(i => sizes[i]).ToList();
        double scale = bounds.Area / total;
        var areas = order.Select(i => sizes[i] * scale).ToList();

        var free = bounds;
        int start = 0;
        while (start < order.Count)
        {
            double side = Math.Min(free.Width, free.Height);
            if (side <= 0) break;
            // Grow the row while the worst aspect ratio improves.
            int end = start + 1;
            double rowSum = areas[start];
            double worst = Worst(areas, start, end, rowSum, side);
            while (end < order.Count)
            {
                double nextSum = rowSum + areas[end];
                double next = Worst(areas, start, end + 1, nextSum, side);
                if (next > worst) break;
                worst = next; rowSum = nextSum; end++;
            }
            // Lay the row along the shorter side.
            bool horizontal = free.Width >= free.Height; // row is a column on the left when wide
            double thickness = rowSum / side;
            double offset = 0;
            for (int k = start; k < end; k++)
            {
                double len = areas[k] / thickness;
                result[order[k]] = horizontal
                    ? new TreeRect(free.X, free.Y + offset, thickness, len)
                    : new TreeRect(free.X + offset, free.Y, len, thickness);
                offset += len;
            }
            free = horizontal
                ? new TreeRect(free.X + thickness, free.Y, Math.Max(0, free.Width - thickness), free.Height)
                : new TreeRect(free.X, free.Y + thickness, free.Width, Math.Max(0, free.Height - thickness));
            start = end;
        }
        return result;
    }

    static double Worst(List<double> areas, int start, int end, double sum, double side)
    {
        double max = 0, min = double.MaxValue;
        for (int i = start; i < end; i++) { max = Math.Max(max, areas[i]); min = Math.Min(min, areas[i]); }
        double s2 = side * side, sum2 = sum * sum;
        return Math.Max(s2 * max / sum2, sum2 / (s2 * min));
    }
}
