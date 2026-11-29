import Foundation

/// Everything WP7 registers in `AppEnvironment` (one line there). Walking comes from
/// `DiskServices` (WP2); this adds reading file contents and, on macOS, Vision features.
public struct DuplicateServices: Sendable {
    public let contentReader: FileContentReader
    /// nil where Vision is not available (demo mode, Linux): Similar Photos is then disabled.
    public let imageFeatures: ImageFeatureExtractor?

    public init(contentReader: FileContentReader, imageFeatures: ImageFeatureExtractor?) {
        self.contentReader = contentReader
        self.imageFeatures = imageFeatures
    }
}
