import Foundation

/// Splits the startup volume into the categories of the menu bar Disk panel ring. Folder sizes
/// come from the last Space Map scan (a full folder walk is far too slow for a live panel), the
/// rest from the volume's own capacity numbers, so the ring always adds up to the volume size.
public struct DiskBreakdown: Sendable, Equatable {
    public enum Role: String, Sendable, Equatable {
        /// A folder group measured by the Space Map scan.
        case category
        /// Used space no scan accounts for: macOS, other users, caches, everything else.
        case other
        /// Space macOS can free on its own (local snapshots and the like).
        case purgeable
        case free
    }

    public struct Slice: Sendable, Equatable, Identifiable {
        public var name: String
        public var bytes: Int64
        public var role: Role
        public var id: String { name }

        public init(name: String, bytes: Int64, role: Role) {
            self.name = name
            self.bytes = bytes
            self.role = role
        }
    }

    public var totalBytes: Int64
    /// Measured categories (largest first), then other, purgeable and free. Empty slices are dropped.
    public var slices: [Slice]
    /// When the folder sizes were measured; nil when there was no scan to use.
    public var measuredAt: Date?

    /// What Finder calls "available": free space plus what macOS can purge.
    public var availableBytes: Int64 {
        slices.filter { $0.role == .free || $0.role == .purgeable }.reduce(0) { $0 + $1.bytes }
    }

    /// Category name and the paths that make it up. Paths starting with "~" are in the home folder.
    public static let categories: [(name: String, paths: [String])] = [
        ("Applications", ["/Applications"]),
        ("Developer", ["~/Developer", "~/Library/Developer"]),
        ("Documents", ["~/Documents"]),
        ("Downloads", ["~/Downloads"]),
        ("Desktop", ["~/Desktop"]),
    ]

    /// - Parameters:
    ///   - volume: live capacity of the startup volume.
    ///   - trees: Space Map trees to read folder sizes from (startup disk and home scans); the
    ///     first tree that contains a path wins.
    ///   - home: the home folder path, to expand "~".
    public static func make(volume: VolumeUsage, trees: [DiskTree], home: String) -> DiskBreakdown {
        let free = max(0, volume.availableBytes)
        let purgeable = max(0, volume.purgeableBytes)
        let used = max(0, volume.totalBytes - free - purgeable)

        var measured: [Slice] = []
        for category in categories {
            var bytes: Int64 = 0
            for raw in category.paths {
                let path = raw.hasPrefix("~") ? home + raw.dropFirst() : raw
                for tree in trees {
                    if let index = tree.index(ofPath: path) {
                        bytes += tree[index].size
                        break
                    }
                }
            }
            if bytes > 0 { measured.append(Slice(name: category.name, bytes: bytes, role: .category)) }
        }
        // A stale scan can add up to more than is used now; scale it down rather than overflow the ring.
        let measuredTotal = measured.reduce(0) { $0 + $1.bytes }
        if measuredTotal > used, measuredTotal > 0 {
            let factor = Double(used) / Double(measuredTotal)
            measured = measured.map { Slice(name: $0.name, bytes: Int64(Double($0.bytes) * factor), role: .category) }
        }
        measured.sort { $0.bytes > $1.bytes }
        let other = max(0, used - measured.reduce(0) { $0 + $1.bytes })

        var slices = measured
        slices.append(Slice(name: measured.isEmpty ? "Used" : "System and other", bytes: other, role: .other))
        slices.append(Slice(name: "Purgeable", bytes: purgeable, role: .purgeable))
        slices.append(Slice(name: "Free", bytes: free, role: .free))
        let dates = trees.filter { tree in
            categories.contains { $0.paths.contains { raw in
                tree.index(ofPath: raw.hasPrefix("~") ? home + raw.dropFirst() : raw) != nil } }
        }.map(\.scannedAt)
        return DiskBreakdown(totalBytes: volume.totalBytes, slices: slices.filter { $0.bytes > 0 },
                             measuredAt: measured.isEmpty ? nil : dates.min())
    }
}
