import CoreGraphics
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

    @Test func paperProbeLeavesInkClearOfCaptureEdgesOnEveryPage() async throws {
        // Include an italic overhang, a combining mark, and repeated lines that
        // reach the top and bottom of multiple columns.
        let paragraphs = (0..<72).map { "_j_ _f_ か\u{3099} 境界 \($0)" }.joined(separator: "\n\n")
        let source = paragraphs + "\n\n| Header | TableEdgeMarker |\n| --- | --- |\n| 左 | 右 |"
        let data = try await MarkdownPDFExport.renderPaperProbe(source: source)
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
                    return try await MarkdownPDFExport.renderPaperProbe(source: source, didRequestTile: { index in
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
        let retry = try await MarkdownPDFExport.renderPaperProbe(source: source)
        #expect(try #require(PDFDocument(data: retry)).pageCount > 1)
    }

    @Test(arguments: [false, true])
    func paperProbeStopsWaitingForAssemblyWithoutPublishing(_ expire: Bool) async throws {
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
                    return try await MarkdownPDFExport.renderPaperProbe(source: source, assemblePaper: { tiles in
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
        let retry = try await MarkdownPDFExport.renderPaperProbe(source: source)
        #expect(PDFDocument(data: retry)?.pageCount == 1)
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
