using CleanAnalog.Core.Motion;

namespace CleanAnalog.Core.Tests;

public class MotionTests
{
    [Theory]
    [InlineData(1.0)]
    [InlineData(0.82)]
    [InlineData(0.6)]
    [InlineData(1.4)]
    public void Spring_starts_at_zero_and_ends_exactly_at_one(double damping)
    {
        Assert.Equal(0, MotionMath.Spring(0, damping));
        Assert.Equal(1, MotionMath.Spring(1, damping));
        Assert.Equal(0, MotionMath.Spring(-0.5, damping));
        Assert.Equal(1, MotionMath.Spring(2, damping));
    }

    [Theory]
    [InlineData(1.0)]
    [InlineData(1.4)]
    public void Critically_and_over_damped_springs_never_overshoot_and_only_rise(double damping)
    {
        double prev = 0;
        for (int i = 1; i <= 200; i++)
        {
            double v = MotionMath.Spring(i / 200.0, damping);
            Assert.True(v >= prev - 1e-9, $"fell at {i}");
            Assert.True(v <= 1 + 1e-9, $"overshot at {i}: {v}");
            prev = v;
        }
    }

    [Fact]
    public void Highlight_spring_overshoots_only_a_little()
    {
        double max = 0;
        for (int i = 0; i <= 400; i++) max = Math.Max(max, MotionMath.Spring(i / 400.0, 0.82));
        Assert.True(max > 1.0, "a 0.82 spring should overshoot");
        Assert.True(max < 1.03, $"overshoot too big: {max}");
    }

    [Fact]
    public void Smooth_spring_is_an_ease_out()
    {
        // Most of the distance is covered early, like SwiftUI's .smooth.
        Assert.True(MotionMath.Spring(0.25) > 0.45);
        Assert.True(MotionMath.Spring(0.5) > 0.8);
        Assert.True(MotionMath.Spring(0.1) > 0.1);
    }

    [Fact]
    public void Cubic_bezier_matches_known_points()
    {
        // Linear control points give the identity.
        for (int i = 0; i <= 10; i++)
            Assert.Equal(i / 10.0, MotionMath.CubicBezier(i / 10.0, 1 / 3.0, 1 / 3.0, 2 / 3.0, 2 / 3.0), 5);
        // The CSS "ease" curve passes about 0.8024 at 0.5.
        Assert.Equal(0.8024, MotionMath.CubicBezier(0.5, 0.25, 0.1, 0.25, 1.0), 3);
        // Symmetric ease-in-out is 0.5 at the middle.
        Assert.Equal(0.5, MotionMath.CubicBezier(0.5, 0.42, 0, 0.58, 1), 5);
        Assert.Equal(0, MotionMath.CubicBezier(0, 0.2, 0, 0, 1));
        Assert.Equal(1, MotionMath.CubicBezier(1, 0.2, 0, 0, 1));
    }

    [Fact]
    public void Cubic_bezier_is_monotonic_for_ease_out()
    {
        double prev = 0;
        for (int i = 1; i <= 100; i++)
        {
            double v = MotionMath.CubicBezier(i / 100.0, 0.2, 0, 0, 1);
            Assert.True(v >= prev - 1e-9);
            prev = v;
        }
    }

    [Fact]
    public void Count_up_interpolates_between_values()
    {
        Assert.Equal(0, MotionMath.CountUp(0, 1000, 0));
        Assert.Equal(1000, MotionMath.CountUp(0, 1000, 1));
        Assert.Equal(500, MotionMath.CountUp(500, 500, 0.3));
        // Counting down works the same way.
        Assert.Equal(200, MotionMath.CountUp(800, 200, 1));
        double mid = MotionMath.CountUp(800, 200, 0.5);
        Assert.InRange(mid, 200, 800);
        // Always between the ends for a smooth spring.
        for (int i = 0; i <= 50; i++) Assert.InRange(MotionMath.CountUp(10, 90, i / 50.0), 10 - 1e-9, 90 + 1e-9);
    }

    [Fact]
    public void Count_up_duration_follows_the_mac()
    {
        Assert.Equal(900, MotionMath.CountUpDurationMs(0, 5_000_000, first: true));
        Assert.Equal(600, MotionMath.CountUpDurationMs(10, 20, first: false));
        Assert.Equal(0, MotionMath.CountUpDurationMs(42, 42, first: false));
        Assert.Equal(0, MotionMath.CountUpDurationMs(double.NaN, 1, first: false));
    }

    [Fact]
    public void Stagger_is_capped()
    {
        Assert.Equal(0, MotionMath.StaggerDelayMs(0));
        Assert.Equal(28, MotionMath.StaggerDelayMs(1));
        Assert.Equal(220, MotionMath.StaggerDelayMs(13));
        Assert.Equal(-1, MotionMath.StaggerDelayMs(14));
        Assert.Equal(-1, MotionMath.StaggerDelayMs(-1));
        Assert.Equal(100, MotionMath.StaggerDelayMs(5, stepMs: 20, maxDelayMs: 100, maxRows: 50));
        Assert.Equal(100, MotionMath.StaggerDelayMs(30, stepMs: 20, maxDelayMs: 100, maxRows: 50));
    }
}
