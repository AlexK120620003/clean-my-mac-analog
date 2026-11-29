import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Reads file contents for hashing. The only place WP7 opens files; never writes.
public protocol FileContentReader: Sendable {
    /// Opens a regular file for reading. Must not follow symlinks.
    func open(_ path: String) throws -> FileContentHandle
}

/// An open file. Not shared between threads.
public protocol FileContentHandle: AnyObject {
    /// Logical size in bytes (not allocated size).
    var size: Int64 { get }
    var modified: Date? { get }
    /// Reads up to `buffer.count` bytes at `offset`. Returns the number of bytes read, 0 at EOF.
    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int
    func close()
}

// MARK: - POSIX implementation (macOS and Linux)

/// `open(O_NOFOLLOW)` + `pread`. On macOS also `F_NOCACHE`, so hashing gigabytes of video does
/// not push everything else out of the page cache.
public struct POSIXFileContentReader: FileContentReader {
    public init() {}

    public func open(_ path: String) throws -> FileContentHandle {
        #if canImport(Darwin)
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        #else
        let fd = Glibc.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        #endif
        guard fd >= 0 else { throw POSIXFileHandle.error(errno, path: path) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let code = errno
            _ = closeFD(fd)
            throw POSIXFileHandle.error(code, path: path)
        }
        guard UInt32(st.st_mode) & 0o170000 == 0o100000 else {
            _ = closeFD(fd)
            throw FileSystemError.other("\(path): not a regular file")
        }
        #if canImport(Darwin)
        _ = fcntl(fd, F_NOCACHE, 1)
        let mtime = st.st_mtimespec
        #else
        let mtime = st.st_mtim
        #endif
        let modified = Date(timeIntervalSince1970: Double(mtime.tv_sec) + Double(mtime.tv_nsec) / 1e9)
        return POSIXFileHandle(fd: fd, path: path, size: Int64(st.st_size), modified: modified)
    }
}

private func closeFD(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    Darwin.close(fd)
    #else
    Glibc.close(fd)
    #endif
}

final class POSIXFileHandle: FileContentHandle {
    let fd: Int32
    let path: String
    let size: Int64
    let modified: Date?
    private var closed = false

    init(fd: Int32, path: String, size: Int64, modified: Date?) {
        self.fd = fd
        self.path = path
        self.size = size
        self.modified = modified
    }

    deinit { close() }

    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        guard let base = buffer.baseAddress, buffer.count > 0 else { return 0 }
        while true {
            let n = pread(fd, base, buffer.count, off_t(offset))
            if n >= 0 { return n }
            if errno == EINTR { continue }
            throw Self.error(errno, path: path)
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        _ = closeFD(fd)
    }

    static func error(_ code: Int32, path: String) -> FileSystemError {
        switch code {
        case EACCES, EPERM: .permissionDenied(path)
        case ENOENT: .notFound(path)
        case ELOOP: .other("\(path): is a symlink")
        default: .other("\(path): errno \(code)")
        }
    }
}

// MARK: - In-memory implementation (tests, demo mode)

/// Synthesises file contents from a "content key": files with the same key and size have
/// identical bytes. Paths without a key get unique bytes (their own path is the key).
/// `edits` flips one byte at an offset, to model files that differ only in the middle.
public final class InMemoryContentReader: FileContentReader, @unchecked Sendable {
    public struct File: Sendable {
        public var size: Int64
        public var key: String
        public var modified: Date?
        public var flippedByte: Int64?

        public init(size: Int64, key: String, modified: Date? = nil, flippedByte: Int64? = nil) {
            self.size = size
            self.key = key
            self.modified = modified
            self.flippedByte = flippedByte
        }
    }

    private let lock = NSLock()
    private var files: [String: File]
    private var opened: [String: Int] = [:]
    private var bytesRead: Int64 = 0
    /// Demo mode: files that exist there but have no entry get unique contents of a thousandth
    /// of their size (see `FakeHome.addDuplicates`).
    private let fallback: FileSystem?

    public init(files: [String: File] = [:], fallback: FileSystem? = nil) {
        self.files = files
        self.fallback = fallback
    }

    public func set(_ path: String, _ file: File?) {
        lock.lock(); files[path] = file; lock.unlock()
    }

    /// Number of times a path was opened (tests check that sizes alone filter most files out).
    public func openCount(_ path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return opened[path, default: 0]
    }

    public var totalBytesRead: Int64 {
        lock.lock(); defer { lock.unlock() }
        return bytesRead
    }

    public func open(_ path: String) throws -> FileContentHandle {
        lock.lock(); defer { lock.unlock() }
        var known = files[path]
        if known == nil, let fallback, let info = try? fallback.info(at: URL(fileURLWithPath: path)), !info.isDirectory {
            known = File(size: info.allocatedSize / 1000, key: path, modified: info.modified)
        }
        guard let file = known else { throw FileSystemError.notFound(path) }
        opened[path, default: 0] += 1
        return InMemoryHandle(file: file, onRead: { [weak self] n in
            guard let self else { return }
            self.lock.lock(); self.bytesRead += Int64(n); self.lock.unlock()
        })
    }

    final class InMemoryHandle: FileContentHandle {
        let file: File
        let seed: UInt64
        let onRead: (Int) -> Void
        var size: Int64 { file.size }
        var modified: Date? { file.modified }

        init(file: File, onRead: @escaping (Int) -> Void) {
            self.file = file
            self.seed = StableHash.fnv1a(file.key)
            self.onRead = onRead
        }

        func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
            guard offset < file.size else { return 0 }
            let n = Int(min(Int64(buffer.count), file.size - offset))
            for i in 0..<n {
                let position = offset + Int64(i)
                var byte = Self.byte(seed: seed, at: position)
                if position == file.flippedByte { byte ^= 0xFF }
                buffer[i] = byte
            }
            onRead(n)
            return n
        }

        func close() {}

        /// Cheap deterministic pseudo-random byte stream (splitmix64 of seed and position).
        static func byte(seed: UInt64, at position: Int64) -> UInt8 {
            var z = seed &+ UInt64(bitPattern: position / 8) &* 0x9E37_79B9_7F4A_7C15
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return UInt8(truncatingIfNeeded: z >> (UInt64(position % 8) * 8))
        }
    }
}
