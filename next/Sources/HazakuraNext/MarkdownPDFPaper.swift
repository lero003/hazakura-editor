import CoreGraphics
import Foundation
import HazakuraNextCore

/// Assembles ordered, single-page tiles from our inert WebKit capture. This is not an
/// importer for user-supplied PDFs. Pagination and capture remain separate from assembly.
enum MarkdownPDFPaper {
    static let paper = CGRect(x: 0, y: 0, width: 595, height: 842)
    private static let margin: CGFloat = 48
    static let tile = CGRect(x: 0, y: 0, width: paper.width - margin * 2, height: paper.height - margin * 2)
    static let pageLimit = 512
    // DOM geometry measures layout, not ink. Leave room for ordinary glyph overhang
    // inside each capture, without narrowing or shifting the PDF capture itself.
    private static let inkInset = 8

    // Fixed categories only: no DOM text, URLs, or geometry in the error payload.
    enum LayoutRejection: String, Error {
        case listMarker, fragmentLimit, invalidGeometry, pageLimit, horizontalBounds, verticalBounds
        case codeHorizontalBounds, codeVerticalBounds, tableRowHeight, skippedPage
        case documentScrollWidth, documentScrollHeight, documentScrollBothAxes
        case figureUnavailable, figureBounds
    }

    static func captureRect(at index: Int) -> CGRect {
        tile.offsetBy(dx: CGFloat(index) * paper.width, dy: 0)
    }

    // The only input is our inert, escaped HTML projection. Keep the fixed style
    // and geometry check in the same isolated-world evaluation before capture.
    static let layoutScript = "(\(layout))(null)"

    static let figureLayoutScript = """
        const images = Array.from(document.images);
        if (images.length !== sizes.length || document.querySelectorAll('figure').length !== sizes.length)
            return 'figureUnavailable';
        for (const [index, image] of images.entries()) {
            const figure = image.parentElement, source = image.getAttribute('src');
            if (figure?.localName !== 'figure' || figure.parentElement !== document.body || figure.childNodes.length !== 1 ||
                image.hasAttribute('srcset') || !source?.startsWith('data:image/png;base64,iVBORw0KGgo'))
                return 'figureUnavailable';
            try { await image.decode(); } catch { return 'figureUnavailable'; }
            if (!image.complete || image.currentSrc !== source ||
                image.naturalWidth !== sizes[index][0] || image.naturalHeight !== sizes[index][1]) return 'figureUnavailable';
        }
        return (\(layout))(images);
        """

    private static let layout = """
        (images) => {
            const width = \(Int(tile.width)), height = \(Int(tile.height));
            const stride = \(Int(paper.width)), pageLimit = \(pageLimit);
            const inset = \(inkInset), flowWidth = width - 2 * inset, flowHeight = height - 2 * inset;
            const style = document.createElement('style');
            style.textContent = `
                html,body { margin:0; padding:0 }
                body { margin:${inset}px 0 0 ${inset}px; width:${flowWidth}px; height:${flowHeight}px; line-height:1.375; hanging-punctuation:none;
                       column-count:1; column-width:${flowWidth}px; column-gap:${stride-flowWidth}px; column-fill:auto }
                /* Quartz embeds Unicode maps for TrueType subsets. Keep serif Latin and
                   prefer a Unicode-mapped system face for Japanese in exported PDFs. */
                body { font-family: "Times New Roman", "Arial Unicode MS", serif; font-synthesis: none }
                code,pre { font-family: Menlo, "Arial Unicode MS", monospace }
                h1,h2,h3,h4,h5,h6 { break-after:avoid-column }
                tr { break-inside:avoid-column }
                /* Trailing block spacing can create an empty overflow column. It
                   separates no content, so leave the paper inset as the end margin. */
                body > :last-child { margin-block-end:0 }
            `;
            if (images) {
                style.textContent += `
                    figure { display:flow-root; margin:0; break-inside:avoid; break-inside:avoid-column }
                    figure > img { display:block; width:auto; height:auto;
                                   max-width:${flowWidth}px; max-height:${flowHeight}px }
                `;
            }
            document.head.append(style);
            for (const image of images || []) {
                // A replaced element should be atomic, but require one actual fragment
                // for it and its wrapper rather than relying on WebKit's break hints.
                const figureRects = image.parentElement.getClientRects();
                const imageRects = image.getClientRects();
                if (figureRects.length !== 1 || imageRects.length !== 1) return 'figureBounds';
                const outer = figureRects[0], inner = imageRects[0];
                if (![outer, inner].every(rect => rect.width > 0 && rect.height > 0 &&
                    [rect.left, rect.right, rect.top, rect.bottom].every(Number.isFinite))) return 'figureBounds';
                // The walker below checks both against the paper inset. Containment
                // here ensures they are on the same page and the image is not clipped.
                if (inner.left < outer.left || inner.right > outer.right ||
                    inner.top < outer.top || inner.bottom > outer.bottom) return 'figureBounds';
                const scale = Math.min(1, flowWidth / image.naturalWidth, flowHeight / image.naturalHeight);
                // Allow subpixel rounding in the dimensions, never in the tile bounds.
                if (Math.abs(inner.width - image.naturalWidth * scale) > 1/32 ||
                    Math.abs(inner.height - image.naturalHeight * scale) > 1/32) return 'figureBounds';
            }
            // Outside list markers do not appear in text ranges or scrollWidth.
            if (Array.from(document.querySelectorAll('li[value]')).some(item => item.value < -99 || item.value > 999))
                return 'listMarker';
            const seen = new Set();
            let fragments = 0;
            function rejection(rects) {
                for (const rect of rects) {
                    if (++fragments > 32768) return 'fragmentLimit';
                    if (rect.width === 0 || rect.height === 0) continue;
                    const index = Math.floor(rect.left / stride);
                    if (![rect.left,rect.right,rect.top,rect.bottom].every(Number.isFinite)) return 'invalidGeometry';
                    if (index >= pageLimit) return 'pageLimit';
                    // Japanese line endings may extend into the flow inset. Require a
                    // remaining pixel on both sides of the captured tile for glyph ink.
                    if (index < 0 || rect.left < index * stride + 1 || rect.right > index * stride + width - 1)
                        return 'horizontalBounds';
                    if (rect.top < inset || rect.bottom > height - inset) return 'verticalBounds';
                    seen.add(index);
                }
                return null;
            }
            const range = document.createRange();
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
            while (walker.nextNode()) {
                const node = walker.currentNode;
                const text = node.nodeType === Node.TEXT_NODE;
                if (text) range.selectNodeContents(node);
                const rects = text ? range.getClientRects() : node.getClientRects();
                // A row too tall to fit its own page is unsupported. WebKit can
                // report multiple fragments even when the whole row fits on paper.
                if (node.localName === 'tr' && Array.from(rects).reduce((sum, rect) => sum + rect.height, 0) > flowHeight)
                    return 'tableRowHeight';
                const reason = rejection(rects);
                if (reason) {
                    const element = text ? node.parentElement : node;
                    if (element?.closest('pre, code')) {
                        if (reason === 'horizontalBounds') return 'codeHorizontalBounds';
                        if (reason === 'verticalBounds') return 'codeVerticalBounds';
                    }
                    return reason;
                }
            }
            const count = seen.size === 0 ? 1 : Math.max(...seen) + 1;
            if (seen.size !== 0 && seen.size !== count) return 'skippedPage';
            const root = document.documentElement;
            const tooWide = root.scrollWidth > (count-1) * stride + width;
            const tooTall = root.scrollHeight > height;
            if (tooWide) return tooTall ? 'documentScrollBothAxes' : 'documentScrollWidth';
            if (tooTall) return 'documentScrollHeight';
            return count;
        }
        """

    typealias Assembly = @MainActor ([Data]) async throws -> Data

    /// Request only measured pages, in order. The renderer owns WebKit's shared
    /// deadline and may have to ignore late native callbacks after cancellation.
    @MainActor
    static func captureAndAssemble(
        pageCount: Int,
        assemblePaper: Assembly = { try await assemble($0) },
        capture: @MainActor (Int) async throws -> Data
    ) async throws -> Data {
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
            let result = try await assemblePaper(tiles)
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
        try withPaperContext(output) { context in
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
    }

    @concurrent static func combineChapters(_ chapters: [Data]) async throws -> Data {
        guard MarkdownBookPreview.chapterCount.contains(chapters.count) else { throw MarkdownBookPreview.Failure.invalidSelection }
        let output = BoundedOutput(limit: SelectedTextCopyWriter.pdfByteLimit)
        var count = 0
        try withPaperContext(output) { context in
            for data in chapters {
                guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider),
                      (1...pageLimit).contains(pdf.numberOfPages) else { throw MarkdownPDFExportError.renderingFailed }
                for index in 1...pdf.numberOfPages {
                    try Task.checkCancellation()
                    guard !output.exceeded else { throw MarkdownPDFExportError.pdfTooLarge }
                    guard let page = pdf.page(at: index), page.getBoxRect(.mediaBox) == paper, page.rotationAngle == 0
                    else { throw MarkdownPDFExportError.renderingFailed }
                    context.beginPDFPage(nil)
                    context.drawPDFPage(page)
                    context.endPDFPage()
                    count += 1
                }
            }
        }
        try Task.checkCancellation()
        guard !output.exceeded else { throw MarkdownPDFExportError.pdfTooLarge }
        try MarkdownPDFExport.validateByteEnvelope(output.bytes)
        guard let provider = CGDataProvider(data: output.bytes as CFData),
              CGPDFDocument(provider)?.numberOfPages == count else { throw MarkdownPDFExportError.renderingFailed }
        return output.bytes
    }

    private static func withPaperContext(_ output: BoundedOutput, draw: (CGContext) throws -> Void) throws {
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
        try draw(context)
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
