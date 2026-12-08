import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Serializes the safe preview projection, and explicitly captured rasters without accessing files.
package enum MarkdownHTMLExport {
    // The generated UTF-8 budget is independent of the selected text file size.
    static let outputByteLimit = 32 * 1024 * 1024
    private static let figurePNGByteLimit = 4 * 1024 * 1024
    private static let figureSideLimit = 1_600

    package enum ExportError: Error, Equatable {
        case unavailable(MarkdownPreview.Limit), tooLarge, figureMismatch, figureUnavailable
    }

    // Fixed by the renderer; no styles or attributes are taken from the source.
    package static let blockStyles: StaticString = """
        p,h1,h2,h3,h4,h5,h6,pre,th,td { white-space: pre-wrap; overflow-wrap: anywhere }
        table { width: 100%; table-layout: fixed; border-collapse: collapse }
        th,td { border: 1px solid; padding: 0.3em; text-align: start; vertical-align: top }
        """

    @concurrent
    package static func render(source: String) async throws -> String {
        let blocks = try await requireBlocks(MarkdownPreview.renderForExport(source))
        return try renderDocument(blocks)
    }

    /// Embeds only the previously selected, decoded raster at its exact projected position.
    @concurrent
    package static func renderIncludingFigure(
        source: String, blockIndex: Int, leaf: LocalMarkdownImageReference.Leaf, image: CGImage
    ) async throws -> String {
        try await renderFigureDocument(source: source, blockIndex: blockIndex, leaf: leaf, image: image)
    }

    @concurrent
    package static func renderForPDFIncludingFigure(
        source: String, blockIndex: Int, leaf: LocalMarkdownImageReference.Leaf, image: CGImage
    ) async throws -> String {
        try await renderFigureDocument(source: source, blockIndex: blockIndex, leaf: leaf, image: image)
    }

    @concurrent
    private static func renderFigureDocument(
        source: String, blockIndex: Int, leaf: LocalMarkdownImageReference.Leaf, image: CGImage
    ) async throws -> String {
        let blocks = try await requireBlocks(MarkdownPreview.renderForExport(source, includesSiblingImages: true))
        let selected = try selectedFigure(in: blocks[...], at: blockIndex, leaf: leaf)
        let png = try encodePNG(image)
        return try renderDocument(blocks, figures: [Figure(blockIndex: blockIndex, alt: selected.alt, media: .embeddedPNG(png))])
    }

    private static func selectedFigure(
        in blocks: ArraySlice<MarkdownPreview.Block>, at blockIndex: Int, leaf: LocalMarkdownImageReference.Leaf
    ) throws -> MarkdownPreview.SiblingFigure {
        try Task.checkCancellation()
        guard blocks.indices.contains(blockIndex), blocks[blockIndex].kind == .paragraph,
              blocks[blockIndex].containers.isEmpty, blocks[blockIndex].runs.count == 1,
              let selected = blocks[blockIndex].runs.first?.siblingFigure, selected.leaf == leaf else {
            throw ExportError.figureMismatch
        }
        return selected
    }

    package struct CapturedImage: Sendable {
        package let blockIndex: Int
        package let destination: URL
        package let image: CGImage

        package init(blockIndex: Int, destination: URL, image: CGImage) {
            self.blockIndex = blockIndex
            self.destination = destination
            self.image = image
        }
    }

    package struct RasterAsset: Sendable {
        package let index: Int
        package let alt: String
        package let png: Data
        package var href: String { "image-\(index).png" }
    }

    @concurrent package static func prepareAssets(source: String, captures: [CapturedImage]) async throws
        -> (blocks: [MarkdownPreview.Block], assets: [RasterAsset]) {
        let blocks = try await requireBlocks(MarkdownPreview.renderForExport(source, includesSiblingImages: true))
        guard captures.count <= 16 else { throw ExportError.tooLarge }
        var assets: [RasterAsset] = []
        var bytes = 0
        for capture in captures {
            guard blocks.indices.contains(capture.blockIndex), let run = blocks[capture.blockIndex].runs.first,
                  run.imageDestination?.absoluteString.utf8.elementsEqual(capture.destination.absoluteString.utf8) == true,
                  let alt = run.imageAlt, !assets.contains(where: { $0.index == capture.blockIndex }) else {
                throw ExportError.figureMismatch
            }
            let png = try encodePNG(capture.image)
            bytes += png.count
            guard bytes <= 20 * 1024 * 1024 else { throw ExportError.tooLarge }
            assets.append(RasterAsset(index: capture.blockIndex, alt: alt, png: png))
        }
        return (blocks, assets)
    }

    @concurrent package static func render(source: String, captures: [CapturedImage]) async throws -> String {
        let (blocks, assets) = try await prepareAssets(source: source, captures: captures)
        let figures = assets.map { Figure(blockIndex: $0.index, alt: $0.alt, media: .embeddedPNG($0.png)) }
        return try renderDocument(blocks, figures: figures)
    }

    package static func renderXHTMLFragment(_ blocks: ArraySlice<MarkdownPreview.Block>, assets: [RasterAsset]) throws -> String {
        var output = Output(xhtml: true)
        let figures = assets.map { Figure(blockIndex: $0.index, alt: $0.alt, media: .epubAsset($0.href)) }
        try appendBlocks(blocks, figures: figures, to: &output)
        return try output.finish()
    }

    private struct Figure {
        enum Media {
            case embeddedPNG(Data), epubBody, epubAsset(String)
        }

        let blockIndex: Int
        let alt: String
        let media: Media
    }

    package struct EPUBBodyFigure: Sendable {
        package static let href = "body-figure.png"
        package let png: Data
        private let blockIndex: Int
        private let selection: MarkdownPreview.SiblingFigure

        private init(blockIndex: Int, selection: MarkdownPreview.SiblingFigure, png: Data) {
            self.blockIndex = blockIndex
            self.selection = selection
            self.png = png
        }

        fileprivate static func prepare(
            in blocks: ArraySlice<MarkdownPreview.Block>, blockIndex: Int, leaf: LocalMarkdownImageReference.Leaf, image: CGImage
        ) throws -> Self {
            let selected = try selectedFigure(in: blocks, at: blockIndex, leaf: leaf)
            return Self(blockIndex: blockIndex, selection: selected, png: try encodePNG(image))
        }

        fileprivate func validate(in blocks: ArraySlice<MarkdownPreview.Block>) throws -> (blockIndex: Int, alt: String) {
            // Chapter slices must preserve the original index and the selected standalone image.
            let selected = try selectedFigure(in: blocks, at: blockIndex, leaf: selection.leaf)
            guard selected.alt.utf8.elementsEqual(selection.alt.utf8) else { throw ExportError.figureMismatch }
            return (blockIndex, selected.alt)
        }
    }

    private final class PNGBuffer {
        var data = Data()
        var exceededLimit = false
    }

    package static func encodePNG(_ image: CGImage) throws -> Data {
        try Task.checkCancellation()
        guard (1...figureSideLimit).contains(image.width), (1...figureSideLimit).contains(image.height) else {
            throw ExportError.figureUnavailable
        }

        // Encode only the canonical raster, never the original file bytes or metadata dictionaries.
        let output = PNGBuffer()
        return try withExtendedLifetime(output) {
            var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
                guard let info else { return 0 }
                let output = Unmanaged<PNGBuffer>.fromOpaque(info).takeUnretainedValue()
                guard !output.exceededLimit else { return 0 }
                guard count <= MarkdownHTMLExport.figurePNGByteLimit - output.data.count else {
                    output.exceededLimit = true
                    return 0
                }
                output.data.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
                return count
            }, releaseConsumer: nil)
            guard let consumer = CGDataConsumer(info: Unmanaged.passUnretained(output).toOpaque(), cbks: &callbacks),
                  let destination = CGImageDestinationCreateWithDataConsumer(consumer, UTType.png.identifier as CFString, 1, nil)
            else { throw ExportError.figureUnavailable }
            CGImageDestinationAddImage(destination, image, nil)
            let encoded = CGImageDestinationFinalize(destination)
            try Task.checkCancellation()
            guard encoded, !output.exceededLimit, !output.data.isEmpty else { throw ExportError.figureUnavailable }
            return output.data
        }
    }

    /// PDF layout and capture retain the smaller projection budget.
    @concurrent
    package static func renderForPDF(source: String) async throws -> String {
        let blocks = try await requireBlocks(MarkdownPreview.renderForExport(source))
        return try renderDocument(blocks)
    }

    @concurrent
    package static func renderForPDF(chapter: MarkdownBookPreview.Section) async throws -> String {
        try Task.checkCancellation()
        return try renderDocument(chapter.blocks)
    }

    private static func renderDocument(_ blocks: [MarkdownPreview.Block], figures: [Figure] = []) throws -> String {
        var output = Output()
        // Preserve projected whitespace (including hard breaks) without author-supplied CSS.
        try output.appendMarkup("""
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none';
            """)
        if !figures.isEmpty { try output.appendMarkup(" img-src data:;") }
        try output.appendMarkup("""
             style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Hazakura Editor</title>
            <style>

            """)
        try output.appendMarkup(blockStyles)
        if !figures.isEmpty { try output.appendMarkup("\nfigure img { max-width: 100%; height: auto }") }
        try output.appendMarkup("""

            </style>
            </head>
            <body>

            """)
        try appendBlocks(blocks[...], figures: figures, to: &output)
        try output.appendMarkup("</body>\n</html>\n")
        return try output.finish()
    }

    @concurrent
    package static func projectedBlocks(source: String) async throws -> [MarkdownPreview.Block] {
        try await requireBlocks(MarkdownPreview.render(source))
    }

    @concurrent
    package static func projectedBlocksForSingleEPUB(source: String) async throws -> [MarkdownPreview.Block] {
        try await requireBlocks(MarkdownPreview.renderForExport(source))
    }

    /// Prepares one selected raster alongside the bounded single-manuscript projection.
    @concurrent
    package static func prepareSingleEPUBWithFigure(
        source: String, blockIndex: Int, leaf: LocalMarkdownImageReference.Leaf, image: CGImage
    ) async throws -> (blocks: [MarkdownPreview.Block], figure: EPUBBodyFigure) {
        let blocks = try await requireBlocks(MarkdownPreview.renderForExport(source, includesSiblingImages: true))
        let figure = try EPUBBodyFigure.prepare(in: blocks[...], blockIndex: blockIndex, leaf: leaf, image: image)
        return (blocks, figure)
    }

    private static func requireBlocks(_ preview: MarkdownPreview.Result) throws -> [MarkdownPreview.Block] {
        try Task.checkCancellation()
        switch preview {
        case .rendered(let blocks): return blocks
        case .unavailable(let reason): throw ExportError.unavailable(reason)
        }
    }

    package static func renderXHTMLFragment(_ blocks: ArraySlice<MarkdownPreview.Block>) throws -> String {
        try renderXHTMLFragment(blocks, renderedFigure: nil)
    }

    /// Only call this for the chapter that contains the selected block's original index.
    package static func renderXHTMLFragment(_ blocks: ArraySlice<MarkdownPreview.Block>, figure: EPUBBodyFigure) throws -> String {
        let (blockIndex, alt) = try figure.validate(in: blocks)
        return try renderXHTMLFragment(blocks, renderedFigure: Figure(blockIndex: blockIndex, alt: alt, media: .epubBody))
    }

    private static func renderXHTMLFragment(_ blocks: ArraySlice<MarkdownPreview.Block>, renderedFigure: Figure?) throws -> String {
        var output = Output(xhtml: true)
        try appendBlocks(blocks, figures: renderedFigure.map { [$0] } ?? [], to: &output)
        return try output.finish()
    }

    /// Escapes a label for XML text, never allowing it to become markup.
    package static func escapedXMLText(_ text: String) throws -> String {
        var output = Output(xhtml: true)
        try output.appendText(text)
        return try output.finish()
    }

    private static func appendBlocks(
        _ blocks: ArraySlice<MarkdownPreview.Block>, figures: [Figure] = [], to output: inout Output
    ) throws {
        var open: [MarkdownPreview.Container] = []
        for index in blocks.indices {
            try Task.checkCancellation()
            let block = blocks[index]
            try adjustWrappers(&open, to: block.containers, output: &output)
            if let figure = figures.first(where: { $0.blockIndex == index }) {
                switch figure.media {
                case .embeddedPNG(let png): try output.appendPNGFigure(png, alt: figure.alt)
                case .epubAsset(let href): try output.appendEPUBBodyFigure(alt: figure.alt, href: href)
                case .epubBody: try output.appendEPUBBodyFigure(alt: figure.alt)
                }
            } else {
                try appendBlock(block, to: &output)
            }
        }
        try adjustWrappers(&open, to: [], output: &output)
    }

    private static func adjustWrappers(
        _ open: inout [MarkdownPreview.Container], to wanted: [MarkdownPreview.Container], output: inout Output
    ) throws {
        let common = zip(open, wanted).prefix { current, next in
            switch (current, next) {
            case (.quote(let a), .quote(let b)): a == b
            case (.listItem(let a), .listItem(let b)): a.listID == b.listID && a.itemID == b.itemID
            default: false
            }
        }.count
        while open.count > common {
            let previous = open.removeLast()
            if open.count == common, wanted.indices.contains(common),
               case .listItem(let current) = previous, case .listItem(let next) = wanted[common],
               current.listID == next.listID {
                // Only the item changes; the list around it remains open.
                try output.appendMarkup("</li>\n")
                try appendItem(next.ordinal, to: &output)
                open.append(wanted[common])
                break
            }
            let closing: StaticString = switch previous {
            case .quote: "</blockquote>\n"
            case .listItem(let item): item.ordinal == nil ? "</li>\n</ul>\n" : "</li>\n</ol>\n"
            }
            try output.appendMarkup(closing)
        }
        for container in wanted.dropFirst(open.count) {
            switch container {
            case .quote:
                try output.appendMarkup("<blockquote>\n")
            case .listItem(let item):
                try output.appendMarkup(item.ordinal == nil ? "<ul>\n" : "<ol>\n")
                try appendItem(item.ordinal, to: &output)
            }
            open.append(container)
        }
    }

    private static func appendItem(_ ordinal: Int?, to output: inout Output) throws {
        if let ordinal {
            try output.appendMarkup("<li value=\"")
            try output.appendText(String(ordinal))
            try output.appendMarkup("\">\n")
        } else {
            try output.appendMarkup("<li>\n")
        }
    }

    /// Intermediate input to the workspace HTML sanitizer. Exports never opt in to source tags.
    static func paneFragment(_ blocks: ArraySlice<MarkdownPreview.Block>) throws -> String {
        var output = Output(paneMarkup: true)
        try appendBlocks(blocks, to: &output)
        return try output.finish()
    }

    private static func appendBlock(_ block: MarkdownPreview.Block, to output: inout Output) throws {
        let tags: (open: StaticString, close: StaticString)
        switch block.kind {
        case .paragraph: tags = ("<p>", "</p>\n")
        case .heading(1): tags = ("<h1>", "</h1>\n")
        case .heading(2): tags = ("<h2>", "</h2>\n")
        case .heading(3): tags = ("<h3>", "</h3>\n")
        case .heading(4): tags = ("<h4>", "</h4>\n")
        case .heading(5): tags = ("<h5>", "</h5>\n")
        case .heading: tags = ("<h6>", "</h6>\n")
        case .codeBlock: tags = ("<pre><code>", "</code></pre>\n")
        case .thematicBreak: return try output.appendMarkup(output.xhtml ? "<hr />\n" : "<hr>\n")
        case .table:
            if let table = block.table { return try appendTable(table, to: &output) }
            fallthrough
        case .unsupported(.table): return try output.appendMarkup("<p>この表は表示できません。</p>\n")
        case .unsupported(.html): return try output.appendMarkup("<p>HTMLの表示には対応していません。</p>\n")
        case .unsupported(.other): return try output.appendMarkup("<p>このMarkdown記法には対応していません。</p>\n")
        }
        try output.appendMarkup(tags.open)
        for run in block.runs {
            if block.kind == .codeBlock {
                try output.appendText(run.text)
            } else {
                try appendInlineRun(run, to: &output)
            }
        }
        try output.appendMarkup(tags.close)
    }

    private static func appendTable(_ table: MarkdownPreview.Table, to output: inout Output) throws {
        try output.appendMarkup("<table>\n<thead>\n")
        for (index, row) in table.rows.enumerated() {
            try Task.checkCancellation()
            if index == 1 { try output.appendMarkup("<tbody>\n") }
            try output.appendMarkup("<tr>")
            for cell in row {
                try output.appendMarkup(index == 0 ? "<th scope=\"col\">" : "<td>")
                for run in cell {
                    if !output.paneMarkup, run.inlineMarkup == "<br>" {
                        try output.appendMarkup("<br />")
                    } else {
                        try appendInlineRun(run, to: &output)
                    }
                }
                try output.appendMarkup(index == 0 ? "</th>" : "</td>")
            }
            try output.appendMarkup("</tr>\n")
            if index == 0 { try output.appendMarkup("</thead>\n") }
        }
        if table.rows.count > 1 { try output.appendMarkup("</tbody>\n") }
        try output.appendMarkup("</table>\n")
    }

    private static func appendInlineRun(_ run: MarkdownPreview.Run, to output: inout Output) throws {
        if output.paneMarkup {
            if let markup = run.inlineMarkup {
                try output.appendPaneTag(markup)
                return
            }
            if let destination = run.imageDestination {
                try output.appendMarkup("<img src=\"")
                try output.appendText(destination.absoluteString)
                try output.appendMarkup("\" alt=\"")
                try output.appendText(run.imageAlt ?? "")
                try output.appendMarkup("\">")
                return
            }
        }
        if run.strong { try output.appendMarkup("<strong>") }
        if run.emphasis { try output.appendMarkup("<em>") }
        if run.strikethrough { try output.appendMarkup("<del>") }
        if run.code { try output.appendMarkup("<code>") }
        try output.appendText(run.text)
        if run.code { try output.appendMarkup("</code>") }
        if run.strikethrough { try output.appendMarkup("</del>") }
        if run.emphasis { try output.appendMarkup("</em>") }
        if run.strong { try output.appendMarkup("</strong>") }
    }

    // Markup must be a literal. Both markup and escaped display text count toward
    // the same UTF-8 budget (the whole HTML document or one XHTML fragment).
    struct Output {
        let xhtml: Bool
        private var bytes: [UInt8] = []

        fileprivate let paneMarkup: Bool

        fileprivate mutating func appendPaneTag(_ text: String) throws {
            precondition(paneMarkup)
            try requireSpace(for: text.utf8.count)
            bytes.append(contentsOf: text.utf8)
        }

        init(xhtml: Bool = false, paneMarkup: Bool = false) {
            self.paneMarkup = paneMarkup
            self.xhtml = xhtml
        }

        mutating func appendMarkup(_ markup: StaticString) throws {
            try requireSpace(for: markup.utf8CodeUnitCount)
            markup.withUTF8Buffer { bytes.append(contentsOf: $0) }
        }

        fileprivate mutating func appendPNGFigure(_ png: Data, alt: String) throws {
            try appendMarkup("<figure><img src=\"data:image/png;base64,")
            // The payload is generated by the fixed PNG encoder, not by Markdown.
            try requireSpace(for: ((png.count + 2) / 3) * 4)
            bytes.append(contentsOf: png.base64EncodedData())
            try appendMarkup("\" alt=\"")
            try appendText(alt) // Uses the same escaping for both kinds of quotes.
            try appendMarkup("\"></figure>\n")
        }

        fileprivate mutating func appendEPUBBodyFigure(alt: String, href: String = EPUBBodyFigure.href) throws {
            try appendMarkup("<figure><img src=\"")
            try appendText(href)
            try appendMarkup("\" alt=\"")
            try appendText(alt, xmlAttribute: true)
            try appendMarkup("\" /></figure>\n")
        }

        mutating func appendText(_ text: String, xmlAttribute: Bool = false) throws {
            if xhtml {
                for (index, scalar) in text.unicodeScalars.enumerated() {
                    if index.isMultiple(of: 1_024) { try Task.checkCancellation() }
                    switch scalar.value {
                    // Character references preserve attribute whitespace through XML normalization.
                    case 9 where xmlAttribute: try appendMarkup("&#9;")
                    case 10 where xmlAttribute: try appendMarkup("&#10;")
                    case 0...127: try appendTextByte(UInt8(scalar.value))
                    case 0xFFFE, 0xFFFF: try appendMarkup("&#xfffd;")
                    default:
                        // Apart from the ASCII controls and the two BMP noncharacters,
                        // every representable Swift Unicode scalar is an XML 1.0 Char.
                        try requireSpace(for: scalar.utf8.count)
                        bytes.append(contentsOf: scalar.utf8)
                    }
                }
            } else {
                for (index, byte) in text.utf8.enumerated() {
                    if index.isMultiple(of: 1_024) { try Task.checkCancellation() }
                    try appendTextByte(byte)
                }
            }
        }

        private mutating func appendTextByte(_ byte: UInt8) throws {
            switch byte {
            case 38: try appendMarkup("&amp;")
            case 60: try appendMarkup("&lt;")
            case 62: try appendMarkup("&gt;")
            case 34: try appendMarkup("&quot;")
            case 39: try appendMarkup("&#39;")
            case 13 where xhtml: try appendMarkup("&#13;") // Preserve through XML line-end normalization.
            case 0...8, 11...12, 14...31, 127:
                // The new-file writer refuses non-text ASCII controls.
                try appendMarkup("&#xfffd;")
            default:
                try requireSpace(for: 1)
                bytes.append(byte)
            }
        }

        func finish() throws -> String {
            try Task.checkCancellation()
            let html = String(decoding: bytes, as: UTF8.self)
            try Task.checkCancellation()
            return html
        }

        private func requireSpace(for count: Int) throws {
            guard count <= MarkdownHTMLExport.outputByteLimit - bytes.count else {
                try Task.checkCancellation()
                throw ExportError.tooLarge
            }
        }
    }
}
