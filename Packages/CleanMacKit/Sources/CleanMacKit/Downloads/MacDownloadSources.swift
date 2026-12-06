import CleanCoreKit
import Darwin
import Foundation

/// Reads `kMDItemWhereFroms`, the extended attribute Safari, Chrome, Firefox and Mail write
/// on downloaded files (a binary plist array: file URL, then the referring page).
public struct MacDownloadSources: DownloadSourceReader {
    public init() {}

    static let attribute = "com.apple.metadata:kMDItemWhereFroms"

    public func whereFroms(for url: URL) -> [String] {
        guard let data = Self.attributeData(Self.attribute, of: url),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return list
    }

    public func savingApp(for url: URL) -> String? {
        guard let data = Self.attributeData("com.apple.quarantine", of: url), let text = String(data: data, encoding: .utf8) else { return nil }
        return QuarantineAttribute.app(from: text)
    }

    private static func attributeData(_ name: String, of url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length > 0, length < 64 * 1024 else { return nil }
            var data = Data(count: length)
            let read = data.withUnsafeMutableBytes { buffer in
                getxattr(path, name, buffer.baseAddress, length, 0, XATTR_NOFOLLOW)
            }
            return read == length ? data : nil
        }
    }
}
