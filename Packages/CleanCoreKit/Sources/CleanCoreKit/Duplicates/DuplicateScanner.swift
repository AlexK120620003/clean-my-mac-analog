import Foundation

/// Where and what the Duplicates and Similar Photos scans look at.
public struct DuplicateScanOptions: Sendable {
    /// Folder to scan. Defaults to the home folder; may be any folder inside it.
    public var root: String
    /// Smaller files are ignored: thousands of tiny identical files free nothing worth the noise.
    public var minimumSize: Int64
    /// Settings > Exclusions ("~/..." allowed).
    public var exclusions: [String]

    public init(root: String, minimumSize: Int64 = 100_000, exclusions: [String] = []) {
        self.root = root
        self.minimumSize = minimumSize
        self.exclusions = exclusions
    }
}

public struct DuplicateScanProgress: Sendable {
    public enum Stage: Sendable, Equatable {
        case walking
        case comparing
        case hashing
    }

    public let stage: Stage
    public let currentPath: String
    /// Files seen by the walk.
    public let filesSeen: Int
    public let fraction: Double?
    public let detail: String
}

public struct DuplicateScanResult: Sendable {
    public let root: String
    public let groups: [DuplicateGroup]
    /// Folders the walk could not enter (no Full Disk Access).
    public let inaccessible: [String]
    public let unreadable: [String]
    public let filesSeen: Int
    public let startedAt: Date
    public let finishedAt: Date

    public var wastedBytes: Int64 { groups.reduce(0) { $0 + $1.wastedBytes } }
}

public enum DuplicateScanEvent: Sendable {
    case progress(DuplicateScanProgress)
    case finished(DuplicateScanResult)
}

/// Walks a folder with the shared WP2 walker, then runs `DuplicateFinder` on what it found.
/// Skips ~/Library, the Trash, hidden folders, bundles (.app, .photoslibrary...) as a whole and
/// dependency folders such as node_modules: removing a copy there breaks things.
public struct DuplicateScanner: Sendable {
    public let disk: DiskServices
    public let reader: FileContentReader
    public let home: String

    /// Never entered: packages managers' and build folders, full of identical files on purpose.
    public static let excludedDirectoryNames: Set<String> = [
        "node_modules", "bower_components", "Pods", "Carthage", "DerivedData", "site-packages",
        "venv", "__pycache__", "vendor",
    ]

    public init(disk: DiskServices, reader: FileContentReader, home: String) {
        self.disk = disk
        self.reader = reader
        self.home = DiskPath.normalize(home)
    }

    /// Walk options shared with the Similar Photos scan.
    func walker(for options: DuplicateScanOptions) -> DiskWalker {
        let home = self.home
        let root = DiskPath.normalize(options.root)
        return disk.walker(root: root) { o in
            o.packagesAsFiles = true
            o.skipHiddenDirectories = true
            o.keepFilesAbove = .max
            o.excludedDirectoryNames = Self.excludedDirectoryNames
            o.excludedPaths += LargeFilesScanner.excludedFolders(home: home).filter { !DiskPath.isInside(root, $0) }
                + options.exclusions.map { LargeFilesScanner.expandTilde($0, home: home) }
        }
    }

    public func scan(options: DuplicateScanOptions) -> AsyncThrowingStream<DuplicateScanEvent, Error> {
        let walker = walker(for: options)
        let root = DiskPath.normalize(options.root)
        let minimum = max(1, options.minimumSize)
        let finder = DuplicateFinder(reader: reader)
        let detector = CodeProjectDetector(reader: disk.reader, stopAt: home)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let started = Date()
                    let found = CandidateList()
                    let summary = try await walker.walk(root, onFile: { file in
                        guard !file.isPackage, file.countedSize >= minimum,
                              !LargeFilesScanner.isInsidePackageOrBlocked(file.path) else { return }
                        found.append(DuplicateCandidate(path: file.path, allocatedSize: file.entry.allocatedSize,
                                                        modified: file.entry.modified, device: file.entry.device,
                                                        inode: file.entry.inode))
                    }, onProgress: { p in
                        continuation.yield(.progress(DuplicateScanProgress(
                            stage: .walking, currentPath: p.currentPath, filesSeen: p.filesVisited, fraction: nil,
                            detail: "\(CountFormat.items(found.count)) to compare"
                        )))
                    })
                    let candidates = found.all
                    continuation.yield(.progress(DuplicateScanProgress(
                        stage: .comparing, currentPath: root, filesSeen: summary.filesVisited, fraction: nil,
                        detail: "Comparing sizes of \(CountFormat.items(candidates.count))"
                    )))
                    let result = try await finder.find(candidates) { p in
                        continuation.yield(.progress(DuplicateScanProgress(
                            stage: .hashing, currentPath: p.currentPath, filesSeen: summary.filesVisited,
                            fraction: p.fraction,
                            detail: p.stage == .partial
                                ? "Checking \(p.filesDone) of \(p.filesTotal) same-size files"
                                : "Comparing contents, \(p.filesDone) of \(p.filesTotal) files"
                        )))
                    }
                    try Task.checkCancellation()
                    let groups = result.groups.map { group in
                        var g = group
                        g.files = g.files.map { file in
                            var f = file
                            f.inCodeProject = detector.isInCodeProject(file.path)
                            return f
                        }
                        return g
                    }
                    continuation.yield(.finished(DuplicateScanResult(
                        root: root, groups: groups, inaccessible: summary.inaccessible, unreadable: result.unreadable,
                        filesSeen: summary.filesVisited, startedAt: started, finishedAt: Date()
                    )))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// "Is this file inside a project folder": a parent folder up to home holds a version control
/// folder (`.git`, `.hg`, `.svn`) or is a PostgreSQL data folder (`PG_VERSION`). Files there are
/// part of something bigger; removing one copy can break a build or a database.
final class CodeProjectDetector: @unchecked Sendable {
    static let markers = [".git", ".hg", ".svn", "PG_VERSION"]
    private let reader: DirectoryReader
    private let stopAt: String
    private let lock = NSLock()
    private var cache: [String: Bool] = [:]

    init(reader: DirectoryReader, stopAt: String) {
        self.reader = reader
        self.stopAt = DiskPath.normalize(stopAt)
    }

    func isInCodeProject(_ filePath: String) -> Bool {
        isProjectFolder((filePath as NSString).deletingLastPathComponent)
    }

    private func isProjectFolder(_ folder: String) -> Bool {
        guard folder.count > 1, folder != stopAt, DiskPath.isInside(folder, stopAt) else { return false }
        lock.lock()
        if let known = cache[folder] { lock.unlock(); return known }
        lock.unlock()
        let here = Self.markers.contains { (try? reader.entry(atPath: DiskPath.join(folder, $0))) != nil }
        let answer = here || isProjectFolder((folder as NSString).deletingLastPathComponent)
        lock.lock(); cache[folder] = answer; lock.unlock()
        return answer
    }
}

/// Thread-safe collector for the walker's callback.
final class CandidateList: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DuplicateCandidate] = []

    func append(_ c: DuplicateCandidate) { lock.lock(); items.append(c); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
    var all: [DuplicateCandidate] { lock.lock(); defer { lock.unlock() }; return items }
}
