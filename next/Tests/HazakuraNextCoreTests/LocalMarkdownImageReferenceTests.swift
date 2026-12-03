import Foundation
import HazakuraNextCore
import Testing

struct LocalMarkdownImageReferenceTests {
    private typealias ReferenceError = LocalMarkdownImageReference.ReferenceError

    @Test(arguments: [
        ("file:///books/AZaz09-._~.png", "file:///books/chapter.md", "AZaz09-._~.png"),
        ("file:///figure.JPG", "file:///chapter.MD", "figure.JPG"),
        ("file://localhost/books/figure.JpEg", "file:///books/chapter.MARKDOWN", "figure.JpEg"),
        ("file:///books/%63af%C3%A9/%C3%A9.png", "file:///books/caf%C3%A9/chapter.md", "%C3%A9.png"),
        ("file:///books/cafe%CC%81/e%CC%81.png", "file:///books/cafe%CC%81/chapter.md", "e%CC%81.png"),
        ("file:///books/%CC%81figure.png", "file:///books/chapter.md", "%CC%81figure.png"),
        ("file:///books/%252e%252e/photo%252f.png", "file:///books/%252e%252e/chapter.md", "photo%252f.png"),
    ])
    func usesOnlyTheEncodedLeaf(image: String, manuscript: String, encodedLeaf: String) throws {
        let result = try LocalMarkdownImageReference.make(image: url(image), manuscript: url(manuscript))
        #expect(result == "![](./\(encodedLeaf))")
    }

    @Test func encodesUTF8ControlsAndMarkdownOrURLPunctuation() throws {
        let image = try url("file:///books/%E6%8C%BF%E7%B5%B5%20%23%28%29%25%3F%5B%5D%5C%0A%C3%A9%F0%9F%8C%B8%3A%26%22.PNG")
        let manuscript = try url("file:///books/chapter.md")
        let result = try LocalMarkdownImageReference.make(image: image, manuscript: manuscript)
        #expect(result == "![](./%E6%8C%BF%E7%B5%B5%20%23%28%29%25%3F%5B%5D%5C%0A%C3%A9%F0%9F%8C%B8%3A%26%22.PNG)")
    }

    @Test(arguments: [
        ("/books/part/figure.png", "/books/chapter.md"),
        ("/books/figure.png", "/books/part/chapter.md"),
        ("/books-other/figure.png", "/books/chapter.md"),
        ("/Books/figure.png", "/books/chapter.md"),
        ("/books/caf%C3%A9/figure.png", "/books/cafe%CC%81/chapter.md"),
        ("/books/e%CC%81/figure.png", "/books/%C3%A9/chapter.md"),
    ])
    func requiresExactParentBytes(imagePath: String, manuscriptPath: String) throws {
        let image = try url("file://\(imagePath)")
        let manuscript = try url("file://\(manuscriptPath)")
        #expect(throws: ReferenceError.notSameDirectory) {
            try LocalMarkdownImageReference.make(image: image, manuscript: manuscript)
        }
    }

    @Test(arguments: [
        "https://example.invalid/books/figure.png",
        "file://example.invalid/books/figure.png",
        "file://user@localhost/books/figure.png",
        "file://localhost:/books/figure.png",
        "file:books/figure.png",
        "file:///books/figure.png?",
        "file:///books/figure.png#",
        "file:///books/figure.png?x=y",
        "file:///books/figure.png#fragment",
        "file:///books/fig%00ure.png",
        "file:///books/%FF.png",
        "file:///books/%C0%AF.png",
        "file:///books/%ED%A0%80.png",
    ])
    func rejectsNonLocalAndMalformedURLsInEitherSelection(literal: String) throws {
        try expectInvalidSelectionInEitherSlot(url(literal))
    }

    @Test func rejectsURLsWithABase() throws {
        let base = try url("file:///books/")
        let relative = try #require(URL(string: "figure.png", relativeTo: base))
        try expectInvalidSelectionInEitherSlot(relative)
    }

    @Test(arguments: [
        "file:///", "file:///books/figure.png/", "file:///books/figure.png%2f",
        "file:///books/./figure.png", "file:///books/../books/figure.png", "file:///books/.", "file:///books/..",
        "file:///books/%2E/figure.png", "file:///books/%2e./figure.png", "file:///books/.%2E/figure.png",
        "file:///books/%2E%2e/figure.png", "file:///books/%2e", "file:///books/%2E%2E",
        "file:///books/..%2Fbooks/figure.png", "file:///books%2ffigure.png", "file:///books/a%2Fb.png",
        "file:///books/figure.png/%CC%81/", "file:///books//figure.png", "file:////books/figure.png",
    ])
    func rejectsDotSegmentsSeparatorsAndDirectoryPaths(literal: String) throws {
        try expectInvalidSelectionInEitherSlot(url(literal))
    }

    @Test(arguments: ["chapter.txt", "chapter.mdown", "chapter", ".md", "chapter.mar%E2%84%AA%64own"])
    func rejectsUnsupportedManuscriptNames(name: String) throws {
        let image = try url("file:///books/figure.png")
        let manuscript = try url("file:///books/\(name)")
        #expect(throws: ReferenceError.unsupportedManuscript) {
            try LocalMarkdownImageReference.make(image: image, manuscript: manuscript)
        }
    }

    @Test(arguments: ["figure.gif", "figure.webp", "figure.svg", "figure.png.txt", "figure", ".png", "figure.png."])
    func rejectsUnsupportedImageNames(name: String) throws {
        let image = try url("file:///books/\(name)")
        let manuscript = try url("file:///books/chapter.md")
        #expect(throws: ReferenceError.unsupportedImage) {
            try LocalMarkdownImageReference.make(image: image, manuscript: manuscript)
        }
    }

    @Test(arguments: [
        ("figure.png", "figure.png"),
        ("./%66igure%2eJpEg", "figure.JpEg"),
        ("./%e6%8c%bf%e7%b5%b5%20%23%3f%5c.PNG", "%E6%8C%BF%E7%B5%B5%20%23%3F%5C.PNG"),
        ("./%CC%81figure.jpg", "%CC%81figure.jpg"),
        ("./photo%252f.png", "photo%252f.png"),
        ("./%2500.png", "%2500.png"),
    ])
    func parsesOnlyTheLeafAndMatchesTheSameSelectedName(destination: String, selectedName: String) throws {
        let leaf = try #require(LocalMarkdownImageReference.parse(url(destination)))
        let image = try url("file:///books/\(selectedName)")
        let manuscript = try url("file:///books/chapter.md")
        #expect(try LocalMarkdownImageReference.matches(leaf, image: image, manuscript: manuscript))
        let inserted = try LocalMarkdownImageReference.make(image: image, manuscript: manuscript)
        let markdown = try AttributedString(markdown: inserted)
        let insertedDestination = try #require(markdown.runs.compactMap { $0.imageURL }.first)
        #expect(LocalMarkdownImageReference.parse(insertedDestination) == leaf)
    }

    @Test(arguments: [
        "https://example.invalid/figure.png", "//example.invalid/figure.png", "//localhost/figure.png",
        "file:///books/figure.png", "file:figure.png", "data:image/png,figure.png", "C:figure.png",
        "/figure.png", "../figure.png", "part/figure.png", "./part/figure.png", "././figure.png",
        "~/figure.png", "figure.png/", "%2E/figure.png", "a%2Fb.png", "a%2fb.png", "./%2Ffigure.png",
        "figure%00.png", "./%FF.png", "%C0%AF.png", "figure%252epng",
        "figure.png?", "figure.png#", "figure.png?download=1", "figure.png#section",
        "./", ".", "..", ".png", "figure.gif", "figure.svg", "figure.png.txt",
    ])
    func rejectsIneligibleDestinations(destination: String) throws {
        #expect(try LocalMarkdownImageReference.parse(url(destination)) == nil)
    }

    @Test func rejectsDestinationWithBaseURL() throws {
        let base = try url("file:///books/")
        let destination = try #require(URL(string: "./figure.png", relativeTo: base))
        #expect(LocalMarkdownImageReference.parse(destination) == nil)
    }

    @Test(arguments: [
        ("figure.png", "Figure.png"),
        ("figure.JPG", "figure.jpg"),
        ("%C3%A9.png", "e%CC%81.png"),
        ("photo%252f.png", "photo%252F.png"),
    ])
    func doesNotFoldCaseNormalizeUnicodeOrDecodeTwice(destination: String, differentName: String) throws {
        let leaf = try #require(LocalMarkdownImageReference.parse(url(destination)))
        let otherLeaf = try #require(LocalMarkdownImageReference.parse(url(differentName)))
        let differentImage = try url("file:///books/\(differentName)")
        let manuscript = try url("file:///books/chapter.md")
        #expect(leaf != otherLeaf)
        #expect(try LocalMarkdownImageReference.matches(leaf, image: differentImage, manuscript: manuscript) == false)
    }

    @Test(arguments: [
        ("file:///Books/figure.png", "file:///books/chapter.md", ReferenceError.notSameDirectory),
        ("file:///books/caf%C3%A9/figure.png", "file:///books/cafe%CC%81/chapter.md", .notSameDirectory),
        ("file:///books/./figure.png", "file:///books/chapter.md", .invalidSelection),
        ("file:///books/figure.png", "file:///books/chapter.md#", .invalidSelection),
        ("file:///books/figure.png", "file:///books/chapter.txt", .unsupportedManuscript),
        ("file:///books/figure.gif", "file:///books/chapter.md", .unsupportedImage),
    ])
    func checksBothSelectionsBeforeNameMatching(
        image: String, manuscript: String, error: LocalMarkdownImageReference.ReferenceError
    ) throws {
        let leaf = try #require(LocalMarkdownImageReference.parse(url("./figure.png")))
        #expect(throws: error) {
            try LocalMarkdownImageReference.matches(leaf, image: url(image), manuscript: url(manuscript))
        }
    }

    // URL literals keep these tests lexical; no fixture paths are opened or probed.
    private func url(_ literal: String) throws -> URL {
        try #require(URL(string: literal, encodingInvalidCharacters: false))
    }

    private func expectInvalidSelectionInEitherSlot(_ invalid: URL) throws {
        let validImage = try url("file:///books/figure.png")
        let validManuscript = try url("file:///books/chapter.md")
        #expect(throws: ReferenceError.invalidSelection) {
            try LocalMarkdownImageReference.make(image: invalid, manuscript: validManuscript)
        }
        #expect(throws: ReferenceError.invalidSelection) {
            try LocalMarkdownImageReference.make(image: validImage, manuscript: invalid)
        }
    }
}
