import Foundation

/// What a walked node is. Stored in `DiskTree` and in the cache file, so raw values are stable.
public enum DiskNodeKind: UInt8, Sendable, Hashable {
    case directory = 0
    case file = 1
    /// A bundle directory (.app, .pvm, .photoslibrary...) shown as one block.
    case package = 2
    /// "N smaller files": files under the keep threshold, merged into one block per folder.
    case smallFiles = 3
    /// Directory we could not read (no permission). Drawn hatched, never shown as empty.
    case noAccess = 4
    /// Removed from disk after the scan (Space Map basket). Size 0, hidden by the UI.
    case removed = 5
}

/// Settings for one walk.
public struct WalkOptions: Sendable {
    /// Do not enter directories on another device (other volumes, network mounts).
    public var stayOnDevice: Bool
    /// Extra devices that count as "the same volume". On macOS the System and Data volumes
    /// are joined by firmlinks, so a walk from "/" allows both and excludes /System/Volumes.
    public var allowedDevices: Set<Int64>
    /// Absolute paths never entered (whole-component prefix match).
    public var excludedPaths: [String]
    /// Treat bundle directories as single items (Large Files lists "Windows 11.pvm", not its parts).
    public var packagesAsFiles: Bool
    /// Skip directories whose name starts with "." (Large Files: ~/.npm and friends are junk territory).
    public var skipHiddenDirectories: Bool
    /// Files at least this big become their own node in the tree; smaller ones are merged
    /// into one "smaller files" node per folder. Keeps the tree for millions of files small.
    public var keepFilesAbove: Int64
    /// Directories up to this depth are read in parallel.
    public var parallelDepth: Int
    /// Expected total, if known (previous scan, volume used bytes). Enables a determinate progress bar.
    public var expectedBytes: Int64?
    /// Directory names never entered anywhere (Duplicates skips `node_modules` and friends).
    public var excludedDirectoryNames: Set<String> = []
    /// Also call `onFile` for files inside bundles (Disk History looks at when every file appeared).
    public var reportFilesInsidePackages = false

    public init(
        stayOnDevice: Bool = true,
        allowedDevices: Set<Int64> = [],
        excludedPaths: [String] = [],
        packagesAsFiles: Bool = false,
        skipHiddenDirectories: Bool = false,
        keepFilesAbove: Int64 = 512 * 1024,
        parallelDepth: Int = 3,
        expectedBytes: Int64? = nil
    ) {
        self.stayOnDevice = stayOnDevice
        self.allowedDevices = allowedDevices
        self.excludedPaths = excludedPaths
        self.packagesAsFiles = packagesAsFiles
        self.skipHiddenDirectories = skipHiddenDirectories
        self.keepFilesAbove = keepFilesAbove
        self.parallelDepth = parallelDepth
        self.expectedBytes = expectedBytes
    }
}

/// A file seen by the walker, passed to the `onFile` callback (Large Files, Duplicates).
public struct WalkedFile: Sendable {
    public let parentPath: String
    public let entry: DiskEntry
    /// Bytes this file adds to the total: 0 for the second and later links of a hard-linked file.
    public let countedSize: Int64
    /// True when this "file" is a whole bundle directory (only with `packagesAsFiles`).
    public let isPackage: Bool
    /// For packages: the newest modification date found inside.
    public let packageModified: Date?

    public var path: String { DiskPath.join(parentPath, entry.name) }
    public var url: URL { URL(fileURLWithPath: path, isDirectory: isPackage) }
    public var modified: Date? { isPackage ? packageModified ?? entry.modified : entry.modified }
}

/// Condensed result of a walk: directories, big files, one merged node for small files per folder.
public struct WalkedNode: Sendable {
    public var name: String
    public var kind: DiskNodeKind
    public var size: Int64
    /// Number of files inside (recursive). 1 for a file, N for a "smaller files" node.
    public var itemCount: Int
    public var modified: Date?
    public var children: [WalkedNode]

    public init(name: String, kind: DiskNodeKind, size: Int64, itemCount: Int, modified: Date?, children: [WalkedNode] = []) {
        self.name = name
        self.kind = kind
        self.size = size
        self.itemCount = itemCount
        self.modified = modified
        self.children = children
    }
}

/// Live counters while walking.
public struct WalkProgress: Sendable {
    public let currentPath: String
    public let filesVisited: Int
    public let bytesVisited: Int64
    public let fraction: Double?
    /// Children of the root that are already complete, for the progressive map.
    public let finishedTopLevel: [WalkedNode]
}

public struct WalkSummary: Sendable {
    public let root: WalkedNode
    public let rootPath: String
    /// Directories that could not be read (missing Full Disk Access or root-only).
    public let inaccessible: [String]
    public let filesVisited: Int
    public let startedAt: Date
    public let finishedAt: Date
}

/// Recursive, parallel directory walker. Shared by Space Map, Large Files and (later) Duplicates.
///
/// Rules (PLAN.md 2.2): never follows symlinks, does not leave the volume (firmlinks handled by
/// `allowedDevices` + `excludedPaths`), counts hard-linked files once (device + inode), never
/// enters a directory twice, reports unreadable folders instead of treating them as empty.
public struct DiskWalker: Sendable {
    public let reader: DirectoryReader
    public let options: WalkOptions

    public init(reader: DirectoryReader, options: WalkOptions = WalkOptions()) {
        self.reader = reader
        self.options = options
    }

    /// Walks `rootPath`. Cancellable through the surrounding task.
    /// - Parameters:
    ///   - onFile: called for every regular file (and for every package when `packagesAsFiles`), from many threads.
    ///   - onProgress: throttled to about 10 calls per second, from many threads.
    public func walk(
        _ rootPath: String,
        onFile: (@Sendable (WalkedFile) -> Void)? = nil,
        onProgress: (@Sendable (WalkProgress) -> Void)? = nil
    ) async throws -> WalkSummary {
        let started = Date()
        let root = DiskPath.normalize(rootPath)
        let rootEntry = try reader.entry(atPath: root)
        var allowed = options.allowedDevices
        allowed.insert(rootEntry.device)
        let context = WalkContext(
            allowedDevices: allowed,
            options: options,
            onFile: onFile,
            onProgress: onProgress
        )
        let name = root == "/" ? "/" : (root as NSString).lastPathComponent
        let node: WalkedNode
        switch rootEntry.kind {
        case .directory:
            node = try await walkDirectory(path: root, name: name, entry: rootEntry, depth: 0, insidePackage: false, context: context)
        default:
            // Walking a single file: report it as a tree of one.
            let size = rootEntry.allocatedSize
            onFile?(WalkedFile(parentPath: (root as NSString).deletingLastPathComponent, entry: rootEntry,
                               countedSize: size, isPackage: false, packageModified: nil))
            node = WalkedNode(name: name, kind: .file, size: size, itemCount: 1, modified: rootEntry.modified)
        }
        context.reportFinal(path: root)
        return WalkSummary(
            root: node,
            rootPath: root,
            inaccessible: context.inaccessibleSorted(),
            filesVisited: context.filesVisited,
            startedAt: started,
            finishedAt: Date()
        )
    }

    // MARK: Recursion

    private func walkDirectory(
        path: String,
        name: String,
        entry: DiskEntry,
        depth: Int,
        insidePackage: Bool,
        context: WalkContext
    ) async throws -> WalkedNode {
        try Task.checkCancellation()
        let children: [DiskEntry]
        do {
            children = try reader.entries(inDirectory: path)
        } catch FileSystemError.permissionDenied {
            context.markInaccessible(path)
            return WalkedNode(name: name, kind: .noAccess, size: 0, itemCount: 0, modified: entry.modified)
        } catch {
            // Vanished or unreadable for another reason: count it as empty, keep walking.
            return WalkedNode(name: name, kind: .directory, size: 0, itemCount: 0, modified: entry.modified)
        }

        var nodes: [WalkedNode] = []
        var smallSize: Int64 = 0
        var smallCount = 0
        // Newest modification inside (files and subfolders), not the folder's own mtime:
        // for a bundle that is the date that matters.
        var newest: Date?
        var filesHere = 0
        var bytesHere: Int64 = 0
        var subdirs: [(path: String, entry: DiskEntry, isPackage: Bool)] = []

        for child in children {
            switch child.kind {
            case .directory:
                let childPath = DiskPath.join(path, child.name)
                guard context.shouldEnter(child, path: childPath) else { continue }
                let isPackage = options.packagesAsFiles && !insidePackage && PackageKinds.isPackage(child.name)
                subdirs.append((childPath, child, isPackage))
            case .file, .symlink, .other:
                let counted = child.kind == .file ? context.countedSize(of: child) : child.allocatedSize
                filesHere += 1
                bytesHere += counted
                if let m = child.modified, newest.map({ m > $0 }) ?? true { newest = m }
                if child.kind == .file, !insidePackage || options.reportFilesInsidePackages {
                    context.onFile?(WalkedFile(parentPath: path, entry: child, countedSize: counted, isPackage: false, packageModified: nil))
                }
                if child.kind == .file, counted >= options.keepFilesAbove, !insidePackage {
                    nodes.append(WalkedNode(name: child.name, kind: .file, size: counted, itemCount: 1, modified: child.modified))
                } else {
                    smallSize += counted
                    smallCount += 1
                }
            }
        }
        context.addVisited(files: filesHere, bytes: bytesHere, path: path)
        if depth == 0 {
            // Root-level files are final right away; show them on the progressive map.
            context.addFinishedTopLevel(nodes)
        }

        let subNodes: [WalkedNode]
        if depth < options.parallelDepth, subdirs.count > 1 {
            subNodes = try await withThrowingTaskGroup(of: WalkedNode.self) { group in
                for sub in subdirs {
                    group.addTask {
                        try await walkChild(sub.path, sub.entry, sub.isPackage, depth: depth, insidePackage: insidePackage, context: context)
                    }
                }
                var out: [WalkedNode] = []
                out.reserveCapacity(subdirs.count)
                for try await node in group { out.append(node) }
                return out
            }
        } else {
            var out: [WalkedNode] = []
            out.reserveCapacity(subdirs.count)
            for sub in subdirs {
                out.append(try await walkChild(sub.path, sub.entry, sub.isPackage, depth: depth, insidePackage: insidePackage, context: context))
            }
            subNodes = out
        }

        var size = bytesHere
        var count = filesHere
        for sub in subNodes {
            size += sub.size
            count += sub.itemCount
            if let m = sub.modified, newest.map({ m > $0 }) ?? true { newest = m }
        }
        if !insidePackage {
            nodes.append(contentsOf: subNodes)
            if smallCount > 0 {
                nodes.append(WalkedNode(name: DiskTree.smallFilesName, kind: .smallFiles, size: smallSize, itemCount: smallCount, modified: nil))
            }
        }
        return WalkedNode(name: name, kind: .directory, size: size, itemCount: count, modified: newest ?? entry.modified, children: nodes)
    }

    private func walkChild(
        _ path: String,
        _ entry: DiskEntry,
        _ isPackage: Bool,
        depth: Int,
        insidePackage: Bool,
        context: WalkContext
    ) async throws -> WalkedNode {
        var node = try await walkDirectory(
            path: path, name: entry.name, entry: entry, depth: depth + 1,
            insidePackage: insidePackage || isPackage, context: context
        )
        if isPackage, node.kind != .noAccess {
            node.kind = .package
            node.children = []
            let parent = (path as NSString).deletingLastPathComponent
            context.onFile?(WalkedFile(parentPath: parent, entry: entry, countedSize: node.size, isPackage: true, packageModified: node.modified))
        }
        if depth == 0 { context.addFinishedTopLevel([node]) }
        return node
    }
}

// MARK: - Shared walk state

/// Mutable state shared by all tasks of one walk. Guarded by a lock; work done under it is tiny.
final class WalkContext: @unchecked Sendable {
    private struct InodeKey: Hashable {
        let device: Int64
        let inode: UInt64
    }

    let allowedDevices: Set<Int64>
    let options: WalkOptions
    let onFile: (@Sendable (WalkedFile) -> Void)?
    let onProgress: (@Sendable (WalkProgress) -> Void)?

    private let lock = NSLock()
    private var seenFiles = Set<InodeKey>()
    private var seenDirectories = Set<InodeKey>()
    private var inaccessible: [String] = []
    private var finishedTop: [WalkedNode] = []
    private var files = 0
    private var bytes: Int64 = 0
    private var lastReport = ContinuousClock.now
    private let clock = ContinuousClock()
    private let excluded: [String]

    init(
        allowedDevices: Set<Int64>,
        options: WalkOptions,
        onFile: (@Sendable (WalkedFile) -> Void)?,
        onProgress: (@Sendable (WalkProgress) -> Void)?
    ) {
        self.allowedDevices = allowedDevices
        self.options = options
        self.onFile = onFile
        self.onProgress = onProgress
        self.excluded = options.excludedPaths.map(DiskPath.normalize)
    }

    var filesVisited: Int {
        lock.lock(); defer { lock.unlock() }
        return files
    }

    /// Volume, mount trigger, exclusion and loop checks for a subdirectory.
    func shouldEnter(_ entry: DiskEntry, path: String) -> Bool {
        if entry.isMountTrigger { return false }
        if options.skipHiddenDirectories, entry.name.hasPrefix(".") { return false }
        if options.excludedDirectoryNames.contains(entry.name) { return false }
        if options.stayOnDevice, !allowedDevices.contains(entry.device) { return false }
        if excluded.contains(where: { DiskPath.isInside(path, $0) }) { return false }
        lock.lock(); defer { lock.unlock() }
        return seenDirectories.insert(InodeKey(device: entry.device, inode: entry.inode)).inserted
    }

    /// Hard links: the first link seen carries the size, the others count 0 bytes.
    func countedSize(of entry: DiskEntry) -> Int64 {
        guard entry.linkCount > 1 else { return entry.allocatedSize }
        lock.lock(); defer { lock.unlock() }
        return seenFiles.insert(InodeKey(device: entry.device, inode: entry.inode)).inserted ? entry.allocatedSize : 0
    }

    func markInaccessible(_ path: String) {
        lock.lock(); defer { lock.unlock() }
        inaccessible.append(path)
    }

    func inaccessibleSorted() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return inaccessible.sorted()
    }

    func addFinishedTopLevel(_ nodes: [WalkedNode]) {
        guard !nodes.isEmpty else { return }
        lock.lock()
        // The progressive map only needs sizes; drop grandchildren to keep snapshots cheap.
        finishedTop.append(contentsOf: nodes.map { WalkedNode(name: $0.name, kind: $0.kind, size: $0.size, itemCount: $0.itemCount, modified: $0.modified) })
        lock.unlock()
    }

    func addVisited(files newFiles: Int, bytes newBytes: Int64, path: String) {
        guard let onProgress else {
            lock.lock(); files += newFiles; bytes += newBytes; lock.unlock()
            return
        }
        lock.lock()
        files += newFiles
        bytes += newBytes
        let now = clock.now
        guard now - lastReport >= .milliseconds(100) else { lock.unlock(); return }
        lastReport = now
        let snapshot = makeProgress(path: path)
        lock.unlock()
        onProgress(snapshot)
    }

    func reportFinal(path: String) {
        guard let onProgress else { return }
        lock.lock()
        let snapshot = makeProgress(path: path)
        lock.unlock()
        onProgress(snapshot)
    }

    /// Call with the lock held.
    private func makeProgress(path: String) -> WalkProgress {
        let fraction = options.expectedBytes.flatMap { $0 > 0 ? min(0.99, Double(bytes) / Double($0)) : nil }
        return WalkProgress(currentPath: path, filesVisited: files, bytesVisited: bytes, fraction: fraction, finishedTopLevel: finishedTop)
    }
}

// MARK: - Helpers

public enum DiskPath {
    public static func join(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/" + name : parent + "/" + name
    }

    public static func normalize(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Whole-component prefix match: "/a/b" is inside "/a", "/ab" is not.
    public static func isInside(_ path: String, _ root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }
}

/// Bundle extensions shown as one item. Finder treats these as packages too.
public enum PackageKinds {
    public static let extensions: Set<String> = [
        "app", "appex", "framework", "bundle", "plugin", "kext", "xpc",
        "pvm", "vmwarevm", "utm", "vbox",
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band",
        "xcarchive", "sparsebundle", "rtfd", "pages", "numbers", "key", "playground", "scriptd",
    ]

    public static func isPackage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return extensions.contains(name[name.index(after: dot)...].lowercased())
    }
}
