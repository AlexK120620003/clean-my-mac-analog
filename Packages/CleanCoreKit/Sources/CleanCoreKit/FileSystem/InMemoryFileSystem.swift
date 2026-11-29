import Foundation

/// Fake file system for tests, previews and the CLI demo mode.
/// Paths are absolute POSIX strings. Thread-safe via a lock.
public final class InMemoryFileSystem: FileSystem, FileOperations, @unchecked Sendable {
    public struct Node: Sendable {
        public var isDirectory: Bool
        public var isSymlink: Bool
        public var size: Int64
        public var modified: Date
        public var readable: Bool
    }

    public let homeDirectory: URL
    private var nodes: [String: Node] = [:]
    private var freeSpace: Int64
    private(set) public var trashed: [String] = []
    private(set) public var deleted: [String] = []
    private let lock = NSLock()

    public init(home: String = "/Users/test", freeSpace: Int64 = 100_000_000_000) {
        self.homeDirectory = URL(fileURLWithPath: home, isDirectory: true)
        self.freeSpace = freeSpace
        addDirectory("/")
        addDirectory(home)
    }

    // MARK: Building

    /// Adds a directory and all missing parents.
    public func addDirectory(_ path: String, modified: Date = Date(), readable: Bool = true) {
        let path = normalize(path)
        lock.lock(); defer { lock.unlock() }
        insertParents(of: path)
        nodes[path] = Node(isDirectory: true, isSymlink: false, size: 0, modified: modified, readable: readable)
    }

    /// Adds a file and all missing parent directories.
    public func addFile(_ path: String, size: Int64, modified: Date = Date()) {
        let path = normalize(path)
        lock.lock(); defer { lock.unlock() }
        insertParents(of: path)
        nodes[path] = Node(isDirectory: false, isSymlink: false, size: size, modified: modified, readable: true)
    }

    public func addSymlink(_ path: String) {
        let path = normalize(path)
        lock.lock(); defer { lock.unlock() }
        insertParents(of: path)
        nodes[path] = Node(isDirectory: false, isSymlink: true, size: 0, modified: Date(), readable: true)
    }

    // MARK: FileSystem

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        let path = normalize(url.path)
        lock.lock(); defer { lock.unlock() }
        guard let node = nodes[path] else { throw FileSystemError.notFound(path) }
        guard node.isDirectory else { throw FileSystemError.notADirectory(path) }
        guard node.readable else { throw FileSystemError.permissionDenied(path) }
        let prefix = path == "/" ? "/" : path + "/"
        return nodes.keys
            .filter { $0.hasPrefix(prefix) && $0 != path && !$0.dropFirst(prefix.count).contains("/") }
            .sorted()
            .map { URL(fileURLWithPath: $0, isDirectory: nodes[$0]?.isDirectory ?? false) }
    }

    public func info(at url: URL) throws -> FileInfo {
        let path = normalize(url.path)
        lock.lock(); defer { lock.unlock() }
        guard let node = nodes[path] else { throw FileSystemError.notFound(path) }
        return FileInfo(url: url, isDirectory: node.isDirectory, isSymlink: node.isSymlink, allocatedSize: node.size, modified: node.modified)
    }

    // MARK: FileOperations

    public func trashItem(at url: URL) throws -> URL? {
        let source = normalize(url.path)
        let target = homeDirectory.path + "/.Trash/" + url.lastPathComponent
        try moveSubtree(from: source, to: target)
        lock.lock(); trashed.append(source); lock.unlock()
        // Trash keeps the bytes on the same volume, so free space does not change.
        return URL(fileURLWithPath: target)
    }

    public func restoreItem(from trashURL: URL, to originalURL: URL) throws {
        let target = normalize(originalURL.path)
        lock.lock()
        let taken = nodes[target] != nil
        lock.unlock()
        if taken { throw FileSystemError.other("Original location is in use: \(target)") }
        try moveSubtree(from: normalize(trashURL.path), to: target)
    }

    public func removeItem(at url: URL) throws {
        let removed = try removeSubtree(normalize(url.path))
        lock.lock()
        deleted.append(normalize(url.path))
        freeSpace += removed
        lock.unlock()
    }

    public func volumeAvailableCapacity(for url: URL) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        return freeSpace
    }

    // MARK: Private

    private func removeSubtree(_ path: String) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        guard nodes[path] != nil else { throw FileSystemError.notFound(path) }
        let prefix = path + "/"
        var freed: Int64 = 0
        for key in nodes.keys where key == path || key.hasPrefix(prefix) {
            freed += nodes[key]?.size ?? 0
            nodes[key] = nil
        }
        return freed
    }

    private func moveSubtree(from source: String, to target: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard nodes[source] != nil else { throw FileSystemError.notFound(source) }
        insertParents(of: target)
        let prefix = source + "/"
        for key in nodes.keys where key == source || key.hasPrefix(prefix) {
            let newKey = target + key.dropFirst(source.count)
            nodes[newKey] = nodes[key]
            nodes[key] = nil
        }
    }

    private func insertParents(of path: String) {
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty, nodes[parent] == nil {
            nodes[parent] = Node(isDirectory: true, isSymlink: false, size: 0, modified: Date(), readable: true)
            if parent == "/" { break }
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    private func normalize(_ path: String) -> String {
        if path == "/" { return path }
        var p = path
        while p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
