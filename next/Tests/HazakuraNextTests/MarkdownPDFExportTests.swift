import CoreGraphics
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import PDFKit
import Testing

@MainActor
@Suite(.serialized)
struct MarkdownPDFExportTests {
    // Exercise one detached WKWebView capture at a time, as in the workspace UI.
    // No app window, file picker or external viewer. The end-to-end test writes
    // only to a fresh temporary directory, using the default renderer and writer.
    enum PaperFixture: CaseIterable {
        case original, shorterCode, fewerParagraphs, trailingMarginAtColumnEnd

        var paragraphCount: Int {
            switch self {
            case .original, .shorterCode: 275
            case .fewerParagraphs: 75
            case .trailingMarginAtColumnEnd: 276
            }
        }

        var codeCharacterCount: Int {
            switch self {
            case .original, .fewerParagraphs: 150
            case .shorterCode: 12
            case .trailingMarginAtColumnEnd: 72
            }
        }
    }

    @Test func keepsTheFirstAndLastRowsOfAThreeHundredRowTable() async throws {
        let rows = (1...300).map { "| ID-\($0)-end | 本文 |" }.joined(separator: "\n")
        let data = try await MarkdownPDFExport.render(source: "| 番号 | 本文 |\n| --- | --- |\n" + rows)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount > 1)
        let text = try #require(pdf.string)
        for index in 1...300 { #expect(text.contains("ID-\(index)-end")) }
    }

    @Test func japaneseTextCarriesAnExplicitUnicodeMap() async throws {
        let data = try await MarkdownPDFExport.render(source: "# 参考文献\n\n王陽明『伝習録』")
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        #expect(page.string?.contains("王陽明『伝習録』") == true)
        // PDFKit can recover text from unmapped CID fonts using system knowledge.
        // Independent extractors also need the mapping inside the exported PDF.
        #expect(data.range(of: Data("/ToUnicode".utf8)) != nil)
    }

    @Test func exportsConfirmedChaptersInReadingOrderWithIndependentPages() async throws {
        let session = WorkspaceSession(source: "# ClosingMarker")
        let closing = try #require(session.tabs.selectedID)
        session.newTab()
        let opening = try #require(session.tabs.selectedID)
        session.applyCommittedSource("# OpeningMarker\n\n[Visible](https://example.invalid/drop-target)", to: opening)
        session.newTab()
        let excluded = try #require(session.tabs.selectedID)
        session.applyCommittedSource("ExcludedMarker", to: excluded)
        let drafts = session.tabs.recoveryDrafts

        session.requestBookPreview()
        let preview = try #require(session.bookPreviewRequest)
        try #require(session.confirmBookPreview(preview.id, orderedTabIDs: [opening, closing]) != nil)
        try #require(session.prepareBookExport(preview.id, format: .pdf))
        let request = try #require(session.exportRequest?.id)
        #expect(session.exportPickerID == nil)
        #expect(session.epubMetadataRequestID == nil)
        session.startPickingExportDestination(request)
        try #require(session.exportPickerID == request)
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "Book.pdf")
        await session.writeRequestedExport(request, to: destination)
        let document = try #require(PDFDocument(url: destination), "\(session.fileNotice ?? "No export notice")")
        try #require(document.pageCount == 2)
        #expect(document.page(at: 0)?.string?.contains("OpeningMarker") == true)
        #expect(document.page(at: 1)?.string?.contains("ClosingMarker") == true)
        #expect(document.string?.contains("ExcludedMarker") == false)
        #expect(document.string?.contains("drop-target") == false)
        #expect(document.page(at: 0)?.annotations.isEmpty == true)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.tabs.selectedID == excluded)
    }

    private func temporaryFolder() throws -> URL {
        let canonical = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let base = try #require(canonical)
        defer { free(base) }
        let folder = URL(fileURLWithPath: String(cString: base), isDirectory: true)
            .appending(path: "hazakura-paginated-export-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    @Test func rejectsInputAboveThePDFProjectionLimitBeforeCapture() async {
        let source = String(repeating: "é", count: 524_288) + "!"
        await #expect(throws: MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)) {
            try await MarkdownPDFExport.render(source: source, didStartCapture: {
                Issue.record("Oversized PDF input must not start capture")
            })
        }
    }

    // Keep the CI regression and its controls, and cover the trailing-margin
    // overflow reproduced locally. Every variant must preserve the full text.
    @Test(arguments: PaperFixture.allCases)
    func exportsPaginatedPaperWithoutPublishingActiveReferences(_ fixture: PaperFixture) async throws {
        let source = "# StartMarker\n\n"
            + "[LinkLabel](https://example.invalid/pdf-target) ![ImageLabel](file:///never-read-pdf-fixture)\n\n"
            + "<script>authorScriptMarker</script>\n\n"
            + "| TableHeaderMarker | Other |\n| --- | --- |\n| [TableCellMarker](https://example.invalid/table-target) | `&` |\n\n"
            + String(repeating: "Body paragraph\n\n", count: fixture.paragraphCount)
            + "```text\n" + String(repeating: "幅", count: fixture.codeCharacterCount) + "\nCodeEndMarker\n```\n\n"
            + "## EndMarker 末尾の日本語"
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "合成原稿.pdf")
        let session = WorkspaceSession(source: source)
        let before = try #require(session.tabs.selectedTab?.document.revision)
        session.requestExport(.pdf)
        let request = try #require(session.exportRequest?.id)
        // Use the same default renderer and writer. Keep the fixed layout reason
        // in the test failure, not in the user-facing notice or application logs.
        var layoutRejection: MarkdownPDFPaper.LayoutRejection?
        var operations = WorkspaceSession.ExportOperations()
        let render = operations.renderPDF
        operations.renderPDF = { source in
            do { return try await render(source) }
            catch let rejection as MarkdownPDFPaper.LayoutRejection {
                layoutRejection = rejection
                throw rejection
            }
        }
        await session.writeRequestedExport(request, to: destination, using: operations)
        #expect(session.fileNotice?.contains("PDFを書き出しました") == true,
                "\(session.fileNotice ?? "no notice") [\(layoutRejection?.rawValue ?? "no layout reason")]")
        #expect(session.tabs.selectedTab?.document.revision == before)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        try #require(FileManager.default.fileExists(atPath: destination.path))
        let document = try #require(PDFDocument(url: destination))
        #expect(document.pageCount > 1 && document.pageCount <= 16)
        let text = try (0..<document.pageCount).map { index in
            let page = try #require(document.page(at: index))
            #expect(page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
            #expect(page.annotations.isEmpty)
            let pageText = try #require(page.string)
            if index == document.pageCount - 1 {
                #expect(pageText.contains("EndMarker"), "The last page must contain the manuscript ending, not just trailing spacing.")
            }
            return pageText
        }.joined(separator: "\n")
        for label in ["StartMarker", "LinkLabel", "ImageLabel", "TableHeaderMarker", "TableCellMarker", "CodeEndMarker", "EndMarker"] {
            #expect(text.contains(label))
        }
        // PDFKit can extract the same glyph as the Unicode Kangxi radical (e.g. ⽇).
        let normalized = text.precomposedStringWithCompatibilityMapping
        #expect(normalized.contains("末尾の日本語"))
        #expect(normalized.filter { $0 == "幅" }.count == fixture.codeCharacterCount)
        #expect(normalized.filter { !$0.isWhitespace }.components(separatedBy: "Bodyparagraph").count == fixture.paragraphCount + 1)
        for dropped in ["pdf-target", "table-target", "never-read-pdf-fixture", "authorScriptMarker"] {
            #expect(!text.contains(dropped))
        }
        #expect(session.canExport && session.tabs.recoveryDrafts.isEmpty)
    }

    @Test func paperPreservesMarkdownAcrossRealWebKitPageBoundaries() async throws {
        let paragraphs = (0..<24).map { index in
            "Paragraph\(index): " + (0..<11).map { "段落\(index)-\($0):折り返しの日本語。" }.joined()
        }
        let code = (0..<65).map { "Code\($0): 日本語" }.joined(separator: "\n")
        let rows = (0..<24).map { "| Row\($0): 表の折り返し | Cell\($0): 日本語 |" }
        let source = "# StartMarker\n\n"
            + "[LinkLabel](https://example.invalid/never-load) ![ImageLabel](file:///never-read)\n\n"
            + paragraphs.joined(separator: "\n\n") + "\n\n7. ParentItem\n   - NestedItem\n8. NextItem\n\n```text\n" + code + "\n```\n\n"
            + "| TableHeader | Other |\n| --- | --- |\n"
            + rows.joined(separator: "\n") + "\n\n## EndMarker 末尾の日本語"
        let data = try await MarkdownPDFExport.render(source: source)
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount > 1)
        let pages = try (0..<document.pageCount).map { index in
            let page = try #require(document.page(at: index))
            #expect(page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
            #expect(page.annotations.isEmpty)
            return try #require(page.string).precomposedStringWithCompatibilityMapping
        }
        #expect(pages.first?.contains("StartMarker") == true)
        #expect(pages.last?.contains("EndMarker 末尾の日本語") == true)
        let text = pages.joined(separator: "\n")
        let compact = String(text.filter { !$0.isWhitespace })
        for paragraph in paragraphs {
            #expect(compact.components(separatedBy: String(paragraph.filter { !$0.isWhitespace })).count == 2)
        }
        let codes = text.matches(of: /Code(\d+):/).map { Int($0.output.1) }
        let rowLabels = text.matches(of: /Row(\d+):/).map { Int($0.output.1) }
        let cells = text.matches(of: /Cell(\d+):/).map { Int($0.output.1) }
        #expect(codes == Array(0..<65).map(Optional.some))
        #expect(rowLabels == Array(0..<24).map(Optional.some))
        #expect(cells == Array(0..<24).map(Optional.some))
        #expect(text.contains("TableHeader") && text.contains("LinkLabel") && text.contains("ImageLabel"))
        #expect(compact.contains("7.ParentItem") && compact.contains("NestedItem") && compact.contains("8.NextItem"))
        #expect(!text.contains("never-load") && !text.contains("never-read"))
    }

    @Test func paperLeavesInkClearOfCaptureEdgesOnEveryPage() async throws {
        // Include an italic overhang, a combining mark, and repeated lines that
        // reach the top and bottom of multiple columns.
        let paragraphs = (0..<72).map { "_j_ _f_ か\u{3099} 境界 \($0)" }.joined(separator: "\n\n")
        let source = paragraphs + "\n\n| Header | TableEdgeMarker |\n| --- | --- |\n| 左 | 右 |"
        let data = try await MarkdownPDFExport.render(source: source)
        let document = try #require(PDFDocument(data: data))
        try #require(document.pageCount > 1)
        for index in 0..<document.pageCount {
            let page = try #require(document.page(at: index))
            let ink = try inkBounds(of: page)
            // The paper margin is 48 pt. Check quiet space *inside* the capture
            // on all four sides, not just the paper margin added by assembly.
            #expect(ink.minX >= 52 && ink.maxX <= 543, "page \(index + 1): \(ink)")
            #expect(ink.minY >= 52 && ink.maxY <= 790, "page \(index + 1): \(ink)")
            #expect(ink.minX < 68, "the paragraph should render near the left edge")
            if index == document.pageCount - 1 {
                #expect(page.string?.contains("TableEdgeMarker") == true)
                #expect(ink.maxX > 530, "the table should render near the right edge")
            }
        }
    }

    @Test func paperMovesAnEntireFigurePastThePageBoundary() async throws {
        let prefix = Array(repeating: "Body paragraph", count: 14) + ["PrefixTailMarker"]
        let reference = "![FigureAltMarker](./figure.png)"
        let source = (prefix + [reference, "AfterFigureMarker"]).joined(separator: "\n\n")
        let leaf = try figureLeaf()
        let image = try figureImage(width: 180, height: 480)
        let data = try await MarkdownPDFExport.renderIncludingFigure(
            source: source, blockIndex: prefix.count, leaf: leaf, image: image
        )
        let document = try #require(PDFDocument(data: data))
        try #require(document.pageCount == 2)
        let firstPage = try #require(document.page(at: 0))
        let secondPage = try #require(document.page(at: 1))
        let lastPrefix = try #require(document.findString("PrefixTailMarker", withOptions: []).first)
        let prefixInk = lastPrefix.bounds(for: firstPage)
        // Even ignoring the bottom margin, an unshifted figure following this
        // text would cross the first page's bottom. Do not test an easy fit.
        #expect(prefixInk.minY > 0 && prefixInk.minY < CGFloat(image.height))
        #expect(secondPage.string?.contains("AfterFigureMarker") == true)
        #expect(firstPage.annotations.isEmpty && secondPage.annotations.isEmpty)
        #expect(try figureBands(of: firstPage).allSatisfy { $0.count == 0 })

        let bands = try figureBands(of: secondPage)
        try #require(bands.allSatisfy { $0.count > 0 }, "All three figure bands must be visible on page 2.")
        let paperInterior = CGRect(x: 52, y: 52, width: 491, height: 738)
        let width = image.width, bandHeight = image.height / bands.count
        for (name, band) in zip(["top red", "middle green", "bottom blue"], bands) {
            let bounds = band.bounds
            #expect(paperInterior.contains(bounds), "\(name): \(bounds)")
            // Allow a pixel or two at interpolated edges, but reject slivers,
            // cropped corners, unexpected scaling, and duplicated bands.
            #expect(abs(bounds.width - CGFloat(width)) <= 2, "\(name): \(bounds)")
            #expect(abs(bounds.height - CGFloat(bandHeight)) <= 2, "\(name): \(bounds)")
            #expect(band.count >= (width - 2) * (bandHeight - 2), "\(name): \(band.count) pixels")
        }
        for (upper, lower) in zip(bands, bands.dropFirst()) {
            #expect(abs(upper.bounds.minY - lower.bounds.maxY) <= 2)
            #expect(abs(upper.bounds.minX - lower.bounds.minX) <= 2)
        }

        // A single-page negative control uses the same source but no opt-in.
        let plain = try await MarkdownPDFExport.render(source: source)
        let plainDocument = try #require(PDFDocument(data: plain))
        try #require(plainDocument.pageCount == 1)
        let plainPage = try #require(plainDocument.page(at: 0))
        #expect(plainPage.string?.contains("FigureAltMarker") == true)
        #expect(try figureBands(of: plainPage).allSatisfy { $0.count == 0 })
    }

    @Test func figurePaperRejectsMismatchAndBudgetViolations() async throws {
        let reference = "![FigureAltMarker](./figure.png)"
        let leaf = try figureLeaf()
        let image = try figureImage(width: 3, height: 3)
        await #expect(throws: MarkdownHTMLExport.ExportError.figureMismatch) {
            try await MarkdownPDFExport.renderIncludingFigure(
                source: "Text\n\n" + reference, blockIndex: 0, leaf: leaf, image: image
            )
        }
        await #expect(throws: MarkdownHTMLExport.ExportError.figureMismatch) {
            try await MarkdownPDFExport.renderIncludingFigure(
                source: "![Other](./other.png)", blockIndex: 0, leaf: leaf, image: image
            )
        }
        let oversized = reference + "\n\n" + String(repeating: "é", count: 524_288)
        await #expect(throws: MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)) {
            try await MarkdownPDFExport.renderIncludingFigure(
                source: oversized, blockIndex: 0, leaf: leaf, image: image
            )
        }
        let tooWide = try figureImage(width: 1_601, height: 3)
        await #expect(throws: MarkdownHTMLExport.ExportError.figureUnavailable) {
            try await MarkdownPDFExport.renderIncludingFigure(
                source: reference, blockIndex: 0, leaf: leaf, image: tooWide
            )
        }
    }

    @Test func twoAuthorizedImagesSurviveHTMLPDFAndEPUBWithoutSourceLocations() async throws {
        let source = "# 表紙\n\n![海](./assets/wave.png)\n\n![空](https://example.invalid/sky.png)"
        let captures: [MarkdownHTMLExport.CapturedImage] = [
            .init(blockIndex: 1, destination: try #require(URL(string: "./assets/wave.png")), image: try figureImage(width: 24, height: 12)),
            .init(blockIndex: 2, destination: try #require(URL(string: "https://example.invalid/sky.png")), image: try figureImage(width: 32, height: 16)),
        ]
        let html = try await MarkdownHTMLExport.render(source: source, captures: captures)
        #expect(html.components(separatedBy: "data:image/png;base64,").count == 3)
        #expect(!html.contains("example.invalid") && !html.contains("wave.png"))
        let pdf = try await MarkdownPDFExport.render(source: source, captures: captures)
        #expect(PDFDocument(data: pdf)?.pageCount == 1)
        let epub = try await MarkdownEPUBExport.render(source: source, metadata: .standard, cover: nil, captures: captures)
        for href in ["image-1.png", "image-2.png"] { #expect(epub.range(of: Data(href.utf8)) != nil) }
        #expect(epub.range(of: Data("example.invalid".utf8)) == nil)
    }

    private func figureLeaf() throws -> LocalMarkdownImageReference.Leaf {
        let relativeURL = try #require(URL(string: "./figure.png"))
        return try #require(LocalMarkdownImageReference.parse(relativeURL))
    }

    private func figureImage(width: Int, height: Int) throws -> CGImage {
        let context = try rgbaBitmap(width: width, height: height)
        let band = CGFloat(height) / 3
        for (index, color) in [CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
                               CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
                               CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)].enumerated() {
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: CGFloat(2 - index) * band, width: CGFloat(width), height: band))
        }
        return try #require(context.makeImage())
    }

    private func rgbaBitmap(width: Int, height: Int) throws -> CGContext {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                          | CGBitmapInfo.byteOrder32Big.rawValue))
    }

    private struct FigureBand {
        var count = 0
        private var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1

        var bounds: CGRect {
            count == 0 ? .null : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }

        mutating func include(x: Int, y: Int) {
            count += 1
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }
    }

    private func figureBands(of page: PDFPage) throws -> [FigureBand] {
        let bounds = page.bounds(for: .mediaBox)
        try #require(bounds == CGRect(x: 0, y: 0, width: 595, height: 842))
        let width = Int(bounds.width), height = Int(bounds.height)
        let context = try rgbaBitmap(width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.drawPDFPage(try #require(page.pageRef))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var bands = Array(repeating: FigureBand(), count: 3)
        for row in 0..<height {
            for x in 0..<width {
                let offset = row * context.bytesPerRow + x * 4
                let r = pixels[offset], g = pixels[offset + 1], b = pixels[offset + 2]
                let index: Int
                // Use channel thresholds to tolerate the HTML/PDF color conversion.
                if r > 192 && g < 64 && b < 64 { index = 0 }
                else if g > 192 && r < 64 && b < 64 { index = 1 }
                else if b > 192 && r < 64 && g < 64 { index = 2 }
                else { continue }
                bands[index].include(x: x, y: height - 1 - row)
            }
        }
        return bands
    }

    private func inkBounds(of page: PDFPage) throws -> CGRect {
        let bounds = page.bounds(for: .mediaBox)
        try #require(bounds == CGRect(x: 0, y: 0, width: 595, height: 842))
        let width = Int(bounds.width), height = Int(bounds.height)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.drawPDFPage(try #require(page.pageRef))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for row in 0..<height {
            for x in 0..<width where pixels[row * context.bytesPerRow + x] < 192 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                let y = height - 1 - row
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        try #require(minX <= maxX && minY <= maxY, "expected visible ink")
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    @Test func exportsLongProofWithEveryParagraphInPageOrder() async throws {
        let markers = (1...800).map { "Proof\($0)End" }
        let source = "# 校正用の合成原稿\n\n" + markers.map { "\($0) 春の庭の短い段落。" }.joined(separator: "\n\n")
            + "\n\n## ManuscriptEnd 末尾の目印\n"
        let data = try await MarkdownPDFExport.render(source: source)
        let document = try #require(PDFDocument(data: data))
        try #require((25...MarkdownPDFPaper.pageLimit).contains(document.pageCount))
        let pages = try (0..<document.pageCount).map { index in
            let page = try #require(document.page(at: index))
            #expect(page.bounds(for: .mediaBox) == MarkdownPDFPaper.paper)
            return try #require(page.string)
        }
        let extracted = pages.joined(separator: "\n").matches(of: /Proof[0-9]+End/).map { String($0.output) }
        #expect(extracted == markers)
        #expect(pages.last?.contains("ManuscriptEnd") == true)
    }

    @Test func paperRejectsExcessPagesAndOverflowingElements() async {
        let oversizedCell = String(repeating: "表の長い本文。", count: 300)
        let tallRow = "| Header | Other |\n| --- | --- |\n| \(oversizedCell) | label |"
        let cases: [(String, MarkdownPDFPaper.LayoutRejection)] = [
            ("```\n" + String(repeating: "Line\n", count: 24_000) + "```\n", .pageLimit),
            ("123456789. Long ordinal", .listMarker),
            (tallRow, .tableRowHeight),
        ]
        for (source, reason) in cases {
            await #expect(throws: reason) {
                try await MarkdownPDFExport.render(source: source, didRequestTile: { _ in
                    Issue.record("A rejected layout must not request a PDF tile.")
                })
            }
        }
    }

    @Test func workspaceDoesNotPublishWhenPaperExceedsThePageLimit() async throws {
        let source = "```\n" + String(repeating: "Line\n", count: 24_000) + "```\n" + "EndMarker"
        let session = WorkspaceSession(source: source)
        session.requestExport(.pdf)
        let request = try #require(session.exportRequest?.id)
        await session.writeRequestedExport(request, to: URL(fileURLWithPath: "/synthetic/too-many-pages.pdf"), using: .init(
            writePDF: { _, _ in Issue.record("An oversized PDF must not reach the writer.") }
        ))
        #expect(session.fileNotice == "PDFを書き出せませんでした。PDFのページ数が書き出しの上限（512ページ）を超えています。")
        #expect(session.completedExport == nil)
        #expect(session.canExport && session.tabs.recoveryDrafts.isEmpty)
        #expect(session.tabs.selectedTab?.document.source == source)
    }

    @Test func paperCancelledDuringSecondTileDoesNotPublishAndCanRetry() async throws {
        let source = (0..<55).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        let session = WorkspaceSession(source: source)
        session.requestExport(.pdf)
        let id = try #require(session.exportRequest?.id)
        var requests: [Int] = []
        var observedCancellation = false
        await session.writeRequestedExport(id, to: URL(fileURLWithPath: "/synthetic/cancelled-paper.pdf"), using: .init(
            renderPDF: { source in
                do {
                    return try await MarkdownPDFExport.render(source: source, didRequestTile: { index in
                        requests.append(index)
                        if index == 1 { session.cancelExportRendering(id) }
                    })
                } catch is CancellationError {
                    observedCancellation = true
                    throw CancellationError()
                }
            },
            writePDF: { _, _ in Issue.record("A cancelled paper capture must not reach publication.") }
        ))
        #expect(requests == [0, 1])
        #expect(observedCancellation)
        #expect(!session.isBusy && session.canExport && session.fileNotice == nil)
        let retry = try await MarkdownPDFExport.render(source: source)
        #expect(try #require(PDFDocument(data: retry)).pageCount > 1)
    }

    @Test(arguments: [false, true])
    func paperStopsWaitingForAssemblyWithoutPublishing(_ expire: Bool) async throws {
        let source = "# Assembly cutoff\n\n日本語の合成原稿"
        let session = WorkspaceSession(source: source)
        session.requestExport(.pdf)
        let id = try #require(session.exportRequest?.id)
        var releaseAssembly: CheckedContinuation<Void, Never>?
        var assemblyReturned: CheckedContinuation<Bool, Never>?
        var stoppedAsExpected = false
        await session.writeRequestedExport(id, to: URL(fileURLWithPath: "/synthetic/assembly-cutoff.pdf"), using: .init(
            renderPDF: { source in
                do {
                    return try await MarkdownPDFExport.render(source: source, assemblePaper: { tiles in
                        let result = try await MarkdownPDFPaper.assemble(tiles)
                        // Hold valid bytes until the caller has returned. Like a native
                        // operation, this wait intentionally ignores cancellation.
                        let failsafe = Task { @MainActor in
                            // A broken watchdog must fail this test instead of hanging CI.
                            do { try await Task.sleep(for: .seconds(12)) } catch { return }
                            guard let pending = releaseAssembly else { return }
                            releaseAssembly = nil
                            Issue.record("Export did not return while the assembly result was held.")
                            pending.resume()
                        }
                        await withCheckedContinuation { continuation in
                            releaseAssembly = continuation
                            if !expire { session.cancelExportRendering(id) }
                        }
                        failsafe.cancel()
                        assemblyReturned?.resume(returning: Task.isCancelled)
                        assemblyReturned = nil
                        return result
                    })
                } catch {
                    stoppedAsExpected = expire ? (error as? MarkdownPDFExportError == .timedOut) : error is CancellationError
                    throw error
                }
            },
            writePDF: { _, _ in Issue.record("Unaccepted assembly bytes must not reach publication.") }
        ))
        let release = try #require(releaseAssembly, "The assembly result must still be held when export returns.")
        releaseAssembly = nil
        let wasCancelled = await withCheckedContinuation { continuation in
            assemblyReturned = continuation
            release.resume()
        }
        #expect(wasCancelled && stoppedAsExpected)
        #expect(!session.isBusy && session.canExport)
        if expire {
            #expect(session.fileNotice?.contains("時間") == true)
        } else {
            #expect(session.fileNotice == nil)
        }
        let retry = try await MarkdownPDFExport.render(source: source)
        #expect(PDFDocument(data: retry)?.pageCount == 1)
    }

    @Test func paperReturnsOneBlankPageForAnEmptyProjection() async throws {
        let data = try await MarkdownPDFExport.render(source: "")
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == 1)
        let page = try #require(document.page(at: 0))
        #expect(page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
        #expect(page.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
    }

    @Test func refusesPDFOverTheWriterBudgetAndMissingNativePDFSignature() throws {
        let limit = SelectedTextCopyWriter.pdfByteLimit
        var bytes = Data("%PDF-".utf8)
        bytes.append(Data(count: limit - bytes.count))
        try MarkdownPDFExport.validateByteEnvelope(bytes)
        bytes.append(0)
        #expect(throws: MarkdownPDFExportError.pdfTooLarge) {
            try MarkdownPDFExport.validateByteEnvelope(bytes)
        }
        #expect(throws: MarkdownPDFExportError.renderingFailed) {
            try MarkdownPDFExport.validateByteEnvelope(Data("not a PDF".utf8))
        }
    }

    @Test func cancellingAfterWebKitNavigationStartsPreventsPDFPublication() async throws {
        let session = WorkspaceSession(source: "# 合成原稿\n\n桜")
        session.requestExport(.pdf)
        let id = try #require(session.exportRequest?.id)
        var capturedCancellation = false
        await session.writeRequestedExport(id, to: URL(fileURLWithPath: "/synthetic/cancelled.pdf"), using: .init(
            renderPDF: { source in
                do {
                    return try await MarkdownPDFExport.render(source: source, didStartCapture: {
                        #expect(session.cancellableExportRenderID == id)
                        session.cancelExportRendering(id)
                        #expect(session.isFinishingCancelledExport && session.isBusy)
                    })
                } catch is CancellationError {
                    #expect(Task.isCancelled)
                    capturedCancellation = true
                    throw CancellationError()
                }
            },
            writePDF: { _, _ in Issue.record("A cancelled capture must not reach publication.") }
        ))
        #expect(capturedCancellation)
        #expect(!session.isBusy && session.canExport)
        #expect(session.fileNotice == nil)
    }

    @Test func propagatesProjectionLimitsAndCancellation() async {
        let source = String(repeating: "a", count: 1_024 * 1024 + 1)
        await #expect(throws: MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)) {
            try await MarkdownPDFExport.render(source: source)
        }
        await withThrowingTaskGroup(of: Data.self) { group in
            group.cancelAll()
            group.addTask { try await MarkdownPDFExport.render(source: "# Cancelled") }
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
    }
}
