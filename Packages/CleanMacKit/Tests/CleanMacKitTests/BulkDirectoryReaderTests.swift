import CleanCoreKit
@testable import CleanMacKit
import Darwin
import Foundation
import Testing

@Suite("BulkDirectoryReader")
struct BulkDirectoryReaderTests {
    /// Temp folder: big.bin (+ hard link big-link.bin), small.txt, sub/inner.dat, link-to-sub -> sub.
    func makeFixture() throws -> String {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bulk-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        // Non-zero bytes so nothing ends up sparse.
        try Data(repeating: 0xAB, count: 300_000).write(to: root.appendingPathComponent("big.bin"))
        try Data(repeating: 0xCD, count: 1_000).write(to: root.appendingPathComponent("small.txt"))
        try Data(repeating: 0xEF, count: 50_000).write(to: root.appendingPathComponent("sub/inner.dat"))
        try fm.linkItem(at: root.appendingPathComponent("big.bin"), to: root.appendingPathComponent("big-link.bin"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("link-to-sub").path, withDestinationPath: "sub")
        return root.path
    }

    @Test func matchesPosixReader() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }

        let bulk = try BulkDirectoryReader().entries(inDirectory: root).sorted { $0.name < $1.name }
        let posix = try PosixDirectoryReader().entries(inDirectory: root).sorted { $0.name < $1.name }

        #expect(bulk.map(\.name) == ["big-link.bin", "big.bin", "link-to-sub", "small.txt", "sub"])
        #expect(bulk.map(\.name) == posix.map(\.name))
        for (b, p) in zip(bulk, posix) {
            #expect(b.kind == p.kind, "kind of \(b.name)")
            #expect(b.inode == p.inode, "inode of \(b.name)")
            #expect(b.device == p.device, "device of \(b.name)")
            if b.kind == .file {
                #expect(b.allocatedSize == p.allocatedSize, "size of \(b.name)")
                #expect(b.linkCount == p.linkCount, "links of \(b.name)")
            }
            if let bm = b.modified, let pm = p.modified {
                #expect(abs(bm.timeIntervalSince(pm)) < 1, "mtime of \(b.name)")
            } else {
                Issue.record("missing modification date for \(b.name)")
            }
            // Birth time, used by Disk History to rebuild past days; the fixture was just made.
            if let bc = b.created, let pc = p.created {
                #expect(abs(bc.timeIntervalSince(pc)) < 1, "birth time of \(b.name)")
                #expect(abs(bc.timeIntervalSinceNow) < 600, "birth time of \(b.name) is recent")
            } else {
                Issue.record("missing birth time for \(b.name)")
            }
        }
        let kinds = Dictionary(uniqueKeysWithValues: bulk.map { ($0.name, $0.kind) })
        #expect(kinds["sub"] == .directory)
        #expect(kinds["link-to-sub"] == .symlink)
        #expect(kinds["big.bin"] == .file)
        #expect(bulk.first { $0.name == "big.bin" }?.linkCount == 2)
        #expect((bulk.first { $0.name == "big.bin" }?.allocatedSize ?? 0) >= 300_000)
        #expect(bulk.first { $0.name == "sub" }?.allocatedSize == 0)
    }

    @Test(.enabled(if: getuid() != 0, "root can read anything"))
    func unreadableDirectoryThrowsPermissionDenied() throws {
        let root = try makeFixture()
        let locked = root + "/locked"
        try FileManager.default.createDirectory(atPath: locked, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked)
            try? FileManager.default.removeItem(atPath: root)
        }
        #expect(throws: FileSystemError.permissionDenied(locked)) {
            try BulkDirectoryReader().entries(inDirectory: locked)
        }
    }

    @Test func missingDirectoryThrowsNotFound() {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)").path
        #expect(throws: FileSystemError.notFound(path)) {
            try BulkDirectoryReader().entries(inDirectory: path)
        }
    }

    @Test func walkerCountsHardLinkedFileOnce() async throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let reader = BulkDirectoryReader()
        let top = Dictionary(uniqueKeysWithValues: try reader.entries(inDirectory: root).map { ($0.name, $0) })
        let inner = try #require(try reader.entries(inDirectory: root + "/sub").first)
        let big = try #require(top["big.bin"]).allocatedSize
        let small = try #require(top["small.txt"]).allocatedSize
        let link = try #require(top["link-to-sub"]).allocatedSize

        let summary = try await DiskWalker(reader: reader).walk(root)

        // big-link.bin adds no bytes; the symlink is counted as itself, never followed.
        #expect(summary.root.size == big + small + link + inner.allocatedSize)
        #expect(summary.root.itemCount == 5)
        #expect(summary.inaccessible.isEmpty)
    }

    @Test func walkOptionsJoinTheVolumeGroupFromRoot() {
        let options = MacDiskServices.walkOptions(root: "/")
        #expect(options.excludedPaths.contains("/System/Volumes"))
        #expect(options.excludedPaths.contains("/Volumes"))
        if let system = MacDiskServices.device(of: "/"), let data = MacDiskServices.device(of: "/System/Volumes/Data") {
            #expect(options.allowedDevices == [system, data])
        }
        let inside = MacDiskServices.walkOptions(root: "/System/Volumes/Data")
        #expect(!inside.excludedPaths.contains("/System/Volumes"))
    }
}
