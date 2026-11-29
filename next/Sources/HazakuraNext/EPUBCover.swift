import CoreGraphics
import Foundation
import HazakuraNextCore
import ImageIO
import UniformTypeIdentifiers

/// A normalized, in-memory JPEG for this export; never the selected file's original bytes.
struct EPUBCover: Sendable {
    enum PreparationError: Error, Equatable {
        case inputTooLarge, unsupportedImage, invalidImage, dimensionsTooLarge, outputTooLarge
    }

    static let maximumInputBytes = SelectedFileBytes.coverByteLimit
    private static let maximumOutputBytes = 4 * 1024 * 1024
    private static let maximumInputSide = 4096
    private static let maximumInputPixels = 12_000_000
    private static let maximumOutputSide = 1600

    let jpeg: Data

    private init(jpeg: Data) {
        self.jpeg = jpeg
    }

    /// Accept only the URL from the explicit cover picker; no path or original bytes
    /// are retained in the result. The caller owns any temporary file access.
    @concurrent
    static func read(from url: URL) async throws -> Self {
        let bytes = try await SelectedFileBytes.readCover(from: url)
        return try await prepare(bytes)
    }

    @concurrent
    static func prepare(_ bytes: Data) async throws -> Self {
        try Task.checkCancellation()
        guard bytes.count <= maximumInputBytes else { throw PreparationError.inputTooLarge }
        guard !bytes.isEmpty else { throw PreparationError.invalidImage }

        // Only send the two allowed signatures to ImageIO, then verify its detected type.
        let expectedType: UTType
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            expectedType = .png
        } else if bytes.starts(with: [0xFF, 0xD8]) {
            expectedType = .jpeg
        } else {
            throw PreparationError.unsupportedImage
        }

        let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(bytes as CFData, readOptions),
              let detectedType = CGImageSourceGetType(source) else { throw PreparationError.invalidImage }
        guard detectedType as String == expectedType.identifier else { throw PreparationError.unsupportedImage }
        guard CGImageSourceGetStatus(source) == .statusComplete else { throw PreparationError.invalidImage }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw PreparationError.invalidImage }
        guard count == 1 else { throw PreparationError.unsupportedImage }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, readOptions) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0 else { throw PreparationError.invalidImage }
        // Bound dimensions before decoding; the side checks also bound the multiplication.
        guard width <= maximumInputSide, height <= maximumInputSide,
              width * height <= maximumInputPixels else { throw PreparationError.dimensionsTooLarge }

        if expectedType == .png {
            // A frame count of one need not mean the PNG has no animation metadata.
            let container = CGImageSourceCopyProperties(source, nil) as? [String: Any] ?? [:]
            guard !hasAPNGProperties(container), !hasAPNGProperties(properties) else {
                throw PreparationError.unsupportedImage
            }
        }
        try Task.checkCancellation()

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumOutputSide,
        ] as CFDictionary
        let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
        try Task.checkCancellation()
        guard let decoded, CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              (1...maximumOutputSide).contains(decoded.width),
              (1...maximumOutputSide).contains(decoded.height) else { throw PreparationError.invalidImage }

        // Bake in orientation and flatten transparency onto white pixels in a fresh sRGB bitmap.
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(
                data: nil, width: decoded.width, height: decoded.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { throw PreparationError.invalidImage }
        let bounds = CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height)
        bitmap.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        bitmap.fill(bounds)
        bitmap.draw(decoded, in: bounds)
        let flattened = bitmap.makeImage()
        try Task.checkCancellation()
        guard let flattened else { throw PreparationError.invalidImage }

        // Encode only the rendered pixels: do not copy source metadata or embedded thumbnails.
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PreparationError.invalidImage
        }
        CGImageDestinationAddImage(destination, flattened, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        let encoded = CGImageDestinationFinalize(destination)
        try Task.checkCancellation()
        guard encoded, output.length > 0 else { throw PreparationError.invalidImage }
        guard output.length <= maximumOutputBytes else { throw PreparationError.outputTooLarge }
        let jpeg = Data(referencing: output)
        try Task.checkCancellation()
        return Self(jpeg: jpeg)
    }

    private static func hasAPNGProperties(_ properties: [String: Any]) -> Bool {
        guard let png = properties[kCGImagePropertyPNGDictionary as String] as? [String: Any] else { return false }
        return [
            kCGImagePropertyAPNGLoopCount,
            kCGImagePropertyAPNGFrameInfoArray,
            kCGImagePropertyAPNGDelayTime,
            kCGImagePropertyAPNGUnclampedDelayTime,
        ].contains { png[$0 as String] != nil }
    }
}
