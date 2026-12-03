import CoreGraphics
import Foundation
@testable import HazakuraNext
import ImageIO
import Testing
import UniformTypeIdentifiers

struct EPUBCoverTests {
    @Test func boundsTheJPEGAndFlattensTransparentPNG() async throws {
        let input = try Self.raster(width: 2000, height: 1000, type: .png, transparent: true)
        let cover = try await EPUBCover.prepare(input)
        let output = try #require(CGImageSourceCreateWithData(cover.jpeg as CFData, nil))
        #expect(CGImageSourceGetType(output) as String? == UTType.jpeg.identifier)
        #expect(CGImageSourceGetCount(output) == 1)
        let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
        #expect(image.width == 1600 && image.height == 800)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                           bytesPerRow: 4, space: colorSpace,
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
        #expect((0..<3).allSatisfy { rgb[$0] >= 250 })
    }

    @Test func appliesJPEGOrientationWithoutCopyingEXIF() async throws {
        let comment = "SyntheticOriginalCoverComment"
        let input = try Self.raster(width: 60, height: 120, type: .jpeg, properties: [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: comment]
        ])
        let source = try #require(CGImageSourceCreateWithData(input as CFData, nil))
        let exif = Self.properties(source)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        try #require(exif?[kCGImagePropertyExifUserComment] as? String == comment)
        let cover = try await EPUBCover.prepare(input)
        let output = try #require(CGImageSourceCreateWithData(cover.jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
        #expect(image.width == 120 && image.height == 60)
        let outputEXIF = Self.properties(output)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(outputEXIF?[kCGImagePropertyExifUserComment] == nil)
        #expect(cover.jpeg.range(of: Data(comment.utf8)) == nil)
    }

    @Test func rejectsUnboundedUnsupportedAndIncompleteImages() async throws {
        typealias Failure = EPUBCover.PreparationError
        await #expect(throws: Failure.inputTooLarge) {
            try await EPUBCover.prepare(Data(count: 4 * 1024 * 1024 + 1))
        }
        let gif = try Self.raster(width: 10, height: 10, type: .gif)
        await #expect(throws: Failure.unsupportedImage) { try await EPUBCover.prepare(gif) }
        let truncatedPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        await #expect(throws: Failure.invalidImage) { try await EPUBCover.prepare(truncatedPNG) }
        let longImage = try Self.raster(width: 4097, height: 1, type: .png)
        await #expect(throws: Failure.dimensionsTooLarge) { try await EPUBCover.prepare(longImage) }
        let tooManyPixels = try Self.raster(width: 3500, height: 3500, type: .png)
        await #expect(throws: Failure.dimensionsTooLarge) { try await EPUBCover.prepare(tooManyPixels) }
    }

    // A single displayed frame still carries acTL/fcTL animation chunks.
    @Test func rejectsOneFrameAPNG() async throws {
        let bytes = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAACGFjVEwAAAABAAAAALQt6aAAAAAaZmNUTAAAAAAAAAABAAAAAQAAAAAAAAAAAAEACgAAWn8w0AAAAAxJREFUeJxjYAg4AQABbAEZ2nCjxAAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        await #expect(throws: EPUBCover.PreparationError.unsupportedImage) { try await EPUBCover.prepare(bytes) }
    }

    @Test func cancelledPreparationNeverReturnsACover() async throws {
        let bytes = try Self.raster(width: 32, height: 32, type: .png)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await EPUBCover.prepare(bytes)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    static func raster(width: Int, height: Int, type: UTType, transparent: Bool = false,
                       properties: [CFString: Any] = [:]) throws -> Data {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: colorSpace,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if transparent { bitmap.clear(bounds) } else {
            bitmap.setFillColor(red: 0, green: 0.3, blue: 0.8, alpha: 1)
            bitmap.fill(bounds)
        }
        let image = try #require(bitmap.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func properties(_ source: CGImageSource) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }
}
