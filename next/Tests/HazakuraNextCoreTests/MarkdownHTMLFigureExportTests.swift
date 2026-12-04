import CoreGraphics
import Foundation
import ImageIO
import HazakuraNextCore
import Testing
import UniformTypeIdentifiers

struct MarkdownHTMLFigureExportTests {
    @Test func onlyTheSelectedDuplicateBecomesASelfContainedPNG() async throws {
        let source = """
            # 見出し

            ![最初の参照](./document-secret.jpg)

            ![リモート](https://example.invalid/do-not-load.png)

            ![挿絵 &quot; onerror=&quot;表示 &amp; &#60;x&#62; &#39;](document-secret.jpg)

            <img src="https://example.invalid/raw.png" onerror="ignored">
            """
        let leaf = try imageLeaf()
        let image = try makeImage(width: 1_600, height: 1)
        let html = try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 3, leaf: leaf, image: image)
        let pdfHTML = try await MarkdownHTMLExport.renderForPDFIncludingFigure(source: source, blockIndex: 3, leaf: leaf, image: image)

        #expect(pdfHTML == html)
        #expect(html.contains("default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"))
        #expect(html.contains("<h1>見出し</h1>\n<p>［画像：最初の参照］</p>\n<p>［画像：リモート］</p>\n<figure>"))
        #expect(html.contains(#"alt="挿絵 &quot; onerror=&quot;表示 &amp; &lt;x&gt; &#39;""#))
        #expect(html.contains("<p>HTMLの表示には対応していません。</p>"))
        #expect(html.components(separatedBy: "<img ").count == 2)
        for absent in ["document-secret.jpg", "example.invalid", #"onerror=""#, "<x>"] {
            #expect(html.contains(absent) == false)
        }
        let png = try embeddedPNG(in: html)
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        let pngSource = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        #expect(CGImageSourceGetType(pngSource) as String? == UTType.png.identifier)
        #expect(CGImageSourceGetCount(pngSource) == 1)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(pngSource, 0, nil))
        #expect(decoded.width == 1_600)
        #expect(decoded.height == 1)
        let repeated = try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 3, leaf: leaf, image: image)
        #expect(try embeddedPNG(in: repeated) == png)
    }

    @Test func aMatchingLeafAtAnotherIndexIsNotASubstitute() async throws {
        let source = "本文\n\n![](./document-secret.jpg)\n\n![別画像](./other.png)"
        let leaf = try imageLeaf()
        let image = try makeImage()
        for index in [-1, 0, 2, 3, Int.max] {
            await #expect(throws: MarkdownHTMLExport.ExportError.figureMismatch) {
                try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: index, leaf: leaf, image: image)
            }
            await #expect(throws: MarkdownHTMLExport.ExportError.figureMismatch) {
                try await MarkdownHTMLExport.renderForPDFIncludingFigure(source: source, blockIndex: index, leaf: leaf, image: image)
            }
        }
        let html = try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 1, leaf: leaf, image: image)
        #expect(html.contains(#"alt="""#))
    }

    @Test(arguments: [
        "![図](https://example.invalid/document-secret.jpg)",
        "![図](./assets/document-secret.jpg)",
        "![図](./document-secret.jpg?name=other)",
        "前 ![図](./document-secret.jpg)",
        "![図](./document-secret.jpg) 後",
        "> ![図](./document-secret.jpg)",
        "`![図](./document-secret.jpg)`",
        "[![図](./document-secret.jpg)](https://example.invalid)",
        "<img src=\"./document-secret.jpg\">",
    ])
    func onlyTheWorkspaceStandaloneImageGrammarIsEligible(source: String) async throws {
        let leaf = try imageLeaf()
        let image = try makeImage()
        await #expect(throws: MarkdownHTMLExport.ExportError.figureMismatch) {
            try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
        }
        await #expect(throws: MarkdownHTMLExport.ExportError.figureMismatch) {
            try await MarkdownHTMLExport.renderForPDFIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
        }
    }

    @Test func ordinaryHTMLPDFAndXHTMLRemainImageFree() async throws {
        let source = "![挿絵](./document-secret.jpg)"
        let html = try await MarkdownHTMLExport.render(source: source)
        let pdfHTML = try await MarkdownHTMLExport.renderForPDF(source: source)
        let blocks = try await MarkdownHTMLExport.projectedBlocksForSingleEPUB(source: source)
        let xhtml = try MarkdownHTMLExport.renderXHTMLFragment(blocks[...])

        #expect(html == pdfHTML)
        #expect(xhtml == "<p>［画像：挿絵］</p>\n")
        for output in [html, pdfHTML, xhtml] {
            #expect(output.contains("<p>［画像：挿絵］</p>"))
            for absent in ["img-src", "<img", "data:", "document-secret.jpg"] {
                #expect(output.contains(absent) == false)
            }
        }
    }

    @Test func checksInputBytesBeforeEncoding() async throws {
        let reference = "![](./document-secret.jpg)\n\n"
        let limit = 1_024 * 1_024
        let source = reference + String(repeating: "a", count: limit - reference.utf8.count)
        let leaf = try imageLeaf()
        let image = try makeImage()
        let html = try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
        #expect(html.contains("<figure>"))
        await #expect(throws: MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)) {
            try await MarkdownHTMLExport.renderIncludingFigure(source: source + "a", blockIndex: 0, leaf: leaf, image: image)
        }
    }

    @Test func pdfFigureHonorsTheManuscriptInputLimit() async throws {
        let reference = "![](./document-secret.jpg)\n\n"
        let ending = "\n\n最終段落"
        let limit = 1_024 * 1_024
        let paddingBytes = limit - reference.utf8.count - ending.utf8.count
        let source = reference + String(repeating: "桜", count: paddingBytes / 3)
            + String(repeating: "a", count: paddingBytes % 3) + ending
        let leaf = try imageLeaf()
        let image = try makeImage()

        try #require(source.utf8.count == limit)
        let pdfHTML = try await MarkdownHTMLExport.renderForPDFIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
        #expect(pdfHTML.contains("<figure>"))
        #expect(pdfHTML.hasSuffix("<p>最終段落</p>\n</body>\n</html>\n"))

        let overLimit = source + "!"
        await #expect(throws: MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)) {
            try await MarkdownHTMLExport.renderForPDFIncludingFigure(source: overLimit, blockIndex: 0, leaf: leaf, image: image)
        }
        let html = try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
        #expect(html.contains("<figure>"))
    }

    @Test func rejectsDimensionsOrPNGBytesBeyondTheirOwnLimits() async throws {
        let source = "![](./document-secret.jpg)"
        let leaf = try imageLeaf()
        let tooWide = try makeImage(width: 1_601, height: 1)
        let oversizedPNG = try makeImage(width: 1_500, height: 1_500, noise: true)
        for image in [tooWide, oversizedPNG] {
            await #expect(throws: MarkdownHTMLExport.ExportError.figureUnavailable) {
                try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
            }
            await #expect(throws: MarkdownHTMLExport.ExportError.figureUnavailable) {
                try await MarkdownHTMLExport.renderForPDFIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
            }
        }
    }

    @Test func base64AndEscapedTextFitInTheIllustratedDocumentBudget() async throws {
        let reference = "![](./document-secret.jpg)"
        let source = reference + "\n\n`" + String(repeating: "\"", count: 195_000) + "`"
        let leaf = try imageLeaf()
        let image = try makeImage(width: 512, height: 512, noise: true)
        let plain = try await MarkdownHTMLExport.render(source: source)
        let figure = try await MarkdownHTMLExport.renderIncludingFigure(source: reference, blockIndex: 0, leaf: leaf, image: image)
        #expect(plain.utf8.count < 2 * 1_024 * 1_024)
        #expect(try embeddedPNG(in: figure).count <= 1_024 * 1_024)
        let combined = try await MarkdownHTMLExport.renderIncludingFigure(source: source, blockIndex: 0, leaf: leaf, image: image)
        #expect(try embeddedPNG(in: combined) == embeddedPNG(in: figure))
        #expect(combined.contains("&quot;"))
    }

    private func imageLeaf() throws -> LocalMarkdownImageReference.Leaf {
        let destination = try #require(URL(string: "./document-secret.jpg"))
        return try #require(LocalMarkdownImageReference.parse(destination))
    }

    private func embeddedPNG(in html: String) throws -> Data {
        let prefix = try #require(html.range(of: #"src="data:image/png;base64,"#))
        let end = try #require(html[prefix.upperBound...].firstIndex(of: "\""))
        return try #require(Data(base64Encoded: String(html[prefix.upperBound..<end])))
    }

    private func makeImage(width: Int = 1, height: Int = 1, noise: Bool = false) throws -> CGImage {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        if noise {
            // Reproducible, incompressible RGB in an opaque sRGB raster.
            var value: UInt32 = 0x5a31_f6e5
            for offset in stride(from: 0, to: pixels.count, by: 4) {
                value ^= value << 13
                value ^= value >> 17
                value ^= value << 5
                pixels[offset] = UInt8(truncatingIfNeeded: value)
                pixels[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
                pixels[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
                pixels[offset + 3] = 255
            }
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}
