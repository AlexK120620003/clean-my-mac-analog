import Foundation

/// On-disk cache of finished trees, one file per scanned root.
/// Lives in the app's Caches folder; losing it only means the next Space Map visit rescans.
public struct DiskTreeCache: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Caches/<bundle id>/DiskMap` on macOS.
    public static func standard(home: URL, bundleID: String = "dev.alex.CleanAnalog") -> DiskTreeCache {
        DiskTreeCache(directory: home.appendingPathComponent("Library/Caches/\(bundleID)/DiskMap", isDirectory: true))
    }

    public func fileURL(forRoot root: String) -> URL {
        let key = String(StableHash.fnv1a(DiskPath.normalize(root)), radix: 16)
        return directory.appendingPathComponent("tree-\(key).cadt")
    }

    public func load(root: String) -> DiskTree? {
        guard let data = try? Data(contentsOf: fileURL(forRoot: root)),
              let tree = try? DiskTreeCodec.decode(data),
              tree.rootPath == DiskPath.normalize(root)
        else { return nil }
        return tree
    }

    public func save(_ tree: DiskTree) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try DiskTreeCodec.encode(tree).write(to: fileURL(forRoot: tree.rootPath), options: .atomic)
    }
}

/// `DiskTreeService` on top of `DiskWalker`: streams progress, builds the flat tree, caches it
/// in memory and on disk. Platform specifics come in through `reader` and `walkOptions`.
public final class WalkingDiskTreeService: DiskTreeService, @unchecked Sendable {
    private let reader: DirectoryReader
    private let cache: DiskTreeCache?
    private let walkOptions: @Sendable (String) -> WalkOptions
    private let lock = NSLock()
    private var memory: [String: DiskTree] = [:]

    public init(reader: DirectoryReader, cache: DiskTreeCache?, walkOptions: @escaping @Sendable (String) -> WalkOptions) {
        self.reader = reader
        self.cache = cache
        self.walkOptions = walkOptions
    }

    public func cachedTree(root: URL) -> DiskTree? {
        let key = DiskPath.normalize(root.path)
        lock.lock()
        if let tree = memory[key] { lock.unlock(); return tree }
        lock.unlock()
        guard let tree = cache?.load(root: key) else { return nil }
        lock.lock(); memory[key] = tree; lock.unlock()
        return tree
    }

    public func store(_ tree: DiskTree) {
        lock.lock(); memory[tree.rootPath] = tree; lock.unlock()
        try? cache?.save(tree)
    }

    public func scan(root: URL) -> AsyncThrowingStream<DiskScanEvent, Error> {
        let rootPath = DiskPath.normalize(root.path)
        var options = walkOptions(rootPath)
        // The previous scan is the best guess for how much there is to walk.
        if options.expectedBytes == nil, let previous = cachedTree(root: root) {
            options.expectedBytes = previous.totalSize
        }
        let walker = DiskWalker(reader: reader, options: options)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let summary = try await walker.walk(rootPath, onProgress: { p in
                        continuation.yield(.progress(DiskScanProgress(
                            progress: ScanProgress(moduleID: .spaceMap, currentPath: p.currentPath, itemsFound: p.filesVisited,
                                                   bytesFound: p.bytesVisited, fraction: p.fraction),
                            finishedTopLevel: p.finishedTopLevel
                        )))
                    })
                    let tree = DiskTree(summary: summary)
                    self.store(tree)
                    continuation.yield(.finished(tree))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
