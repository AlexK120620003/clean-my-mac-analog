import CleanCoreKit
import Darwin
import Foundation

/// Reads `kMDItemWhereFroms`, the extended attribute Safari, Chrome, Firefox and Mail write
/// on downloaded files (a binary plist array: file URL, then the referring page).
public struct MacDownloadSources: DownloadSourceReader {
    public init() {}

    static let attribute = "com.apple.metadata:kMDItemWhereFroms"

    public func whereFroms(for url: URL) -> [String] {
        url.withUnsafeFileSystemRepresentation { path -> [String] in
            guard let path else { return [] }
            let length = getxattr(path, Self.attribute, nil, 0, 0, XATTR_NOFOLLOW)
            guard length > 0, length < 64 * 1024 else { return [] }
            var data = Data(count: length)
            let read = data.withUnsafeMutableBytes { buffer in
                getxattr(path, Self.attribute, buffer.baseAddress, length, 0, XATTR_NOFOLLOW)
            }
            guard read == length,
                  let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
            return list
        }
    }
}
