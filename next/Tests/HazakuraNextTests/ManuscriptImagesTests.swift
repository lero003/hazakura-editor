import Foundation
@testable import HazakuraNext
import Testing

@MainActor struct ManuscriptImagesTests {
    @Test func relativeImageKeepsTheSelectedDirectorySpelling() throws {
        let folder = URL(filePath: "/private/tmp").appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manuscript = folder.appending(path: "book.md")
        let path = try #require(URL(string: "./drafts/../%E3%82%AC.png"))
        let reference = try #require(ManuscriptImages.Reference(path, manuscript: manuscript))
        let expected = folder.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        #expect(reference.url.path(percentEncoded: false).utf8.elementsEqual(("/" + expected + "/ガ.png").utf8))
    }

    @Test func deniedReferencesCauseNoFileOrNetworkRead() async throws {
        let loader = ManuscriptImages()
        let manuscript = URL(filePath: "/synthetic/chapters/book.md")
        for path in ["../art/picture.jpg", "https://example.invalid/cat.png"] {
            let url = try #require(URL(string: path))
            let ref = try #require(ManuscriptImages.Reference(url, manuscript: manuscript))
            #expect(try await loader.read(ref, for: UUID(), options: .init()) == nil)
        }
        for path in ["http://example.invalid/x.png", "https://user@example.invalid/x.png", "//example.invalid/x.png",
                     "file:///synthetic/image.png", "data:text/html,test", "./assets%2Fsecret.png"] {
            #expect(ManuscriptImages.Reference(try #require(URL(string: path)), manuscript: manuscript) == nil)
        }
    }
}
