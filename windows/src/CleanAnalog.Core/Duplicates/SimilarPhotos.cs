using System.Numerics;

namespace CleanAnalog.Core.Duplicates;

/// <summary>What Similar Photos knows about one picture. The hash is a 128-bit difference hash (dHash, rows + columns).</summary>
public sealed record PhotoSignature(
    string Path,
    UInt128 Hash,
    double Sharpness,
    long Pixels,
    DateTime? TakenUtc,
    DateTime ModifiedUtc,
    long FileBytes,
    long Allocated,
    bool IsScreenshot)
{
    public DateTime SortDate => TakenUtc ?? ModifiedUtc;
}

public enum SimilarityLevel { NearlyIdentical, Similar, Loose }

/// <summary>
/// Perceptual hashing from a small grey copy of a picture. dHash compares neighbouring
/// pixels, so it survives resizing, re-compression and small edits; Hamming distance between
/// two hashes says how different two pictures look (0 = same, 128 = opposite).
/// </summary>
public static class ImageHash
{
    public static readonly IReadOnlySet<string> Extensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".bmp", ".tif", ".tiff", ".gif", ".jxr",
    };

    /// <summary>dHash (64 bits across rows, 64 down columns) and sharpness from 8-bit grey pixels.</summary>
    public static (UInt128 Hash, double Sharpness) FromGray(byte[] gray, int width, int height)
    {
        if (width < 2 || height < 2 || gray.Length < width * height) return (UInt128.Zero, 0);
        var h = Resize(gray, width, height, 9, 8);
        var v = Resize(gray, width, height, 8, 9);
        UInt128 hash = UInt128.Zero;
        int bit = 0;
        for (int y = 0; y < 8; y++)
            for (int x = 0; x < 8; x++, bit++)
                if (h[y * 9 + x] < h[y * 9 + x + 1]) hash |= UInt128.One << bit;
        for (int y = 0; y < 8; y++)
            for (int x = 0; x < 8; x++, bit++)
                if (v[y * 8 + x] < v[(y + 1) * 8 + x]) hash |= UInt128.One << bit;
        return (hash, Sharpness(gray, width, height));
    }

    public static int Distance(UInt128 a, UInt128 b)
    {
        var x = a ^ b;
        return BitOperations.PopCount((ulong)x) + BitOperations.PopCount((ulong)(x >> 64));
    }

    /// <summary>Box-filter downscale to w×h.</summary>
    static double[] Resize(byte[] src, int sw, int sh, int w, int h)
    {
        var dst = new double[w * h];
        for (int y = 0; y < h; y++)
        {
            int y0 = y * sh / h, y1 = Math.Max(y0 + 1, (y + 1) * sh / h);
            for (int x = 0; x < w; x++)
            {
                int x0 = x * sw / w, x1 = Math.Max(x0 + 1, (x + 1) * sw / w);
                double sum = 0; int n = 0;
                for (int yy = y0; yy < y1 && yy < sh; yy++)
                    for (int xx = x0; xx < x1 && xx < sw; xx++) { sum += src[yy * sw + xx]; n++; }
                dst[y * w + x] = n == 0 ? 0 : sum / n;
            }
        }
        return dst;
    }

    /// <summary>Variance of the Laplacian: higher is sharper (compare only pictures decoded at the same size).</summary>
    public static double Sharpness(byte[] g, int w, int h)
    {
        if (w < 3 || h < 3) return 0;
        double sum = 0, sum2 = 0; int n = 0;
        for (int y = 1; y < h - 1; y++)
            for (int x = 1; x < w - 1; x++)
            {
                int i = y * w + x;
                double lap = g[i - 1] + g[i + 1] + g[i - w] + g[i + w] - 4.0 * g[i];
                sum += lap; sum2 += lap * lap; n++;
            }
        var mean = sum / n;
        return sum2 / n - mean * mean;
    }

    /// <summary>Screenshots look alike even when they show different screens, so they get a stricter limit.</summary>
    public static bool LooksLikeScreenshot(string path, DateTime? taken)
    {
        var name = System.IO.Path.GetFileName(path);
        foreach (var p in new[] { "Screenshot", "Screen Shot", "Screen_Shot", "CleanShot", "Снимок экрана", "Capture" })
            if (name.StartsWith(p, StringComparison.OrdinalIgnoreCase)) return true;
        if (path.Contains("\\Screenshots\\", StringComparison.OrdinalIgnoreCase)) return true;
        return taken == null && System.IO.Path.GetExtension(path).Equals(".png", StringComparison.OrdinalIgnoreCase);
    }
}

/// <summary>Groups pictures that look alike and picks the best of each group.</summary>
public static class SimilarPhotoGrouper
{
    /// <summary>Hamming-distance limit (of 128 bits) for each level.</summary>
    public static int Threshold(SimilarityLevel level) => level switch
    {
        SimilarityLevel.NearlyIdentical => 8,
        SimilarityLevel.Similar => 16,
        _ => 24,
    };

    /// <summary>Screenshots never use a looser limit than this.</summary>
    public const int ScreenshotThreshold = 6;

    public static string Title(this SimilarityLevel level) => level switch
    {
        SimilarityLevel.NearlyIdentical => "Nearly identical",
        SimilarityLevel.Similar => "Similar",
        _ => "Loosely similar",
    };

    /// <summary>
    /// Greedy clustering in date order. A photo joins the closest group whose first photo is
    /// within the limit and whose other photos are all within 1.25 × the limit, so a chain of
    /// slightly different shots does not glue unrelated photos together. Groups of one are dropped.
    /// </summary>
    public static List<List<PhotoSignature>> Group(IEnumerable<PhotoSignature> photos, SimilarityLevel level)
    {
        var groups = new List<List<PhotoSignature>>();
        foreach (var p in photos.Where(p => p.Hash != UInt128.Zero).OrderBy(p => p.SortDate).ThenBy(p => p.Path, StringComparer.OrdinalIgnoreCase))
        {
            List<PhotoSignature>? best = null;
            int bestDist = int.MaxValue;
            foreach (var g in groups)
            {
                int limit = Limit(level, p, g[0]);
                int d = ImageHash.Distance(p.Hash, g[0].Hash);
                if (d > limit || d >= bestDist) continue;
                double wide = limit * 1.25;
                if (g.Skip(1).Any(o => ImageHash.Distance(p.Hash, o.Hash) > wide)) continue;
                best = g; bestDist = d;
            }
            if (best != null) best.Add(p); else groups.Add([p]);
        }
        return groups.Where(g => g.Count > 1).OrderByDescending(g => g.Sum(p => p.Allocated)).ToList();
    }

    static int Limit(SimilarityLevel level, PhotoSignature a, PhotoSignature b)
    {
        var t = Threshold(level);
        return a.IsScreenshot || b.IsScreenshot ? Math.Min(t, ScreenshotThreshold) : t;
    }

    /// <summary>
    /// The best photo: noticeably smaller exports never win; among the rest the sharpest
    /// (within 10% of the sharpest counts as a tie), then more pixels, then the bigger file
    /// (less compressed), then the newer one.
    /// </summary>
    public static int BestIndex(IReadOnlyList<PhotoSignature> group)
    {
        if (group.Count == 0) return -1;
        long maxPixels = group.Max(p => p.Pixels);
        var big = Enumerable.Range(0, group.Count).Where(i => group[i].Pixels >= maxPixels * 0.8).ToList();
        double maxSharp = big.Max(i => group[i].Sharpness);
        var sharp = big.Where(i => group[i].Sharpness >= maxSharp * 0.9).ToList();
        return sharp.OrderByDescending(i => group[i].Pixels).ThenByDescending(i => group[i].FileBytes).ThenByDescending(i => group[i].SortDate).First();
    }
}
