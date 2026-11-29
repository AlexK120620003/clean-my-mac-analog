import Foundation

/// Flat, size-sorted disk tree for the Space Map. Nodes live in one array (no per-node objects),
/// children of a node are contiguous and sorted by size, largest first. Index 0 is the root.
public struct DiskTree: Sendable {
    public typealias Index = Int

    public struct Node: Sendable, Hashable {
        public var name: String
        public var kind: DiskNodeKind
        public var size: Int64
        public var itemCount: Int
        public var modified: Date?
        public let parent: Int32
        public let firstChild: Int32
        public let childCount: Int32

        public var isDirectoryLike: Bool { kind == .directory || kind == .noAccess || kind == .package }
    }

    /// Name of the synthetic node that merges small files of one folder.
    public static let smallFilesName = "Smaller files"

    public let rootPath: String
    public let scannedAt: Date
    public let duration: TimeInterval
    public let inaccessible: [String]
    public private(set) var nodes: [Node]

    public init(rootPath: String, scannedAt: Date, duration: TimeInterval, inaccessible: [String], nodes: [Node]) {
        self.rootPath = rootPath
        self.scannedAt = scannedAt
        self.duration = duration
        self.inaccessible = inaccessible
        self.nodes = nodes
    }

    /// Flattens a walk result breadth-first so each node's children are contiguous.
    public init(summary: WalkSummary) {
        self.init(root: summary.root, rootPath: summary.rootPath, scannedAt: summary.finishedAt,
                  duration: summary.finishedAt.timeIntervalSince(summary.startedAt), inaccessible: summary.inaccessible)
    }

    public init(root: WalkedNode, rootPath: String, scannedAt: Date = Date(), duration: TimeInterval = 0, inaccessible: [String] = []) {
        var flat: [Node] = []
        // Queue of (node, parent index). Children get appended as one sorted block.
        var queue: [(WalkedNode, Int32)] = [(root, -1)]
        var head = 0
        // Reserve the root slot; each node is written when it is dequeued, its children block
        // is appended at the end of the array at the same time.
        flat.append(Node(name: root.name, kind: root.kind, size: root.size, itemCount: root.itemCount,
                         modified: root.modified, parent: -1, firstChild: 0, childCount: 0))
        var indexOfQueued: [Int32] = [0]
        while head < queue.count {
            let (node, parent) = queue[head]
            let myIndex = indexOfQueued[head]
            head += 1
            let kids = node.children.sorted { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
            let first = Int32(flat.count)
            for kid in kids {
                indexOfQueued.append(Int32(flat.count))
                queue.append((kid, myIndex))
                // Placeholder, patched with its own child range when dequeued.
                flat.append(Node(name: kid.name, kind: kid.kind, size: kid.size, itemCount: kid.itemCount,
                                 modified: kid.modified, parent: myIndex, firstChild: 0, childCount: 0))
            }
            let me = flat[Int(myIndex)]
            flat[Int(myIndex)] = Node(name: me.name, kind: me.kind, size: me.size, itemCount: me.itemCount, modified: me.modified,
                                      parent: parent, firstChild: kids.isEmpty ? 0 : first, childCount: Int32(kids.count))
            // Free the processed subtree early; the queue would otherwise hold the whole input twice.
            queue[head - 1].0.children = []
        }
        self.init(rootPath: DiskPath.normalize(rootPath), scannedAt: scannedAt, duration: duration, inaccessible: inaccessible, nodes: flat)
    }

    // MARK: Queries

    public var root: Node { nodes[0] }
    public var totalSize: Int64 { nodes[0].size }

    public subscript(index: Index) -> Node { nodes[index] }

    /// Children sorted by size, without removed nodes.
    public func children(of index: Index) -> [Index] {
        let node = nodes[index]
        guard node.childCount > 0 else { return [] }
        let start = Int(node.firstChild)
        return (start..<start + Int(node.childCount)).filter { nodes[$0].kind != .removed && nodes[$0].size > 0 || nodes[$0].kind == .noAccess }
            .sorted { nodes[$0].size > nodes[$1].size }
    }

    public func parent(of index: Index) -> Index? {
        let p = nodes[index].parent
        return p < 0 ? nil : Int(p)
    }

    /// Root first, `index` last.
    public func ancestry(of index: Index) -> [Index] {
        var chain: [Index] = [index]
        var current = index
        while let p = parent(of: current) {
            chain.append(p)
            current = p
        }
        return chain.reversed()
    }

    /// Absolute path of a node. "Smaller files" nodes return their folder's path.
    public func path(of index: Index) -> String {
        var path = rootPath
        for i in ancestry(of: index).dropFirst() where nodes[i].kind != .smallFiles {
            path = DiskPath.join(path, nodes[i].name)
        }
        return path
    }

    /// Finds a node by absolute path.
    public func index(ofPath path: String) -> Index? {
        let target = DiskPath.normalize(path)
        guard DiskPath.isInside(target, rootPath) else { return nil }
        if target == rootPath { return 0 }
        let rest = rootPath == "/" ? String(target.dropFirst()) : String(target.dropFirst(rootPath.count + 1))
        var current = 0
        for component in rest.split(separator: "/") {
            let node = nodes[current]
            let start = Int(node.firstChild)
            guard node.childCount > 0,
                  let next = (start..<start + Int(node.childCount)).first(where: { nodes[$0].name == component && nodes[$0].kind != .smallFiles })
            else { return nil }
            current = next
        }
        return current
    }

    // MARK: Mutation

    /// Marks nodes as removed (after a successful move to Trash) and subtracts their size and
    /// item count from every ancestor, so the map reflects reality without a rescan.
    public mutating func markRemoved(_ indexes: [Index]) {
        for index in indexes where index > 0 && index < nodes.count && nodes[index].kind != .removed {
            // Skip nodes whose ancestor was already removed in this batch.
            if ancestry(of: index).dropLast().contains(where: { nodes[$0].kind == .removed }) { continue }
            let size = nodes[index].size
            let count = nodes[index].itemCount
            nodes[index].kind = .removed
            nodes[index].size = 0
            nodes[index].itemCount = 0
            var current = parent(of: index)
            while let p = current {
                nodes[p].size -= size
                nodes[p].itemCount -= count
                current = parent(of: p)
            }
        }
    }
}

// MARK: - Binary codec for the cache

/// Compact little-endian format: "CADT", version, header, then one record per node.
/// About 40 bytes plus the name per node, so a 300k-node tree is roughly 15 MB.
public enum DiskTreeCodec {
    static let magic: [UInt8] = Array("CADT".utf8)
    static let version: UInt32 = 1

    public enum DecodeError: Error { case badHeader, truncated, badVersion }

    public static func encode(_ tree: DiskTree) -> Data {
        var w = ByteWriter()
        w.bytes(magic)
        w.u32(version)
        w.string(tree.rootPath)
        w.f64(tree.scannedAt.timeIntervalSince1970)
        w.f64(tree.duration)
        w.u32(UInt32(tree.inaccessible.count))
        for path in tree.inaccessible { w.string(path) }
        w.u32(UInt32(tree.nodes.count))
        for n in tree.nodes {
            w.string(n.name)
            w.u8(n.kind.rawValue)
            w.i64(n.size)
            w.i64(Int64(n.itemCount))
            w.f64(n.modified?.timeIntervalSince1970 ?? .nan)
            w.i32(n.parent)
            w.i32(n.firstChild)
            w.i32(n.childCount)
        }
        return w.data
    }

    public static func decode(_ data: Data) throws -> DiskTree {
        var r = ByteReader(data: data)
        guard try r.bytes(4) == magic else { throw DecodeError.badHeader }
        guard try r.u32() == version else { throw DecodeError.badVersion }
        let rootPath = try r.string()
        let scannedAt = Date(timeIntervalSince1970: try r.f64())
        let duration = try r.f64()
        let inaccessibleCount = Int(try r.u32())
        var inaccessible: [String] = []
        inaccessible.reserveCapacity(inaccessibleCount)
        for _ in 0..<inaccessibleCount { inaccessible.append(try r.string()) }
        let count = Int(try r.u32())
        var nodes: [DiskTree.Node] = []
        nodes.reserveCapacity(count)
        for _ in 0..<count {
            let name = try r.string()
            let kind = DiskNodeKind(rawValue: try r.u8()) ?? .directory
            let size = try r.i64()
            let items = Int(try r.i64())
            let modifiedRaw = try r.f64()
            let parent = try r.i32()
            let first = try r.i32()
            let childCount = try r.i32()
            nodes.append(DiskTree.Node(name: name, kind: kind, size: size, itemCount: items,
                                       modified: modifiedRaw.isNaN ? nil : Date(timeIntervalSince1970: modifiedRaw),
                                       parent: parent, firstChild: first, childCount: childCount))
        }
        guard !nodes.isEmpty else { throw DecodeError.truncated }
        // Validate child ranges so a corrupt file can never crash the UI.
        for n in nodes where n.childCount > 0 {
            guard n.firstChild > 0, Int(n.firstChild) + Int(n.childCount) <= nodes.count else { throw DecodeError.truncated }
        }
        return DiskTree(rootPath: rootPath, scannedAt: scannedAt, duration: duration, inaccessible: inaccessible, nodes: nodes)
    }
}

struct ByteWriter {
    var data = Data()

    mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func i64(_ v: Int64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func f64(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
    mutating func string(_ s: String) {
        let utf8 = Array(s.utf8)
        u32(UInt32(utf8.count))
        data.append(contentsOf: utf8)
    }
}

struct ByteReader {
    let data: Data
    var offset = 0

    init(data: Data) { self.data = Data(data) }

    mutating func bytes(_ n: Int) throws -> [UInt8] {
        guard n >= 0, offset + n <= data.count else { throw DiskTreeCodec.DecodeError.truncated }
        let start = data.startIndex + offset
        offset += n
        return Array(data[start..<start + n])
    }

    private mutating func fixed<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let raw = try bytes(MemoryLayout<T>.size)
        var value: T = 0
        for (i, byte) in raw.enumerated() { value |= T(truncatingIfNeeded: byte) << (8 * i) }
        return value
    }

    mutating func u8() throws -> UInt8 { try fixed(UInt8.self) }
    mutating func u32() throws -> UInt32 { try fixed(UInt32.self) }
    mutating func i32() throws -> Int32 { try fixed(Int32.self) }
    mutating func i64() throws -> Int64 { try fixed(Int64.self) }
    mutating func f64() throws -> Double { Double(bitPattern: try fixed(UInt64.self)) }
    mutating func string() throws -> String {
        let n = Int(try u32())
        return String(decoding: try bytes(n), as: UTF8.self)
    }
}
