import Foundation

// MARK: - Comparing two folder samples

/// One line of "what took the space". `bytes` > 0: it grew (took free space); < 0: it shrank.
public struct DiskChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// A folder, package or big file that changed.
        case item
        /// Files in a folder not explained by any listed subfolder.
        case rest
        /// Several smaller changes added together.
        case merged
        /// Free space change no measured folder accounts for: macOS, local snapshots, purgeable.
        case unexplained
        /// Free space changed after the last folder check; not measured yet.
        case notMeasured
    }

    public var id: String
    public var path: String
    public var name: String
    public var bytes: Int64
    public var kind: Kind
    public var before: Int64?
    public var after: Int64?
    /// The next level down (for an item) or the members (for a merged row), largest first.
    public var parts: [DiskChange]

    public init(id: String, path: String, name: String, bytes: Int64, kind: Kind,
                before: Int64? = nil, after: Int64? = nil, parts: [DiskChange] = []) {
        self.id = id
        self.path = path
        self.name = name
        self.bytes = bytes
        self.kind = kind
        self.before = before
        self.after = after
        self.parts = parts
    }
}

/// Difference between two folder samples.
public struct DiskComparison: Sendable, Equatable {
    public var fromDate: Date
    public var toDate: Date
    public var fromFree: Int64
    public var toFree: Int64
    /// Attributed folder changes, largest first (by size of the change, either sign).
    public var changes: [DiskChange]
    /// Free space lost that no folder explains (negative: more came back than folders show).
    public var unexplained: Int64
    public var purgeableChange: Int64
    /// Measured folder changes too small to list on their own, added together.
    public var smallChanges: Int64 = 0
    /// At least one side was reconstructed from file dates.
    public var estimated = false
    /// The roots both samples measured.
    public var roots: [String] = []

    /// Free bytes lost between the two samples (negative when free space grew).
    public var freeLost: Int64 { fromFree - toFree }

    public var grew: [DiskChange] { changes.filter { $0.bytes > 0 } }
    public var shrank: [DiskChange] { changes.filter { $0.bytes < 0 } }

    /// Changes plus the unexplained remainder, for lists that should add up to `freeLost`.
    public func rows(limit: Int, home: String) -> [DiskChange] {
        var rows = DiskHistoryAnalysis.limited(grouped(limit: limit, home: home), limit: limit)
        if abs(smallChanges) >= 1_000_000 {
            if let i = rows.firstIndex(where: { $0.kind == .merged && ($0.bytes > 0) == (smallChanges > 0) }) {
                rows[i].bytes += smallChanges
            } else {
                rows.append(DiskChange(id: "#small", path: "", name: "Small changes", bytes: smallChanges, kind: .merged))
            }
        }
        if abs(unexplained) >= DiskHistoryAnalysis.minDelta {
            rows.append(DiskChange(id: "#unexplained", path: "", name: "Not explained by folders", bytes: unexplained, kind: .unexplained))
        }
        return rows
    }

    /// When many small changes would end up in one big "Other" row, the tail is added up by
    /// area instead ("Applications", "Programs", "Caches"), so the list still says where.
    func grouped(limit: Int, home: String) -> [DiskChange] {
        let sorted = changes.sorted { abs($0.bytes) > abs($1.bytes) }
        guard sorted.count > limit else { return sorted }
        let head = Array(sorted.prefix(max(1, limit / 2)))
        let tail = sorted.dropFirst(head.count)
        var groups: [String: [DiskChange]] = [:]
        var order: [String] = []
        for change in tail {
            let key = area(of: change.path) + (change.bytes > 0 ? "+" : "-")
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(change)
        }
        let merged: [DiskChange] = order.map { key in
            let members = groups[key] ?? []
            if members.count == 1 { return members[0] }
            let path = String(key.dropLast())
            return DiskChange(id: "#area:" + key, path: path, name: DiskHistoryNames.name(for: path, home: home),
                              bytes: members.reduce(0) { $0 + $1.bytes }, kind: .merged,
                              parts: Array(members.sorted { abs($0.bytes) > abs($1.bytes) }.prefix(6)))
        }
        return (head + merged).sorted { abs($0.bytes) > abs($1.bytes) }
    }

    /// The folder a change belongs to for grouping: one level below its root, two inside Library.
    func area(of path: String) -> String {
        guard let root = roots.filter({ DiskPath.isInside(path, $0) }).max(by: { $0.count < $1.count }) else { return "/" }
        let rest = path.dropFirst(root == "/" ? 1 : root.count + 1).split(separator: "/").map(String.init)
        guard rest.count >= 2 else { return root }
        let depth = rest[0] == "Library" && rest.count >= 3 ? 2 : 1
        return DiskPath.join(root, rest.prefix(depth).joined(separator: "/"))
    }

    /// "Docker and iOS simulators", from the biggest changes in the direction of `sign`.
    public func headline(losing: Bool) -> String? {
        let side = (losing ? grew : shrank).sorted { abs($0.bytes) > abs($1.bytes) }.filter { $0.kind == .item }
        guard let first = side.first else { return nil }
        if side.count > 1, abs(side[1].bytes) * 3 >= abs(first.bytes) {
            return "\(first.name) and \(side[1].name)"
        }
        return first.name
    }
}

public enum DiskHistoryAnalysis {
    /// Changes smaller than this are not listed on their own.
    public static let minDelta: Int64 = 100_000_000
    /// A day whose free space changed at least this much is an event.
    public static let eventThreshold: Int64 = 1_000_000_000

    /// Roots both samples measured, without nesting ("/" vs. "/Users/a": "/Users/a").
    static func commonRoots(_ a: DiskSample, _ b: DiskSample) -> [String] {
        let ra = a.roots ?? [], rb = b.roots ?? []
        let candidates = Set(ra + rb).filter { r in
            ra.contains { DiskPath.isInside(r, $0) } && rb.contains { DiskPath.isInside(r, $0) }
        }
        // Keep the outermost: a root inside another candidate adds nothing.
        return candidates.filter { r in !candidates.contains { $0 != r && DiskPath.isInside(r, $0) } }.sorted()
    }

    public static func compare(_ a: DiskSample, _ b: DiskSample, home: String, minDelta: Int64 = minDelta) -> DiskComparison? {
        guard let fa = a.folders, let fb = b.folders else { return nil }
        // A root counts only when both samples have its size.
        let roots = commonRoots(a, b).filter { fa[$0] != nil && fb[$0] != nil }
        guard !roots.isEmpty else { return nil }

        func inside(_ p: String) -> Bool { roots.contains { DiskPath.isInside(p, $0) } }
        var children: [String: [String]] = [:]
        for path in Set(fa.keys).union(fb.keys) where inside(path) && !roots.contains(path) {
            children[(path as NSString).deletingLastPathComponent, default: []].append(path)
        }
        func delta(_ p: String) -> Int64 { (fb[p] ?? 0) - (fa[p] ?? 0) }
        func item(_ p: String, kind: DiskChange.Kind = .item) -> DiskChange {
            DiskChange(id: p, path: p, name: DiskHistoryNames.name(for: p, home: home), bytes: delta(p), kind: kind,
                       before: fa[p], after: fb[p], parts: nextLevel(p))
        }
        // Through machine-made folders down to the one item that explains them ("Data/vms/0/data" -> "Docker.raw").
        func explaining(_ c: String) -> String {
            var p = c
            while !DiskHistoryNames.isMeaningful(p),
                  let only = (children[p] ?? []).first(where: { abs(delta($0)) * 10 >= abs(delta(p)) * 9 }) {
                p = only
            }
            return p
        }
        func nextLevel(_ p: String) -> [DiskChange] {
            (children[p] ?? []).map { child in
                let c = explaining(child)
                return DiskChange(id: c, path: c, name: DiskHistoryNames.name(for: c, home: home), bytes: delta(c), kind: .item, before: fa[c], after: fb[c])
            }
            .filter { abs($0.bytes) >= minDelta / 2 }
            .sorted { abs($0.bytes) > abs($1.bytes) }
            .prefix(5).map { $0 }
        }
        // Goes down while one subfolder explains the change, stops where it spreads out, and
        // never into machine-made insides (device ids, image internals).
        func attribute(_ p: String) -> [DiskChange] {
            let kids = (children[p] ?? []).filter { abs(delta($0)) >= minDelta && DiskHistoryNames.isMeaningful($0) }
            let picks = kids.flatMap(attribute)
            guard !picks.isEmpty else { return [item(p)] }
            var out = picks
            let rest = delta(p) - picks.reduce(0) { $0 + $1.bytes }
            if abs(rest) >= minDelta {
                out.append(DiskChange(id: p + "#rest", path: p, name: "Other in " + DiskHistoryNames.name(for: p, home: home),
                                      bytes: rest, kind: .rest, before: fa[p], after: fb[p]))
            }
            return out
        }

        var changes: [DiskChange] = []
        var measured: Int64 = 0
        for root in roots {
            measured += delta(root)
            if abs(delta(root)) >= minDelta || (children[root] ?? []).contains(where: { abs(delta($0)) >= minDelta }) {
                changes += attribute(root)
            }
        }
        changes = changes.filter { abs($0.bytes) >= minDelta }.sorted { abs($0.bytes) > abs($1.bytes) }
        let lost = a.free - b.free
        return DiskComparison(fromDate: a.date, toDate: b.date, fromFree: a.free, toFree: b.free, changes: changes,
                              unexplained: lost - measured, purgeableChange: b.purgeable - a.purgeable,
                              smallChanges: measured - changes.reduce(0) { $0 + $1.bytes },
                              estimated: a.isEstimated || b.isEstimated, roots: roots)
    }

    /// The `limit` biggest changes; the rest of each sign merged into one "Other" row.
    public static func limited(_ changes: [DiskChange], limit: Int) -> [DiskChange] {
        let sorted = changes.sorted { abs($0.bytes) > abs($1.bytes) }
        guard sorted.count > limit else { return sorted }
        var head = Array(sorted.prefix(max(0, limit - 1)))
        let tail = sorted.dropFirst(head.count)
        for positive in [true, false] {
            let group = tail.filter { ($0.bytes > 0) == positive }
            guard !group.isEmpty else { continue }
            if group.count == 1 { head.append(group[0]); continue }
            let sum = group.reduce(0) { $0 + $1.bytes }
            head.append(DiskChange(id: positive ? "#other-grew" : "#other-shrank", path: "",
                                   name: positive ? "Other folders" : "Other folders, smaller",
                                   bytes: sum, kind: .merged, parts: Array(group.prefix(6))))
        }
        return head
    }
}

// MARK: - Timeline

public enum DiskHistoryPeriod: String, CaseIterable, Identifiable, Sendable {
    case week, month, quarter

    public var id: String { rawValue }
    public var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .quarter: 91
        }
    }
    public var title: String {
        switch self {
        case .week: "7 days"
        case .month: "30 days"
        case .quarter: "3 months"
        }
    }
}

public struct DiskHistoryPoint: Sendable, Equatable {
    public var date: Date
    public var free: Int64
    public init(date: Date, free: Int64) {
        self.date = date
        self.free = free
    }
}

/// A day whose free space changed a lot, with what changed.
public struct DiskEvent: Sendable, Equatable, Identifiable {
    /// A day can hold two events: space taken and space freed.
    public var id: String { "\(Int(day.timeIntervalSince1970))\(freeChange < 0 ? "-" : "+")" }
    public var day: Date
    /// When the biggest single step of the day happened (the dot on the chart).
    public var time: Date
    /// Change of free space over the day: negative = space was taken.
    public var freeChange: Int64
    public var comparison: DiskComparison?
    /// Real cleanups that day (not dry runs).
    public var cleanups: [OperationRecord]
    public var title: String
    /// The day lies in the reconstructed part of the history.
    public var estimated = false
}

/// One entry of the day-by-day feed, newest first.
public enum DiskFeedEntry: Sendable, Equatable, Identifiable {
    case event(DiskEvent)
    /// Days without a big change, added together.
    case quiet(from: Date, to: Date, days: Int, freeChange: Int64, note: String?, estimated: Bool)

    public var id: String {
        switch self {
        case let .event(e): "e" + e.id
        case let .quiet(from, _, _, _, _, _): "q\(from.timeIntervalSince1970)"
        }
    }
}

public struct DiskDay: Sendable, Equatable {
    public var day: Date
    /// Free space change over the day; nil without a reading that day.
    public var freeChange: Int64?
    public var isEvent: Bool
}

public struct DiskTimeline: Sendable, Equatable {
    public var period: DiskHistoryPeriod
    /// The chart's left edge: the period start, or the first reading if history is shorter.
    public var start: Date
    public var end: Date
    public var points: [DiskHistoryPoint]
    public var days: [DiskDay]
    public var events: [DiskEvent]
    public var feed: [DiskFeedEntry]
    /// Folder changes over the whole period (first and last folder check in it).
    public var comparison: DiskComparison?
    public var startFree: Int64
    public var endFree: Int64
    /// True when the history is shorter than the period.
    public var isPartial: Bool
    /// The history up to this moment is reconstructed from file dates; nil when none of the
    /// period is.
    public var estimatedUntil: Date?

    public var freeChange: Int64 { endFree - startFree }
    public var spanDays: Double { max(end.timeIntervalSince(start) / 86_400, 1.0 / 24) }
    /// Average free bytes lost per day (negative when free space grows).
    public var lossPerDay: Double { Double(startFree - endFree) / spanDays }
    /// Days until the disk is full at this pace; nil when free space is not shrinking or the
    /// history is too short to say (under two days).
    public var daysUntilFull: Double? {
        guard lossPerDay > 50_000_000, spanDays >= 2 else { return nil }
        return Double(endFree) / lossPerDay
    }
}

extension DiskHistoryAnalysis {
    /// - Parameters:
    ///   - samples: the whole history, any order.
    ///   - live: a reading taken now (appended as the last point).
    ///   - cleanups: the operation log, for naming days with a cleanup.
    public static func timeline(_ samples: [DiskSample], period: DiskHistoryPeriod, live: DiskSample?, cleanups: [OperationRecord] = [],
                                home: String, now: Date = Date(), calendar: Calendar = .current) -> DiskTimeline? {
        var all = samples.sorted { $0.date < $1.date }
        if let live, (all.last?.date ?? .distantPast) < live.date { all.append(live) }
        guard let first = all.first, let last = all.last else { return nil }
        // Whole days: "7 days" starts at midnight a week ago.
        let periodStart = calendar.startOfDay(for: now.addingTimeInterval(-Double(period.days) * 86_400))
        let start = max(periodStart, first.date)
        let anchor = all.last { $0.date <= start }
        var points: [DiskHistoryPoint] = []
        if let anchor { points.append(DiskHistoryPoint(date: start, free: anchor.free)) }
        points += all.filter { $0.date > start }.map { DiskHistoryPoint(date: $0.date, free: $0.free) }
        let folderSamples = all.filter(\.hasFolders)
        var estimatedUntil: Date?
        if let lastEstimate = all.last(where: \.isEstimated)?.date, lastEstimate > start {
            // Up to the first real reading: the change from the last estimate to it is estimated too.
            estimatedUntil = all.first { !$0.isEstimated && $0.date > lastEstimate }?.date ?? lastEstimate
        }
        let realCleanups = cleanups.filter { !$0.dryRun && $0.succeededCount > 0 && $0.mode == .delete }

        // Days.
        var days: [DiskDay] = []
        var events: [DiskEvent] = []
        var day = calendar.startOfDay(for: start)
        while day <= now {
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            let inDay = points.filter { $0.date >= day && $0.date < next }
            let before = points.last { $0.date < day }
            var change: Int64?
            if let lastOfDay = inDay.last, let base = before ?? (inDay.count > 1 ? inDay.first : nil) {
                change = lastOfDay.free - base.free
            }
            // Steps between readings, from the last reading before the day.
            var steps: [(from: DiskHistoryPoint, to: DiskHistoryPoint)] = []
            var previous = before ?? inDay.first
            for p in inDay {
                if let previous, p.date > previous.date { steps.append((previous, p)) }
                previous = p
            }
            // Hour-to-hour jitter (caches, swap) is left out of the per-direction sums.
            let stepMin = eventThreshold / 2
            func sideSum(_ losing: Bool) -> Int64 {
                steps.filter { abs($0.to.free - $0.from.free) >= stepMin && (losing ? $0.to.free < $0.from.free : $0.to.free > $0.from.free) }
                    .reduce(Int64(0)) { $0 + $1.to.free - $1.from.free }
            }
            let isEvent = (change.map { abs($0) >= eventThreshold } ?? false)
                || abs(sideSum(true)) >= eventThreshold || sideSum(false) >= eventThreshold
            days.append(DiskDay(day: day, freeChange: change, isEvent: isEvent))
            if isEvent, let change {
                let dayCleanups = realCleanups.filter { $0.date >= day && $0.date < next }
                // Space taken and space freed are separate events, so a morning of downloads and an
                // evening of deleting don't cancel out into one small number.
                var dayEvents: [DiskEvent] = []
                // Big moves both ways: one event each. Otherwise one event for the day's net change.
                let split = abs(sideSum(true)) >= eventThreshold && sideSum(false) >= eventThreshold
                for losing in split ? [true, false] : [change < 0] {
                    let side = steps.filter {
                        (losing ? $0.to.free < $0.from.free : $0.to.free > $0.from.free)
                            && (!split || abs($0.to.free - $0.from.free) >= stepMin)
                    }
                    let sum = split ? side.reduce(Int64(0)) { $0 + $1.to.free - $1.from.free } : change
                    guard abs(sum) >= eventThreshold || !split, let first = side.first, let last = side.last,
                          let biggest = side.max(by: { abs($0.to.free - $0.from.free) < abs($1.to.free - $1.from.free) }) else { continue }
                    // Compare folders around all steps of this side, unless a big step the other way
                    // lies in between; then only around the biggest one.
                    let otherWayInside = steps.contains { s in
                        s.from.date >= first.from.date && s.to.date <= last.to.date
                            && (losing ? s.to.free > s.from.free : s.to.free < s.from.free)
                            && abs(s.to.free - s.from.free) >= eventThreshold / 2
                    }
                    let span = otherWayInside ? (biggest.from.date, biggest.to.date) : (first.from.date, last.to.date)
                    let fromSample = folderSamples.last { $0.date <= span.0 } ?? folderSamples.last { $0.date < day }
                    let toSample = folderSamples.first { $0.date >= span.1 }
                        ?? folderSamples.first { $0.date >= day && $0.date > (fromSample?.date ?? .distantFuture) }
                    var comparison: DiskComparison?
                    if let fromSample, let toSample, fromSample.date < toSample.date {
                        comparison = compare(fromSample, toSample, home: home)
                    }
                    let time = biggest.to.date
                    dayEvents.append(DiskEvent(day: day, time: time, freeChange: sum, comparison: comparison,
                                               cleanups: losing ? [] : dayCleanups,
                                               title: eventTitle(change: sum, comparison: comparison, cleanups: losing ? [] : dayCleanups),
                                               estimated: estimatedUntil.map { span.0 < $0 } ?? false))
                }
                events += dayEvents.sorted { $0.time < $1.time }
            }
            day = next
        }

        // Feed: events and quiet runs, newest first.
        var feed: [DiskFeedEntry] = []
        var run: [DiskDay] = []
        func flush() {
            run.sort { $0.day < $1.day }
            guard let firstDay = run.first, let lastDay = run.last else { return }
            let sum = run.compactMap(\.freeChange).reduce(0, +)
            let runEnd = calendar.date(byAdding: .day, value: 1, to: lastDay.day) ?? lastDay.day
            var note: String?
            if let a = folderSamples.first(where: { $0.date >= firstDay.day }),
               let b = folderSamples.last(where: { $0.date <= runEnd }), a.date < b.date,
               let c = compare(a, b, home: home) {
                note = c.headline(losing: sum <= 0).map { "mostly \($0)" }
            }
            feed.append(.quiet(from: firstDay.day, to: lastDay.day, days: run.count, freeChange: sum, note: note,
                               estimated: estimatedUntil.map { firstDay.day < $0 } ?? false))
            run = []
        }
        for d in days.reversed() {
            let dayEvents = events.filter { $0.day == d.day }
            if d.isEvent, !dayEvents.isEmpty {
                flush()
                feed += dayEvents.sorted { $0.time > $1.time }.map { .event($0) }
            } else if d.freeChange != nil {
                run.append(d)
            }
        }
        flush()

        // Whole period.
        var comparison: DiskComparison?
        if let a = folderSamples.last(where: { $0.date <= start }) ?? folderSamples.first(where: { $0.date >= start }),
           let b = folderSamples.last, a.date < b.date {
            comparison = compare(a, b, home: home)
        }
        let startFree = points.first?.free ?? last.free
        return DiskTimeline(period: period, start: start, end: max(now, last.date), points: points, days: days, events: events, feed: feed,
                            comparison: comparison, startFree: startFree, endFree: last.free, isPartial: periodStart < first.date,
                            estimatedUntil: estimatedUntil)
    }

    /// Consecutive real folder checks of the last day, newest first: what each check found
    /// changed since the one before ("Check folders" right after deleting shows what was freed).
    /// Checks a minute or two apart count as one.
    public static func recentChecks(_ samples: [DiskSample], home: String, now: Date = Date(),
                                    within: TimeInterval = 86_400, limit: Int = 4) -> [DiskComparison] {
        var checks: [DiskSample] = []
        for s in samples.filter({ $0.hasFolders && !$0.isEstimated }).sorted(by: { $0.date < $1.date }) {
            if let last = checks.last, s.date.timeIntervalSince(last.date) < 120 { checks[checks.count - 1] = s } else { checks.append(s) }
        }
        var out: [DiskComparison] = []
        for (a, b) in zip(checks, checks.dropFirst()).reversed() where now.timeIntervalSince(b.date) <= within {
            guard let c = compare(a, b, home: home), abs(c.freeLost) >= minDelta || !c.changes.isEmpty else { continue }
            out.append(c)
            if out.count == limit { break }
        }
        return out
    }

    static func eventTitle(change: Int64, comparison: DiskComparison?, cleanups: [OperationRecord]) -> String {
        if change > 0, !cleanups.isEmpty {
            let freed = cleanups.reduce(Int64(0)) { $0 + OperationHistory.freedBytes($1) }
            if freed * 2 >= change { return "Cleaned with CleanAnalog" }
        }
        if let name = comparison?.headline(losing: change < 0) {
            return change < 0 ? "\(name) grew" : "\(name) got smaller"
        }
        return change < 0 ? "Free space dropped" : "Free space came back"
    }
}
