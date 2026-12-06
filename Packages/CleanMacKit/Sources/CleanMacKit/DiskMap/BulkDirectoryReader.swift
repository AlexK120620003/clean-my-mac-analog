import CleanCoreKit
import Darwin
import Foundation

/// Fast directory reader for the disk walker: one `getattrlistbulk` call returns the attributes
/// of hundreds of entries at once (no per-file stat). Never follows symlinks.
/// Falls back to `PosixDirectoryReader` on file systems that do not support bulk attributes.
public struct BulkDirectoryReader: DirectoryReader {
    public init() {}

    /// Bit values from <sys/attr.h>, typed as `attrgroup_t` (UInt32) to avoid Int32/UInt32
    /// import differences of the C macros.
    enum Attr {
        static let cmnName: UInt32 = 0x0000_0001
        static let cmnDevID: UInt32 = 0x0000_0002
        static let cmnObjType: UInt32 = 0x0000_0008
        static let cmnCrTime: UInt32 = 0x0000_0200
        static let cmnModTime: UInt32 = 0x0000_0400
        static let cmnAccTime: UInt32 = 0x0000_1000
        static let cmnFileID: UInt32 = 0x0200_0000
        static let cmnError: UInt32 = 0x2000_0000
        static let cmnReturnedAttrs: UInt32 = 0x8000_0000

        static let dirMountStatus: UInt32 = 0x0000_0004
        /// `DIR_MNTSTATUS_TRIGGER`: an autofs trigger, entering it would mount something.
        static let dirMountStatusTrigger: UInt32 = 0x0000_0002

        static let fileLinkCount: UInt32 = 0x0000_0001
        static let fileAllocSize: UInt32 = 0x0000_0004

        /// `ATTR_BIT_MAP_COUNT`.
        static let bitmapCount: UInt16 = 5
    }

    /// `enum vtype` from <sys/vnode.h>: VNON, VREG, VDIR, VBLK, VCHR, VLNK, ...
    enum VType {
        static let reg: UInt32 = 1
        static let dir: UInt32 = 2
        static let lnk: UInt32 = 5
    }

    static let bufferSize = 128 * 1024

    public func entry(atPath path: String) throws -> DiskEntry {
        try PosixDirectoryReader().entry(atPath: path)
    }

    public func entries(inDirectory path: String) throws -> [DiskEntry] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.error(errno, path: path) }
        defer { close(fd) }

        var list = attrlist()
        list.bitmapcount = Attr.bitmapCount
        list.commonattr = Attr.cmnReturnedAttrs | Attr.cmnName | Attr.cmnDevID | Attr.cmnObjType
            | Attr.cmnCrTime | Attr.cmnModTime | Attr.cmnAccTime | Attr.cmnFileID | Attr.cmnError
        list.dirattr = Attr.dirMountStatus
        list.fileattr = Attr.fileLinkCount | Attr.fileAllocSize

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        var result: [DiskEntry] = []
        while true {
            let count = getattrlistbulk(fd, &list, buffer, Self.bufferSize, 0)
            if count == 0 { break }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                if result.isEmpty {
                    if code == ENOTSUP || code == EINVAL {
                        return try PosixDirectoryReader().entries(inDirectory: path)
                    }
                    throw Self.error(code, path: path)
                }
                // Failure in the middle of a listing: keep what was read.
                break
            }
            var entryStart = UnsafeRawPointer(buffer)
            let end = UnsafeRawPointer(buffer).advanced(by: Self.bufferSize)
            for _ in 0..<Int(count) {
                guard entryStart.advanced(by: 4) <= end else { break }
                let length = Int(entryStart.loadUnaligned(as: UInt32.self))
                guard length > 0, entryStart.advanced(by: length) <= end else { break }
                if let entry = Self.parse(entryStart) { result.append(entry) }
                entryStart = entryStart.advanced(by: length)
            }
        }
        return result
    }

    /// Parses one packed entry. Layout: u32 length, attribute_set_t returned (5 x u32), then
    /// ATTR_CMN_ERROR (always right after the returned set), then the common attributes in bit
    /// order, then dir attributes, then file attributes. Every field is 4-byte aligned only.
    static func parse(_ start: UnsafeRawPointer) -> DiskEntry? {
        var p = start.advanced(by: 4)
        // attribute_set_t: commonattr, volattr, dirattr, fileattr, forkattr.
        let common = p.loadUnaligned(as: UInt32.self)
        let dir = p.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
        let file = p.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
        p = p.advanced(by: 20)

        if common & Attr.cmnError != 0 {
            let error = p.loadUnaligned(as: UInt32.self)
            p = p.advanced(by: 4)
            if error != 0 { return nil }
        }

        var name: String?
        if common & Attr.cmnName != 0 {
            // attrreference_t: Int32 offset (relative to this attrreference), UInt32 length incl. NUL.
            let offset = Int(p.loadUnaligned(as: Int32.self))
            let nameStart = p.advanced(by: offset).assumingMemoryBound(to: CChar.self)
            name = String(cString: nameStart)
            p = p.advanced(by: 8)
        }
        var device: Int64 = 0
        if common & Attr.cmnDevID != 0 {
            device = Int64(p.loadUnaligned(as: Int32.self))  // dev_t
            p = p.advanced(by: 4)
        }
        var objType: UInt32 = 0
        if common & Attr.cmnObjType != 0 {
            objType = p.loadUnaligned(as: UInt32.self)  // fsobj_type_t
            p = p.advanced(by: 4)
        }
        var created: Date?
        if common & Attr.cmnCrTime != 0 {
            created = readTimespec(p)
            p = p.advanced(by: 16)
        }
        var modified: Date?
        if common & Attr.cmnModTime != 0 {
            modified = readTimespec(p)
            p = p.advanced(by: 16)
        }
        var accessed: Date?
        if common & Attr.cmnAccTime != 0 {
            accessed = readTimespec(p)
            p = p.advanced(by: 16)
        }
        var inode: UInt64 = 0
        if common & Attr.cmnFileID != 0 {
            inode = p.loadUnaligned(as: UInt64.self)
            p = p.advanced(by: 8)
        }

        var isTrigger = false
        if dir & Attr.dirMountStatus != 0 {
            let status = p.loadUnaligned(as: UInt32.self)
            isTrigger = status & Attr.dirMountStatusTrigger != 0
            p = p.advanced(by: 4)
        }

        var linkCount: UInt32 = 1
        if file & Attr.fileLinkCount != 0 {
            linkCount = p.loadUnaligned(as: UInt32.self)
            p = p.advanced(by: 4)
        }
        var allocated: Int64 = 0
        if file & Attr.fileAllocSize != 0 {
            allocated = p.loadUnaligned(as: Int64.self)  // off_t
            p = p.advanced(by: 8)
        }

        guard let name, !name.isEmpty else { return nil }
        let kind: DiskEntry.Kind = switch objType {
        case VType.reg: .file
        case VType.dir: .directory
        case VType.lnk: .symlink
        default: .other
        }
        return DiskEntry(
            name: name,
            kind: kind,
            allocatedSize: kind == .directory ? 0 : allocated,
            modified: modified,
            accessed: accessed,
            created: created,
            device: device,
            inode: inode,
            linkCount: max(1, linkCount),
            isMountTrigger: isTrigger
        )
    }

    /// struct timespec on 64-bit Darwin: two 8-byte longs.
    private static func readTimespec(_ p: UnsafeRawPointer) -> Date {
        let seconds = p.loadUnaligned(as: Int64.self)
        let nanos = p.loadUnaligned(fromByteOffset: 8, as: Int64.self)
        return Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1e9)
    }

    static func error(_ code: Int32, path: String) -> FileSystemError {
        switch code {
        case EACCES, EPERM: .permissionDenied(path)
        case ENOENT: .notFound(path)
        case ENOTDIR: .notADirectory(path)
        default: .other("\(path): \(String(cString: strerror(code)))")
        }
    }
}
