import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

/// An in-memory raster for viewing, with no reference to the selected file or its original bytes.
package struct LocalImagePreview: Sendable {
    package enum PreparationError: Error, Equatable {
        case inputTooLarge, unsupportedImage, invalidImage, dimensionsTooLarge
    }

    private static let maximumInputBytes = 4 * 1024 * 1024
    private static let maximumInputSide = 4096
    private static let maximumInputPixels = 12_000_000
    private static let maximumOutputSide = 1600

    package let image: CGImage

    private init(image: CGImage) {
        self.image = image
    }

    // Standalone documents follow the editor's image-open contract. Embedded manuscript
    // figures continue to use the smaller, single-frame PNG/JPEG admission below.
    package static let documentByteLimit = 20 * 1024 * 1024

    private static func documentType(named name: String) -> UTType? {
        switch (name as NSString).pathExtension.lowercased() {
        case "png": .png
        case "jpg", "jpeg": .jpeg
        case "gif": .gif
        case "webp": .webP
        default: nil
        }
    }

    package static func supportsDocument(named name: String) -> Bool { documentType(named: name) != nil }

    @concurrent
    package static func readDocument(from url: URL) async throws -> Self {
        let bytes: Data
        do { bytes = try SelectedFileBytes.readLocalFile(from: url, byteLimit: documentByteLimit) }
        catch SelectedTextFile.ReadError.tooLarge { throw PreparationError.inputTooLarge }
        return try prepareDocument(bytes, named: url.lastPathComponent)
    }

    static func prepareDocument(_ bytes: Data, named name: String) throws -> Self {
        guard bytes.count <= documentByteLimit else { throw PreparationError.inputTooLarge }
        guard let type = documentType(named: name) else { throw PreparationError.unsupportedImage }
        return try decode(bytes, as: type, document: true)
    }

    /// The caller owns any picker access. File I/O errors are returned unchanged.
    @concurrent
    package static func read(from url: URL) async throws -> Self {
        let bytes = try SelectedFileBytes.readLocalFile(from: url, byteLimit: maximumInputBytes)
        return try await prepare(bytes)
    }

    /// Nothing in the manuscript permits I/O: the caller supplies one explicitly selected file.
    /// An unrelated selection is neither opened nor substituted for the referenced image.
    @concurrent
    package static func readMatchingSibling(
        _ leaf: LocalMarkdownImageReference.Leaf, selectedImage: URL, manuscript: URL
    ) async throws -> Self? {
        try Task.checkCancellation()
        guard try LocalMarkdownImageReference.matches(leaf, image: selectedImage, manuscript: manuscript) else { return nil }
        return try await read(from: selectedImage)
    }

    @concurrent
    package static func prepare(_ bytes: Data) async throws -> Self {
        try Task.checkCancellation()
        guard bytes.count <= maximumInputBytes else { throw PreparationError.inputTooLarge }
        guard !bytes.isEmpty else { throw PreparationError.invalidImage }

        let expectedType: UTType
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            expectedType = .png
            try validateStaticPNG(bytes)
        } else if bytes.starts(with: [0xFF, 0xD8]) {
            expectedType = .jpeg
            // ImageIO can report complete even when a JPEG is truncated before its EOI marker.
            guard bytes.suffix(2).elementsEqual([0xFF, 0xD9]) else { throw PreparationError.invalidImage }
        } else {
            throw PreparationError.unsupportedImage
        }

        return try decode(bytes, as: expectedType, document: false)
    }

    private static func decode(_ bytes: Data, as expectedType: UTType, document: Bool) throws -> Self {
        try Task.checkCancellation()
        let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(bytes as CFData, readOptions),
              let detectedType = CGImageSourceGetType(source) else { throw PreparationError.invalidImage }
        guard detectedType as String == expectedType.identifier else { throw PreparationError.unsupportedImage }
        guard CGImageSourceGetStatus(source) == .statusComplete else { throw PreparationError.invalidImage }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw PreparationError.invalidImage }
        guard document || count == 1 else { throw PreparationError.unsupportedImage }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, readOptions) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0 else { throw PreparationError.invalidImage }
        // Bound the dimensions before decoding; the side checks also bound the multiplication.
        let sideLimit = document ? 16_384 : maximumInputSide
        let pixelLimit = document ? 64_000_000 : maximumInputPixels
        guard width <= sideLimit, height <= sideLimit, width * height <= pixelLimit else { throw PreparationError.dimensionsTooLarge }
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

        // Copy the oriented pixels into independent sRGB RGBA storage without a background.
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(
                data: nil, width: decoded.width, height: decoded.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw PreparationError.invalidImage }
        bitmap.setBlendMode(.copy)
        bitmap.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        let image = bitmap.makeImage()
        try Task.checkCancellation()
        guard let image else { throw PreparationError.invalidImage }
        return Self(image: image)
    }

    // ImageIO may accept a PNG that lacks IEND or has a damaged chunk. Also, a PNG
    // with APNG chunks can be reported as a single still image by the decoder.
    private static func validateStaticPNG(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                throw PreparationError.invalidImage
            }
            func word(_ offset: Int) -> UInt32 {
                UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }

            var offset = 8 // PNG signature already checked.
            var sawImageData = false
            while bytes.count - offset >= 12 { // length, type, CRC
                try Task.checkCancellation()
                let length = Int(word(offset))
                guard length <= bytes.count - offset - 12 else { throw PreparationError.invalidImage }
                let typeOffset = offset + 4
                let type = word(typeOffset)
                let crcOffset = typeOffset + 4 + length
                guard crc32(0, base.advanced(by: typeOffset), UInt32(4 + length)) == UInt(word(crcOffset)) else {
                    throw PreparationError.invalidImage
                }

                if offset == 8 || type == 0x4948_4452 { // IHDR
                    guard offset == 8, type == 0x4948_4452, length == 13 else {
                        throw PreparationError.invalidImage
                    }
                }
                offset = crcOffset + 4
                switch type {
                case 0x6163_544C, 0x6663_544C, 0x6664_4154: // acTL, fcTL, fdAT
                    throw PreparationError.unsupportedImage
                case 0x4944_4154: // IDAT
                    if length > 0 { sawImageData = true }
                case 0x4945_4E44: // IEND
                    guard length == 0, sawImageData, offset == bytes.count else {
                        throw PreparationError.invalidImage
                    }
                    return
                default:
                    break
                }
            }
            throw PreparationError.invalidImage
        }
    }
}
