import CleanCoreKit
import CoreServices
import Darwin
import Foundation

/// WP2 services for the real Mac: bulk reader, cached tree service, Spotlight dates and
/// walk options that understand the APFS System/Data volume group.
public enum MacDiskServices {
    public static func live(home: URL) -> DiskServices {
        let reader = BulkDirectoryReader()
        let options: @Sendable (String) -> WalkOptions = { MacDiskServices.walkOptions(root: $0) }
        return DiskServices(
            reader: reader,
            tree: WalkingDiskTreeService(reader: reader, cache: .standard(home: home), walkOptions: options),
            lastUsed: SpotlightLastUsed(),
            walkOptions: options
        )
    }

    /// Paths a walk never enters, unless the walk starts inside one of them:
    /// - /System/Volumes: holds the Data volume (already reached through the firmlinks of /Users,
    ///   /Applications, /Library, /private...), so walking it would count everything twice, plus
    ///   VM, Preboot, Update and other helper volumes.
    /// - /Volumes: other disks and network shares; a map of the startup disk stops there.
    /// - /dev: devfs, device nodes, not files.
    /// - /net, /home: autofs triggers; listing them can try to mount network shares and hang.
    /// - /.vol: volfs, a virtual view of every volume by id.
    static let excludedPaths = ["/System/Volumes", "/Volumes", "/dev", "/net", "/home", "/.vol"]

    public static func walkOptions(root: String) -> WalkOptions {
        let root = DiskPath.normalize(root)
        var options = WalkOptions()
        // Firmlinks join the read-only System volume and the Data volume into one tree under "/".
        // Both devices count as "the same volume" so the walk can pass through the firmlinks.
        let group = [device(of: "/"), device(of: "/System/Volumes/Data")].compactMap { $0 }
        if let rootDevice = device(of: root), group.contains(rootDevice) {
            options.allowedDevices = Set(group)
        }
        options.excludedPaths = excludedPaths.filter { !DiskPath.isInside(root, $0) }
        if root == "/" {
            options.expectedBytes = MacVolumeInfo().startupVolume()?.usedBytes
        }
        return options
    }

    static func device(of path: String) -> Int64? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Int64(st.st_dev)
    }
}

/// "Last opened" from Spotlight (kMDItemLastUsedDate). atime is unreliable on macOS.
/// Returns nil for files Spotlight does not index or never saw opened.
public struct SpotlightLastUsed: LastUsedDateProvider {
    public init() {}

    public func lastUsedDate(for url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}
