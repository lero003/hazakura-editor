import CoreGraphics
import Darwin
import Foundation
import HazakuraNextCore
import ImageIO
import Testing
import UniformTypeIdentifiers

struct LocalImagePreviewTests {
    private typealias PreparationError = LocalImagePreview.PreparationError
    private typealias ReadError = SelectedTextFile.ReadError

    @Test func listedImageRequiresTheObservedFileAndMatchingFormat() async throws {
        try await withFixture { folder in
            let data = try Self.raster(width: 18, height: 9, type: .png)
            let url = folder.appending(path: "表紙.PNG")
            try data.write(to: url)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            let preview = try await catalog.readImageDocument(id, from: folder)
            #expect(preview.image.width == 18)
            try data.write(to: url, options: .atomic)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readImageDocument(id, from: folder)
            }
            let mislabeled = folder.appending(path: "表紙.webp")
            try data.write(to: mislabeled)
            await #expect(throws: PreparationError.unsupportedImage) {
                try await LocalImagePreview.readDocument(from: mislabeled)
            }
        }
    }

    @Test func reducesTheLongSideWithoutFlatteningPNGAlpha() async throws {
        let png = try Self.raster(width: 2_000, height: 1_000, type: .png, alpha: 0.5)
        let preview = try await LocalImagePreview.prepare(png)
        #expect(preview.image.width == 1_600)
        #expect(preview.image.height == 800)

        let sample = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        sample.setBlendMode(.copy)
        sample.draw(preview.image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgba = try #require(sample.data).assumingMemoryBound(to: UInt8.self)
        #expect((126...129).contains(rgba[3]), "Expected the rendered pixel to stay half transparent")
    }

    @Test func readsTheExactJPEGWithoutChangingIt() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "挿絵 #?%:@.jpeg")
            let jpeg = try Self.raster(width: 19, height: 23, type: .jpeg)
            try jpeg.write(to: url)
            let manager = FileManager.default
            try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)
            let before = try manager.attributesOfItem(atPath: url.path)
            let fileNumber = try #require(before[.systemFileNumber] as? NSNumber)
            let modified = try #require(before[.modificationDate] as? Date)

            let preview = try await LocalImagePreview.read(from: url)
            #expect(preview.image.width == 19)
            #expect(preview.image.height == 23)
            #expect(try Data(contentsOf: url) == jpeg)
            let after = try manager.attributesOfItem(atPath: url.path)
            #expect(after[.systemFileNumber] as? NSNumber == fileNumber)
            #expect(after[.modificationDate] as? Date == modified)
        }
    }

    @Test func readsOnlyTheExplicitlySelectedMatchingSibling() async throws {
        try await withFixture { folder in
            let manuscript = folder.appending(path: "原稿.md")
            let png = try Self.raster(width: 7, height: 4, type: .png)
            let selected = folder.appending(path: "挿絵 (#%).png")
            try png.write(to: selected, options: .withoutOverwriting)
            let source = try LocalMarkdownImageReference.make(image: selected, manuscript: manuscript)
            let projected = try await MarkdownPreview.renderForWorkspacePreview(source)
            guard case let .rendered(blocks) = projected else {
                Issue.record("The generated image reference must render a preview block.")
                return
            }
            let run = try #require(blocks.first?.runs.first)
            #expect(run.text == "［画像］")
            let leaf = try #require(run.siblingImage)
            let preview = try #require(try await LocalImagePreview.readMatchingSibling(
                leaf, selectedImage: selected, manuscript: manuscript
            ))
            #expect(preview.image.width == 7 && preview.image.height == 4)
            #expect(try Data(contentsOf: selected) == png)
            #expect(FileManager.default.fileExists(atPath: manuscript.path) == false)

            // This URL does not exist; any attempted read would throw instead of returning nil.
            let wrongFile = folder.appending(path: "not-selected.png")
            #expect(try await LocalImagePreview.readMatchingSibling(
                leaf, selectedImage: wrongFile, manuscript: manuscript
            ) == nil)
            let wrongFolder = folder.appending(path: "elsewhere/挿絵 (#%).png")
            await #expect(throws: LocalMarkdownImageReference.ReferenceError.notSameDirectory) {
                try await LocalImagePreview.readMatchingSibling(leaf, selectedImage: wrongFolder, manuscript: manuscript)
            }
        }
    }

    @Test func matchingASiblingNameDoesNotAuthorizeFollowingALink() async throws {
        try await withFixture { folder in
            let manuscript = folder.appending(path: "draft.md")
            let original = folder.appending(path: "other.png")
            let selected = folder.appending(path: "figure.png")
            let png = try Self.raster(width: 3, height: 2, type: .png)
            try png.write(to: original, options: .withoutOverwriting)
            try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: original)
            let destination = try #require(URL(string: "./figure.png"))
            let leaf = try #require(LocalMarkdownImageReference.parse(destination))
            await #expect(throws: ReadError.accessDenied) {
                try await LocalImagePreview.readMatchingSibling(leaf, selectedImage: selected, manuscript: manuscript)
            }
            #expect(try Data(contentsOf: original) == png)
        }
    }

    @Test func doesNotTrustTheFileExtension() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "disguised.png")
            let gif = try Self.raster(width: 3, height: 2, type: .gif)
            try gif.write(to: url)
            await #expect(throws: PreparationError.unsupportedImage) { try await LocalImagePreview.read(from: url) }
            #expect(try Data(contentsOf: url) == gif)
        }
    }

    @Test func rejectsAnIncompletePNGDespiteItsSignature() async {
        let signatureOnly = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        await #expect(throws: PreparationError.invalidImage) { try await LocalImagePreview.prepare(signatureOnly) }
    }

    @Test(arguments: [(UTType.png, 12), (UTType.jpeg, 2)])
    func rejectsMissingEndMarkers(type: UTType, endMarkerBytes: Int) async throws {
        let complete = try Self.raster(width: 3, height: 2, type: type)
        // Drop only IEND (PNG) or EOI (JPEG); some decoders still report a complete image.
        let incomplete = Data(complete.dropLast(endMarkerBytes))
        await #expect(throws: PreparationError.invalidImage) { try await LocalImagePreview.prepare(incomplete) }
    }

    @Test func rejectsAChangedPNGChunkWithTheOriginalChecksum() async throws {
        var bytes = try Self.raster(width: 3, height: 2, type: .png)
        // The 13-byte IHDR is first. Change its CRC without changing dimensions or image data.
        bytes[32] ^= 1
        await #expect(throws: PreparationError.invalidImage) { try await LocalImagePreview.prepare(bytes) }
    }

    @Test func rejectsOneFrameAPNG() async throws {
        // A single 1×1 frame with acTL/fcTL animation chunks.
        let bytes = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAACGFjVEwAAAABAAAAALQt6aAAAAAaZmNUTAAAAAAAAAABAAAAAQAAAAAAAAAAAAEACgAAWn8w0AAAAAxJREFUeJxjYAg4AQABbAEZ2nCjxAAAAABJRU5ErkJggg=="
        ))
        await #expect(throws: PreparationError.unsupportedImage) { try await LocalImagePreview.prepare(bytes) }
    }

    @Test(arguments: [(4_097, 1), (4_000, 3_001)])
    func rejectsTheSideAndPixelLimitsIndependently(width: Int, height: Int) async throws {
        // A 1-bit image crosses the dimension limit without allocating a large RGBA bitmap.
        let rowBytes = (width + 7) / 8
        let provider = try #require(CGDataProvider(data: Data(count: rowBytes * height) as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let png = try Self.encoded(image, as: .png)
        await #expect(throws: PreparationError.dimensionsTooLarge) { try await LocalImagePreview.prepare(png) }
    }

    @Test func enforcesFourMiBOnBothEntryPoints() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "sized.png")
            var bytes = Data(count: 4 * 1024 * 1024)
            try bytes.write(to: url)
            // At the exact limit, the bytes reach format validation instead of failing the read.
            await #expect(throws: PreparationError.unsupportedImage) { try await LocalImagePreview.read(from: url) }
            bytes.append(0)
            await #expect(throws: PreparationError.inputTooLarge) { try await LocalImagePreview.prepare(bytes) }
            try bytes.write(to: url)
            await #expect(throws: ReadError.tooLarge) { try await LocalImagePreview.read(from: url) }
        }
    }

    @Test func rejectsLeafAndAncestorSymlinksWithoutChangingTheOriginal() async throws {
        try await withFixture { folder in
            let realFolder = folder.appending(path: "real", directoryHint: .isDirectory)
            let manager = FileManager.default
            try manager.createDirectory(at: realFolder, withIntermediateDirectories: false)
            let original = realFolder.appending(path: "image.png")
            let png = try Self.raster(width: 3, height: 2, type: .png)
            try png.write(to: original)
            let leafLink = folder.appending(path: "leaf.png")
            let parentLink = folder.appending(path: "parent", directoryHint: .isDirectory)
            try manager.createSymbolicLink(at: leafLink, withDestinationURL: original)
            try manager.createSymbolicLink(at: parentLink, withDestinationURL: realFolder)

            for candidate in [leafLink, parentLink.appending(path: "image.png")] {
                await #expect(throws: ReadError.accessDenied) { try await LocalImagePreview.read(from: candidate) }
            }
            #expect(try Data(contentsOf: original) == png)
        }
    }

    @Test func preCancelledPreparationDoesNotReturnAnImage() async throws {
        let png = try Self.raster(width: 3, height: 2, type: .png)
        await #expect(throws: CancellationError.self) {
            try await withThrowingTaskGroup(of: LocalImagePreview.self) { group in
                group.cancelAll()
                group.addTask { try await LocalImagePreview.prepare(png) }
                return try await group.next()
            }
        }
    }

    private static func raster(width: Int, height: Int, type: UTType, alpha: CGFloat = 1) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setBlendMode(.copy)
        context.setFillColor(red: 0.8, green: 0.2, blue: 0.4, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try encoded(#require(context.makeImage()), as: type)
    }

    private static func encoded(_ image: CGImage, as type: UTType) throws -> Data {
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    private func withFixture(_ body: (URL) async throws -> Void) async throws {
        // Resolve system aliases such as /var before constructing any fixture paths.
        let root = try FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            let resolved = try #require(path.flatMap { Darwin.realpath($0, nil) })
            defer { Darwin.free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        }
        var template = root.appending(path: "hazakura-local-image-XXXXXX").path.utf8CString
        let folder = try template.withUnsafeMutableBufferPointer { buffer in
            let path = try #require(buffer.baseAddress.flatMap { Darwin.mkdtemp($0) })
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }
}
