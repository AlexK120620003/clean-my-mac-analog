import Foundation

// Disk History: how free space on the startup disk changed over time, and which folders took it.
// The app records a cheap free-space sample every hour and, about once a day, the sizes of the
// big folders. Comparing two folder samples answers "what grew". Everything stays on this Mac.

/// One reading of the startup volume. Folder sizes are present only on folder samples.
public struct DiskSample: Codable, Sendable, Equatable {
    public var date: Date
    /// Free bytes as Finder counts "available", without purgeable space.
    public var free: Int64
    public var purgeable: Int64
    public var total: Int64
    /// Allocated bytes per absolute path (folders, packages and big files), nil for a
    /// free-space-only sample. Only entries above `FolderSizes.minBytes` are kept.
    public var folders: [String: Int64]?
    /// The roots the folder sizes cover ("/Users/alex", "/Applications"). A path is compared
    /// between two samples only when both cover it.
    public var roots: [String]?
    /// How the folder sizes were measured: "walk" (the daily check), "spaceMap" (a Space Map scan)
    /// or "fileDates" (reconstructed afterwards, see `DiskHistoryBackfill`).
    public var source: String?
    /// Reconstructed from file dates rather than measured at the time.
    public var estimated: Bool?

    public init(date: Date, free: Int64, purgeable: Int64, total: Int64,
                folders: [String: Int64]? = nil, roots: [String]? = nil, source: String? = nil, estimated: Bool? = nil) {
        self.date = date
        self.free = free
        self.purgeable = purgeable
        self.total = total
        self.folders = folders
        self.roots = roots
        self.source = source
        self.estimated = estimated
    }

    public var isEstimated: Bool { estimated == true }

    public var hasFolders: Bool { folders != nil && !(roots ?? []).isEmpty }

    public init(volume: VolumeUsage, date: Date = Date()) {
        self.init(date: date, free: volume.availableBytes, purgeable: volume.purgeableBytes, total: volume.totalBytes)
    }
}

// MARK: - Store

public protocol DiskHistoryStore: Sendable {
    func load() -> [DiskSample]
    func append(_ sample: DiskSample)
    /// Rewrites the whole history (after pruning).
    func replaceAll(_ samples: [DiskSample])
}

/// JSON Lines file, one sample per line, oldest first. A damaged line is skipped, never fatal.
public final class JSONLDiskHistoryStore: DiskHistoryStore, @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/CleanAnalog/disk-history.jsonl")
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public func load() -> [DiskSample] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(DiskSample.self, from: Data($0)) }
            .sorted { $0.date < $1.date }
    }

    public func append(_ sample: DiskSample) {
        lock.lock(); defer { lock.unlock() }
        guard var line = try? Self.encoder().encode(sample) else { return }
        line.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: fileURL.path) {
            try? line.write(to: fileURL, options: .atomic)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    public func replaceAll(_ samples: [DiskSample]) {
        lock.lock(); defer { lock.unlock() }
        let encoder = Self.encoder()
        var data = Data()
        for sample in samples {
            guard let line = try? encoder.encode(sample) else { continue }
            data.append(line)
            data.append(0x0A)
        }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

public final class InMemoryDiskHistoryStore: DiskHistoryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [DiskSample]

    public init(samples: [DiskSample] = []) {
        self.samples = samples.sorted { $0.date < $1.date }
    }

    public func load() -> [DiskSample] {
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    public func append(_ sample: DiskSample) {
        lock.lock(); defer { lock.unlock() }
        samples.append(sample)
        samples.sort { $0.date < $1.date }
    }

    public func replaceAll(_ newSamples: [DiskSample]) {
        lock.lock(); defer { lock.unlock() }
        samples = newSamples.sorted { $0.date < $1.date }
    }
}

// MARK: - Recording policy

/// When to record what. Pure, so the app's timer and the tests agree.
public enum DiskHistoryPolicy {
    /// A free-space sample at most this often.
    public static let freeInterval: TimeInterval = 3600
    /// The routine folder check, about once a day, only on power adapter.
    public static let folderInterval: TimeInterval = 20 * 3600
    /// Free space fell this much since the last folder check: check folders again soon, to
    /// catch what grew while it is still fresh.
    public static let dropTrigger: Int64 = 2_000_000_000
    /// A drop this big is worth a check even on battery.
    public static let bigDropTrigger: Int64 = 5_000_000_000
    /// Never two folder checks closer than this.
    public static let minFolderGap: TimeInterval = 3600

    public static func needsFreeSample(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= freeInterval - 60
    }

    /// - Parameters:
    ///   - lastFolder: the latest sample with folder sizes.
    ///   - freeNow: free bytes right now.
    ///   - onBattery: true when running on battery (or in Low Power Mode).
    public static func needsFolderCheck(lastFolder: DiskSample?, freeNow: Int64, onBattery: Bool, now: Date) -> Bool {
        guard let lastFolder else { return !onBattery }
        let age = now.timeIntervalSince(lastFolder.date)
        guard age >= minFolderGap else { return false }
        let drop = lastFolder.free - freeNow
        if drop >= bigDropTrigger { return true }
        if onBattery { return false }
        return age >= folderInterval || drop >= dropTrigger
    }

    /// Keeps the file small: everything from the last 14 days; older free-only samples one per
    /// day; folder samples daily for 120 days, then one per week; nothing older than two years.
    public static func prune(_ samples: [DiskSample], now: Date, calendar: Calendar = .current) -> [DiskSample] {
        let recent = now.addingTimeInterval(-14 * 86_400)
        let folderDaily = now.addingTimeInterval(-120 * 86_400)
        let oldest = now.addingTimeInterval(-730 * 86_400)
        var keep: [DiskSample] = []
        var lastFreeDay: [Date: Int] = [:]
        var lastFolderDay: [Date: Int] = [:]
        var lastFolderWeek: [String: Int] = [:]
        for sample in samples.sorted(by: { $0.date < $1.date }) where sample.date >= oldest {
            if sample.date >= recent {
                keep.append(sample)
                continue
            }
            let day = calendar.startOfDay(for: sample.date)
            if sample.hasFolders {
                if sample.date >= folderDaily {
                    if let i = lastFolderDay[day] { keep[i] = sample } else { lastFolderDay[day] = keep.count; keep.append(sample) }
                } else {
                    let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: sample.date)
                    let week = "\(c.yearForWeekOfYear ?? 0)-\(c.weekOfYear ?? 0)"
                    if let i = lastFolderWeek[week] { keep[i] = sample } else { lastFolderWeek[week] = keep.count; keep.append(sample) }
                }
            } else {
                // A folder sample of the same day already carries a free reading.
                if lastFolderDay[day] != nil { continue }
                if let i = lastFreeDay[day] { keep[i] = sample } else { lastFreeDay[day] = keep.count; keep.append(sample) }
            }
        }
        return keep.sorted { $0.date < $1.date }
    }
}

// MARK: - Folder sizes from a tree

public enum FolderSizes {
    /// Entries smaller than this are not stored: they cannot explain a noticeable change.
    public static let minBytes: Int64 = 100_000_000
    public static let maxDepth = 8

    /// Sizes of every folder, package and big file in the tree down to `maxDepth` below its root
    /// that is at least `minBytes`, by absolute path. The root itself is included.
    public static func collect(_ tree: DiskTree, minBytes: Int64 = minBytes, maxDepth: Int = maxDepth) -> [String: Int64] {
        var out: [String: Int64] = [:]
        guard !tree.nodes.isEmpty else { return out }
        out[tree.rootPath] = tree.totalSize
        var stack: [(DiskTree.Index, String, Int)] = [(0, tree.rootPath, 0)]
        while let (index, path, depth) = stack.popLast() {
            guard depth < maxDepth else { continue }
            let node = tree[index]
            guard node.childCount > 0 else { continue }
            let start = Int(node.firstChild)
            for child in start..<start + Int(node.childCount) {
                let c = tree[child]
                guard c.size >= minBytes else { continue }
                switch c.kind {
                case .smallFiles, .removed, .noAccess: continue
                default: break
                }
                let childPath = DiskPath.join(path, c.name)
                out[childPath] = c.size
                if c.kind == .directory { stack.append((child, childPath, depth + 1)) }
            }
        }
        return out
    }

    /// Folder sample from several trees (home, /Applications, /Library). Trees nested in another
    /// one are skipped: the outer tree already has their sizes.
    public static func sample(trees: [DiskTree], volume: VolumeUsage, date: Date = Date(), source: String) -> DiskSample {
        let sorted = trees.sorted { $0.rootPath.count < $1.rootPath.count }
        var roots: [String] = []
        var folders: [String: Int64] = [:]
        for tree in sorted where !roots.contains(where: { DiskPath.isInside(tree.rootPath, $0) }) {
            roots.append(tree.rootPath)
            folders.merge(collect(tree)) { a, _ in a }
        }
        return DiskSample(date: date, free: volume.availableBytes, purgeable: volume.purgeableBytes,
                          total: volume.totalBytes, folders: folders, roots: roots, source: source)
    }

    /// Roots the daily check walks: the home folder plus the shared app and library folders.
    public static func defaultRoots(home: String) -> [String] {
        [home, "/Applications", "/Library"]
    }
}

// MARK: - Names

/// Friendly names for well-known folders ("CoreSimulator" -> "iOS simulators").
public enum DiskHistoryNames {
    private static let known: [String: String] = [
        "com.docker.docker": "Docker",
        "Docker.raw": "Docker disk image",
        "CoreSimulator": "iOS simulators",
        "DerivedData": "Xcode DerivedData",
        "iOS DeviceSupport": "iOS device support",
        "MobileSync": "iPhone and iPad backups",
        "Caches": "Caches",
        "Containers": "App containers",
        "Group Containers": "Shared app data",
        "Application Support": "Application Support",
        "Mobile Documents": "iCloud Drive",
        "CloudStorage": "Cloud drives",
        ".Trash": "Trash",
        "node_modules": "node_modules",
        ".ollama": "Ollama models",
        "huggingface": "Hugging Face models",
        ".npm": "npm cache",
        ".gradle": "Gradle cache",
        ".cargo": "Cargo",
        "Mail": "Mail",
        "Messages": "Messages",
        "claudevm.bundle": "Claude virtual machine",
        ".build": "Swift build folder",
        ".claude": "Claude Code",
        "worktrees": "Git worktrees",
    ]

    /// Folders whose insides are machine-made (device ids, image internals): a change is
    /// reported on the folder above them, not split across dozens of look-alike subfolders.
    private static let opaque: Set<String> = [
        "Data", "data", "vms", "Devices", "Symbols", "private", "var", "usr", "System", "Volumes", "Images",
        "Contents", "Resources", "default", "files", "storage", "tmp", "Frameworks", "lib", "objects", "blobs",
        "arm64e", "arm64", "x86_64",
    ]

    /// False for folders not worth naming on their own (see `opaque`, UUIDs, numbers).
    public static func isMeaningful(_ path: String) -> Bool {
        let last = (path as NSString).lastPathComponent
        if known[last] != nil { return true }
        if opaque.contains(last) || (!last.isEmpty && last.allSatisfy(\.isNumber)) { return false }
        // Hash-named cache entries ("670c1461c29885f9aa22…").
        if last.prefix(while: \.isHexDigit).count >= 20 { return false }
        return !(last.count == 36 && last.filter { $0 == "-" }.count == 4)
    }

    /// Folder names that say nothing on their own ("Data", "vms", "0"): the name comes from the
    /// nearest parent that does.
    private static let generic: Set<String> = [
        "Data", "data", "vms", "default", "Default", "files", "Files", "storage", "Storage", "Library",
        "Support", "Documents", "tmp", "Contents", "Resources", "Volumes", "Images", "Devices", "Backup",
        "private", "var", "Symbols", "System", "usr", "lib",
    ]

    public static func name(for path: String, home: String) -> String {
        if path == home { return "Home folder" }
        if path == "/" { return "Startup disk" }
        var current = path
        var last = (current as NSString).lastPathComponent
        while isGeneric(last), known[last] == nil {
            let parent = (current as NSString).deletingLastPathComponent
            guard parent != current, parent != "/", parent != home else { break }
            current = parent
            last = (current as NSString).lastPathComponent
        }
        if let known = known[last] { return known }
        for ext in [".app", ".photoslibrary", ".musiclibrary", ".bundle"] where last.hasSuffix(ext) {
            return String(last.dropLast(ext.count))
        }
        let parts = last.split(separator: ".")
        if parts.count >= 3, ["com", "org", "io", "net", "dev"].contains(String(parts[0])) {
            // "com.apple.Safari" -> "Safari"; "com.spotify.client" -> "Spotify".
            let tail = String(parts[parts.count - 1])
            let pick = ["client", "app", "helper", "desktop", "mac", "macos"].contains(tail.lowercased()) ? String(parts[parts.count - 2]) : tail
            return pick.prefix(1).uppercased() + pick.dropFirst()
        }
        return last
    }

    private static func isGeneric(_ name: String) -> Bool {
        if generic.contains(name) { return true }
        if !name.isEmpty, name.allSatisfy(\.isNumber) { return true }
        // UUID folders (simulator devices, containers).
        return name.count == 36 && name.filter { $0 == "-" }.count == 4
    }
}
