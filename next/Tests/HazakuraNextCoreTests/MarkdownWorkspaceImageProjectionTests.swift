import Foundation
import HazakuraNextCore
import Testing

struct MarkdownWorkspaceImageProjectionTests {
    @Test func generatedSiblingReferenceAddsMetadataWithoutChangingFallbackText() async throws {
        let reference = try LocalMarkdownImageReference.make(
            image: URL(filePath: "/synthetic/挿絵 (%)#].png"), manuscript: URL(filePath: "/synthetic/原稿.md")
        )
        let destination = try #require(URL(string: "./%E6%8C%BF%E7%B5%B5%20%28%25%29%23%5D.png"))
        let expectedLeaf = try #require(LocalMarkdownImageReference.parse(destination))
        let source = "前\n\n\(reference)\n\n後\n\n![挿絵](\(destination.relativeString))"
        let blocks = try await renderedBlocks(MarkdownPreview.renderForWorkspacePreview(source))

        #expect(blocks.map(\.kind) == [.paragraph, .paragraph, .paragraph, .paragraph])
        #expect(blocks.map { $0.runs.map(\.text) } == [["前"], ["［画像］"], ["後"], ["［画像：挿絵］"]])
        #expect(blocks.flatMap(\.runs).map(\.siblingImage) == [nil, expectedLeaf, nil, expectedLeaf])
    }

    @Test func readerOptInMatchesWorkspaceMetadataAndPreservesReadingPositions() async throws {
        let source = "# 一章 🌸\r\n\r\n![挿絵](./%E6%8C%BF%E7%B5%B5.png)\r\n\r\n本文\r\n\r\n## 二章\r\n\r\n![](./cover.jpg)"
        let standard = try await renderedBlocks(MarkdownPreview.renderForReader(source))
        let workspace = try await renderedBlocks(MarkdownPreview.renderForWorkspacePreview(source))
        let reader = try await renderedBlocks(MarkdownPreview.renderForReader(source, includesSiblingImages: true))
        let withoutAnchors = try await renderedBlocks(MarkdownPreview.renderForReader(
            source, includesReadingAnchors: false, includesSiblingImages: true
        ))

        #expect(withoutAnchors == workspace)
        #expect(reader.map(\.kind) == standard.map(\.kind))
        #expect(reader.map(\.headingLocation) == standard.map(\.headingLocation))
        #expect(reader.map { $0.runs.map(\.text) } == standard.map { $0.runs.map(\.text) })
        let imageBlocks = reader.indices.filter { index in reader[index].runs.contains { $0.siblingImage != nil } }
        #expect(imageBlocks == [1, 4])
        #expect(reader.map { $0.runs.map(\.siblingImage) } == workspace.map { $0.runs.map(\.siblingImage) })
        #expect(standard.flatMap(\.runs).allSatisfy { $0.siblingImage == nil })
        for index in [0, 3] {
            let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: index, in: standard))
            #expect(MarkdownReadingAnchor.capture(blockIndex: index, in: reader) == anchor)
            #expect(anchor.resolve(in: reader) == index)
        }
    }

    @Test(arguments: [
        "https://example.invalid/image.png", "//example.invalid/image.png", "file:///synthetic/image.jpg",
        "/synthetic/image.png", "../image.png", "./assets/image.png",
    ])
    func nonSiblingImagesKeepOnlyTheirAltFallback(destination: String) async throws {
        let source = "![挿絵](\(destination))"
        let blocks = try await renderedBlocks(MarkdownPreview.renderForWorkspacePreview(source))
        let reader = try await renderedBlocks(MarkdownPreview.renderForReader(source, includesSiblingImages: true))

        #expect(blocks.flatMap(\.runs).map(\.text) == ["［画像：挿絵］"])
        #expect(blocks.flatMap(\.runs).allSatisfy { $0.siblingImage == nil })
        #expect(reader == blocks)
    }

    @Test(arguments: [
        "`![挿絵](./image.png)`",
        "```text\n![挿絵](./image.png)\n```",
        "[挿絵](./image.png)",
        "[![挿絵](./image.png)](https://example.invalid)",
        "前 ![挿絵](./image.png)",
        "![挿絵](./image.png) 後",
        "# ![挿絵](./image.png)",
        "> ![挿絵](./image.png)",
        "- ![挿絵](./image.png)",
        "| ![挿絵](./image.png) |\n| --- |",
    ])
    func otherMarkdownContextsKeepTheDefaultProjection(source: String) async throws {
        let workspace = try await renderedBlocks(MarkdownPreview.renderForWorkspacePreview(source))
        let standard = try await renderedBlocks(MarkdownPreview.render(source))
        let reader = try await renderedBlocks(MarkdownPreview.renderForReader(
            source, includesReadingAnchors: false, includesSiblingImages: true
        ))

        #expect(workspace == standard)
        #expect(reader == standard)
    }

    @Test(arguments: ["<img src=\"./image.png\">", "前 <img src=\"./image.png\"> 後"])
    func htmlImageUsesThePaneImagePolicyOnly(_ source: String) async throws {
        let pane = try await renderedBlocks(MarkdownPreview.renderForWorkspacePreview(source))
        let reader = try await renderedBlocks(MarkdownPreview.renderForReader(source, includesSiblingImages: true))
        let exported = try await renderedBlocks(MarkdownPreview.renderForExport(source, includesSiblingImages: true))
        let fragment = try #require(pane.first?.paneHTML)
        let destination = try #require(URL(string: "./image.png"))
        #expect(fragment.parts.contains(.imageSource(destination)))
        #expect(pane.flatMap(\.runs).allSatisfy { $0.siblingImage == nil })
        #expect(reader == exported)
        #expect(reader.allSatisfy { $0.paneHTML == nil })
    }

    @Test func standardReaderAndExportProjectionsKeepImageReferencesInert() async throws {
        let source = "![挿絵](./image.png)"
        let blocks = try await renderedBlocks(MarkdownPreview.render(source))
        let reader = try await renderedBlocks(MarkdownPreview.renderForReader(source))
        let epub = try await MarkdownHTMLExport.projectedBlocksForSingleEPUB(source: source)
        let html = try await MarkdownHTMLExport.render(source: source)
        let pdfHTML = try await MarkdownHTMLExport.renderForPDF(source: source)

        #expect(blocks.flatMap(\.runs).map(\.text) == ["［画像：挿絵］"])
        #expect(blocks.flatMap(\.runs).allSatisfy { $0.siblingImage == nil })
        #expect(reader == blocks)
        #expect(epub == blocks)
        #expect(html.contains("<p>［画像：挿絵］</p>"))
        #expect(html.contains("./image.png") == false)
        #expect(pdfHTML == html)
    }

    @Test func workspaceProjectionUsesTheStandardInputBudget() async throws {
        let oversized = String(repeating: "a", count: MarkdownPreview.standardInputByteLimit + 1)
        #expect(try await MarkdownPreview.renderForWorkspacePreview(oversized) == .unavailable(.inputTooLarge))
    }

    private func renderedBlocks(
        _ result: MarkdownPreview.Result, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [MarkdownPreview.Block] {
        let blocks: [MarkdownPreview.Block]?
        if case .rendered(let rendered) = result { blocks = rendered } else { blocks = nil }
        return try #require(blocks, "Expected a Markdown projection, got \(result)", sourceLocation: sourceLocation)
    }
}
