import CoreGraphics
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import ImageIO
import Testing
import UniformTypeIdentifiers

struct MarkdownEPUBExportTests {
    private let figureSourceComment = "FixtureFigureOriginalComment"

    @Test func buildsEPUB3FromReaderChapterRangesInOrder() async throws {
        let files = try await exportedFiles("""
            前書き

            # 同じ < &

            一章の本文

            > ## 引用見出し
            > 引用本文

            - # リスト内見出し

            ### 小見出し

            ---

            ## 同じ < &

            原稿末尾
            """)
        let expectedHrefs = ["chapter-1.xhtml", "chapter-2.xhtml", "chapter-3.xhtml"]
        #expect(Set(files.keys) == Set(["mimetype", "META-INF/container.xml", "EPUB/package.opf", "EPUB/nav.xhtml"]
            + expectedHrefs.map { "EPUB/" + $0 }))
        #expect(files["mimetype"] == Data("application/epub+zip".utf8))

        let container = try document("META-INF/container.xml", in: files, namespace: "urn:oasis:names:tc:opendocument:xmlns:container")
        let rootfile = try #require(nodes("rootfile", in: container).first as? XMLElement)
        #expect(rootfile.attribute(forName: "full-path")?.stringValue == "EPUB/package.opf")
        #expect(rootfile.attribute(forName: "media-type")?.stringValue == "application/oebps-package+xml")

        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        let root = try #require(package.rootElement())
        #expect(root.attribute(forName: "version")?.stringValue == "3.0")
        #expect(try nodes("title", in: package).map(\.stringValue) == ["Hazakura Editor"])
        #expect(try nodes("language", in: package).map(\.stringValue) == ["und"])
        let id = try #require(nodes("identifier", in: package).first as? XMLElement)
        #expect(root.attribute(forName: "unique-identifier")?.stringValue == id.attribute(forName: "id")?.stringValue)
        let identifier = try #require(id.stringValue)
        try #require(identifier.hasPrefix("urn:uuid:"))
        #expect(UUID(uuidString: String(identifier.dropFirst("urn:uuid:".count))) != nil)
        let modified = try #require(nodes("meta", in: package).first as? XMLElement)
        #expect(modified.attribute(forName: "property")?.stringValue == "dcterms:modified")
        let timestamp = try #require(modified.stringValue)
        #expect(timestamp.count == 20 && timestamp.hasSuffix("Z"))
        #expect(ISO8601DateFormatter().date(from: timestamp) != nil)

        let manifest = try nodes("item", in: package).compactMap { $0 as? XMLElement }
        let ids = manifest.compactMap { $0.attribute(forName: "id")?.stringValue }
        let hrefs = manifest.compactMap { $0.attribute(forName: "href")?.stringValue }
        #expect(Set(ids).count == 4)
        #expect(Set(hrefs) == Set(["nav.xhtml"] + expectedHrefs))
        #expect(manifest.allSatisfy { $0.attribute(forName: "media-type")?.stringValue == "application/xhtml+xml" })
        let navItem = try #require(manifest.first { $0.attribute(forName: "href")?.stringValue == "nav.xhtml" })
        #expect(navItem.attribute(forName: "properties")?.stringValue == "nav")
        let spine = try nodes("itemref", in: package).compactMap { ($0 as? XMLElement)?.attribute(forName: "idref")?.stringValue }
        let itemsById = zip(ids, hrefs)
        #expect(spine.compactMap { id in itemsById.first { $0.0 == id }?.1 } == expectedHrefs)

        let nav = try document("EPUB/nav.xhtml", in: files)
        let navElements = try nodes("nav", in: nav)
        try #require(navElements.count == 1)
        let toc = try #require(navElements.first as? XMLElement)
        #expect(toc.attribute(forLocalName: "type", uri: "http://www.idpf.org/2007/ops")?.stringValue == "toc")
        let links = try nodes("a", in: nav).compactMap { $0 as? XMLElement }
        #expect(links.compactMap { $0.attribute(forName: "href")?.stringValue } == expectedHrefs)
        #expect(links.map(\.stringValue) == ["前書き", "同じ < &", "同じ < &"])

        let intro = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("p", in: intro).map(\.stringValue) == ["前書き"])
        let first = try document("EPUB/chapter-2.xhtml", in: files)
        #expect(try nodes("h1", in: first).map(\.stringValue) == ["同じ < &", "リスト内見出し"])
        #expect(try nodes("h2", in: first).map(\.stringValue) == ["引用見出し"])
        #expect(try nodes("h3", in: first).map(\.stringValue) == ["小見出し"])
        #expect(try nodes("hr", in: first).count == 1)
        #expect(try nodes("p", in: first).map(\.stringValue) == ["一章の本文", "引用本文"])
        let last = try document("EPUB/chapter-3.xhtml", in: files)
        #expect(try nodes("h2", in: last).map(\.stringValue) == ["同じ < &"])
        #expect(try nodes("p", in: last).map(\.stringValue) == ["原稿末尾"])
    }

    @Test(arguments: [false, true])
    func usesOnlyExplicitMetadataWithoutChangingPathsOrChapterTitles(_ book: Bool) async throws {
        let title = "../桜 <&> \"題\""
        let author = "著者 & </dc:creator><script>文字</script>"
        let metadata = try MarkdownEPUBExport.Metadata(title: "  \(title)　", author: " \(author) ", language: .japanese)
        let source = "# ManuscriptHeadingMarker\n\n本文"
        let data = if book {
            try await MarkdownEPUBExport.renderBook(sources: [manuscript(source, title: "PrivateFilenameMarker.md"), manuscript("第二稿")], metadata: metadata)
        } else {
            try await MarkdownEPUBExport.render(source: source, metadata: metadata)
        }
        let files = try storedFiles(data)
        let chapterPaths = (1...(book ? 2 : 1)).map { "EPUB/chapter-\($0).xhtml" }
        #expect(Set(files.keys) == Set(["mimetype", "META-INF/container.xml", "EPUB/package.opf", "EPUB/nav.xhtml"] + chapterPaths))
        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        #expect(try nodes("title", in: package).map(\.stringValue) == [title])
        #expect(try nodes("creator", in: package).map(\.stringValue) == [author])
        #expect(try nodes("language", in: package).map(\.stringValue) == ["ja"])
        #expect(try nodes("script", in: package).isEmpty)
        let rawPackage = String(decoding: try #require(files["EPUB/package.opf"]), as: UTF8.self)
        #expect(!rawPackage.contains("PrivateFilenameMarker") && !rawPackage.contains("ManuscriptHeadingMarker"))
        for path in chapterPaths + ["EPUB/nav.xhtml"] {
            let xhtml = try document(path, in: files)
            let root = try #require(xhtml.rootElement())
            #expect(root.attribute(forName: "lang")?.stringValue == "ja")
            #expect(root.attribute(forLocalName: "lang", uri: "http://www.w3.org/XML/1998/namespace")?.stringValue == "ja")
            let text = String(decoding: try #require(files[path]), as: UTF8.self)
            #expect(!text.contains("../桜") && !text.contains("著者"))
        }
        let chapter = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("title", in: chapter).map(\.stringValue) == [book ? "原稿 1" : "ManuscriptHeadingMarker"])
    }

    @Test(arguments: [false, true])
    func embedsOnePreparedCoverWithoutChangingTheChapterNavigation(_ book: Bool) async throws {
        let cover = try await EPUBCover.prepare(EPUBCoverTests.raster(width: 64, height: 96, type: .png))
        let source = "# はじめ\n\n本文 ![外部画像](https://example.invalid/never-read)"
        let metadata = try MarkdownEPUBExport.Metadata(title: "試験用の本", language: book ? .english : .japanese)
        let data = if book {
            try await MarkdownEPUBExport.renderBook(sources: [manuscript(source), manuscript("次の原稿")], metadata: metadata, cover: cover)
        } else {
            try await MarkdownEPUBExport.render(source: source, metadata: metadata, cover: cover)
        }
        let files = try storedFiles(data)
        let paths = (1...(book ? 2 : 1)).map { "chapter-\($0).xhtml" }
        #expect(Set(files.keys) == Set(["mimetype", "META-INF/container.xml", "EPUB/package.opf", "EPUB/nav.xhtml",
                                       "EPUB/cover.jpg", "EPUB/cover.xhtml"] + paths.map { "EPUB/" + $0 }))
        #expect(files["EPUB/cover.jpg"] == cover.jpeg)
        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        let items = try nodes("item", in: package).compactMap { $0 as? XMLElement }
        let image = try #require(items.first { $0.attribute(forName: "properties")?.stringValue == "cover-image" })
        #expect(image.attribute(forName: "media-type")?.stringValue == "image/jpeg")
        #expect(image.attribute(forName: "href")?.stringValue == "cover.jpg")
        let spine = try nodes("itemref", in: package).compactMap { ($0 as? XMLElement)?.attribute(forName: "idref")?.stringValue }
        #expect(spine == ["cover"] + (1...paths.count).map { "chapter-\($0)" })
        let coverPage = try document("EPUB/cover.xhtml", in: files)
        let imageNodes = try nodes("img", in: coverPage)
        try #require(imageNodes.count == 1)
        let embedded = try #require(imageNodes.first as? XMLElement)
        #expect(embedded.attribute(forName: "src")?.stringValue == "cover.jpg")
        let coverLabel = book ? "Cover" : "表紙"
        #expect(embedded.attribute(forName: "alt")?.stringValue == coverLabel)
        #expect(try nodes("title", in: coverPage).map(\.stringValue) == [coverLabel])
        let nav = try document("EPUB/nav.xhtml", in: files)
        #expect(try nodes("a", in: nav).compactMap { ($0 as? XMLElement)?.attribute(forName: "href")?.stringValue } == paths)
        let chapter = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("img", in: chapter).isEmpty)
        let chapterBytes = try #require(files["EPUB/chapter-1.xhtml"])
        #expect(chapterBytes.range(of: Data("never-read".utf8)) == nil)
    }

    @Test(arguments: [false, true])
    func embedsOnlyTheSelectedFigureInItsChapterAndKeepsTheCoverSeparate(_ withCover: Bool) async throws {
        let source = """
            前書き

            # 第一章

            ![先の参照](./unstored-figure.jpg)

            # 第二章

            本文の前

            ![リモート](https://example.invalid/unstored-figure.jpg)

            ![挿絵 &quot; onerror=&quot;表示 &amp; &#60;x&#62; &#39;](unstored-figure.jpg)

            本文の後
            """
        let metadata = try MarkdownEPUBExport.Metadata(title: "試験用の本", language: .japanese)
        let cover = withCover ? try await preparedCover() : nil
        let archive = try await MarkdownEPUBExport.renderIncludingFigure(
            source: source, metadata: metadata, cover: cover, blockIndex: 6,
            leaf: figureLeaf(), image: figureRaster()
        )
        let files = try storedFiles(archive)
        let chapterIDs = ["chapter-1", "chapter-2", "chapter-3"]
        let chapterHrefs = chapterIDs.map { $0 + ".xhtml" }
        let coverHrefs = withCover ? ["cover.xhtml", "cover.jpg"] : []
        let manifestHrefs = ["nav.xhtml", "body-figure.png"] + chapterHrefs + coverHrefs
        let expectedPaths = ["mimetype", "META-INF/container.xml", "EPUB/package.opf"]
            + manifestHrefs.map { "EPUB/" + $0 }
        #expect(Set(files.keys) == Set(expectedPaths))
        #expect(EPUBStoredArchive.hasMimetypePrefix(archive))

        let png = try #require(files["EPUB/body-figure.png"])
        #expect(png.count <= 1_024 * 1_024)
        #expect(png.range(of: Data(figureSourceComment.utf8)) == nil)
        let image = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        #expect(CGImageSourceGetType(image) as String? == UTType.png.identifier)
        #expect(CGImageSourceGetCount(image) == 1)
        #expect(exifComment(in: image) == nil)
        let raster = try #require(CGImageSourceCreateImageAtIndex(image, 0, nil))
        #expect(raster.width == 23 && raster.height == 11)

        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        let manifest = try nodes("item", in: package).compactMap { $0 as? XMLElement }
        #expect(manifest.count == manifestHrefs.count)
        #expect(Set(manifest.compactMap { $0.attribute(forName: "href")?.stringValue }) == Set(manifestHrefs))
        let manifestIDs = manifest.compactMap { $0.attribute(forName: "id")?.stringValue }
        #expect(Set(manifestIDs) == Set(["nav", "body-figure"] + chapterIDs + (withCover ? ["cover", "cover-image"] : [])))
        let xhtmlIDs = ["nav"] + chapterIDs + (withCover ? ["cover"] : [])
        for id in xhtmlIDs {
            let item = try #require(manifest.first { $0.attribute(forName: "id")?.stringValue == id })
            #expect(item.attribute(forName: "href")?.stringValue == id + ".xhtml")
            #expect(item.attribute(forName: "media-type")?.stringValue == "application/xhtml+xml")
            #expect(item.attribute(forName: "properties")?.stringValue == (id == "nav" ? "nav" : nil))
        }
        let figureItem = try #require(manifest.first { $0.attribute(forName: "id")?.stringValue == "body-figure" })
        #expect(figureItem.attribute(forName: "href")?.stringValue == "body-figure.png")
        #expect(figureItem.attribute(forName: "media-type")?.stringValue == "image/png")
        #expect(figureItem.attribute(forName: "properties") == nil)
        let coverItems = manifest.filter { $0.attribute(forName: "properties")?.stringValue == "cover-image" }
        #expect(coverItems.compactMap { $0.attribute(forName: "href")?.stringValue } == (withCover ? ["cover.jpg"] : []))
        let spine = try nodes("itemref", in: package).compactMap { ($0 as? XMLElement)?.attribute(forName: "idref")?.stringValue }
        #expect(spine == (withCover ? ["cover"] : []) + chapterIDs)

        let nav = try document("EPUB/nav.xhtml", in: files)
        let navLinks = try nodes("a", in: nav).compactMap { $0 as? XMLElement }
        #expect(navLinks.compactMap { $0.attribute(forName: "href")?.stringValue } == chapterHrefs)
        #expect(navLinks.map(\.stringValue) == ["前書き", "第一章", "第二章"])
        #expect(try nodes("img", in: nav).isEmpty)
        if let cover {
            let coverItem = try #require(coverItems.first)
            #expect(coverItem.attribute(forName: "id")?.stringValue == "cover-image")
            #expect(coverItem.attribute(forName: "media-type")?.stringValue == "image/jpeg")
            #expect(files["EPUB/cover.jpg"] == cover.jpeg)
            let coverPage = try document("EPUB/cover.xhtml", in: files)
            let images = try nodes("img", in: coverPage).compactMap { $0 as? XMLElement }
            #expect(images.count == 1)
            #expect(images.first?.attribute(forName: "src")?.stringValue == "cover.jpg")
            #expect(images.first?.attribute(forName: "alt")?.stringValue == "表紙")
        }

        let intro = try document("EPUB/chapter-1.xhtml", in: files)
        let first = try document("EPUB/chapter-2.xhtml", in: files)
        for chapter in [intro, first] {
            #expect(try nodes("img", in: chapter).isEmpty)
            #expect(try chapter.nodes(forXPath: "//*[@href or @src or @srcset]").isEmpty)
        }
        #expect(try nodes("p", in: first).map(\.stringValue) == ["［画像：先の参照］"])
        let second = try document("EPUB/chapter-3.xhtml", in: files)
        let body = try second.nodes(forXPath: "//*[local-name()='body']/*")
        #expect(body.map(\.localName) == ["h1", "p", "p", "figure", "p"])
        #expect(try nodes("p", in: second).map(\.stringValue) == ["本文の前", "［画像：リモート］", "本文の後"])
        let images = try nodes("img", in: second)
        try #require(images.count == 1)
        let figure = try #require(images.first as? XMLElement)
        #expect(figure.parent?.localName == "figure")
        #expect(figure.attribute(forName: "src")?.stringValue == "body-figure.png")
        #expect(figure.attribute(forName: "alt")?.stringValue == "挿絵 \" onerror=\"表示 & <x> '")
        #expect(Set((figure.attributes ?? []).compactMap(\.name)) == ["src", "alt"])
        #expect(try second.nodes(forXPath: "//*[@href or @src or @srcset or @onerror]").count == 1)
        #expect(try nodes("x", in: second).isEmpty)
        for path in expectedPaths where path.hasSuffix(".xml") || path.hasSuffix(".opf") || path.hasSuffix(".xhtml") {
            let xml = String(decoding: try #require(files[path]), as: UTF8.self)
            #expect(xml.contains("unstored-figure.jpg") == false)
            #expect(xml.contains("example.invalid") == false)
        }
    }

    @Test(arguments: [false, true])
    func ordinarySingleAndBookExportsKeepTheEligibleReferenceAsText(_ book: Bool) async throws {
        let source = "# 見出し\n\n![図版](./unstored-figure.jpg)"
        let data = if book {
            try await MarkdownEPUBExport.renderBook(sources: [manuscript(source), manuscript("次の原稿")])
        } else {
            try await MarkdownEPUBExport.render(source: source)
        }
        let files = try storedFiles(data)
        let chapterPaths = book ? ["EPUB/chapter-1.xhtml", "EPUB/chapter-2.xhtml"] : ["EPUB/chapter-1.xhtml"]
        #expect(Set(files.keys) == Set(["mimetype", "META-INF/container.xml", "EPUB/package.opf", "EPUB/nav.xhtml"] + chapterPaths))
        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        let items = try nodes("item", in: package).compactMap { $0 as? XMLElement }
        #expect(items.allSatisfy { $0.attribute(forName: "media-type")?.stringValue == "application/xhtml+xml" })
        for path in chapterPaths {
            let chapter = try document(path, in: files)
            #expect(try nodes("img", in: chapter).isEmpty)
            #expect(try nodes("figure", in: chapter).isEmpty)
        }
        let first = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("p", in: first).map(\.stringValue) == ["［画像：図版］"])
    }

    @Test(arguments: [0, 1, 3, 4])
    func refusesAnUnmatchedPositionRatherThanEmbeddingAnotherOccurrence(_ blockIndex: Int) async throws {
        let source = """
            本文

            ![リモート](https://example.invalid/unstored-figure.jpg)

            ![図版](./unstored-figure.jpg)

            ![別の図版](./other.png)
            """
        let leaf = try figureLeaf()
        let image = try figureRaster()
        await #expect(throws: MarkdownHTMLExport.ExportError.figureMismatch) {
            try await MarkdownEPUBExport.renderIncludingFigure(
                source: source, metadata: .standard, cover: nil, blockIndex: blockIndex, leaf: leaf, image: image
            )
        }
    }

    @Test func figureAndCoverFitAtTheSingleManuscriptByteAndChapterLimits() async throws {
        let start = "# 先頭\n\n"
        let rest = "\n\n" + String(repeating: "# 章\n\n", count: 126)
            + "# 最終章\n\n![図版](./unstored-figure.jpg)\n\n末尾"
        let limit = 1_024 * 1_024
        let (count, remainder) = (limit - start.utf8.count - rest.utf8.count).quotientAndRemainder(dividingBy: 3)
        let source = start + String(repeating: "桜", count: count) + String(repeating: "a", count: remainder) + rest
        try #require(source.utf8.count == limit)
        let cover = try await preparedCover()
        let leaf = try figureLeaf()
        let image = try figureRaster()
        // Initial heading/body, 126 intervening headings, final heading, then the figure.
        let blockIndex = 129
        let archive = try await MarkdownEPUBExport.renderIncludingFigure(
            source: source, metadata: .standard, cover: cover, blockIndex: blockIndex, leaf: leaf, image: image
        )
        let files = try storedFiles(archive)
        let chapterPaths = (1...128).map { "EPUB/chapter-\($0).xhtml" }
        #expect(Set(files.keys) == Set(["mimetype", "META-INF/container.xml", "EPUB/package.opf", "EPUB/nav.xhtml",
                                       "EPUB/cover.xhtml", "EPUB/cover.jpg", "EPUB/body-figure.png"] + chapterPaths))
        #expect(files.count == 135)
        #expect(archive.count <= 16 * 1_024 * 1_024)
        let last = try document("EPUB/chapter-128.xhtml", in: files)
        let figure = try #require(nodes("img", in: last).first as? XMLElement)
        #expect(figure.attribute(forName: "src")?.stringValue == "body-figure.png")
        #expect(try nodes("p", in: last).map(\.stringValue) == ["末尾"])
        await #expect(throws: MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)) {
            try await MarkdownEPUBExport.renderIncludingFigure(
                source: source + "!", metadata: .standard, cover: cover, blockIndex: blockIndex, leaf: leaf, image: image
            )
        }
        let tooManyChapters = start + "本文" + rest + "\n\n# 129章目"
        await #expect(throws: MarkdownEPUBExport.ExportError.tooManyChapters) {
            try await MarkdownEPUBExport.renderIncludingFigure(
                source: tooManyChapters, metadata: .standard, cover: cover, blockIndex: blockIndex, leaf: leaf, image: image
            )
        }
    }

    @Test func omitsABlankCreatorAndUsesTheSelectedEnglishTag() async throws {
        let metadata = try MarkdownEPUBExport.Metadata(title: "A book", author: "　 ", language: .english)
        let files = try storedFiles(try await MarkdownEPUBExport.render(source: "本文の言語は推測しない", metadata: metadata))
        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        #expect(try nodes("creator", in: package).isEmpty)
        #expect(try nodes("language", in: package).map(\.stringValue) == ["en"])
    }

    @Test func rejectsMissingTitleAndBoundsMetadataByUTF8Bytes() throws {
        typealias Metadata = MarkdownEPUBExport.Metadata
        let title = String(repeating: "é", count: 256)
        let author = String(repeating: "é", count: 128)
        let maximum = try Metadata(title: title, author: author)
        #expect(maximum.title == title && maximum.author == author)
        #expect(throws: Metadata.ValidationError.missingTitle) { try Metadata(title: " 　") }
        #expect(throws: Metadata.ValidationError.tooLong(.title)) { try Metadata(title: title + "!") }
        #expect(throws: Metadata.ValidationError.tooLong(.author)) { try Metadata(title: "書名", author: author + "!") }
    }

    @Test(arguments: ["\n", "\r", "\t", "\u{0}", "\u{85}", "\u{2028}", "\u{2029}", "\u{FFFF}"])
    func rejectsLineBreaksAndInvalidMetadataCharacters(_ forbidden: String) {
        typealias Metadata = MarkdownEPUBExport.Metadata
        #expect(throws: Metadata.ValidationError.invalidCharacter(.title)) { try Metadata(title: "書\(forbidden)名") }
        #expect(throws: Metadata.ValidationError.invalidCharacter(.author)) { try Metadata(title: "書名", author: "著者\(forbidden)") }
    }

    @Test func keepsLiteralsAndLabelsAsTextAndReplacesInvalidXMLScalars() async throws {
        let files = try await exportedFiles("""
            # `\" ' < &` 章\u{FFFF}

            [ラベル](https://example.invalid/epub-target) ![絵](file:///never-read-epub-fixture)

            <script>authorScriptMarker</script>

            ```text
            </code> <img src=\"not-an-attribute\"> & \u{1}\u{FFFE}
            ```
            """)
        let chapter = try document("EPUB/chapter-1.xhtml", in: files)
        let h1 = try #require(nodes("h1", in: chapter).first?.stringValue)
        #expect(h1 == "\" ' < & 章\u{FFFD}")
        let code = try #require(nodes("pre", in: chapter).first?.stringValue)
        #expect(code == "</code> <img src=\"not-an-attribute\"> & \u{FFFD}\u{FFFD}\n")
        #expect(try nodes("p", in: chapter).map(\.stringValue).contains("ラベル ［画像：絵］"))
        #expect(try chapter.nodes(forXPath: "//*[@href or @src or @srcset or @style or @onclick]").isEmpty)
        for tag in ["a", "img", "script", "iframe", "object", "link", "base"] {
            #expect(try nodes(tag, in: chapter).isEmpty)
        }
        let raw = String(decoding: try #require(files["EPUB/chapter-1.xhtml"]), as: UTF8.self)
        for discarded in ["epub-target", "never-read-epub-fixture", "authorScriptMarker"] {
            #expect(raw.contains(discarded) == false)
        }
        let nav = try document("EPUB/nav.xhtml", in: files)
        #expect(try nodes("a", in: nav).map(\.stringValue) == [h1])
    }

    @Test func retainsAllThousandTableRowsInThePackagedChapter() async throws {
        let rows = (1...1_000).map { "|\($0)|本文|" }.joined(separator: "\n")
        let files = try await exportedFiles("|番号|本文|\n|---|---|\n" + rows)
        let chapter = String(decoding: try #require(files["EPUB/chapter-1.xhtml"]), as: UTF8.self)
        #expect(chapter.components(separatedBy: "<tr>").count == 1_002)
        #expect(chapter.contains("<td>1000</td><td>本文</td>"))
    }

    @Test func includesSemanticTableInTheReadingChapterWithoutActiveReferences() async throws {
        let files = try await exportedFiles("""
            # 章

            | 項目 | 値 |
            | --- | --- |
            | [しおり](./hidden.md) | `</td>` |
            """)
        let chapter = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("table", in: chapter).count == 1)
        #expect(try nodes("thead", in: chapter).count == 1)
        #expect(try nodes("th", in: chapter).map(\.stringValue) == ["項目", "値"])
        #expect(try nodes("td", in: chapter).map(\.stringValue) == ["しおり", "</td>"])
        #expect(try chapter.nodes(forXPath: "//*[@href or @src]").isEmpty)
        let style = try #require(nodes("style", in: chapter).first?.stringValue)
        #expect(style.contains("table-layout: fixed"))
        #expect(style.contains("pre,th,td { white-space: pre-wrap; overflow-wrap: anywhere }"))
        let raw = String(decoding: try #require(files["EPUB/chapter-1.xhtml"]), as: UTF8.self)
        #expect(!raw.contains("hidden.md"))
    }

    @Test func usesOneFallbackChapterWithoutRootChapterHeadings() async throws {
        let files = try await exportedFiles("本文\n\n### 小見出し\n\n> # 引用")
        let nav = try document("EPUB/nav.xhtml", in: files)
        #expect(try nodes("a", in: nav).map(\.stringValue) == ["本文"])
        let chapter = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("p", in: chapter).map(\.stringValue) == ["本文"])
        #expect(try nodes("h3", in: chapter).map(\.stringValue) == ["小見出し"])
        #expect(try nodes("h1", in: chapter).map(\.stringValue) == ["引用"])
    }

    @Test func capsChaptersIncludingAnyIntroduction() async throws {
        let source = "前書き\n\n" + String(repeating: "# 同名\n\n", count: 127)
        let files = try await exportedFiles(source)
        let nav = try document("EPUB/nav.xhtml", in: files)
        #expect(try nodes("a", in: nav).count == 128)
        #expect(files["EPUB/chapter-128.xhtml"] != nil)
        await #expect(throws: MarkdownEPUBExport.ExportError.tooManyChapters) {
            try await MarkdownEPUBExport.render(source: source + "## 129番目")
        }
    }

    @Test func refusesAnEmptyProjection() async {
        await #expect(throws: MarkdownEPUBExport.ExportError.emptyDocument) {
            try await MarkdownEPUBExport.render(source: " \n\t\n")
        }
    }

    @Test func exportsTheWholeSingleManuscriptAtOneMiBInChapterOrder() async throws {
        let limit = 1_024 * 1_024
        let paragraph = String(repeating: "校正用の日本語の短い段落。", count: 6)
        let block = paragraph + "\n\n"
        let first = "# はじめ\n\n"
        let last = "\n\n# おわり & 校正\n\n末尾の目印。\n"
        let available = limit - first.utf8.count - last.utf8.count
        let (count, remainder) = available.quotientAndRemainder(dividingBy: block.utf8.count)
        let source = first + String(repeating: block, count: count) + String(repeating: "x", count: remainder) + last
        try #require(source.utf8.count == limit)

        let files = try await exportedFiles(source)
        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        let spine = try nodes("itemref", in: package).compactMap { ($0 as? XMLElement)?.attribute(forName: "idref")?.stringValue }
        #expect(spine == ["chapter-1", "chapter-2"])
        let nav = try document("EPUB/nav.xhtml", in: files)
        #expect(try nodes("a", in: nav).map(\.stringValue) == ["はじめ", "おわり & 校正"])
        let firstChapter = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("p", in: firstChapter).filter { $0.stringValue == paragraph }.count == count)
        let lastChapter = try document("EPUB/chapter-2.xhtml", in: files)
        #expect(try nodes("h1", in: lastChapter).map(\.stringValue) == ["おわり & 校正"])
        #expect(try nodes("p", in: lastChapter).map(\.stringValue) == ["末尾の目印。"])
    }

    @Test func preservesPreviewLimitsAndCancellation() async {
        await #expect(throws: MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)) {
            try await MarkdownEPUBExport.render(source: String(repeating: "a", count: 1_024 * 1_024 + 1))
        }
        await withThrowingTaskGroup(of: Data.self) { group in
            group.cancelAll()
            group.addTask { try await MarkdownEPUBExport.render(source: "# Cancelled") }
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
    }

    @Test func bookKeepsInputOrderAndParsesEachManuscriptSeparately() async throws {
        let sources = [
            manuscript("""
                [shared]: https://example.invalid/reference-target

                [同じ原稿の参照][shared]

                ```text
                閉じていないコード
                """, title: "Z.md"),
            manuscript(" \n\t\n", title: "B.md"),
            manuscript("""
                # 次の原稿

                [別の原稿の参照][shared]

                ## 区切らない見出し

                末尾
                """, title: "A.md"),
        ]
        let render: @Sendable ([MarkdownBookPreview.Source]) async throws -> Data = MarkdownEPUBExport.renderBook
        let files = try storedFiles(try await render(sources))
        let chapterIDs = ["chapter-1", "chapter-2", "chapter-3"]
        let hrefs = chapterIDs.map { $0 + ".xhtml" }
        #expect(Set(files.keys) == Set(["mimetype", "META-INF/container.xml", "EPUB/package.opf", "EPUB/nav.xhtml"]
            + hrefs.map { "EPUB/" + $0 }))

        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        let spine = try nodes("itemref", in: package).compactMap { ($0 as? XMLElement)?.attribute(forName: "idref")?.stringValue }
        #expect(spine == chapterIDs)
        for (id, href) in zip(chapterIDs, hrefs) {
            let items = try package.nodes(forXPath: "//*[local-name()='item'][@id='\(id)']")
            let item = try #require(items.first as? XMLElement)
            #expect(item.attribute(forName: "href")?.stringValue == href)
        }
        let nav = try document("EPUB/nav.xhtml", in: files)
        let links = try nodes("a", in: nav).compactMap { $0 as? XMLElement }
        #expect(links.compactMap { $0.attribute(forName: "href")?.stringValue } == hrefs)
        #expect(links.map(\.stringValue) == ["原稿 1", "原稿 2", "原稿 3"])

        let first = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("title", in: first).map(\.stringValue) == ["原稿 1"])
        #expect(try nodes("p", in: first).map(\.stringValue) == ["同じ原稿の参照"])
        let code = try #require(nodes("pre", in: first).first?.stringValue)
        #expect(code.trimmingCharacters(in: .newlines) == "閉じていないコード")

        let empty = try document("EPUB/chapter-2.xhtml", in: files)
        #expect(try nodes("title", in: empty).map(\.stringValue) == ["原稿 2"])
        #expect(try nodes("p", in: empty).map(\.stringValue) == ["表示する本文がありません。"])

        let last = try document("EPUB/chapter-3.xhtml", in: files)
        #expect(try nodes("title", in: last).map(\.stringValue) == ["原稿 3"])
        #expect(try nodes("h1", in: last).map(\.stringValue) == ["次の原稿"])
        #expect(try nodes("h2", in: last).map(\.stringValue) == ["区切らない見出し"])
        #expect(try nodes("p", in: last).map(\.stringValue) == ["[別の原稿の参照][shared]", "末尾"])
        #expect(try nodes("pre", in: last).isEmpty)
    }

    @Test func bookNeverUsesManuscriptNamesOrContentForMetadataOrActiveMarkup() async throws {
        let sources = [
            manuscript("""
                # `ManuscriptHeadingMarker < &`

                [ラベル](https://example.invalid/book-link-target) ![絵](file:///book-image-target)

                <script>bookScriptMarker</script>

                ```text
                </code> <img src="bookLiteralMarker" /> &
                ```
                """, title: "../PrivateFilenameMarker <img src='name-target'>.md"),
            manuscript("末尾", title: "SecondFilenameMarker.md"),
        ]
        let files = try storedFiles(try await MarkdownEPUBExport.renderBook(sources: sources))
        for xml in files.values.map({ String(decoding: $0, as: UTF8.self) }) {
            for marker in ["PrivateFilenameMarker", "SecondFilenameMarker", "name-target",
                           "book-link-target", "book-image-target", "bookScriptMarker"] {
                #expect(xml.contains(marker) == false)
            }
            for source in sources {
                #expect(xml.lowercased().contains(source.id.uuidString.lowercased()) == false)
            }
        }
        let chapter = try document("EPUB/chapter-1.xhtml", in: files)
        #expect(try nodes("title", in: chapter).map(\.stringValue) == ["原稿 1"])
        #expect(try nodes("h1", in: chapter).map(\.stringValue) == ["ManuscriptHeadingMarker < &"])
        #expect(try nodes("pre", in: chapter).map(\.stringValue) == ["</code> <img src=\"bookLiteralMarker\" /> &\n"])
        #expect(try nodes("p", in: chapter).map(\.stringValue).contains("ラベル ［画像：絵］"))
        #expect(try chapter.nodes(forXPath: "//*[@href or @src or @srcset or @style or @onclick]").isEmpty)
        for tag in ["a", "img", "script", "iframe", "object", "link", "base"] {
            #expect(try nodes(tag, in: chapter).isEmpty)
        }
        let package = try document("EPUB/package.opf", in: files, namespace: "http://www.idpf.org/2007/opf")
        #expect(try nodes("title", in: package).map(\.stringValue) == ["Hazakura Editor"])
        #expect(try nodes("language", in: package).map(\.stringValue) == ["und"])
        for path in ["EPUB/package.opf", "EPUB/nav.xhtml"] {
            let raw = String(decoding: try #require(files[path]), as: UTF8.self)
            #expect(raw.contains("ManuscriptHeadingMarker") == false)
            #expect(raw.contains("bookLiteralMarker") == false)
        }
    }

    @Test func bookWithOnlyEmptyManuscriptsStillExportsEntries() async throws {
        let files = try storedFiles(try await MarkdownEPUBExport.renderBook(sources: [manuscript(""), manuscript("\n")]))
        let nav = try document("EPUB/nav.xhtml", in: files)
        #expect(try nodes("a", in: nav).map(\.stringValue) == ["原稿 1", "原稿 2"])
        for number in 1...2 {
            let chapter = try document("EPUB/chapter-\(number).xhtml", in: files)
            #expect(try nodes("p", in: chapter).map(\.stringValue) == ["表示する本文がありません。"])
        }
    }

    @Test func bookPreservesPerManuscriptAndAggregateByteLimits() async {
        let half = String(repeating: "é", count: 65_536) // 128 KiB in UTF-8.
        let oversized = manuscript(half + "!")
        await #expect(throws: MarkdownBookPreview.Failure.unavailable(sectionID: oversized.id, .inputTooLarge)) {
            try await MarkdownEPUBExport.renderBook(sources: [manuscript("最初"), oversized])
        }
        await #expect(throws: MarkdownBookPreview.Failure.tooLarge) {
            try await MarkdownEPUBExport.renderBook(sources: [manuscript(half), manuscript(half), manuscript("!")])
        }
    }

    @Test func bookPropagatesCancellationWithoutAnArchive() async {
        let sources = [manuscript("# 先頭"), manuscript("# 末尾")]
        await withThrowingTaskGroup(of: Data.self) { group in
            group.cancelAll()
            group.addTask { try await MarkdownEPUBExport.renderBook(sources: sources) }
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
    }

    private func figureLeaf() throws -> LocalMarkdownImageReference.Leaf {
        let url = try #require(URL(string: "./unstored-figure.jpg"))
        return try #require(LocalMarkdownImageReference.parse(url))
    }

    private func figureRaster() throws -> CGImage {
        let jpeg = try EPUBCoverTests.raster(width: 23, height: 11, type: .jpeg, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: figureSourceComment],
        ])
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        try #require(exifComment(in: source) == figureSourceComment)
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func exifComment(in source: CGImageSource) -> String? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        return exif?[kCGImagePropertyExifUserComment] as? String
    }

    private func preparedCover() async throws -> EPUBCover {
        try await EPUBCover.prepare(EPUBCoverTests.raster(width: 64, height: 96, type: .png))
    }

    private func manuscript(_ text: String, title: String = "原稿.md") -> MarkdownBookPreview.Source {
        MarkdownBookPreview.Source(id: UUID(), title: title, text: text)
    }

    private func document(
        _ path: String, in files: [String: Data], namespace: String = "http://www.w3.org/1999/xhtml"
    ) throws -> XMLDocument {
        let document = try XMLDocument(data: #require(files[path]), options: .nodeLoadExternalEntitiesNever)
        #expect(document.rootElement()?.uri == namespace)
        return document
    }

    private func nodes(_ localName: String, in document: XMLDocument) throws -> [XMLNode] {
        try document.nodes(forXPath: "//*[local-name()='\(localName)']")
    }

    private func exportedFiles(_ source: String) async throws -> [String: Data] {
        try storedFiles(try await MarkdownEPUBExport.render(source: source))
    }

    /// Extract stored entries and match them to the ZIP directory (CRCs are verified in archive tests).
    private func storedFiles(_ archive: Data) throws -> [String: Data] {
        func uint16(_ offset: Int) -> Int {
            Int(archive.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) })
        }
        func uint32(_ offset: Int) -> Int {
            Int(archive.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
        }
        var offset = 0
        var files: [String: Data] = [:]
        var localOffsets: [String: Int] = [:]
        while offset + 30 <= archive.count, uint32(offset) == 0x04034B50 {
            try #require(uint16(offset + 8) == 0) // Stored, not compressed.
            let pathStart = offset + 30
            let pathEnd = pathStart + uint16(offset + 26)
            let dataStart = pathEnd + uint16(offset + 28)
            let dataEnd = dataStart + uint32(offset + 18)
            try #require(dataEnd <= archive.count)
            let path = String(decoding: archive[pathStart..<pathEnd], as: UTF8.self)
            try #require(files[path] == nil)
            files[path] = Data(archive[dataStart..<dataEnd])
            localOffsets[path] = offset
            offset = dataEnd
        }

        let directoryStart = offset
        let endRecord = archive.count - 22
        try #require(offset <= endRecord)
        try #require(uint32(endRecord) == 0x06054B50)
        #expect(uint16(endRecord + 8) == files.count)
        #expect(uint16(endRecord + 10) == files.count)
        #expect(uint32(endRecord + 12) == endRecord - directoryStart)
        #expect(uint32(endRecord + 16) == directoryStart)
        #expect(uint16(endRecord + 20) == 0)
        for _ in 0..<files.count {
            let pathStart = offset + 46
            try #require(pathStart <= endRecord && uint32(offset) == 0x02014B50)
            let pathEnd = pathStart + uint16(offset + 28)
            let next = pathEnd + uint16(offset + 30) + uint16(offset + 32)
            try #require(next <= endRecord)
            let path = String(decoding: archive[pathStart..<pathEnd], as: UTF8.self)
            let recordedOffset = localOffsets.removeValue(forKey: path)
            let localOffset = try #require(recordedOffset)
            #expect(uint32(offset + 42) == localOffset)
            offset = next
        }
        #expect(offset == endRecord)
        return files
    }
}
