import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// WP2: the disk walker reads directories through `DirectoryReader`. CleanMacKit provides the
// fast macOS reader (getattrlistbulk); this file has the portable ones used by tests, the
// demo mode and as a fallback.

/// One directory entry as the walker sees it. Symlinks are never followed.
public struct DiskEntry: Sendable, Hashable {
    public enum Kind: UInt8, Sendable {
        case file, directory, symlink, other
    }

    public let name: String
    public let kind: Kind
    /// Allocated bytes on disk (data + resource fork). 0 for directories.
    public let allocatedSize: Int64
    public let modified: Date?
    /// Last access time. Unreliable on macOS (noatime-like behaviour), only a fallback.
    public let accessed: Date?
    /// Birth time: when the file appeared on this disk (a copy made by Finder keeps the original's).
    public let created: Date?
    /// Device (volume) id. Used to stay on one volume and to dedupe hard links.
    public let device: Int64
    public let inode: UInt64
    /// Hard link count for files. Files with more than one link are counted once.
    public let linkCount: UInt32
    /// Autofs trigger or similar: entering it would mount something. Never entered.
    public let isMountTrigger: Bool

    public init(
        name: String,
        kind: Kind,
        allocatedSize: Int64,
        modified: Date?,
        accessed: Date? = nil,
        created: Date? = nil,
        device: Int64,
        inode: UInt64,
        linkCount: UInt32 = 1,
        isMountTrigger: Bool = false
    ) {
        self.name = name
        self.kind = kind
        self.allocatedSize = allocatedSize
        self.modified = modified
        self.accessed = accessed
        self.created = created
        self.device = device
        self.inode = inode
        self.linkCount = linkCount
        self.isMountTrigger = isMountTrigger
    }
}

/// Reads one directory level. Implementations must not follow symlinks and must throw
/// `FileSystemError.permissionDenied` for unreadable directories (shown as "No access").
public protocol DirectoryReader: Sendable {
    /// lstat-like info for a single path (used for the walk root).
    func entry(atPath path: String) throws -> DiskEntry
    /// Direct children of a directory, without "." and "..".
    func entries(inDirectory path: String) throws -> [DiskEntry]
}

/// Adapter over the WP0 `FileSystem` protocol (InMemoryFileSystem in tests and demo mode).
/// It has no device or inode information, so every path gets a synthetic inode and device 1.
public struct FileSystemDirectoryReader: DirectoryReader {
    public let fileSystem: FileSystem

    public init(fileSystem: FileSystem) {
        self.fileSystem = fileSystem
    }

    public func entry(atPath path: String) throws -> DiskEntry {
        let info = try fileSystem.info(at: URL(fileURLWithPath: path))
        return Self.entry(name: (path as NSString).lastPathComponent, path: path, info: info)
    }

    public func entries(inDirectory path: String) throws -> [DiskEntry] {
        let children = try fileSystem.contentsOfDirectory(at: URL(fileURLWithPath: path, isDirectory: true))
        return children.compactMap { url in
            guard let info = try? fileSystem.info(at: url) else { return nil }
            return Self.entry(name: url.lastPathComponent, path: url.path, info: info)
        }
    }

    private static func entry(name: String, path: String, info: FileInfo) -> DiskEntry {
        let kind: DiskEntry.Kind = info.isSymlink ? .symlink : info.isDirectory ? .directory : .file
        return DiskEntry(
            name: name,
            kind: kind,
            allocatedSize: kind == .directory ? 0 : info.allocatedSize,
            modified: info.modified,
            device: 1,
            inode: StableHash.fnv1a(path),
            linkCount: 1
        )
    }
}

/// Portable reader on top of opendir/readdir + fstatat. Works on Linux and macOS; the macOS app
/// uses the faster getattrlistbulk reader from CleanMacKit and keeps this one as a fallback.
public struct PosixDirectoryReader: DirectoryReader {
    public init() {}

    public func entry(atPath path: String) throws -> DiskEntry {
        var st = stat()
        guard lstat(path, &st) == 0 else { throw Self.error(errno, path: path) }
        return Self.entry(name: (path as NSString).lastPathComponent, st: st)
    }

    public func entries(inDirectory path: String) throws -> [DiskEntry] {
        guard let dir = opendir(path) else { throw Self.error(errno, path: path) }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        var result: [DiskEntry] = []
        while let ent = readdir(dir) {
            let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            // Entries can vanish between readdir and stat; skip them silently.
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            result.append(Self.entry(name: name, st: st))
        }
        return result
    }

    private static func entry(name: String, st: stat) -> DiskEntry {
        let mode = UInt32(st.st_mode) & 0o170000
        let kind: DiskEntry.Kind = switch mode {
        case 0o040000: .directory
        case 0o100000: .file
        case 0o120000: .symlink
        default: .other
        }
        #if canImport(Darwin)
        let mtime = st.st_mtimespec
        let atime = st.st_atimespec
        let created: Date? = Date(timeIntervalSince1970: Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) / 1e9)
        #else
        let mtime = st.st_mtim
        let atime = st.st_atim
        let created: Date? = nil
        #endif
        return DiskEntry(
            name: name,
            kind: kind,
            allocatedSize: kind == .directory ? 0 : Int64(st.st_blocks) * 512,
            modified: Date(timeIntervalSince1970: Double(mtime.tv_sec) + Double(mtime.tv_nsec) / 1e9),
            accessed: Date(timeIntervalSince1970: Double(atime.tv_sec) + Double(atime.tv_nsec) / 1e9),
            created: created,
            device: Int64(truncatingIfNeeded: st.st_dev),
            inode: UInt64(truncatingIfNeeded: st.st_ino),
            linkCount: UInt32(truncatingIfNeeded: st.st_nlink)
        )
    }

    static func error(_ code: Int32, path: String) -> FileSystemError {
        switch code {
        case EACCES, EPERM: .permissionDenied(path)
        case ENOENT: .notFound(path)
        case ENOTDIR: .notADirectory(path)
        default: .other("\(path): errno \(code)")
        }
    }
}

/// FNV-1a 64-bit, deterministic across launches (unlike `Hasher`).
public enum StableHash {
    public static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
