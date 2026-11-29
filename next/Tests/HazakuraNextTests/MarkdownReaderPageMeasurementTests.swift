import AppKit
@testable import HazakuraNext
import HazakuraNextCore
import SwiftUI
import Testing

@MainActor
struct MarkdownReaderPageMeasurementTests {
    @Test func sharedReaderRowsReflowAndKeepTheirBlockAnchors() async throws {
        let source = """
            # 桜

            \(String(repeating: "日本語の本文は読書幅に合わせて自然に折り返します。", count: 24))

            | 見出し | 値 |
            | --- | --- |
            | 桜 | 春 |

            ~~~
            \(Array(repeating: "let value = 1", count: 40).joined(separator: "\n"))
            ~~~

            ## 末尾

            読書位置の目印
            """
        let rendered = try await MarkdownPreview.render(source)
        guard case .rendered(let blocks) = rendered else {
            Issue.record("Expected rendered blocks, got \(rendered)")
            return
        }
        let outline = MarkdownPreviewOutline(blocks: blocks)
        let heading = try #require(outline.entries.first?.id)
        let paragraph = heading + 1
        try #require(blocks.indices.contains(paragraph) && blocks[paragraph].kind == .paragraph)
        let code = try #require(blocks.firstIndex { $0.kind == .codeBlock })
        let table = try #require(blocks.firstIndex { $0.kind == .table })
        let anchor = try #require(blocks.indices.last)
        try #require(blocks[heading].headingLocation != nil)
        _ = NSApplication.shared

        let narrow = try heights(of: blocks, width: 220)
        let wide = try heights(of: blocks, width: 640)
        #expect(narrow[paragraph] > wide[paragraph])
        let headingWithoutAction = height(of: MarkdownPreviewBlockView(block: blocks[heading]), width: 640)
        #expect(wide[heading] > headingWithoutAction.rounded(.up))
        #expect(wide[table] > 0)

        let pageHeight: CGFloat = 320
        let narrowPages = try MarkdownReaderPages(heights: narrow[...], pageHeight: pageHeight, spacing: 12)
        let widePages = try MarkdownReaderPages(heights: wide[...], pageHeight: pageHeight, spacing: 12)
        for layout in [narrowPages, widePages] {
            #expect(layout.pages.flatMap(\.range) == Array(blocks.indices))
            let codePage = try #require(layout.pageIndex(containing: code))
            #expect(layout.pages[codePage].range == code..<(code + 1))
            #expect(layout.pages[codePage].requiresScrolling)
            let anchorPage = try #require(layout.pageIndex(containing: anchor))
            #expect(layout.pages[anchorPage].range.contains(anchor))
        }
        // When the caller shows only a chapter, measurements must still use global indices.
        let chapters = MarkdownReaderChapters(blocks: blocks, outline: outline)
        let lastChapter = try #require(chapters.chapters.last)
        try #require(lastChapter.range.lowerBound > 0)
        let chapterPages = try MarkdownReaderPages(heights: wide[lastChapter.range], pageHeight: pageHeight, spacing: 12)
        #expect(chapterPages.pages.flatMap(\.range) == Array(lastChapter.range))
        #expect(chapterPages.pageIndex(containing: heading) == nil)
    }

    private func heights(of blocks: [MarkdownPreview.Block], width: CGFloat) throws -> [CGFloat] {
        try blocks.map { block in
            let measured = height(of: MarkdownReaderBlockRow(block: block, isSearchResult: false, reveal: { _ in }), width: width)
            try #require(measured.isFinite && measured > 0)
            return measured.rounded(.up)
        }
    }

    private func height(of content: some View, width: CGFloat) -> CGFloat {
        // This is a layout probe, not an opened window or an interaction test.
        let host = NSHostingController(rootView: content.fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading))
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
}
