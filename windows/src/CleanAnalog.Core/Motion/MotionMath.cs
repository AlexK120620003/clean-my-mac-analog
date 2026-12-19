namespace CleanAnalog.Core.Motion;

/// <summary>
/// Pure math behind the app's motion (springs, bezier curves, count-up numbers, list stagger).
/// The WPF side wraps these in easing functions; keeping them here makes them unit-testable.
/// Values follow the Mac app's Tide motion (Packages/CleanUI Motion.swift).
/// </summary>
public static class MotionMath
{
    /// <summary>How far the spring envelope has decayed at t = 1 (e^-Settle). 7 leaves under 0.1%.</summary>
    public const double DefaultSettle = 7.0;

    public static double Clamp01(double t) => t <= 0 ? 0 : t >= 1 ? 1 : t;

    public static double Lerp(double from, double to, double p) => from + (to - from) * p;

    /// <summary>
    /// Step response of a damped spring squeezed into normalized time [0, 1]: starts at 0, ends exactly at 1.
    /// <paramref name="damping"/> 1 is critically damped (SwiftUI ".smooth", no overshoot); below 1 overshoots a
    /// little (0.82 ≈ ".spring(dampingFraction: 0.82)", about 1%); above 1 is slower and never overshoots.
    /// The residual left at t = 1 is spread linearly over the curve so the end is exact and continuous.
    /// </summary>
    public static double Spring(double t, double damping = 1.0, double settle = DefaultSettle)
    {
        t = Clamp01(t);
        if (t == 0) return 0;
        if (t == 1) return 1;
        damping = Math.Max(0.05, damping);
        return Raw(t) + t * (1 - Raw(1));

        double Raw(double u)
        {
            // Envelope decay rate fixed so every damping settles in the same window.
            double decay = settle;           // = ζ·ω0
            double w0 = decay / damping;
            if (Math.Abs(damping - 1) < 1e-6)
                return 1 - Math.Exp(-w0 * u) * (1 + w0 * u);
            if (damping < 1)
            {
                double wd = w0 * Math.Sqrt(1 - damping * damping);
                return 1 - Math.Exp(-decay * u) * (Math.Cos(wd * u) + decay / wd * Math.Sin(wd * u));
            }
            // Overdamped: two real roots r1 = -ζω0 + ω0√(ζ²-1), r2 = -ζω0 - ω0√(ζ²-1).
            double s = w0 * Math.Sqrt(damping * damping - 1);
            double r1 = -decay + s, r2 = -decay - s;
            return 1 - (r2 * Math.Exp(r1 * u) - r1 * Math.Exp(r2 * u)) / (r2 - r1);
        }
    }

    /// <summary>CSS-style cubic-bezier(x1, y1, x2, y2) evaluated at progress <paramref name="t"/>.</summary>
    public static double CubicBezier(double t, double x1, double y1, double x2, double y2)
    {
        t = Clamp01(t);
        if (t == 0) return 0;
        if (t == 1) return 1;
        x1 = Clamp01(x1); x2 = Clamp01(x2);

        static double Bez(double s, double p1, double p2)
        {
            double u = 1 - s;
            return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s;
        }
        static double Deriv(double s, double p1, double p2)
        {
            double u = 1 - s;
            return 3 * u * u * p1 + 6 * u * s * (p2 - p1) + 3 * s * s * (1 - p2);
        }

        // Solve x(s) = t: Newton first, bisection as a fallback.
        double s = t;
        for (int i = 0; i < 8; i++)
        {
            double err = Bez(s, x1, x2) - t;
            if (Math.Abs(err) < 1e-7) return Bez(s, y1, y2);
            double d = Deriv(s, x1, x2);
            if (Math.Abs(d) < 1e-6) break;
            s -= err / d;
            if (s is < 0 or > 1) break;
        }
        double lo = 0, hi = 1;
        s = t;
        for (int i = 0; i < 40; i++)
        {
            double x = Bez(s, x1, x2);
            if (Math.Abs(x - t) < 1e-7) break;
            if (x < t) lo = s; else hi = s;
            s = (lo + hi) / 2;
        }
        return Bez(s, y1, y2);
    }

    /// <summary>The number a count-up label shows at <paramref name="progress"/> (0..1) of its animation.</summary>
    public static double CountUp(double from, double to, double progress, double damping = 1.0)
        => Lerp(from, to, Spring(progress, damping));

    /// <summary>
    /// How long a count-up runs, in ms: 900 the first time (from zero), 600 for later changes (the Mac's
    /// CountUpBytes), 0 when nothing changes.
    /// </summary>
    public static double CountUpDurationMs(double from, double to, bool first)
    {
        if (from.Equals(to) || double.IsNaN(from) || double.IsNaN(to)) return 0;
        return first ? 900 : 600;
    }

    /// <summary>
    /// Delay before list row <paramref name="index"/> appears after a scan: <paramref name="stepMs"/> per row,
    /// never more than <paramref name="maxDelayMs"/>, and -1 (no animation) past <paramref name="maxRows"/> rows.
    /// </summary>
    public static double StaggerDelayMs(int index, double stepMs = 28, double maxDelayMs = 220, int maxRows = 14)
    {
        if (index < 0 || index >= maxRows) return -1;
        return Math.Min(index * stepMs, maxDelayMs);
    }
}
