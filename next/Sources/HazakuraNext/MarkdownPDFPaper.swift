import CoreGraphics
import Foundation
import HazakuraNextCore

/// Assembles ordered, single-page tiles from our inert WebKit capture. This is not an
/// importer for user-supplied PDFs. Pagination and capture remain separate from assembly.
enum MarkdownPDFPaper {
    static let paper = CGRect(x: 0, y: 0, width: 595, height: 842)
    private static let margin: CGFloat = 48
    static let tile = CGRect(x: 0, y: 0, width: paper.width - margin * 2, height: paper.height - margin * 2)
    static let pageLimit = 16

    /// Request only measured pages, in order. The renderer owns WebKit's shared
    /// deadline and may have to ignore late native callbacks after cancellation.
    @MainActor
    static func captureAndAssemble(pageCount: Int, capture: @MainActor (Int) async throws -> Data) async throws -> Data {
        try Task.checkCancellation()
        try validatePageCount(pageCount)
        do {
            var remainingBytes = SelectedTextCopyWriter.pdfByteLimit
            var tiles: [Data] = []
            tiles.reserveCapacity(pageCount)
            for index in 0..<pageCount {
                try Task.checkCancellation()
                let data = try await capture(index)
                try Task.checkCancellation()
                guard data.count <= remainingBytes else { throw MarkdownPDFExportError.pdfTooLarge }
                try MarkdownPDFExport.validateByteEnvelope(data)
                remainingBytes -= data.count
                tiles.append(data)
            }
            let result = try await assemble(tiles)
            try Task.checkCancellation()
            return result
        } catch {
            // A native capture or the off-actor assembly may fail after cancellation.
            try Task.checkCancellation()
            throw error
        }
    }

    private static func validatePageCount(_ count: Int) throws {
        guard count > 0 else { throw MarkdownPDFExportError.renderingFailed }
        guard count <= pageLimit else { throw MarkdownPDFExportError.documentTooLarge }
    }

    @concurrent
    static func assemble(_ tiles: [Data], outputLimit: Int = SelectedTextCopyWriter.pdfByteLimit) async throws -> Data {
        try Task.checkCancellation()
        try validatePageCount(tiles.count)
        guard tiles.reduce(0, { $0 + min($1.count, SelectedTextCopyWriter.pdfByteLimit + 1) })
                <= SelectedTextCopyWriter.pdfByteLimit else { throw MarkdownPDFExportError.pdfTooLarge }

        let output = BoundedOutput(limit: min(outputLimit, SelectedTextCopyWriter.pdfByteLimit))
        try draw(tiles, into: output)
        try Task.checkCancellation()
        guard !output.exceeded else { throw MarkdownPDFExportError.pdfTooLarge }
        try MarkdownPDFExport.validateByteEnvelope(output.bytes)
        guard let provider = CGDataProvider(data: output.bytes as CFData),
              let document = CGPDFDocument(provider), document.numberOfPages == tiles.count,
              (1...tiles.count).allSatisfy({ document.page(at: $0)?.getBoxRect(.mediaBox) == paper }) else {
            throw MarkdownPDFExportError.renderingFailed
        }
        try Task.checkCancellation()
        return output.bytes
    }

    private static func draw(_ tiles: [Data], into output: BoundedOutput) throws {
        var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
            guard let info else { return 0 }
            return Unmanaged<BoundedOutput>.fromOpaque(info).takeUnretainedValue().append(bytes, count: count)
        }, releaseConsumer: { info in
            if let info { Unmanaged<BoundedOutput>.fromOpaque(info).release() }
        })
        let retained = Unmanaged.passRetained(output)
        guard let consumer = CGDataConsumer(info: retained.toOpaque(), cbks: &callbacks) else {
            retained.release()
            throw MarkdownPDFExportError.renderingFailed
        }
        var paper = Self.paper
        guard let context = CGContext(consumer: consumer, mediaBox: &paper, nil) else {
            throw MarkdownPDFExportError.renderingFailed
        }
        defer { context.closePDF() }
        for data in tiles {
            try Task.checkCancellation()
            guard !output.exceeded else { throw MarkdownPDFExportError.pdfTooLarge }
            guard let provider = CGDataProvider(data: data as CFData),
                  let document = CGPDFDocument(provider), document.numberOfPages == 1,
                  let page = document.page(at: 1), page.rotationAngle == 0,
                  page.getBoxRect(.mediaBox) == tile, page.getBoxRect(.cropBox) == tile else {
                throw MarkdownPDFExportError.renderingFailed
            }
            context.beginPDFPage(nil)
            context.saveGState()
            context.translateBy(x: margin, y: margin)
            context.clip(to: tile)
            context.drawPDFPage(page)
            context.restoreGState()
            context.endPDFPage()
        }
    }

    // Core Graphics invokes the consumer synchronously while drawing and closing the context.
    private final class BoundedOutput {
        let limit: Int
        private(set) var bytes = Data()
        private(set) var exceeded = false

        init(limit: Int) { self.limit = max(0, limit) }

        func append(_ buffer: UnsafeRawPointer, count: Int) -> Int {
            guard !exceeded, count <= limit - bytes.count else {
                exceeded = true
                return 0
            }
            bytes.append(buffer.assumingMemoryBound(to: UInt8.self), count: count)
            return count
        }
    }
}
