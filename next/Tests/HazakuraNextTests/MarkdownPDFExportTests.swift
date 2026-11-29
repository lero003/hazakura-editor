import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import PDFKit
import Testing

@MainActor
@Suite(.serialized)
struct MarkdownPDFExportTests {
    // Exercise one detached WKWebView capture at a time, as in the workspace UI.
    // No app window, file picker, external viewer or output file.
    @Test func capturesWholeFlowWithoutExportingActiveReferences() async throws {
        let source = "# StartMarker\n\n"
            + "[LinkLabel](https://example.invalid/pdf-target) ![ImageLabel](file:///never-read-pdf-fixture)\n\n"
            + "<script>authorScriptMarker</script>\n\n"
            + "| TableHeaderMarker | Other |\n| --- | --- |\n| [TableCellMarker](https://example.invalid/table-target) | `&` |\n\n"
            + String(repeating: "Body paragraph\n\n", count: 275)
            + "```text\n" + String(repeating: "幅", count: 150) + "\nCodeEndMarker\n```\n\n"
            + "## EndMarker 末尾の日本語"
        let data = try await MarkdownPDFExport.render(source: source)
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == 1)
        let page = try #require(document.page(at: 0))
        let text = try #require(page.string)
        for label in ["StartMarker", "LinkLabel", "ImageLabel", "TableHeaderMarker", "TableCellMarker", "CodeEndMarker", "EndMarker"] {
            #expect(text.contains(label))
        }
        // PDFKit can extract the same glyph as the Unicode Kangxi radical (e.g. ⽇).
        #expect(text.precomposedStringWithCompatibilityMapping.contains("末尾の日本語"))
        for dropped in ["pdf-target", "table-target", "never-read-pdf-fixture", "authorScriptMarker"] {
            #expect(!text.contains(dropped))
        }
        #expect(page.annotations.isEmpty)
        let bounds = page.bounds(for: .mediaBox)
        #expect(bounds.width == 720)
        #expect(bounds.height > 8_000 && bounds.height <= 12_000)
    }

    @Test func paperProbePreservesMarkdownAcrossRealWebKitPageBoundaries() async throws {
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
        let data = try await MarkdownPDFExport.renderPaperProbe(source: source)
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

    @Test func paperProbeRejectsExcessPagesAndOverflowingElements() async {
        let oversizedCell = String(repeating: "表の長い本文。", count: 300)
        let tallRow = "| Header | Other |\n| --- | --- |\n| \(oversizedCell) | label |"
        for source in [String(repeating: "Body paragraph\n\n", count: 800), "123456789. Long ordinal", tallRow] {
            await #expect(throws: MarkdownPDFExportError.documentTooLarge) {
                try await MarkdownPDFExport.renderPaperProbe(source: source)
            }
        }
    }

    @Test func paperProbeCancelledDuringSecondTileDoesNotPublishAndCanRetry() async throws {
        let source = (0..<55).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        let session = WorkspaceSession(source: source)
        session.requestExport(.pdf)
        let id = try #require(session.exportRequest?.id)
        var requests: [Int] = []
        var observedCancellation = false
        await session.writeRequestedExport(id, to: URL(fileURLWithPath: "/synthetic/cancelled-paper.pdf"), using: .init(
            renderPDF: { source in
                do {
                    return try await MarkdownPDFExport.renderPaperProbe(source: source) { index in
                        requests.append(index)
                        if index == 1 { session.cancelExportRendering(id) }
                    }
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
        let retry = try await MarkdownPDFExport.renderPaperProbe(source: source)
        #expect(try #require(PDFDocument(data: retry)).pageCount > 1)
    }

    @Test func paperProbeReturnsOneBlankPageForAnEmptyProjection() async throws {
        let data = try await MarkdownPDFExport.renderPaperProbe(source: "")
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == 1)
        let page = try #require(document.page(at: 0))
        #expect(page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
        #expect(page.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
    }

    @Test func refusesLongFlowRatherThanReturningACroppedPDF() async {
        let source = String(repeating: "Body paragraph\n\n", count: 500) + "EndMarker"
        await #expect(throws: MarkdownPDFExportError.documentTooLarge) {
            try await MarkdownPDFExport.render(source: source)
        }
    }

    @Test func refusesOrderedMarkerThatMayOverflowLeftOfThePage() async {
        await #expect(throws: MarkdownPDFExportError.documentTooLarge) {
            try await MarkdownPDFExport.render(source: "123456789. Long ordinal")
        }
    }

    @Test func rejectsUnusableOrExcessiveLayoutBeforeCapture() throws {
        for value in [Double.nan, .infinity, -.infinity, -1, 0] {
            #expect(throws: MarkdownPDFExportError.renderingFailed) {
                try MarkdownPDFExport.captureRect(width: value, height: 160)
            }
            #expect(throws: MarkdownPDFExportError.renderingFailed) {
                try MarkdownPDFExport.captureRect(width: 720, height: value)
            }
        }
        #expect(throws: MarkdownPDFExportError.documentTooLarge) {
            try MarkdownPDFExport.captureRect(width: 720.01, height: 160)
        }
        #expect(throws: MarkdownPDFExportError.documentTooLarge) {
            try MarkdownPDFExport.captureRect(width: 720, height: 11_999)
        }
        let maximum = try MarkdownPDFExport.captureRect(width: 720, height: 11_997.5)
        #expect(maximum.size == CGSize(width: 720, height: 12_000))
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
        let source = String(repeating: "a", count: 128 * 1024 + 1)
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
