using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.DiskHistory;

public enum DiskChangeKind
{
    /// <summary>A folder or big file that changed.</summary>
    Item,
    /// <summary>Files in a folder not explained by any listed subfolder.</summary>
    Rest,
    /// <summary>Several smaller changes added together.</summary>
    Merged,
    /// <summary>Free space change no measured folder accounts for: Windows itself, restore points, page file.</summary>
    Unexplained,
    /// <summary>Free space changed after the last folder check; not measured yet.</summary>
    NotMeasured,
}

/// <summary>One line of "What took the space". Bytes &gt; 0: it grew (took free space); &lt; 0: it shrank.</summary>
public sealed record DiskChange(string Id, string Path, string Name, long Bytes, DiskChangeKind Kind, long? Before = null, long? After = null)
{
    /// <summary>The next level down (an item) or the members (a merged row), largest first.</summary>
    public IReadOnlyList<DiskChange> Parts { get; init; } = [];
}

/// <summary>Difference between two folder samples.</summary>
public sealed record DiskComparison
{
    public DateTimeOffset FromDate { get; init; }
    public DateTimeOffset ToDate { get; init; }
    public long FromFree { get; init; }
    public long ToFree { get; init; }
    public IReadOnlyList<DiskChange> Changes { get; init; } = [];
    /// <summary>Free space lost that no folder explains (negative: more came back than folders show).</summary>
    public long Unexplained { get; init; }
    /// <summary>Measured changes too small to list on their own, added together.</summary>
    public long SmallChanges { get; init; }
    public bool Estimated { get; init; }
    public IReadOnlyList<string> Roots { get; init; } = [];

    /// <summary>Free bytes lost between the two samples (negative when free space grew).</summary>
    public long FreeLost => FromFree - ToFree;
    public IEnumerable<DiskChange> Grew => Changes.Where(c => c.Bytes > 0);
    public IEnumerable<DiskChange> Shrank => Changes.Where(c => c.Bytes < 0);

    /// <summary>Changes plus small changes and the unexplained remainder: a list that adds up to <see cref="FreeLost"/>.</summary>
    public List<DiskChange> Rows(int limit, PathEnvironment env)
    {
        var rows = DiskHistoryAnalysis.Limited(Grouped(limit, env), limit);
        if (Math.Abs(SmallChanges) >= 1_000_000)
        {
            var i = rows.FindIndex(r => r.Kind == DiskChangeKind.Merged && (r.Bytes > 0) == (SmallChanges > 0));
            if (i >= 0) rows[i] = rows[i] with { Bytes = rows[i].Bytes + SmallChanges };
            else rows.Add(new DiskChange("#small", "", L.T("Many small changes"), SmallChanges, DiskChangeKind.Merged));
        }
        if (Math.Abs(Unexplained) >= DiskHistoryAnalysis.MinDelta)
            rows.Add(new DiskChange("#unexplained", "", L.T("Not explained by folders"), Unexplained, DiskChangeKind.Unexplained));
        return DiskHistoryAnalysis.UniqueNames(rows, env);
    }

    /// <summary>When many small changes would end up in one "Other" row, the tail is added up by area instead.</summary>
    internal List<DiskChange> Grouped(int limit, PathEnvironment env)
    {
        var sorted = Changes.OrderByDescending(c => Math.Abs(c.Bytes)).ToList();
        if (sorted.Count <= limit) return sorted;
        var head = sorted.Take(Math.Max(1, limit / 2)).ToList();
        var groups = new Dictionary<string, List<DiskChange>>();
        var order = new List<string>();
        foreach (var c in sorted.Skip(head.Count))
        {
            var key = Area(c.Path) + (c.Bytes > 0 ? "+" : "-");
            if (!groups.ContainsKey(key)) { order.Add(key); groups[key] = []; }
            groups[key].Add(c);
        }
        var merged = order.Select(key =>
        {
            var members = groups[key];
            if (members.Count == 1) return members[0];
            var path = key[..^1];
            return new DiskChange("#area:" + key, path, DiskHistoryNames.Name(path, env), members.Sum(m => m.Bytes), DiskChangeKind.Merged)
            { Parts = members.OrderByDescending(m => Math.Abs(m.Bytes)).Take(6).ToList() };
        });
        return head.Concat(merged).OrderByDescending(c => Math.Abs(c.Bytes)).ToList();
    }

    /// <summary>The folder a change belongs to for grouping: one level below its root, two inside AppData.</summary>
    internal string Area(string path)
    {
        var root = Roots.Where(r => PathUtil.IsSameOrInside(path, r)).OrderByDescending(r => r.Length).FirstOrDefault();
        if (root == null) return "";
        var rest = path.Length > root.Length ? path[(root.Length + 1)..].Split('\\', StringSplitOptions.RemoveEmptyEntries) : [];
        if (rest.Length < 2) return root;
        var depth = rest[0].Equals("AppData", StringComparison.OrdinalIgnoreCase) && rest.Length >= 3 ? 2 : 1;
        return System.IO.Path.Combine(root, string.Join('\\', rest.Take(depth)));
    }

    /// <summary>"Docker and Steam games", from the biggest changes in one direction.</summary>
    public string? Headline(bool losing)
    {
        var side = (losing ? Grew : Shrank).Where(c => c.Kind == DiskChangeKind.Item).OrderByDescending(c => Math.Abs(c.Bytes)).ToList();
        if (side.Count == 0) return null;
        if (side.Count > 1 && Math.Abs(side[1].Bytes) * 3 >= Math.Abs(side[0].Bytes)) return L.F("{0} and {1}", side[0].Name, side[1].Name);
        return side[0].Name;
    }
}

public enum DiskHistoryPeriod { Week = 7, Month = 30, Quarter = 91 }

public sealed record DiskHistoryPoint(DateTimeOffset Date, long Free, bool Estimated = false);

/// <summary>A day whose free space changed a lot, with what changed.</summary>
public sealed record DiskEvent
{
    public DateTime Day { get; init; }
    /// <summary>When the biggest single step of the day happened (the dot on the chart).</summary>
    public DateTimeOffset Time { get; init; }
    /// <summary>Change of free space: negative = space was taken.</summary>
    public long FreeChange { get; init; }
    public DiskComparison? Comparison { get; init; }
    /// <summary>Real cleanups that day (not dry runs).</summary>
    public IReadOnlyList<OperationRecord> Cleanups { get; init; } = [];
    public string Title { get; init; } = "";
    public bool Estimated { get; init; }
}

/// <summary>One entry of the day-by-day feed (Chronicle), newest first.</summary>
public sealed record DiskFeedEntry(DiskEvent? Event, DateTime From, DateTime To, int Days, long FreeChange, string? Note, bool Estimated)
{
    public bool IsQuiet => Event == null;
}

public sealed record DiskDay(DateTime Day, long? FreeChange, bool IsEvent);

public sealed record DiskTimeline
{
    public DiskHistoryPeriod Period { get; init; }
    public DateTimeOffset Start { get; init; }
    public DateTimeOffset End { get; init; }
    public IReadOnlyList<DiskHistoryPoint> Points { get; init; } = [];
    public IReadOnlyList<DiskDay> Days { get; init; } = [];
    public IReadOnlyList<DiskEvent> Events { get; init; } = [];
    public IReadOnlyList<DiskFeedEntry> Feed { get; init; } = [];
    /// <summary>Folder changes over the whole period (first and last folder check in it).</summary>
    public DiskComparison? Comparison { get; init; }
    public long StartFree { get; init; }
    public long EndFree { get; init; }
    public long Total { get; init; }
    /// <summary>History is shorter than the period.</summary>
    public bool IsPartial { get; init; }
    /// <summary>History up to this moment is reconstructed from file dates; null when none of the period is.</summary>
    public DateTimeOffset? EstimatedUntil { get; init; }

    public long FreeChange => EndFree - StartFree;
    public double SpanDays => Math.Max((End - Start).TotalDays, 1.0 / 24);
    /// <summary>Average free bytes lost per day (negative when free space grows).</summary>
    public double LossPerDay => (StartFree - EndFree) / SpanDays;
    /// <summary>Days until the disk is full at this pace; null when not shrinking or under two days of history.</summary>
    public double? DaysUntilFull => LossPerDay > 50_000_000 && SpanDays >= 2 ? EndFree / LossPerDay : null;

    /// <summary>"At this pace C: is full in 3 weeks" / "Free space is growing" / "Free space is steady".</summary>
    public string PaceText(string driveName)
    {
        if (SpanDays < 2) return L.T("Pace needs at least two days of history.");
        if (DaysUntilFull is { } d) return L.F("At this pace {0} is full in {1}.", driveName, Duration(d));
        if (LossPerDay < -50_000_000) return L.T("Free space is growing.");
        return L.T("Free space is steady.");
    }

    static string Duration(double days) => days switch
    {
        < 2 => L.T("a day or two"),
        < 14 => L.Count((int)Math.Round(days), "day"),
        < 60 => L.Count((int)Math.Round(days / 7), "week"),
        < 730 => L.Count((int)Math.Round(days / 30.4), "month"),
        _ => L.T("years"),
    };
}

public static class DiskHistoryAnalysis
{
    /// <summary>Changes smaller than this are not listed on their own.</summary>
    public const long MinDelta = 100_000_000;
    /// <summary>A day whose free space changed at least this much is an event.</summary>
    public const long EventThreshold = 1_000_000_000;

    internal static bool IsRealCleanup(OperationRecord r) => !r.DryRun && r.Succeeded > 0 && r.Mode == "delete";
    internal static long Freed(OperationRecord r) => r.MeasuredBytes ?? r.EstimatedBytes;

    static List<string> CommonRoots(DiskSample a, DiskSample b)
    {
        var ra = a.Roots ?? [];
        var rb = b.Roots ?? [];
        var candidates = ra.Concat(rb).Distinct(StringComparer.OrdinalIgnoreCase)
            .Where(r => ra.Any(x => PathUtil.IsSameOrInside(r, x)) && rb.Any(x => PathUtil.IsSameOrInside(r, x))).ToList();
        return candidates.Where(r => !candidates.Any(o => !PathUtil.PathEquals(o, r) && PathUtil.IsSameOrInside(r, o)))
            .OrderBy(r => r, StringComparer.OrdinalIgnoreCase).ToList();
    }

    public static DiskComparison? Compare(DiskSample a, DiskSample b, PathEnvironment env, long minDelta = MinDelta)
    {
        a = a.WithCaseInsensitiveFolders(); b = b.WithCaseInsensitiveFolders();
        if (a.Folders is not { } fa || b.Folders is not { } fb) return null;
        var roots = CommonRoots(a, b).Where(r => fa.ContainsKey(r) && fb.ContainsKey(r)).ToList();
        if (roots.Count == 0) return null;

        bool Inside(string p) => roots.Any(r => PathUtil.IsSameOrInside(p, r));
        var children = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
        foreach (var p in fa.Keys.Union(fb.Keys, StringComparer.OrdinalIgnoreCase))
        {
            if (!Inside(p) || roots.Any(r => PathUtil.PathEquals(r, p))) continue;
            var parent = Path.GetDirectoryName(p) ?? "";
            if (!children.TryGetValue(parent, out var l)) children[parent] = l = [];
            l.Add(p);
        }
        List<string> Kids(string p) => children.TryGetValue(p, out var l) ? l : [];
        long Delta(string p) => (fb.TryGetValue(p, out var y) ? y : 0) - (fa.TryGetValue(p, out var x) ? x : 0);
        long? Get(Dictionary<string, long> d, string p) => d.TryGetValue(p, out var v) ? v : null;

        // Through machine-made folders down to the one item that explains them.
        string Explaining(string c)
        {
            var p = c;
            while (!DiskHistoryNames.IsMeaningful(p))
            {
                var only = Kids(p).FirstOrDefault(k => Math.Abs(Delta(k)) * 10 >= Math.Abs(Delta(p)) * 9);
                if (only == null) break;
                p = only;
            }
            return p;
        }
        List<DiskChange> NextLevel(string p) => Kids(p)
            .Select(Explaining)
            .Select(c => new DiskChange(c, c, DiskHistoryNames.Name(c, env), Delta(c), DiskChangeKind.Item, Get(fa, c), Get(fb, c)))
            .Where(c => Math.Abs(c.Bytes) >= minDelta / 2)
            .OrderByDescending(c => Math.Abs(c.Bytes)).Take(5).ToList();
        DiskChange Item(string p) => new(p, p, DiskHistoryNames.Name(p, env), Delta(p), DiskChangeKind.Item, Get(fa, p), Get(fb, p)) { Parts = NextLevel(p) };

        // Goes down while one subfolder explains the change, stops where it spreads out.
        List<DiskChange> Attribute(string p)
        {
            var picks = Kids(p).Where(k => Math.Abs(Delta(k)) >= minDelta && DiskHistoryNames.IsMeaningful(k)).SelectMany(Attribute).ToList();
            if (picks.Count == 0) return [Item(p)];
            var rest = Delta(p) - picks.Sum(x => x.Bytes);
            if (Math.Abs(rest) >= minDelta)
                picks.Add(new DiskChange(p + "#rest", p, L.F("Other in {0}", DiskHistoryNames.Name(p, env)), rest, DiskChangeKind.Rest, Get(fa, p), Get(fb, p)));
            return picks;
        }

        var changes = new List<DiskChange>();
        long measured = 0;
        foreach (var root in roots)
        {
            measured += Delta(root);
            if (Math.Abs(Delta(root)) >= minDelta || Kids(root).Any(k => Math.Abs(Delta(k)) >= minDelta))
                changes.AddRange(Attribute(root));
        }
        changes = changes.Where(c => Math.Abs(c.Bytes) >= minDelta).OrderByDescending(c => Math.Abs(c.Bytes)).ToList();
        var lost = a.Free - b.Free;
        return new DiskComparison
        {
            FromDate = a.Date, ToDate = b.Date, FromFree = a.Free, ToFree = b.Free, Changes = changes,
            Unexplained = lost - measured, SmallChanges = measured - changes.Sum(c => c.Bytes),
            Estimated = a.IsEstimated || b.IsEstimated, Roots = roots,
        };
    }

    /// <summary>
    /// Rows that would read alike ("App data" twice: Local and Roaming, or one that grew and one that
    /// shrank) get the folder that tells them apart: "App data (Local)", "Cache (Chrome)". Rows with
    /// the same folder on both sides end in ", grew" / ", shrank".
    /// </summary>
    public static List<DiskChange> UniqueNames(List<DiskChange> rows, PathEnvironment env)
    {
        static bool Named(DiskChange r) => !string.IsNullOrEmpty(r.Path) && r.Kind is DiskChangeKind.Item or DiskChangeKind.Merged or DiskChangeKind.Rest;
        string Qualifier(DiskChange r)
        {
            var path = r.Path.TrimEnd('\\');
            var last = Path.GetFileName(path);
            if (last.Length > 0 && !last.Equals(r.Name, StringComparison.OrdinalIgnoreCase)) return last;
            var parent = Path.GetDirectoryName(path);
            return string.IsNullOrEmpty(parent) ? "" : DiskHistoryNames.Name(parent, env);
        }
        var result = rows.ToList();
        List<List<int>> Alike() => Enumerable.Range(0, result.Count).Where(i => Named(result[i]))
            .GroupBy(i => result[i].Name, StringComparer.OrdinalIgnoreCase).Where(g => g.Count() > 1).Select(g => g.ToList()).ToList();
        // Different folders: add the folder that tells them apart, when it differs between them.
        foreach (var g in Alike())
        {
            var quals = g.Select(i => Qualifier(result[i])).ToList();
            if (quals.Distinct(StringComparer.OrdinalIgnoreCase).Count() < 2) continue;
            for (int k = 0; k < g.Count; k++)
                if (quals[k].Length > 0 && !quals[k].Equals(result[g[k]].Name, StringComparison.OrdinalIgnoreCase))
                    result[g[k]] = result[g[k]] with { Name = $"{result[g[k]].Name} ({quals[k]})" };
        }
        // Still alike (the same folder grew in one place and shrank in another): say which way.
        foreach (var g in Alike())
            foreach (var i in g)
                result[i] = result[i] with { Name = result[i].Bytes > 0 ? L.F("{0}, grew", result[i].Name) : L.F("{0}, shrank", result[i].Name) };
        return result;
    }

    /// <summary>The <paramref name="limit"/> biggest changes; the rest of each sign merged into one "Other" row.</summary>
    public static List<DiskChange> Limited(IEnumerable<DiskChange> changes, int limit)
    {
        var sorted = changes.OrderByDescending(c => Math.Abs(c.Bytes)).ToList();
        if (sorted.Count <= limit) return sorted;
        var head = sorted.Take(Math.Max(0, limit - 1)).ToList();
        var tail = sorted.Skip(head.Count).ToList();
        foreach (var positive in new[] { true, false })
        {
            var g = tail.Where(c => (c.Bytes > 0) == positive).ToList();
            if (g.Count == 0) continue;
            if (g.Count == 1) { head.Add(g[0]); continue; }
            head.Add(new DiskChange(positive ? "#other-grew" : "#other-shrank", "", positive ? L.T("Other folders") : L.T("Other folders, smaller"),
                g.Sum(c => c.Bytes), DiskChangeKind.Merged) { Parts = g.Take(6).ToList() });
        }
        return head;
    }

    /// <summary>
    /// The chart, the big days and the day-by-day feed for a period.
    /// </summary>
    /// <param name="live">A reading taken now, appended as the last point.</param>
    /// <param name="cleanups">The operation journal, to name days with a cleanup.</param>
    public static DiskTimeline? Timeline(IEnumerable<DiskSample> samples, DiskHistoryPeriod period, DiskSample? live,
        IEnumerable<OperationRecord> cleanups, PathEnvironment env, DateTimeOffset now)
    {
        var all = samples.OrderBy(s => s.Date).ToList();
        if (live != null && (all.Count == 0 || all[^1].Date < live.Date)) all.Add(live);
        if (all.Count == 0) return null;
        var first = all[0]; var last = all[^1];
        var periodStart = new DateTimeOffset(now.LocalDateTime.Date.AddDays(-(int)period));
        var start = periodStart > first.Date ? periodStart : first.Date;
        var anchor = all.LastOrDefault(s => s.Date <= start);
        DateTimeOffset? estimatedUntil = null;
        var lastEstimate = all.LastOrDefault(s => s.IsEstimated)?.Date;
        if (lastEstimate is { } le && le > start)
            estimatedUntil = all.FirstOrDefault(s => !s.IsEstimated && s.Date > le)?.Date ?? le;

        var points = new List<DiskHistoryPoint>();
        if (anchor != null) points.Add(new DiskHistoryPoint(start, anchor.Free, anchor.IsEstimated));
        points.AddRange(all.Where(s => s.Date > start).Select(s => new DiskHistoryPoint(s.Date, s.Free, estimatedUntil is { } eu && s.Date <= eu)));
        var folderSamples = all.Where(s => s.HasFolders).ToList();
        var realCleanups = cleanups.Where(IsRealCleanup).ToList();

        var days = new List<DiskDay>();
        var events = new List<DiskEvent>();
        for (var day = start.LocalDateTime.Date; day <= now.LocalDateTime.Date; day = day.AddDays(1))
        {
            var dayStart = new DateTimeOffset(day);
            var next = dayStart.AddDays(1);
            var inDay = points.Where(p => p.Date >= dayStart && p.Date < next).ToList();
            var before = points.LastOrDefault(p => p.Date < dayStart);
            long? change = null;
            if (inDay.Count > 0 && (before ?? (inDay.Count > 1 ? inDay[0] : null)) is { } baseP) change = inDay[^1].Free - baseP.Free;

            var steps = new List<(DiskHistoryPoint From, DiskHistoryPoint To)>();
            var prev = before ?? inDay.FirstOrDefault();
            foreach (var p in inDay)
            {
                if (prev != null && p.Date > prev.Date) steps.Add((prev, p));
                prev = p;
            }
            const long stepMin = EventThreshold / 2;
            long SideSum(bool losing) => steps.Where(s => Math.Abs(s.To.Free - s.From.Free) >= stepMin && (losing ? s.To.Free < s.From.Free : s.To.Free > s.From.Free))
                .Sum(s => s.To.Free - s.From.Free);
            bool isEvent = (change is { } c0 && Math.Abs(c0) >= EventThreshold) || Math.Abs(SideSum(true)) >= EventThreshold || SideSum(false) >= EventThreshold;
            days.Add(new DiskDay(day, change, isEvent));
            if (!isEvent || change is not { } ch) continue;

            var dayCleanups = realCleanups.Where(r => r.Date >= dayStart && r.Date < next).ToList();
            bool split = Math.Abs(SideSum(true)) >= EventThreshold && SideSum(false) >= EventThreshold;
            var dayEvents = new List<DiskEvent>();
            foreach (var losing in split ? new[] { true, false } : new[] { ch < 0 })
            {
                var side = steps.Where(s => (losing ? s.To.Free < s.From.Free : s.To.Free > s.From.Free) && (!split || Math.Abs(s.To.Free - s.From.Free) >= stepMin)).ToList();
                if (side.Count == 0) continue;
                var sum = split ? side.Sum(s => s.To.Free - s.From.Free) : ch;
                var biggest = side.MaxBy(s => Math.Abs(s.To.Free - s.From.Free));
                var f0 = side[0]; var l0 = side[^1];
                bool otherWayInside = steps.Any(s => s.From.Date >= f0.From.Date && s.To.Date <= l0.To.Date
                    && (losing ? s.To.Free > s.From.Free : s.To.Free < s.From.Free) && Math.Abs(s.To.Free - s.From.Free) >= EventThreshold / 2);
                var span = otherWayInside ? (biggest.From.Date, biggest.To.Date) : (f0.From.Date, l0.To.Date);
                var fromS = folderSamples.LastOrDefault(s => s.Date <= span.Item1) ?? folderSamples.LastOrDefault(s => s.Date < dayStart);
                var toS = folderSamples.FirstOrDefault(s => s.Date >= span.Item2)
                    ?? folderSamples.FirstOrDefault(s => s.Date >= dayStart && fromS != null && s.Date > fromS.Date);
                DiskComparison? cmp = fromS != null && toS != null && fromS.Date < toS.Date ? Compare(fromS, toS, env) : null;
                IReadOnlyList<OperationRecord> cl = losing ? [] : dayCleanups;
                dayEvents.Add(new DiskEvent
                {
                    Day = day, Time = biggest.To.Date, FreeChange = sum, Comparison = cmp, Cleanups = cl,
                    Title = EventTitle(sum, cmp, cl), Estimated = estimatedUntil is { } eu && span.Item1 < eu,
                });
            }
            events.AddRange(dayEvents.OrderBy(e => e.Time));
        }

        // Feed: events and quiet runs, newest first.
        var feed = new List<DiskFeedEntry>();
        var run = new List<DiskDay>();
        void Flush()
        {
            if (run.Count == 0) return;
            run.Sort((x, y) => x.Day.CompareTo(y.Day));
            var fd = run[0].Day; var ld = run[^1].Day;
            var sum = run.Sum(d => d.FreeChange ?? 0);
            var runEnd = new DateTimeOffset(ld.AddDays(1));
            string? note = null;
            var a = folderSamples.FirstOrDefault(s => s.Date >= new DateTimeOffset(fd));
            var b = folderSamples.LastOrDefault(s => s.Date <= runEnd);
            if (a != null && b != null && a.Date < b.Date && Compare(a, b, env) is { } c && c.Headline(sum <= 0) is { } h) note = L.F("mostly {0}", h);
            feed.Add(new DiskFeedEntry(null, fd, ld, run.Count, sum, note, estimatedUntil is { } eu && new DateTimeOffset(fd) < eu));
            run.Clear();
        }
        foreach (var d in Enumerable.Reverse(days))
        {
            var dayEvents = events.Where(e => e.Day == d.Day).ToList();
            if (d.IsEvent && dayEvents.Count > 0)
            {
                Flush();
                feed.AddRange(dayEvents.OrderByDescending(e => e.Time).Select(e => new DiskFeedEntry(e, e.Day, e.Day, 1, e.FreeChange, null, e.Estimated)));
            }
            else if (d.FreeChange != null) run.Add(d);
        }
        Flush();

        DiskComparison? whole = null;
        var wa = folderSamples.LastOrDefault(s => s.Date <= start) ?? folderSamples.FirstOrDefault(s => s.Date >= start);
        var wb = folderSamples.LastOrDefault();
        if (wa != null && wb != null && wa.Date < wb.Date) whole = Compare(wa, wb, env);

        return new DiskTimeline
        {
            Period = period, Start = start, End = now > last.Date ? now : last.Date, Points = points, Days = days, Events = events, Feed = feed,
            Comparison = whole, StartFree = points.FirstOrDefault()?.Free ?? last.Free, EndFree = last.Free, Total = last.Total,
            IsPartial = periodStart < first.Date, EstimatedUntil = estimatedUntil,
        };
    }

    /// <summary>
    /// Consecutive real folder checks of the last day, newest first: what each one found changed
    /// since the one before. Checks a minute or two apart count as one.
    /// </summary>
    public static List<DiskComparison> RecentChecks(IEnumerable<DiskSample> samples, PathEnvironment env, DateTimeOffset now, TimeSpan? within = null, int limit = 4)
    {
        var w = within ?? TimeSpan.FromDays(1);
        var checks = new List<DiskSample>();
        foreach (var s in samples.Where(s => s.HasFolders && !s.IsEstimated).OrderBy(s => s.Date))
        {
            if (checks.Count > 0 && (s.Date - checks[^1].Date).TotalSeconds < 120) checks[^1] = s; else checks.Add(s);
        }
        var outp = new List<DiskComparison>();
        for (int i = checks.Count - 1; i >= 1; i--)
        {
            var (a, b) = (checks[i - 1], checks[i]);
            if (now - b.Date > w) continue;
            var c = Compare(a, b, env);
            if (c == null || (Math.Abs(c.FreeLost) < MinDelta && c.Changes.Count == 0)) continue;
            outp.Add(c);
            if (outp.Count == limit) break;
        }
        return outp;
    }

    public static string EventTitle(long change, DiskComparison? comparison, IReadOnlyList<OperationRecord> cleanups)
    {
        if (change > 0 && cleanups.Count > 0 && cleanups.Sum(Freed) * 2 >= change) return L.T("Cleaned with CleanAnalog");
        if (comparison?.Headline(change < 0) is { } name) return change < 0 ? L.F("{0} grew", name) : L.F("{0} got smaller", name);
        return change < 0 ? L.T("Free space dropped") : L.T("Free space came back");
    }
}
