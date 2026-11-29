import CleanCoreKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

/// WP7 services for the real Mac.
public enum MacDuplicateServices {
    public static func live() -> DuplicateServices {
        DuplicateServices(contentReader: POSIXFileContentReader(), imageFeatures: VisionImageFeatures())
    }
}

/// Similar Photos features from Vision. The image is decoded once as a 512 px thumbnail
/// (ImageIO, EXIF orientation applied), which feeds the feature print, the sharpness measure
/// and, on macOS 15+, the aesthetics score. Full-size decoding is never needed.
public struct VisionImageFeatures: ImageFeatureExtractor {
    public let thumbnailSize: Int

    public init(thumbnailSize: Int = 512) {
        self.thumbnailSize = thumbnailSize
    }

    public func features(forImageAt path: String) throws -> ImageFeatures {
        let url = URL(fileURLWithPath: path)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            throw FileSystemError.other("\(path): not an image")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let thumbOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions) else {
            throw FileSystemError.other("\(path): could not decode")
        }

        let request = VNGenerateImageFeaturePrintRequest()
        // Revision 2 (macOS 14+) gives unit-length vectors; SimilarityLevel thresholds assume it.
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        var requests: [VNRequest] = [request]
        var aestheticsRequest: VNRequest?
        if #available(macOS 15.0, *) {
            let aesthetics = VNCalculateImageAestheticsScoresRequest()
            requests.append(aesthetics)
            aestheticsRequest = aesthetics
        }
        try handler.perform(requests)
        guard let observation = request.results?.first else {
            throw FileSystemError.other("\(path): no feature print")
        }

        var aestheticsScore: Double?
        if #available(macOS 15.0, *), let scores = (aestheticsRequest as? VNCalculateImageAestheticsScoresRequest)?.results?.first {
            aestheticsScore = Double(scores.overallScore)
        }

        return ImageFeatures(
            vector: Self.vector(from: observation),
            pixelWidth: width > 0 ? width : image.width,
            pixelHeight: height > 0 ? height : image.height,
            sharpness: Self.sharpness(of: image),
            aesthetics: aestheticsScore,
            captureDate: Self.captureDate(properties)
        )
    }

    static func vector(from observation: VNFeaturePrintObservation) -> [Float] {
        let count = observation.elementCount
        return observation.data.withUnsafeBytes { raw -> [Float] in
            switch observation.elementType {
            case .float:
                return Array(raw.bindMemory(to: Float.self).prefix(count))
            case .double:
                return raw.bindMemory(to: Double.self).prefix(count).map { Float($0) }
            default:
                return []
            }
        }
    }

    /// Variance of a 4-neighbour Laplacian on a 256 px grayscale copy. Blurry shots score low.
    static func sharpness(of image: CGImage) -> Double? {
        let maxSide = 256
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(3, Int(Double(image.width) * scale))
        let h = max(3, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var sum = 0.0
        var sumSquares = 0.0
        var n = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Double(pixels[y * w + x])
                let lap = Double(pixels[y * w + x - 1]) + Double(pixels[y * w + x + 1])
                    + Double(pixels[(y - 1) * w + x]) + Double(pixels[(y + 1) * w + x]) - 4 * c
                sum += lap
                sumSquares += lap * lap
                n += 1
            }
        }
        guard n > 0 else { return nil }
        let mean = sum / n
        return sumSquares / n - mean * mean
    }

    static func captureDate(_ properties: [CFString: Any]) -> Date? {
        guard let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: raw)
    }
}
