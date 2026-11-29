import Foundation

/// Metadata for a single file system entry. Symlinks are never followed.
public struct FileInfo: Sendable, Hashable {
    public let url: URL
    public let isDirectory: Bool
    public let isSymlink: Bool
    /// Allocated size of this entry alone (not recursive).
    public let allocatedSize: Int64
    public let modified: Date?

    public init(url: URL, isDirectory: Bool, isSymlink: Bool, allocatedSize: Int64, modified: Date?) {
        self.url = url
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.allocatedSize = allocatedSize
        self.modified = modified
    }
}

public enum FileSystemError: Error, Equatable, Sendable {
    case notFound(String)
    case permissionDenied(String)
    case notADirectory(String)
    case other(String)
}

/// Read-only view of the file system. The macOS implementation lives in CleanMacKit,
/// `InMemoryFileSystem` is used for tests and previews.
public protocol FileSystem: Sendable {
    var homeDirectory: URL { get }
    /// Direct children of a directory. Throws `permissionDenied` when unreadable.
    func contentsOfDirectory(at url: URL) throws -> [URL]
    /// lstat-like info, does not follow symlinks.
    func info(at url: URL) throws -> FileInfo
    /// Recursive allocated size. A requirement (with a default) so real implementations can
    /// provide a faster walk and still be called through the protocol.
    func allocatedSizeRecursive(at url: URL) throws -> Int64
}

public extension FileSystem {
    func exists(_ url: URL) -> Bool {
        (try? info(at: url)) != nil
    }

    /// Recursive allocated size. Symlinks count as their own size, never their target.
    /// Unreadable subdirectories are skipped (their own entry size still counts).
    func allocatedSizeRecursive(at url: URL) throws -> Int64 {
        let root = try info(at: url)
        guard root.isDirectory, !root.isSymlink else { return root.allocatedSize }
        var total = root.allocatedSize
        var stack = [url]
        while let dir = stack.popLast() {
            guard let children = try? contentsOfDirectory(at: dir) else { continue }
            for child in children {
                guard let childInfo = try? info(at: child) else { continue }
                total += childInfo.allocatedSize
                if childInfo.isDirectory, !childInfo.isSymlink {
                    stack.append(child)
                }
            }
        }
        return total
    }

    /// Expands a leading "~" to the home directory.
    func expandTilde(_ path: String) -> String {
        if path == "~" { return homeDirectory.path }
        if path.hasPrefix("~/") { return homeDirectory.path + String(path.dropFirst(1)) }
        return path
    }
}

/// Mutating operations. Only `SafeRemover` is allowed to call these.
public protocol FileOperations: Sendable {
    /// Moves the item to the Trash. Returns the new location if known.
    @discardableResult
    func trashItem(at url: URL) throws -> URL?
    func removeItem(at url: URL) throws
    /// Puts a trashed item back where it was (Undo). Fails if the original location is taken.
    func restoreItem(from trashURL: URL, to originalURL: URL) throws
    /// Free space on the volume holding `url`, used to measure real freed space.
    func volumeAvailableCapacity(for url: URL) -> Int64?
}
