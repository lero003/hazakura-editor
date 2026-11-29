import AppKit
@testable import HazakuraNext
import HazakuraNextCore
import SwiftUI
import Testing

@MainActor
struct MarkdownReaderPagePaneTests {
    @Test func productionMeasurementReflowsWithoutLosingBlocks() async throws {
        let source = """
            # 桜

            \(String(repeating: "日本語の本文を幅に合わせて折り返します。", count: 32))

            | 見出し | 値 |
            | --- | --- |
            | 桜 | 春 |

            ~~~
            \(Array(repeating: "let value = 1", count: 45).joined(separator: "\n"))
            ~~~

            ## 末尾

            読書位置の目印
            """
        let blocks = try await render(source)
        let paragraph = try #require(blocks.firstIndex { $0.kind == .paragraph })
        let code = try #require(blocks.firstIndex { $0.kind == .codeBlock })
        let anchor = try #require(blocks.indices.last)
        _ = NSApplication.shared

        let narrow = try await MarkdownReaderPagePane.measure(blocks, at: layout(width: 245))
        let wide = try await MarkdownReaderPagePane.measure(blocks, at: layout(width: 645))
        #expect(narrow.rowHeights[paragraph] > wide.rowHeights[paragraph])
        for result in [narrow, wide] {
            #expect(result.pages.pages.flatMap(\.range) == Array(blocks.indices))
            let codeIndex = try #require(result.pages.pageIndex(containing: code))
            #expect(result.pages.pages[codeIndex].range == code..<(code + 1))
            #expect(result.pages.pages[codeIndex].requiresScrolling)
            let anchorIndex = try #require(result.pages.pageIndex(containing: anchor))
            #expect(result.pages.pages[anchorIndex].range.contains(anchor))
        }

        // Pick a page height from the actual fonts: heading and paragraph just fit together at the wide width.
        try #require(paragraph == 1 && blocks[0].kind == .heading(level: 1))
        let viewportHeight = wide.rowHeights[0] + wide.rowHeights[paragraph]
            + MarkdownReaderPagePane.LayoutKey.spacing + 2 * MarkdownReaderPagePane.LayoutKey.padding
        let firstTwoBlocks = Array(blocks.prefix(2))
        let widePair = try await MarkdownReaderPagePane.measure(firstTwoBlocks, at: layout(width: 645, height: viewportHeight))
        let narrowPair = try await MarkdownReaderPagePane.measure(firstTwoBlocks, at: layout(width: 245, height: viewportHeight))
        let wideAnchor = try #require(widePair.pages.pageIndex(containing: paragraph))
        let narrowAnchor = try #require(narrowPair.pages.pageIndex(containing: paragraph))
        #expect(widePair.pages.pages[wideAnchor].range == 0..<2)
        #expect(narrowPair.pages.pages[narrowAnchor].range == 1..<2)
    }

    @Test func viewportExcludesPaddingAndScrollbarSpace() throws {
        let key = try layout(width: 245.75)
        #expect(key.rowWidth == 205)
        #expect(key.pageHeight == 320)
        #expect(MarkdownReaderPagePane.LayoutKey(
            viewport: CGSize(width: 40, height: 344), scrollerGutter: 16, environment: EnvironmentValues()
        ) == nil)
    }

    @Test func heightOnlyReflowReusesRowsButWidthOrStyleChangeDoesNot() async throws {
        let blocks = try await render("最初の段落\n\n次の段落")
        let original = try layout(width: 445)
        _ = NSApplication.shared
        let measured = try await MarkdownReaderPagePane.measure(blocks, at: original)
        try #require(measured.rowHeights.count == 2)
        let combinedHeight = measured.rowHeights.reduce(0, +) + MarkdownReaderPagePane.LayoutKey.spacing
        let viewportHeight = combinedHeight + 2 * MarkdownReaderPagePane.LayoutKey.padding
        let fitting = try layout(width: 445, height: viewportHeight)
        let shorter = try layout(width: 445, height: viewportHeight - 1)
        let fittingResult = try measured.reflow(at: fitting)
        let shorterResult = try measured.reflow(at: shorter)
        let fits = try #require(fittingResult)
        let splits = try #require(shorterResult)
        #expect(fits.pages.pages.map(\.range) == [0..<2])
        #expect(splits.pages.pages.map(\.range) == [0..<1, 1..<2])
        #expect(splits.rowHeights == measured.rowHeights)

        let narrower = try measured.reflow(at: layout(width: 444))
        var changedEnvironment = EnvironmentValues()
        changedEnvironment.font = .title
        let changedStyle = try measured.reflow(at: layout(width: 445, environment: changedEnvironment))
        #expect(narrower == nil)
        #expect(changedStyle == nil)
    }

    @Test func bookHeadingIsMeasuredWithoutAnEditorAction() async throws {
        let blocks = try await render("# 見出し\n\n本文")
        try #require(blocks.count == 2 && blocks.first?.headingLocation != nil)
        _ = NSApplication.shared
        let size = CGSize(width: 445, height: 345)
        let singleKey = try layout(width: size.width, height: size.height)
        let bookKey = try #require(MarkdownReaderPagePane.LayoutKey(
            viewport: size, scrollerGutter: 16, environment: EnvironmentValues(), includesSourceReveal: false
        ))
        let single = try await MarkdownReaderPagePane.measure(blocks, at: singleKey)
        let book = try await MarkdownReaderPagePane.measure(blocks, at: bookKey)
        #expect(book.rowHeights[0] < single.rowHeights[0])
        #expect(book.rowHeights[1] == single.rowHeights[1])
        let reused = try single.reflow(at: bookKey)
        #expect(reused == nil)
    }

    @Test func noMeasurementIsReturnedAfterReaderBecomesStale() async throws {
        let blocks = try await render("本文")
        let key = try layout(width: 645)
        _ = NSApplication.shared
        let lifetime = ReaderLifetime()
        await #expect(throws: CancellationError.self) {
            try await MarkdownReaderPagePane.measure(blocks, at: key) { lifetime.check() }
        }
    }

    @MainActor private final class ReaderLifetime {
        private var firstCheck = true

        func check() -> Bool {
            defer { firstCheck = false }
            return firstCheck
        }
    }

    private func layout(width: CGFloat, height: CGFloat = 344.75,
                        environment: EnvironmentValues = EnvironmentValues()) throws -> MarkdownReaderPagePane.LayoutKey {
        try #require(MarkdownReaderPagePane.LayoutKey(
            viewport: CGSize(width: width, height: height), scrollerGutter: 16, environment: environment
        ))
    }

    private func render(_ source: String) async throws -> [MarkdownPreview.Block] {
        let result = try await MarkdownPreview.render(source)
        switch result {
        case .rendered(let blocks): return blocks
        case .unavailable(let limit): throw TestError.unavailable(limit)
        }
    }

    private enum TestError: Error {
        case unavailable(MarkdownPreview.Limit)
    }
}
