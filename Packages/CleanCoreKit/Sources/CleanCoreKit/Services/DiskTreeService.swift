import Foundation

// WP2 service contracts: Space Map (DiskTreeService) and the shared pieces Large Files and
// Duplicates (WP7) use. Implementations: `WalkingDiskTreeService` (CleanCoreKit/DiskMap) with a
// reader from CleanMacKit (`MacDiskServices.live`) or the in-memory one in demo mode.

public struct DiskScanProgress: Sendable {
    public let progress: ScanProgress
    /// Children of the root already measured, so the map can fill in while scanning.
    public let finishedTopLevel: [WalkedNode]

    public init(progress: ScanProgress, finishedTopLevel: [WalkedNode]) {
        self.progress = progress
        self.finishedTopLevel = finishedTopLevel
    }
}

public enum DiskScanEvent: Sendable {
    case progress(DiskScanProgress)
    case finished(DiskTree)
}

public protocol DiskTreeService: Sendable {
    /// Walks `root` and streams progress, then the finished tree (which is also cached).
    func scan(root: URL) -> AsyncThrowingStream<DiskScanEvent, Error>
    /// Last finished tree for `root`, from memory or disk. nil when never scanned.
    func cachedTree(root: URL) -> DiskTree?
    /// Saves an updated tree (after items were removed from the map).
    func store(_ tree: DiskTree)
}

/// "When was this file last opened". On macOS: Spotlight's kMDItemLastUsedDate.
public protocol LastUsedDateProvider: Sendable {
    func lastUsedDate(for url: URL) -> Date?
}

public struct NoLastUsedDates: LastUsedDateProvider {
    public init() {}
    public func lastUsedDate(for url: URL) -> Date? { nil }
}

/// Everything WP2 registers in `AppEnvironment` (one line there).
public struct DiskServices: Sendable {
    /// Directory reader for walkers (Space Map, Large Files, Duplicates).
    public let reader: DirectoryReader
    public let tree: DiskTreeService
    public let lastUsed: LastUsedDateProvider
    /// Options for walking a given root: volume and firmlink handling differ per platform.
    public let walkOptions: @Sendable (_ root: String) -> WalkOptions

    public init(
        reader: DirectoryReader,
        tree: DiskTreeService,
        lastUsed: LastUsedDateProvider,
        walkOptions: @escaping @Sendable (_ root: String) -> WalkOptions
    ) {
        self.reader = reader
        self.tree = tree
        self.lastUsed = lastUsed
        self.walkOptions = walkOptions
    }

    /// Demo mode and tests: everything on top of a `FileSystem` (InMemoryFileSystem).
    public static func inMemory(_ fileSystem: FileSystem, cache: DiskTreeCache? = nil) -> DiskServices {
        let reader = FileSystemDirectoryReader(fileSystem: fileSystem)
        let options: @Sendable (String) -> WalkOptions = { _ in WalkOptions() }
        return DiskServices(
            reader: reader,
            tree: WalkingDiskTreeService(reader: reader, cache: cache, walkOptions: options),
            lastUsed: NoLastUsedDates(),
            walkOptions: options
        )
    }

    public func walker(root: String, adjust: (inout WalkOptions) -> Void = { _ in }) -> DiskWalker {
        var options = walkOptions(root)
        adjust(&options)
        return DiskWalker(reader: reader, options: options)
    }
}
