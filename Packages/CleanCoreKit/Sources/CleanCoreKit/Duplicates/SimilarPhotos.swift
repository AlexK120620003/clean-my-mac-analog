import Foundation

// WP7: photos that look alike (bursts, edits, resized exports). Feature vectors come from
// Vision (`VNGenerateImageFeaturePrintRequest`, CleanMacKit); grouping and "keep best" are
// plain logic here so they run in Linux tests.

/// What an extractor knows about one image.
public struct ImageFeatures: Sendable {
    /// Unit-length feature vector (Vision feature print revision 2: 768 floats).
    public let vector: [Float]
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Variance of the Laplacian on a small grayscale copy: higher is sharper.
    public let sharpness: Double?
    /// Vision aesthetics score (-1...1) where the OS has it (macOS 15+).
    public let aesthetics: Double?
    /// EXIF capture date, when present.
    public let captureDate: Date?

    public init(vector: [Float], pixelWidth: Int, pixelHeight: Int, sharpness: Double? = nil,
                aesthetics: Double? = nil, captureDate: Date? = nil) {
        self.vector = vector
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.sharpness = sharpness
        self.aesthetics = aesthetics
        self.captureDate = captureDate
    }
}

public protocol ImageFeatureExtractor: Sendable {
    func features(forImageAt path: String) throws -> ImageFeatures
}

/// How alike photos must look to be grouped. Distances are Euclidean between unit vectors.
/// Calibrated on 2026-11-29 (macOS 27.2, revision 2) with 17 photos and 5 edits of each
/// (JPEG quality 35, resized, cropped, two shifted crops): edits of one photo stayed under
/// 0.56 (90% under 0.4), different photos stayed above 0.51.
public enum SimilarityLevel: String, CaseIterable, Sendable, Codable {
    case strict, balanced, loose

    public var threshold: Float {
        switch self {
        case .strict: 0.3
        case .balanced: 0.4
        case .loose: 0.5
        }
    }

    public var title: String {
        switch self {
        case .strict: "Nearly identical"
        case .balanced: "Similar"
        case .loose: "Loosely similar"
        }
    }
}

public struct SimilarPhoto: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let allocatedSize: Int64
    public let modified: Date?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let sharpness: Double?
    public let aesthetics: Double?
    public let captureDate: Date?
    /// Distance to the group's best photo (0 for the best one).
    public var distance: Float

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { (path as NSString).lastPathComponent }
    public var date: Date? { captureDate ?? modified }
    public var pixels: Int { pixelWidth * pixelHeight }
}

public struct SimilarPhotoGroup: Sendable, Hashable, Identifiable {
    public let id: String
    public var photos: [SimilarPhoto]
    /// Suggested keeper.
    public var bestIndex: Int

    public var best: SimilarPhoto { photos[bestIndex] }
    public var totalBytes: Int64 { photos.reduce(0) { $0 + $1.allocatedSize } }
    /// What removing every photo but the best frees.
    public var extraBytes: Int64 { totalBytes - best.allocatedSize }
}

public enum SimilarPhotoGrouper {
    public struct Input: Sendable {
        public let path: String
        public let allocatedSize: Int64
        public let modified: Date?
        public let features: ImageFeatures

        public init(path: String, allocatedSize: Int64, modified: Date?, features: ImageFeatures) {
            self.path = path
            self.allocatedSize = allocatedSize
            self.modified = modified
            self.features = features
        }
    }

    /// Greedy clustering in date order. A photo joins the closest group whose first photo is
    /// within `threshold` and whose other photos are all within `threshold * 1.25`, so a chain
    /// of slightly different shots does not merge unrelated photos into one big group.
    public static func group(_ inputs: [Input], threshold: Float, isCancelled: () -> Bool = { false }) -> [SimilarPhotoGroup] {
        let ordered = inputs.sorted {
            let a = $0.features.captureDate ?? $0.modified ?? .distantPast
            let b = $1.features.captureDate ?? $1.modified ?? .distantPast
            return a != b ? a < b : $0.path < $1.path
        }
        let shots = ordered.map { isScreenshot(path: $0.path, features: $0.features) }
        var clusters: [[Int]] = []
        for (index, input) in ordered.enumerated() {
            if index % 256 == 0, isCancelled() { return [] }
            var bestCluster: Int?
            var bestDistance = Float.greatestFiniteMagnitude
            // Screenshots of text or code all look alike to Vision, so they only group when
            // nearly identical, and never with camera photos.
            let t = shots[index] ? min(threshold, screenshotThreshold) : threshold
            let limit = t * 1.25
            for (c, members) in clusters.enumerated() where shots[members[0]] == shots[index] {
                let d = distance(input.features.vector, ordered[members[0]].features.vector)
                guard d < t, d < bestDistance else { continue }
                if members.dropFirst().allSatisfy({ distance(input.features.vector, ordered[$0].features.vector) <= limit }) {
                    bestCluster = c
                    bestDistance = d
                }
            }
            if let c = bestCluster { clusters[c].append(index) } else { clusters.append([index]) }
        }

        return clusters.filter { $0.count > 1 }.map { members in
            var photos = members.map { i -> SimilarPhoto in
                let input = ordered[i]
                return SimilarPhoto(path: input.path, allocatedSize: input.allocatedSize, modified: input.modified,
                                    pixelWidth: input.features.pixelWidth, pixelHeight: input.features.pixelHeight,
                                    sharpness: input.features.sharpness, aesthetics: input.features.aesthetics,
                                    captureDate: input.features.captureDate, distance: 0)
            }
            let best = bestIndex(photos)
            let bestVector = ordered[members[best]].features.vector
            for (k, i) in members.enumerated() {
                photos[k].distance = k == best ? 0 : distance(ordered[i].features.vector, bestVector)
            }
            return SimilarPhotoGroup(id: String(StableHash.fnv1a(photos.map(\.path).joined(separator: "\n")), radix: 16),
                                     photos: photos, bestIndex: best)
        }
        .sorted { $0.extraBytes != $1.extraBytes ? $0.extraBytes > $1.extraBytes : $0.id < $1.id }
    }

    /// Grouping threshold for screenshots, whatever the chosen level.
    public static let screenshotThreshold: Float = 0.2

    /// macOS, CleanShot and iOS screenshot names, or a PNG without a camera capture date.
    public static func isScreenshot(path: String, features: ImageFeatures) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        let prefixes = ["screenshot", "screen shot", "cleanshot", "снимок экрана", "bildschirmfoto", "capture d", "captura de pantalla"]
        if prefixes.contains(where: name.hasPrefix) { return true }
        return name.hasSuffix(".png") && features.captureDate == nil
    }

    /// "Keep best": first drop photos with clearly fewer pixels than the largest (a resized
    /// export is never the best copy, whatever it scores on a thumbnail). Then keep the photos
    /// that score close to the top, by aesthetics when every photo has it, otherwise sharpness.
    /// Scores come from a small thumbnail and cannot see JPEG compression, so near-ties go to
    /// more pixels, then the bigger (less compressed) file, then the newer one.
    public static func bestIndex(_ photos: [SimilarPhoto]) -> Int {
        guard photos.count > 1 else { return 0 }
        let maxPixels = photos.map(\.pixels).max() ?? 0
        let eligible = photos.indices.filter { Double(photos[$0].pixels) >= 0.75 * Double(maxPixels) }
        let useAesthetics = eligible.allSatisfy { photos[$0].aesthetics != nil }
        func score(_ i: Int) -> Double {
            useAesthetics ? photos[i].aesthetics ?? 0 : photos[i].sharpness ?? 0
        }
        let top = eligible.map(score).max() ?? 0
        let tolerance = useAesthetics ? 0.05 : abs(top) * 0.1
        let contenders = eligible.filter { score($0) >= top - tolerance }
        return contenders.max { a, b in
            if photos[a].pixels != photos[b].pixels { return photos[a].pixels < photos[b].pixels }
            if photos[a].allocatedSize != photos[b].allocatedSize { return photos[a].allocatedSize < photos[b].allocatedSize }
            let sa = score(a), sb = score(b)
            if abs(sa - sb) > 1e-9 { return sa < sb }
            return (photos[a].date ?? .distantPast) < (photos[b].date ?? .distantPast)
        } ?? 0
    }

    /// Euclidean distance, 8 lanes at a time.
    public static func distance(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        var sum = SIMD8<Float>()
        var i = 0
        a.withUnsafeBytes { ra in
            b.withUnsafeBytes { rb in
                let stride = MemoryLayout<Float>.stride
                while i + 8 <= n {
                    let va = ra.loadUnaligned(fromByteOffset: i * stride, as: SIMD8<Float>.self)
                    let vb = rb.loadUnaligned(fromByteOffset: i * stride, as: SIMD8<Float>.self)
                    let d = va - vb
                    sum += d * d
                    i += 8
                }
            }
        }
        var total = sum.sum()
        while i < n {
            let d = a[i] - b[i]
            total += d * d
            i += 1
        }
        return total.squareRoot()
    }
}

// MARK: - Scanner

public enum PhotoKinds {
    public static let extensions: Set<String> = [
        "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "webp", "bmp",
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2",
    ]

    public static func isPhoto(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return extensions.contains(name[name.index(after: dot)...].lowercased())
    }
}

public struct SimilarPhotoProgress: Sendable {
    public let currentPath: String
    public let photosFound: Int
    public let photosAnalyzed: Int
    /// nil while walking.
    public let fraction: Double?
}

public struct SimilarPhotoResult: Sendable {
    public let root: String
    public let groups: [SimilarPhotoGroup]
    public let photosAnalyzed: Int
    public let unreadable: [String]
    public let inaccessible: [String]
    public let level: SimilarityLevel
    public let startedAt: Date
    public let finishedAt: Date
    /// Kept so the level can change without analysing every photo again.
    public let inputs: [SimilarPhotoGrouper.Input]
}

public enum SimilarPhotoEvent: Sendable {
    case progress(SimilarPhotoProgress)
    case finished(SimilarPhotoResult)
}

/// Walks like the duplicate scan, keeps images of at least 50 KB, computes features with
/// bounded parallelism, then groups.
public struct SimilarPhotoScanner: Sendable {
    public let duplicates: DuplicateScanner
    public let extractor: ImageFeatureExtractor
    public var concurrency: Int

    public init(duplicates: DuplicateScanner, extractor: ImageFeatureExtractor, concurrency: Int = 4) {
        self.duplicates = duplicates
        self.extractor = extractor
        self.concurrency = concurrency
    }

    public func scan(options: DuplicateScanOptions, level: SimilarityLevel) -> AsyncThrowingStream<SimilarPhotoEvent, Error> {
        let walker = duplicates.walker(for: options)
        let root = DiskPath.normalize(options.root)
        let minimum = max(1, options.minimumSize)
        let extractor = self.extractor
        let finder = DuplicateFinder(reader: duplicates.reader, concurrency: concurrency)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let started = Date()
                    let found = CandidateList()
                    let summary = try await walker.walk(root, onFile: { file in
                        guard !file.isPackage, file.countedSize >= minimum, PhotoKinds.isPhoto(file.entry.name),
                              !LargeFilesScanner.isInsidePackageOrBlocked(file.path) else { return }
                        found.append(DuplicateCandidate(path: file.path, allocatedSize: file.entry.allocatedSize,
                                                        modified: file.entry.modified, device: file.entry.device,
                                                        inode: file.entry.inode))
                    }, onProgress: { p in
                        continuation.yield(.progress(SimilarPhotoProgress(currentPath: p.currentPath, photosFound: found.count,
                                                                          photosAnalyzed: 0, fraction: nil)))
                    })
                    let photos = found.all.sorted { $0.path < $1.path }
                    let counter = HashCounter()
                    let analysed: [SimilarPhotoGrouper.Input?] = try await finder.boundedMap(photos) { photo in
                        let features = try? extractor.features(forImageAt: photo.path)
                        let done = counter.add(files: 1, bytes: 0)
                        continuation.yield(.progress(SimilarPhotoProgress(
                            currentPath: photo.path, photosFound: photos.count, photosAnalyzed: done.files,
                            fraction: Double(done.files) / Double(max(1, photos.count))
                        )))
                        return features.map {
                            SimilarPhotoGrouper.Input(path: photo.path, allocatedSize: photo.allocatedSize, modified: photo.modified, features: $0)
                        }
                    }
                    let inputs = analysed.compactMap { $0 }
                    let unreadable = zip(photos, analysed).filter { $0.1 == nil }.map(\.0.path)
                    let groups = SimilarPhotoGrouper.group(inputs, threshold: level.threshold, isCancelled: { Task.isCancelled })
                    try Task.checkCancellation()
                    continuation.yield(.finished(SimilarPhotoResult(
                        root: root, groups: groups, photosAnalyzed: inputs.count, unreadable: unreadable,
                        inaccessible: summary.inaccessible, level: level, startedAt: started, finishedAt: Date(), inputs: inputs
                    )))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Removal items for photos the user picked on the Similar Photos tab. The best photo of a
/// group is kept unless the user picked it too, and never every photo of a group.
public enum SimilarPhotoRemoval {
    public static func items(groups: [SimilarPhotoGroup], selection: Set<String>, home: String) -> (items: [ScanItem], skippedGroups: Int) {
        var items: [ScanItem] = []
        var skipped = 0
        for group in groups {
            let chosen = group.photos.filter { selection.contains($0.path) }
            guard !chosen.isEmpty else { continue }
            guard chosen.count < group.photos.count else { skipped += 1; continue }
            let kept = group.photos.first { !selection.contains($0.path) }
            for photo in chosen {
                items.append(ScanItem(
                    url: photo.url, sizeBytes: photo.allocatedSize, isDirectory: false, moduleID: .duplicates,
                    categoryID: "similar-photo", risk: .review, selectedByDefault: false,
                    reason: "Looks like \(kept.map { PathFormat.abbreviated($0.path, home: home) } ?? "another photo")",
                    lastUsed: photo.modified, requiresAdmin: false, mode: .trash
                ))
            }
        }
        return (items, skipped)
    }
}
