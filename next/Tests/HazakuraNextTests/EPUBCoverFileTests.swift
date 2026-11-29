import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import ImageIO
import Testing
import UniformTypeIdentifiers

struct EPUBCoverFileTests {
    private typealias ReadError = SelectedTextFile.ReadError

    @Test(arguments: [19, 37])
    func readsPNGAsJPEGWithoutChangingTheSelectedFile(_ width: Int) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "表紙 #?%:@.png")
            let png = try EPUBCoverTests.raster(width: width, height: 23, type: .png)
            try png.write(to: url)

            let cover = try await EPUBCover.read(from: url)

            let source = try #require(CGImageSourceCreateWithData(cover.jpeg as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
            #expect(CGImageSourceGetCount(source) == 1)
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == width)
            #expect(image.height == 23)
            #expect(try Data(contentsOf: url) == png)
        }
    }

    @Test func rejectsLeafAndAncestorSymlinks() async throws {
        try await withFixture { folder in
            let real = folder.appending(path: "real", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
            let cover = real.appending(path: "cover.png")
            let png = try EPUBCoverTests.raster(width: 19, height: 23, type: .png)
            try png.write(to: cover)

            let leafLink = folder.appending(path: "leaf.png")
            let ancestorLink = folder.appending(path: "ancestor", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: leafLink, withDestinationURL: cover)
            try FileManager.default.createSymbolicLink(at: ancestorLink, withDestinationURL: real)

            for url in [leafLink, ancestorLink.appending(path: "cover.png")] {
                await #expect(throws: ReadError.accessDenied) {
                    try await EPUBCover.read(from: url)
                }
            }
            #expect(try Data(contentsOf: cover) == png)
        }
    }

    @Test func rejectsDirectoryAndFIFO() async throws {
        try await withFixture { folder in
            let fifo = folder.appending(path: "pipe.png")
            let created = fifo.withUnsafeFileSystemRepresentation { path in
                path.map { Darwin.mkfifo($0, 0o600) } ?? -1
            }
            try #require(created == 0)
            // Keep a writer present so even a regressed blocking open doesn't wait for one.
            let keeper = fifo.withUnsafeFileSystemRepresentation { path in
                path.map { Darwin.open($0, O_RDWR | O_NONBLOCK | O_CLOEXEC) } ?? -1
            }
            try #require(keeper >= 0)
            defer { _ = Darwin.close(keeper) }

            for url in [folder, fifo] {
                await #expect(throws: ReadError.notRegularFile) {
                    try await EPUBCover.read(from: url)
                }
            }
        }
    }

    @Test func enforcesFourMiBAtTheFileReadBoundary() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "sized.png")
            let limit = 4 * 1024 * 1024
            // Exactly at the limit, the bytes reach image validation instead of failing the file read.
            try Data(count: limit).write(to: url)
            await #expect(throws: EPUBCover.PreparationError.unsupportedImage) {
                try await EPUBCover.read(from: url)
            }
            try Data(count: limit + 1).write(to: url)
            await #expect(throws: ReadError.tooLarge) {
                try await EPUBCover.read(from: url)
            }
        }
    }

    private enum InvalidLocation: String, CaseIterable {
        case query, fragment, user, encodedUser, port, emptyPort, oversizedPort, nonLocalHost, relative, nonFile
    }

    @Test(arguments: InvalidLocation.allCases)
    private func rejectsURLsWithInvalidLocations(_ variant: InvalidLocation) async throws {
        try await withFixture { folder in
            let selected = folder.appending(path: "cover.png")
            try EPUBCoverTests.raster(width: 19, height: 23, type: .png).write(to: selected)
            let path = selected.path(percentEncoded: true)
            // Except for the non-file scheme, each invalid URL names the fixture if its extra form is ignored.
            let candidate: URL? = switch variant {
            case .query: URL(string: "\(selected.absoluteString)?selected=copy")
            case .fragment: URL(string: "\(selected.absoluteString)#cover")
            case .user: URL(string: "file://sample@localhost\(path)")
            case .encodedUser: URL(string: "file://%FF@localhost\(path)")
            case .port: URL(string: "file://localhost:99\(path)")
            case .emptyPort: URL(string: "file://localhost:\(path)")
            case .oversizedPort: URL(string: "file://localhost:999999999999999999999999\(path)")
            case .nonLocalHost: URL(string: "file://example.invalid\(path)")
            case .relative: URL(string: "./cover.png", relativeTo: folder)
            case .nonFile: URL(string: "data:,not-a-local-file")
            }
            let url = try #require(candidate)
            if variant == .relative { try #require(url.baseURL != nil) }
            await #expect(throws: ReadError.invalidLocation) {
                try await EPUBCover.read(from: url)
            }
        }
    }

    @Test(arguments: [false, true])
    func preCancelledReadThrowsCancellationRatherThanReturningACoverOrLocationError(_ invalidURL: Bool) async throws {
        try await withFixture { folder in
            let selected = folder.appending(path: "cover.png")
            try EPUBCoverTests.raster(width: 19, height: 23, type: .png).write(to: selected)
            let url = invalidURL ? try #require(URL(string: "\(selected.absoluteString)#cover")) : selected

            await #expect(throws: CancellationError.self) {
                try await withThrowingTaskGroup(of: EPUBCover.self) { group in
                    group.cancelAll()
                    group.addTask { try await EPUBCover.read(from: url) }
                    return try await group.next()
                }
            }
        }
    }

    private func withFixture(_ test: (URL) async throws -> Void) async throws {
        // realpath removes aliases such as /var before the no-symlink reader sees the fixture.
        let root = try FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            let resolved = try #require(path.flatMap { Darwin.realpath($0, nil) })
            defer { Darwin.free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        }
        var template = root.appending(path: "hazakura-cover-file-XXXXXX").path.utf8CString
        let folder = try template.withUnsafeMutableBufferPointer { buffer in
            // mkdtemp atomically creates an isolated directory with owner-only permissions.
            let path = try #require(buffer.baseAddress.flatMap { Darwin.mkdtemp($0) })
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        try await test(folder)
    }
}
