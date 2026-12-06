import Foundation

/// A file that is on the disk now and appeared after the backfill start.
public struct BornFile: Sendable, Equatable {
    public var path: String
    public var bytes: Int64
    public var created: Date

    public init(path: String, bytes: Int64, created: Date) {
        self.path = path
        self.bytes = bytes
        self.created = created
    }
}

/// Reconstructs the days before recording started from what is on the disk now: every file
/// knows when it appeared (its birth time). Going back in time, a file born later was not there
/// yet, so free space was higher by its size and its folders were smaller. Real cleanups from
/// the operation log are put back the same way.
///
/// What this cannot see: files deleted since (other than CleanAnalog cleanups) and files that
/// grew in place (disk images, databases). The result is marked estimated.
public enum DiskHistoryBackfill {
    /// How far back to reconstruct.
    public static let days = 14

    /// One estimated sample at the end of each day from `start` up to (not including) `until`.
    /// - Parameters:
    ///   - current: a folder sample measured now, by the same walk that collected `born`.
    ///   - born: files created after `start` that still exist, with their allocated size.
    ///   - cleanups: the operation log; real deletions after a day end are added back.
    public static func samples(current: DiskSample, born: [BornFile], cleanups: [OperationRecord], start: Date, until: Date,
                               calendar: Calendar = .current) -> [DiskSample] {
        guard let folders = current.folders else { return [] }
        // Each file's recorded ancestors (folders over 100 MB, and the file itself if it is that big).
        func ancestors(of path: String) -> [String] {
            var out: [String] = []
            var p = path
            while true {
                if folders[p] != nil { out.append(p) }
                let parent = (p as NSString).deletingLastPathComponent
                if parent == p || p == "/" { break }
                p = parent
            }
            return out
        }
        let files = born.filter { $0.created >= start && $0.bytes > 0 }.map { (file: $0, keys: ancestors(of: $0.path)) }
        let removals: [(date: Date, bytes: Int64, keys: [String])] = cleanups
            .filter { !$0.dryRun && $0.mode == .delete && $0.succeededCount > 0 && $0.date >= start }
            .map { record in
                (record.date, OperationHistory.freedBytes(record), ancestors(of: commonFolder(record.paths)))
            }
            .filter { $0.1 > 0 }

        var out: [DiskSample] = []
        var day = calendar.startOfDay(for: start)
        while true {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            let boundary = next.addingTimeInterval(-1)
            if boundary >= until { break }
            if boundary >= start {
                var sizes = folders
                var free = current.free
                for (file, keys) in files where file.created > boundary {
                    free += file.bytes
                    for k in keys { sizes[k, default: 0] -= file.bytes }
                }
                for removal in removals where removal.date > boundary {
                    free -= removal.bytes
                    for k in removal.keys { sizes[k, default: 0] += removal.bytes }
                }
                out.append(DiskSample(date: boundary, free: free, purgeable: current.purgeable, total: current.total,
                                      folders: sizes.filter { $0.value > 0 }, roots: current.roots, source: "fileDates", estimated: true))
            }
            day = next
        }
        return out
    }

    /// The deepest folder that holds every path ("~" paths stay as they are and match nothing).
    static func commonFolder(_ paths: [String]) -> String {
        let parts = paths.map { ($0 as NSString).deletingLastPathComponent.split(separator: "/", omittingEmptySubsequences: true) }
        guard var common = parts.first else { return "/" }
        for p in parts.dropFirst() {
            var i = 0
            while i < common.count, i < p.count, common[i] == p[i] { i += 1 }
            common = Array(common.prefix(i))
        }
        return "/" + common.joined(separator: "/")
    }
}
