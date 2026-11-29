import Foundation

/// What `diskutil info -plist /` says about the drive behind the startup volume. Used for the
/// Disk panel subtitle ("APFS, internal SSD") and its "Verified" status pill.
public struct DriveInfo: Sendable, Equatable {
    public enum SMARTStatus: Sendable, Equatable {
        case verified
        case failing
        /// The drive does not report SMART (most external enclosures, disk images).
        case notSupported
        case other(String)

        public init(_ raw: String?) {
            switch raw?.lowercased() {
            case "verified"?: self = .verified
            case "failing"?: self = .failing
            case nil, ""?, "not supported"?: self = .notSupported
            case let text?: self = .other(text)
            }
        }
    }

    /// "APFS", "Mac OS Extended (Journaled)", ...
    public var fileSystem: String?
    public var isInternal: Bool?
    public var isSolidState: Bool?
    public var smart: SMARTStatus

    public init(fileSystem: String? = nil, isInternal: Bool? = nil, isSolidState: Bool? = nil, smart: SMARTStatus = .notSupported) {
        self.fileSystem = fileSystem
        self.isInternal = isInternal
        self.isSolidState = isSolidState
        self.smart = smart
    }

    /// "APFS, internal SSD"; parts that are unknown are left out.
    public var summary: String {
        var parts: [String] = []
        if let fileSystem, !fileSystem.isEmpty { parts.append(fileSystem) }
        var drive: [String] = []
        if let isInternal { drive.append(isInternal ? "internal" : "external") }
        if let isSolidState { drive.append(isSolidState ? "SSD" : "disk") }
        if !drive.isEmpty { parts.append(drive.joined(separator: " ")) }
        return parts.joined(separator: ", ")
    }

    /// Parses the dictionary of `diskutil info -plist <volume>`.
    public static func parse(_ plist: [String: Any]) -> DriveInfo {
        let fs = (plist["FilesystemName"] as? String) ?? (plist["FilesystemUserVisibleName"] as? String)
        return DriveInfo(
            fileSystem: fs,
            isInternal: Loose.bool(plist["Internal"]),
            isSolidState: Loose.bool(plist["SolidState"]),
            smart: SMARTStatus(plist["SMARTStatus"] as? String)
        )
    }

    public static func parse(plistData: Data) -> DriveInfo? {
        guard let dict = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else { return nil }
        return parse(dict)
    }
}

/// A mounted volume other than the startup disk: an external drive, a card or a disk image.
public struct MountedVolume: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable {
        case externalDrive, diskImage, network, other
    }

    public var name: String
    /// Mount point, "/Volumes/Samsung T7".
    public var path: String
    public var kind: Kind
    public var totalBytes: Int64
    public var availableBytes: Int64
    public var isEjectable: Bool

    public init(name: String, path: String, kind: Kind, totalBytes: Int64, availableBytes: Int64, isEjectable: Bool) {
        self.name = name
        self.path = path
        self.kind = kind
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.isEjectable = isEjectable
    }

    public var id: String { path }
    public var usedFraction: Double {
        totalBytes > 0 ? min(1, max(0, Double(totalBytes - availableBytes) / Double(totalBytes))) : 0
    }

    /// Which mounted volumes the panels list: everything the user plugged in or opened, never
    /// the startup disk or the hidden system volumes.
    public static func isUserVisible(path: String, isRoot: Bool, isInternal: Bool?, isEjectable: Bool, isRemovable: Bool) -> Bool {
        if isRoot || path == "/" { return false }
        if path.hasPrefix("/System/Volumes") || path.hasPrefix("/private/var") { return false }
        return isEjectable || isRemovable || isInternal == false
    }
}
