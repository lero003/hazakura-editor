import CoreGraphics
import CoreText
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import PDFKit
import Testing

struct MarkdownPDFPaperTests {
    @Test func preservesSearchableTextAndOrderOnSeparatePaperPages() async throws {
        let first = try tile(text: "PageOneMarker 日本語")
        let second = try tile(text: "PageTwoMarker 末尾")
        let data = try await MarkdownPDFPaper.assemble([first, second])
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == 2)
        for (index, marker) in ["PageOneMarker 日本語", "PageTwoMarker 末尾"].enumerated() {
            let page = try #require(document.page(at: index))
            #expect(page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
            #expect(page.annotations.isEmpty)
            let text = try #require(page.string).precomposedStringWithCompatibilityMapping
            #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == marker)
            let search = marker.components(separatedBy: " ")[0]
            let selection = try #require(document.findString(search, withOptions: .literal).first)
            let bounds = selection.bounds(for: page)
            let input = try #require(PDFDocument(data: index == 0 ? first : second))
            let inputPage = try #require(input.page(at: 0))
            // Re-embedding fonts can change PDFKit's text-selection ascenders and
            // descenders. Measure the visible glyphs, not the selection metrics.
            let inputInk = try inkBounds(inputPage)
            let outputInk = try inkBounds(page)
            #expect(abs(outputInk.minX - inputInk.minX - 48) <= 1)
            #expect(abs(outputInk.minY - inputInk.minY - 48) <= 1)
            #expect(bounds.minX >= 48 && bounds.maxX <= 547)
            #expect(bounds.minY >= 48 && bounds.maxY <= 794)
        }
    }

    @Test func rejectsInvalidGeometryAndPageCounts() async throws {
        await #expect(throws: MarkdownPDFExportError.renderingFailed) { try await MarkdownPDFPaper.assemble([]) }
        let malformed = Data("%PDF-not a document".utf8)
        await #expect(throws: MarkdownPDFExportError.renderingFailed) { try await MarkdownPDFPaper.assemble([malformed]) }
        let wrongSize = try tile(text: "Wrong size", width: 498)
        let valid = try tile(text: "First page")
        await #expect(throws: MarkdownPDFExportError.renderingFailed) { try await MarkdownPDFPaper.assemble([valid, wrongSize]) }
        let multiple = try tile(text: "Two pages", pages: 2)
        await #expect(throws: MarkdownPDFExportError.renderingFailed) { try await MarkdownPDFPaper.assemble([multiple]) }
        let page = try tile(text: "Count limit")
        await #expect(throws: MarkdownPDFExportError.documentTooLarge) {
            try await MarkdownPDFPaper.assemble(Array(repeating: page, count: MarkdownPDFPaper.pageLimit + 1))
        }
    }

    @Test func rejectsByteBudgetOverflowAndCancellationBeforeAssembly() async throws {
        let page = try tile(text: "Budget fixture")
        // Reusing the tile as input takes less than rebuilding both pages in this small budget.
        await #expect(throws: MarkdownPDFExportError.pdfTooLarge) {
            try await MarkdownPDFPaper.assemble([page], outputLimit: 64)
        }
        let oversizedTogether = Data(count: SelectedTextCopyWriter.pdfByteLimit / 2 + 1)
        await #expect(throws: MarkdownPDFExportError.pdfTooLarge) {
            try await MarkdownPDFPaper.assemble([oversizedTogether, oversizedTogether])
        }
        await withThrowingTaskGroup(of: Data.self) { group in
            group.cancelAll()
            group.addTask { try await MarkdownPDFPaper.assemble([page]) }
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
    }

    @Test(arguments: [2, 24]) @MainActor
    func capturesOnePageAtATimeInOrderAndReturnsTheCompletePaper(_ pageCount: Int) async throws {
        let first = try tile(text: "FirstCapturedPage")
        let last = try tile(text: "LastCapturedPage")
        var completed: [Int] = []
        let data = try await MarkdownPDFPaper.captureAndAssemble(pageCount: pageCount, capture: { index in
            #expect(completed == Array(0..<index))
            await Task.yield()
            completed.append(index)
            return index == pageCount - 1 ? last : first
        })
        #expect(completed == Array(0..<pageCount))
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == pageCount)
        #expect(document.page(at: 0)?.string?.contains("FirstCapturedPage") == true)
        #expect(document.page(at: pageCount - 1)?.string?.contains("LastCapturedPage") == true)
    }

    @Test @MainActor func refusesInvalidCountBeforeStartingCapture() async {
        for (count, error) in [(0, MarkdownPDFExportError.renderingFailed), (MarkdownPDFPaper.pageLimit + 1, .documentTooLarge)] {
            await #expect(throws: error) {
                try await MarkdownPDFPaper.captureAndAssemble(pageCount: count, capture: { _ in
                    Issue.record("An invalid count must not start a capture.")
                    return Data()
                })
            }
        }
    }

    @Test @MainActor func stopsRequestingPagesWhenTheCumulativeByteBudgetIsExceeded() async throws {
        // Assembly must never start, so only the envelope used by capture is needed.
        var large = Data("%PDF-".utf8)
        large.append(Data(count: SelectedTextCopyWriter.pdfByteLimit / 2 + 1 - large.count))
        var requests: [Int] = []
        await #expect(throws: MarkdownPDFExportError.pdfTooLarge) {
            try await MarkdownPDFPaper.captureAndAssemble(pageCount: 3, capture: { index in
                requests.append(index)
                return large
            })
        }
        #expect(requests == [0, 1])
    }

    @Test(arguments: [2, 3], [false, true]) @MainActor
    func aCancelledCaptureDiscardsLateBytesAndErrors(_ pageCount: Int, _ fails: Bool) async throws {
        let page = try tile(text: "Discard this capture")
        // Use a child: cancellation must not escape to the test or the next render.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await Self.checkCancelledCapture(pageCount: pageCount, fails: fails, page: page) }
        }
        let retry = try await MarkdownPDFPaper.captureAndAssemble(pageCount: 1, capture: { _ in page })
        #expect(PDFDocument(data: retry)?.pageCount == 1)
    }

    @MainActor private static func checkCancelledCapture(pageCount: Int, fails: Bool, page: Data) async {
        var requests: [Int] = []
        await #expect(throws: CancellationError.self) {
            try await MarkdownPDFPaper.captureAndAssemble(pageCount: pageCount, capture: { index in
                requests.append(index)
                if index == 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                    if fails { throw MarkdownPDFExportError.renderingFailed }
                    // Competes with a validation error, not just the next cancellation check.
                    return Data("invalid late capture".utf8)
                }
                return page
            })
        }
        #expect(requests == [0, 1])
    }

    private func inkBounds(_ page: PDFPage) throws -> CGRect {
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width)
        let height = Int(box.height)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                                 | CGBitmapInfo.byteOrder32Big.rawValue))
        context.clear(box)
        let native = try #require(page.pageRef)
        context.drawPDFPage(native)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var minX = width, maxX = -1, minY = height, maxY = -1
        for row in 0..<height {
            for x in 0..<width where pixels[row * context.bytesPerRow + x * 4 + 3] >= 128 {
                let y = height - 1 - row
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        try #require(maxX >= minX && maxY >= minY)
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private func tile(text: String, width: CGFloat = 499, pages: Int = 1) throws -> Data {
        let output = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: output))
        var bounds = CGRect(x: 0, y: 0, width: width, height: 746)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Hiragino Sans" as CFString, 14, nil),
            ])
            context.textPosition = CGPoint(x: 16, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }
}
