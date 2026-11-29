import AppKit
import CleanCoreKit
import Foundation

/// Real file system, read-only. Sizes are allocated sizes (`totalFileAllocatedSize`).
public struct MacFileSystem: FileSystem {
    public let homeDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey,
    ]

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Self.keys, options: [])
        } catch let error as NSError {
            throw Self.map(error, path: url.path)
        }
    }

    public func info(at url: URL) throws -> FileInfo {
        // URL resource values use lstat semantics for isSymbolicLink; never resolve the link.
        do {
            let values = try url.resourceValues(forKeys: Set(Self.keys))
            let isSymlink = values.isSymbolicLink ?? false
            return FileInfo(
                url: url,
                isDirectory: (values.isDirectory ?? false) && !isSymlink,
                isSymlink: isSymlink,
                allocatedSize: Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0),
                modified: values.contentModificationDate
            )
        } catch let error as NSError {
            throw Self.map(error, path: url.path)
        }
    }

    /// Faster than the protocol default: one enumerator with prefetched keys, no symlink following.
    public func allocatedSizeRecursive(at url: URL) throws -> Int64 {
        let root = try info(at: url)
        guard root.isDirectory else { return root.allocatedSize }
        var total = root.allocatedSize
        var seenInodes = Set<UInt64>()
        let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Self.keys + [.fileResourceIdentifierKey, .linkCountKey],
            options: [],
            errorHandler: { _, _ in true }
        )
        while let child = enumerator?.nextObject() as? URL {
            guard let values = try? child.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .linkCountKey, .isDirectoryKey]) else { continue }
            // Count hard-linked files once.
            if (values.linkCount ?? 1) > 1, values.isDirectory != true,
               let id = (try? child.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
               let inode = (id as? NSNumber)?.uint64Value ?? (id as? Int).map(UInt64.init) {
                if !seenInodes.insert(inode).inserted { continue }
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    private static func map(_ error: NSError, path: String) -> FileSystemError {
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError): return .permissionDenied(path)
        case (NSCocoaErrorDomain, NSFileReadNoSuchFileError), (NSCocoaErrorDomain, NSFileNoSuchFileError): return .notFound(path)
        case (NSPOSIXErrorDomain, Int(EPERM)), (NSPOSIXErrorDomain, Int(EACCES)): return .permissionDenied(path)
        default:
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain, underlying.code == Int(EPERM) || underlying.code == Int(EACCES) {
                return .permissionDenied(path)
            }
            return .other(error.localizedDescription)
        }
    }
}

/// The only place that actually moves or deletes files. Called exclusively by `SafeRemover`.
public struct MacFileOperations: FileOperations {
    public init() {}

    public func trashItem(at url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    public func volumeAvailableCapacity(for url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}

public struct MacVolumeInfo: VolumeInfoService {
    public init() {}

    public func startupVolume() -> VolumeUsage? {
        let root = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]
        guard let v = try? root.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity else { return nil }
        let available = Int64(v.volumeAvailableCapacity ?? 0)
        let important = v.volumeAvailableCapacityForImportantUsage ?? available
        return VolumeUsage(
            name: v.volumeLocalizedName ?? "Macintosh HD",
            totalBytes: Int64(total),
            availableBytes: available,
            purgeableBytes: max(0, important - available)
        )
    }
}

public enum RunningApps {
    @MainActor
    public static func bundleIdentifiers() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}

extension MacFileOperations {
    public func restoreItem(from trashURL: URL, to originalURL: URL) throws {
        guard !FileManager.default.fileExists(atPath: originalURL.path) else {
            throw FileSystemError.other("Original location is in use: \(originalURL.path)")
        }
        try FileManager.default.createDirectory(at: originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: trashURL, to: originalURL)
    }
}
