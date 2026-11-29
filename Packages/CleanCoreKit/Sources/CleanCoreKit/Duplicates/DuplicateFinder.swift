import Foundation

// WP7: identical files, found in stages (PLAN.md 2.3) so that most files are never read:
// 1. same allocated size (free, from the walk), hard links of one inode counted once;
// 2. same logical size + hash of the first and last 16 KB;
// 3. full-content hash, 128 bits (xxHash64 with two seeds).

/// A file the walk found, before any reading.
public struct DuplicateCandidate: Sendable, Hashable {
    public let path: String
    public let allocatedSize: Int64
    public let modified: Date?
    public let device: Int64
    public let inode: UInt64

    public init(path: String, allocatedSize: Int64, modified: Date?, device: Int64, inode: UInt64) {
        self.path = path
        self.allocatedSize = allocatedSize
        self.modified = modified
        self.device = device
        self.inode = inode
    }
}

/// One copy in a duplicate group.
public struct DuplicateFile: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    /// Bytes this copy takes on disk (what moving it to the Trash and emptying it frees).
    public let allocatedSize: Int64
    /// Logical size and modification date at hashing time. Checked again before removal.
    public let logicalSize: Int64
    public let modified: Date?
    /// Inside a project folder (git/hg/svn working copy or a PostgreSQL data folder): never
    /// auto-selected, removing it can break a build or a database.
    public var inCodeProject: Bool

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }

    public init(path: String, allocatedSize: Int64, logicalSize: Int64, modified: Date?, inCodeProject: Bool = false) {
        self.path = path
        self.allocatedSize = allocatedSize
        self.logicalSize = logicalSize
        self.modified = modified
        self.inCodeProject = inCodeProject
    }
}

/// Files with byte-identical contents.
public struct DuplicateGroup: Sendable, Hashable, Identifiable {
    /// Content digest + size, stable across rescans of unchanged files.
    public let id: String
    public let logicalSize: Int64
    /// Sorted by path.
    public var files: [DuplicateFile]

    public init(id: String, logicalSize: Int64, files: [DuplicateFile]) {
        self.id = id
        self.logicalSize = logicalSize
        self.files = files.sorted { $0.path < $1.path }
    }

    /// Most common name among the copies (they can be named differently).
    public var displayName: String {
        let counts = Dictionary(grouping: files.map(\.name), by: { $0 }).mapValues(\.count)
        return counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? files.first?.name ?? ""
    }

    /// Space taken by all copies but one (the largest allocation is assumed kept).
    public var wastedBytes: Int64 {
        let sizes = files.map(\.allocatedSize)
        return sizes.reduce(0, +) - (sizes.max() ?? 0)
    }
}

/// 128-bit content digest.
public struct ContentDigest: Sendable, Hashable {
    public let high: UInt64
    public let low: UInt64

    public var hex: String {
        let h = String(high, radix: 16)
        let l = String(low, radix: 16)
        return String(repeating: "0", count: 16 - h.count) + h + String(repeating: "0", count: 16 - l.count) + l
    }
}

public struct DuplicateHashProgress: Sendable {
    public enum Stage: Sendable, Equatable {
        /// Hashing the first and last 16 KB of same-size files.
        case partial
        /// Hashing whole files that still match.
        case full
    }

    public let stage: Stage
    public let filesDone: Int
    public let filesTotal: Int
    public let bytesDone: Int64
    public let bytesTotal: Int64
    public let currentPath: String

    public var fraction: Double {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return filesTotal > 0 ? min(1, Double(filesDone) / Double(filesTotal)) : 0
    }
}

public struct DuplicateFinderResult: Sendable {
    public let groups: [DuplicateGroup]
    /// Files that matched by size but could not be read (permissions, vanished).
    public let unreadable: [String]
    /// Paths that were actually opened, for diagnostics.
    public let filesOpened: Int
    public let bytesHashed: Int64
}

/// The staged comparison. Pure logic on top of `FileContentReader`, so it is tested on Linux.
public struct DuplicateFinder: Sendable {
    public let reader: FileContentReader
    /// Bytes hashed at the start and at the end of each file in the partial stage.
    public var edgeBytes: Int
    public var bufferSize: Int
    /// Files hashed at the same time. Fast SSDs like a few parallel readers.
    public var concurrency: Int

    public static let seedA: UInt64 = 0
    public static let seedB: UInt64 = 0x9E37_79B9_7F4A_7C15

    public init(reader: FileContentReader, edgeBytes: Int = 16 * 1024, bufferSize: Int = 1 << 20, concurrency: Int = 4) {
        self.reader = reader
        self.edgeBytes = edgeBytes
        self.bufferSize = bufferSize
        self.concurrency = max(1, concurrency)
    }

    public func find(
        _ candidates: [DuplicateCandidate],
        onProgress: (@Sendable (DuplicateHashProgress) -> Void)? = nil
    ) async throws -> DuplicateFinderResult {
        // Stage 1: one path per inode (hard links are not duplicates: removing one frees nothing),
        // then same allocated size.
        var byInode: [InodeKey: DuplicateCandidate] = [:]
        for c in candidates where c.allocatedSize > 0 {
            let key = InodeKey(device: c.device, inode: c.inode)
            if let existing = byInode[key], existing.path <= c.path { continue }
            byInode[key] = c
        }
        let sizeGroups = Dictionary(grouping: byInode.values, by: \.allocatedSize).values.filter { $0.count > 1 }
        let stage2 = sizeGroups.flatMap { $0 }.sorted { $0.path < $1.path }

        // Stage 2: logical size + edges.
        let counter = HashCounter()
        let stage2Count = stage2.count
        let partialTotal = stage2.reduce(Int64(0)) { $0 + min($1.allocatedSize, Int64(edgeBytes * 2)) }
        let partials: [Hashed] = try await boundedMap(stage2) { candidate in
            let result = try? self.partialHash(candidate)
            let done = counter.add(files: 1, bytes: Int64(result?.bytesRead ?? 0))
            onProgress?(DuplicateHashProgress(stage: .partial, filesDone: done.files, filesTotal: stage2Count,
                                              bytesDone: done.bytes, bytesTotal: partialTotal, currentPath: candidate.path))
            return result ?? Hashed(candidate: candidate, logicalSize: -1, modified: nil, key: nil, complete: false, bytesRead: 0)
        }
        var unreadable = partials.filter { $0.key == nil }.map(\.candidate.path)
        let partialGroups = Dictionary(grouping: partials.filter { $0.key != nil }) {
            PartialKey(allocated: $0.candidate.allocatedSize, logical: $0.logicalSize, digest: $0.key!)
        }.values.filter { $0.count > 1 }

        var groups: [DuplicateGroup] = []
        var needFull: [Hashed] = []
        for group in partialGroups {
            // Small files were read completely in stage 2: the edge digest is the content digest.
            if group.allSatisfy(\.complete) {
                groups.append(Self.makeGroup(group, digest: group[0].key!))
            } else {
                needFull.append(contentsOf: group)
            }
        }

        // Stage 3: full content.
        let fullCounter = HashCounter()
        let fullInput = needFull.sorted { $0.candidate.path < $1.candidate.path }
        let fullTotal = fullInput.reduce(Int64(0)) { $0 + max(0, $1.logicalSize) }
        let fullCount = fullInput.count
        let fulls: [Hashed] = try await boundedMap(fullInput) { item in
            let digest = try? self.fullHash(item)
            let done = fullCounter.add(files: 1, bytes: item.logicalSize)
            onProgress?(DuplicateHashProgress(stage: .full, filesDone: done.files, filesTotal: fullCount,
                                              bytesDone: done.bytes, bytesTotal: fullTotal, currentPath: item.candidate.path))
            return Hashed(candidate: item.candidate, logicalSize: item.logicalSize, modified: item.modified,
                          key: digest, complete: true, bytesRead: digest == nil ? 0 : Int(item.logicalSize))
        }
        unreadable += fulls.filter { $0.key == nil }.map(\.candidate.path)
        let fullGroups = Dictionary(grouping: fulls.filter { $0.key != nil }) {
            PartialKey(allocated: $0.candidate.allocatedSize, logical: $0.logicalSize, digest: $0.key!)
        }.values.filter { $0.count > 1 }
        for group in fullGroups {
            groups.append(Self.makeGroup(group, digest: group[0].key!))
        }

        groups.sort { $0.wastedBytes != $1.wastedBytes ? $0.wastedBytes > $1.wastedBytes : $0.id < $1.id }
        return DuplicateFinderResult(
            groups: groups,
            unreadable: unreadable.sorted(),
            filesOpened: stage2.count,
            bytesHashed: counter.bytes + fullCounter.bytes
        )
    }

    // MARK: Hashing

    struct Hashed: Sendable {
        let candidate: DuplicateCandidate
        let logicalSize: Int64
        let modified: Date?
        /// nil when the file could not be read.
        let key: ContentDigest?
        /// True when the whole file was hashed.
        let complete: Bool
        let bytesRead: Int
    }

    private struct PartialKey: Hashable {
        let allocated: Int64
        let logical: Int64
        let digest: ContentDigest
    }

    private struct InodeKey: Hashable {
        let device: Int64
        let inode: UInt64
    }

    /// Small files (up to two edges) are hashed whole with both seeds, so they skip stage 3.
    func partialHash(_ candidate: DuplicateCandidate) throws -> Hashed {
        let handle = try reader.open(candidate.path)
        defer { handle.close() }
        let size = handle.size
        if size <= Int64(edgeBytes * 2) {
            let digest = try Self.hashWhole(handle, bufferSize: max(edgeBytes * 2, 1))
            return Hashed(candidate: candidate, logicalSize: size, modified: handle.modified, key: digest, complete: true, bytesRead: Int(size))
        }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: edgeBytes, alignment: 16)
        defer { buffer.deallocate() }
        var a = XXHash64(seed: Self.seedA)
        var read = 0
        for offset in [Int64(0), size - Int64(edgeBytes)] {
            let n = try Self.readFully(handle, at: offset, into: buffer)
            guard n == edgeBytes else { throw FileSystemError.other("\(candidate.path): changed while reading") }
            a.update(UnsafeRawBufferPointer(rebasing: buffer[0..<n]))
            read += n
        }
        let sizeBytes = UInt64(size).littleEndian
        withUnsafeBytes(of: sizeBytes) { a.update($0) }
        // Partial digests only compare with each other; `low` marks them apart from full ones.
        let digest = ContentDigest(high: a.finalize(), low: 0)
        return Hashed(candidate: candidate, logicalSize: size, modified: handle.modified, key: digest, complete: false, bytesRead: read)
    }

    func fullHash(_ item: Hashed) throws -> ContentDigest {
        let handle = try reader.open(item.candidate.path)
        defer { handle.close() }
        guard handle.size == item.logicalSize else { throw FileSystemError.other("\(item.candidate.path): changed during scan") }
        return try Self.hashWhole(handle, bufferSize: bufferSize)
    }

    static func hashWhole(_ handle: FileContentHandle, bufferSize: Int) throws -> ContentDigest {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var a = XXHash64(seed: seedA)
        var b = XXHash64(seed: seedB)
        var offset: Int64 = 0
        while offset < handle.size {
            try Task.checkCancellation()
            let n = try handle.read(at: offset, into: buffer)
            if n == 0 { break }
            let chunk = UnsafeRawBufferPointer(rebasing: buffer[0..<n])
            a.update(chunk)
            b.update(chunk)
            offset += Int64(n)
        }
        guard offset == handle.size else { throw FileSystemError.other("File changed while reading") }
        return ContentDigest(high: a.finalize(), low: b.finalize() | 1)
    }

    static func readFully(_ handle: FileContentHandle, at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        var total = 0
        while total < buffer.count {
            let n = try handle.read(at: offset + Int64(total), into: UnsafeMutableRawBufferPointer(rebasing: buffer[total...]))
            if n == 0 { break }
            total += n
        }
        return total
    }

    static func makeGroup(_ items: [Hashed], digest: ContentDigest) -> DuplicateGroup {
        let size = items[0].logicalSize
        let files = items.map {
            DuplicateFile(path: $0.candidate.path, allocatedSize: $0.candidate.allocatedSize, logicalSize: $0.logicalSize, modified: $0.modified)
        }
        return DuplicateGroup(id: digest.hex + "-" + String(size), logicalSize: size, files: files)
    }

    /// Ordered parallel map with at most `concurrency` tasks in flight. Cancellable.
    func boundedMap<T: Sendable, R: Sendable>(_ input: [T], _ transform: @escaping @Sendable (T) throws -> R) async throws -> [R] {
        guard !input.isEmpty else { return [] }
        let concurrency = self.concurrency
        return try await withThrowingTaskGroup(of: (Int, R).self) { group in
            var results = [R?](repeating: nil, count: input.count)
            var next = 0
            var completed = 0
            while next < input.count || !group.isEmpty {
                while next < input.count, next < concurrency + completed {
                    let index = next
                    let value = input[index]
                    group.addTask {
                        try Task.checkCancellation()
                        return (index, try transform(value))
                    }
                    next += 1
                }
                guard let (index, value) = try await group.next() else { break }
                results[index] = value
                completed += 1
            }
            return results.map { $0! }
        }
    }
}

/// Thread-safe progress counter.
final class HashCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var files = 0
    private(set) var bytesValue: Int64 = 0

    var bytes: Int64 { lock.lock(); defer { lock.unlock() }; return bytesValue }

    func add(files f: Int, bytes b: Int64) -> (files: Int, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        files += f
        bytesValue += b
        return (files, bytesValue)
    }
}
