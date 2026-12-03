import CoreGraphics
import Foundation
import HazakuraNextCore

/// Builds an inert, reflowable EPUB from a single Reader document or selected Book Preview manuscripts.
enum MarkdownEPUBExport {
    enum ExportError: Error, Equatable {
        case tooManyChapters, emptyDocument
    }

    /// Metadata comes from an explicit export choice, never the source or its filename.
    struct Metadata: Equatable, Sendable {
        enum Language: String, CaseIterable, Sendable {
            case unspecified = "und", japanese = "ja", english = "en"
        }

        enum Field: Equatable, Sendable { case title, author }
        enum ValidationError: Error, Equatable {
            case missingTitle, tooLong(Field), invalidCharacter(Field)
        }

        static let defaultTitle = "Hazakura Editor"
        static let standard = Self()

        let title: String
        let author: String?
        let language: Language

        private init() {
            title = Self.defaultTitle
            author = nil
            language = .unspecified
        }

        init(title: String, author: String = "", language: Language = .unspecified) throws {
            let title = try Self.normalize(title, field: .title, byteLimit: 512)
            guard !title.isEmpty else { throw ValidationError.missingTitle }
            let author = try Self.normalize(author, field: .author, byteLimit: 256)
            self.title = title
            self.author = author.isEmpty ? nil : author
            self.language = language
        }

        private static func normalize(_ value: String, field: Field, byteLimit: Int) throws -> String {
            guard value.utf8.prefix(byteLimit + 1).count <= byteLimit else { throw ValidationError.tooLong(field) }
            for scalar in value.unicodeScalars {
                switch scalar.value {
                case 0...0x1F, 0x7F...0x9F, 0x2028...0x2029, 0xFFFE...0xFFFF:
                    throw ValidationError.invalidCharacter(field)
                default: continue
                }
            }
            return value.trimmingCharacters(in: .whitespaces)
        }
    }

    private static let chapterLimit = 128
    private static let contentDirectory = "EPUB/"
    private static let packagePath = contentDirectory + "package.opf"
    private static let navHref = "nav.xhtml"
    private static let coverHref = "cover.xhtml"
    private static let coverImageHref = "cover.jpg"

    @concurrent
    static func render(source: String) async throws -> Data {
        try await render(source: source, metadata: .standard)
    }

    @concurrent
    static func render(source: String, metadata: Metadata) async throws -> Data {
        try await render(source: source, metadata: metadata, cover: nil)
    }

    @concurrent
    static func render(source: String, metadata: Metadata, cover: EPUBCover?) async throws -> Data {
        let blocks = try await MarkdownHTMLExport.projectedBlocksForSingleEPUB(source: source)
        return try buildSingleArchive(blocks, metadata: metadata, cover: cover)
    }

    @concurrent
    static func renderIncludingFigure(
        source: String, metadata: Metadata, cover: EPUBCover?, blockIndex: Int,
        leaf: LocalMarkdownImageReference.Leaf, image: CGImage
    ) async throws -> Data {
        let (blocks, figure) = try await MarkdownHTMLExport.prepareSingleEPUBWithFigure(
            source: source, blockIndex: blockIndex, leaf: leaf, image: image
        )
        return try buildSingleArchive(blocks, metadata: metadata, cover: cover, bodyFigure: (blockIndex, figure))
    }

    @concurrent static func render(source: String, metadata: Metadata, cover: EPUBCover?,
                                    captures: [MarkdownHTMLExport.CapturedImage]) async throws -> Data {
        let (blocks, assets) = try await MarkdownHTMLExport.prepareAssets(source: source, captures: captures)
        return try buildSingleArchive(blocks, metadata: metadata, cover: cover, assets: assets)
    }

    private static func buildSingleArchive(
        _ blocks: [MarkdownPreview.Block], metadata: Metadata, cover: EPUBCover?,
        assets: [MarkdownHTMLExport.RasterAsset] = [], bodyFigure: (blockIndex: Int, figure: MarkdownHTMLExport.EPUBBodyFigure)? = nil
    ) throws -> Data {
        try Task.checkCancellation()
        let outline = MarkdownPreviewOutline(blocks: blocks)
        let projection = MarkdownReaderChapters(blocks: blocks, outline: outline)
        let chapters = projection.chapters
        let chapterFigure = try bodyFigure.map { bodyFigure in
            guard let chapterIndex = projection.chapterIndex(containing: bodyFigure.blockIndex) else {
                throw MarkdownHTMLExport.ExportError.figureMismatch
            }
            return (chapterIndex: chapterIndex, figure: bodyFigure.figure)
        }
        return try buildArchive(chapters.enumerated().map { index, chapter in
            let label: String
            if let heading = chapter.heading {
                label = heading.title.isEmpty ? "第\(index + 1)章" : heading.title
            } else {
                label = chapters.count == 1 ? "本文" : "前書き"
            }
            // Keep the original global indices so only the selected paragraph can embed the figure.
            return Chapter(label: label, blocks: blocks[chapter.range])
        }, metadata: metadata, cover: cover, assets: assets, bodyFigure: chapterFigure)
    }

    @concurrent
    static func renderBook(sources: [MarkdownBookPreview.Source]) async throws -> Data {
        try await renderBook(sources: sources, metadata: .standard)
    }

    @concurrent
    static func renderBook(sources: [MarkdownBookPreview.Source], metadata: Metadata) async throws -> Data {
        try await renderBook(sources: sources, metadata: metadata, cover: nil)
    }

    @concurrent
    static func renderBook(sources: [MarkdownBookPreview.Source], metadata: Metadata, cover: EPUBCover?) async throws -> Data {
        let sections = try await MarkdownBookPreview.render(sources)
        // Each independently projected manuscript is one chapter, even when empty.
        // Only its position and its safe body projection feed the publication.
        return try buildArchive(sections.enumerated().map { index, section in
            Chapter(label: "原稿 \(index + 1)", blocks: section.blocks[...])
        }, metadata: metadata, cover: cover)
    }

    private struct Chapter {
        let label: String
        let blocks: ArraySlice<MarkdownPreview.Block>
    }

    private static func buildArchive(
        _ chapters: [Chapter], metadata: Metadata, cover: EPUBCover?,
        assets: [MarkdownHTMLExport.RasterAsset] = [], bodyFigure: (chapterIndex: Int, figure: MarkdownHTMLExport.EPUBBodyFigure)? = nil
    ) throws -> Data {
        try Task.checkCancellation()
        guard !chapters.isEmpty else { throw ExportError.emptyDocument }
        guard chapters.count <= chapterLimit else { throw ExportError.tooManyChapters }

        var entries: [(path: String, data: Data)] = [("META-INF/container.xml", Data(containerXML.utf8))]
        var navItems = ""
        var manifestItems = "<item id=\"nav\" href=\"\(navHref)\" media-type=\"application/xhtml+xml\" properties=\"nav\" />\n"
        var spineItems = ""
        if let cover {
            // Only the freshly encoded image is accepted. The source's name, URL,
            // image references and metadata never determine these paths or markup.
            entries.append((contentDirectory + coverImageHref, cover.jpeg))
            let label = metadata.language == .english ? "Cover" : "表紙"
            let coverPage = xhtml(escapedTitle: label, body: """
                <section epub:type="cover">
                <img src="\(coverImageHref)" alt="\(label)" style="max-width:100%;height:auto" />
                </section>
                """, language: metadata.language)
            entries.append((contentDirectory + coverHref, Data(coverPage.utf8)))
            manifestItems += """
                <item id="cover-image" href="\(coverImageHref)" media-type="image/jpeg" properties="cover-image" />
                <item id="cover" href="\(coverHref)" media-type="application/xhtml+xml" />

                """
            spineItems += "<itemref idref=\"cover\" />\n"
        }
        for asset in assets {
            entries.append((contentDirectory + asset.href, asset.png))
            manifestItems += "<item id=\"image-\(asset.index)\" href=\"\(asset.href)\" media-type=\"image/png\" />\n"
        }
        if let bodyFigure {
            let href = MarkdownHTMLExport.EPUBBodyFigure.href
            entries.append((EPUBStoredArchive.bodyFigurePath, bodyFigure.figure.png))
            manifestItems += "<item id=\"body-figure\" href=\"\(href)\" media-type=\"image/png\" />\n"
        }
        for (index, chapter) in chapters.enumerated() {
            try Task.checkCancellation()
            // The path, manifest ID, spine reference, and nav target must agree.
            // None of them may incorporate the heading, source, or destination filename.
            let id = "chapter-\(index + 1)"
            let href = id + ".xhtml"
            let escapedLabel = try MarkdownHTMLExport.escapedXMLText(chapter.label)
            let body = if let bodyFigure, bodyFigure.chapterIndex == index {
                try MarkdownHTMLExport.renderXHTMLFragment(chapter.blocks, figure: bodyFigure.figure)
            } else if !assets.isEmpty && !chapter.blocks.isEmpty {
                try MarkdownHTMLExport.renderXHTMLFragment(chapter.blocks, assets: assets)
            } else if chapter.blocks.isEmpty {
                "<p>表示する本文がありません。</p>"
            } else {
                try MarkdownHTMLExport.renderXHTMLFragment(chapter.blocks)
            }
            entries.append((contentDirectory + href, Data(xhtml(escapedTitle: escapedLabel, body: body, language: metadata.language).utf8)))
            navItems += "<li><a href=\"\(href)\">\(escapedLabel)</a></li>\n"
            manifestItems += "<item id=\"\(id)\" href=\"\(href)\" media-type=\"application/xhtml+xml\" />\n"
            spineItems += "<itemref idref=\"\(id)\" />\n"
        }

        let nav = xhtml(escapedTitle: "目次", body: """
            <nav epub:type="toc">
            <h1>目次</h1>
            <ol>
            \(navItems)</ol>
            </nav>
            """, language: metadata.language)
        entries.append((contentDirectory + navHref, Data(nav.utf8)))
        let package = try packageXML(metadata: metadata, manifestItems: manifestItems, spineItems: spineItems)
        entries.append((packagePath, Data(package.utf8)))
        try Task.checkCancellation()
        return try EPUBStoredArchive.build(entries: entries)
    }

    private static let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles>
        <rootfile full-path="\(packagePath)" media-type="application/oebps-package+xml" />
        </rootfiles>
        </container>
        """

    private static func packageXML(metadata: Metadata, manifestItems: String, spineItems: String) throws -> String {
        // Mint one identifier for this publication, without using or revealing manuscript metadata.
        let identifier = "urn:uuid:\(UUID().uuidString.lowercased())"
        let modified = Date.ISO8601FormatStyle(timeZone: .gmt).format(Date())
        let title = try MarkdownHTMLExport.escapedXMLText(metadata.title)
        let creator = try metadata.author.map { "<dc:creator>\(try MarkdownHTMLExport.escapedXMLText($0))</dc:creator>\n" } ?? ""
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="publication-id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="publication-id">\(identifier)</dc:identifier>
            <dc:title>\(title)</dc:title>
            <dc:language>\(metadata.language.rawValue)</dc:language>
            \(creator)<meta property="dcterms:modified">\(modified)</meta>
            </metadata>
            <manifest>
            \(manifestItems)</manifest>
            <spine>
            \(spineItems)</spine>
            </package>
            """
    }

    // Accept only the shared renderer's escaped text and generated block/nav markup here.
    private static func xhtml(escapedTitle: String, body: String, language: Metadata.Language) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(language.rawValue)" lang="\(language.rawValue)">
        <head>
        <title>\(escapedTitle)</title>
        <style>
        \(MarkdownHTMLExport.blockStyles)
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }
}
