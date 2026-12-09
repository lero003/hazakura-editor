import AppKit
@testable import HazakuraNext
import HazakuraNextCore
import SwiftUI
import Testing

@MainActor
struct MarkdownReaderPageMeasurementTests {
    @Test func longTableHasItsOwnScrollablePageBetweenTheSurroundingBlocks() async throws {
        let source = "前\n\n|左|右|\n|---|---|\n" + String(repeating: "|値|値|\n", count: 999)
            + "|最後|一<br>二|\n\n後"
        guard case let .rendered(blocks) = try await MarkdownPreview.renderForReader(source) else {
            Issue.record("Expected rendered blocks"); return
        }
        try #require(blocks.map(\.kind) == [.paragraph, .table, .paragraph])
        let key = try #require(MarkdownReaderPagePane.LayoutKey(viewport: CGSize(width: 400, height: 600),
            scrollerGutter: 16, environment: EnvironmentValues()))
        let measurement = try await MarkdownReaderPagePane.measure(blocks, at: key)
        let page = try #require(measurement.pages.pageIndex(containing: 1))
        #expect(measurement.pages.pages[page].range == 1..<2)
        #expect(measurement.pages.pages[page].requiresScrolling)
    }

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
        let headingWithoutAction = height(of: MarkdownPreviewBlockView(block: blocks[heading], language: .japanese), width: 640)
        #expect(wide[heading] >= headingWithoutAction.rounded(.up))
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

    @Test func largerReaderTextRemeasuresRowsAndKeepsBlockAnchor() async throws {
        let source = """
            # 桜の季節

            \(String(repeating: "日本語の本文は読書幅に合わせて折り返します。", count: 5))

            ~~~swift
            // 桜が咲く季節
            let season = "春"
            print(season)
            ~~~

            | 季節 | 花 |
            | --- | --- |
            | 春 | 桜 |
            | 夏 | 朝顔 |
            """
        let rendered = try await MarkdownPreview.render(source)
        guard case .rendered(let blocks) = rendered else {
            Issue.record("Expected rendered blocks, got \(rendered)")
            return
        }
        try #require(blocks.map(\.kind) == [.heading(level: 1), .paragraph, .codeBlock, .table])
        let anchor = try #require(blocks.firstIndex { $0.kind == .codeBlock })
        _ = NSApplication.shared

        let viewport = CGSize(width: 400, height: 180)
        let environment = EnvironmentValues()
        let standardKey = try #require(MarkdownReaderPagePane.LayoutKey(
            viewport: viewport, scrollerGutter: 16, environment: environment,
            includesSourceReveal: false, textSize: .standard
        ))
        let largeKey = try #require(MarkdownReaderPagePane.LayoutKey(
            viewport: viewport, scrollerGutter: 16, environment: environment,
            includesSourceReveal: false, textSize: .large
        ))
        #expect(standardKey != largeKey)

        let standard = try await MarkdownReaderPagePane.measure(blocks, at: standardKey)
        let reused = try standard.reflow(at: largeKey)
        #expect(reused == nil)
        let large = try await MarkdownReaderPagePane.measure(blocks, at: largeKey)

        for measurement in [standard, large] {
            try #require(measurement.rowHeights.count == blocks.count)
            #expect(measurement.pages.pages.flatMap(\.range) == Array(blocks.indices))
            let page = try #require(measurement.pages.pageIndex(containing: anchor))
            #expect(measurement.pages.pages[page].range.contains(anchor))
        }
        for index in blocks.indices {
            #expect(large.rowHeights[index] > standard.rowHeights[index], "Expected a taller \(blocks[index].kind) row")
        }
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func annotationsTranslateOnlyLabelsAndKeepVerbatimPayload(_ language: WorkspaceMenuLanguage) {
        let annotations = MarkdownPreviewAnnotations(language: language)
        let code = "let name = \"か\u{3099}\"\r\n"
        let codeLabel = annotations.codeBlock(code)
        #expect(codeLabel.utf8.suffix(code.utf8.count).elementsEqual(code.utf8))
        switch language {
        case .japanese:
            #expect(annotations.unsupported(.html) == "HTMLの表示には対応していません。")
            #expect(annotations.emptyCell == "空欄")
            #expect(annotations.listItem("7.") == "リスト項目：7.")
            #expect(codeLabel.hasPrefix("コードブロック："))
        case .english:
            #expect(annotations.unsupported(.html) == "HTML is not displayed.")
            #expect(annotations.emptyCell == "Empty cell")
            #expect(annotations.listItem("7.") == "List item: 7.")
            #expect(codeLabel.hasPrefix("Code block: "))
        case .kana:
            #expect(annotations.unsupported(.html) == "HTMLはひょうじしません。")
            #expect(annotations.emptyCell == "くうらん")
            #expect(annotations.listItem("7.") == "りすとこうもく：7.")
            #expect(codeLabel.hasPrefix("こーどぶろっく："))
        }
    }

    @Test func realisticManuscriptPaginatesQuicklyAndMatchesRowProportions() async throws {
        let section = """
            ## 春の記録

            朝の川辺を歩くと、風が草の葉を揺らしていました。
            橋の向こうから通学の足音が聞こえます。

            > **朝の風**を感じ、*水音*を聞く。

            - ひとつ目の覚書
            - ふたつ目の覚書

            ```swift
            let count = 3
            print("桜")
            ```

            | 項目 | 状態 |
            | --- | --- |
            | 風 | 穏やか |
            | 花 | 五分咲き |

            """
        let source = "# 長編テスト\n\n" + String(repeating: section, count: 42)
        guard case let .rendered(blocks) = try await MarkdownPreview.renderForReader(source, preservesSoftBreaks: true) else {
            Issue.record("Expected rendered blocks")
            return
        }
        try #require(blocks.count >= 250)
        _ = NSApplication.shared

        let key = try #require(MarkdownReaderPagePane.LayoutKey(
            viewport: CGSize(width: 620, height: 680),
            scrollerGutter: 16,
            environment: EnvironmentValues()
        ))

        let clock = ContinuousClock()
        let start = clock.now
        _ = try await MarkdownReaderPagePane.measure(Array(blocks.prefix(64)), at: key)
        let prefixElapsed = start.duration(to: clock.now)
        #expect(prefixElapsed < .seconds(1))

        let measurement = try await MarkdownReaderPagePane.measure(blocks, at: key)

        #expect(measurement.rowHeights.count == blocks.count)
        #expect(measurement.pages.pages.count > 1)
        #expect(measurement.pages.pages.flatMap(\.range) == Array(blocks.indices))

        // Verify sample blocks remain closely proportional to actual SwiftUI row layout.
        let sampleKinds: [MarkdownPreview.Block.Kind] = [.heading(level: 2), .paragraph, .codeBlock, .table]
        for kind in sampleKinds {
            if let index = blocks.firstIndex(where: { $0.kind == kind }) {
                let hostingHeight = height(
                    of: MarkdownReaderBlockRow(block: blocks[index], isSearchResult: false, reveal: { _ in },
                                               availableWidth: key.rowWidth),
                    width: key.rowWidth
                )
                let measured = measurement.rowHeights[index]
                let ratio = measured / max(1, hostingHeight)
                #expect(ratio >= 0.6 && ratio <= 1.6, "Kind \(kind) ratio out of bounds: \(ratio)")
            }
        }
    }

    @Test func wideComparisonTablePaginatesWithReadableColumnWidthsInsteadOfOneCharColumns() async throws {
        let headers = (1...10).map { "項目\($0)" }
        let alignments = Array(repeating: ":---", count: 10)
        let row = (1...10).map { "比較条件の値\($0)" }
        let source = """
        # 比較ページ

        | \(headers.joined(separator: " | ")) |
        | \(alignments.joined(separator: " | ")) |
        | \(row.joined(separator: " | ")) |
        | \(row.joined(separator: " | ")) |

        結びの段落
        """
        guard case let .rendered(blocks) = try await MarkdownPreview.renderForReader(source) else {
            Issue.record("Expected rendered blocks")
            return
        }
        let tableIndex = try #require(blocks.firstIndex { $0.kind == .table })
        _ = NSApplication.shared
        let key = try #require(MarkdownReaderPagePane.LayoutKey(
            viewport: CGSize(width: 680, height: 640),
            scrollerGutter: 16,
            environment: EnvironmentValues()
        ))
        let measurement = try await MarkdownReaderPagePane.measure(blocks, at: key)
        let hostingHeight = height(
            of: MarkdownReaderBlockRow(block: blocks[tableIndex], isSearchResult: false, reveal: nil,
                                       availableWidth: key.rowWidth),
            width: key.rowWidth
        )
        // With horizontal table scroll & minimum readable column widths, the 3-row table stays compact (< 260pt).
        #expect(measurement.rowHeights[tableIndex] < 260)
        let ratio = measurement.rowHeights[tableIndex] / max(1, hostingHeight)
        #expect(ratio >= 0.7 && ratio <= 1.4, "Wide table ratio out of bounds: \(ratio)")
        #expect(measurement.pages.pages.flatMap(\.range) == Array(blocks.indices))
    }

    @Test func emptyManuscriptKeepsSharedHeaderCloseControlInsteadOfUnifiedReadingBar() async throws {
        for source in ["", "   \n\n\t  "] {
            guard case let .rendered(blocks) = try await MarkdownPreview.renderForReader(source) else {
                Issue.record("Expected empty rendered blocks")
                return
            }
            #expect(blocks.isEmpty)
            #expect(MarkdownPreviewView.showsUnifiedReadingBar(forRenderedBlocks: blocks) == false)
        }
        guard case let .rendered(nonEmpty) = try await MarkdownPreview.renderForReader("# 見出し\n\n本文") else {
            Issue.record("Expected rendered blocks")
            return
        }
        #expect(MarkdownPreviewView.showsUnifiedReadingBar(forRenderedBlocks: nonEmpty))
    }

    @Test func wideTallTableInReaderEnablesHorizontalPageScrolling() async throws {
        let cols = 32
        let header = "| " + (1...cols).map { "列\($0)" }.joined(separator: " | ") + " |"
        let separator = "| " + Array(repeating: "---", count: cols).joined(separator: " | ") + " |"
        let dataRow = "| " + (1...cols).map { "値\($0)" }.joined(separator: " | ") + " |"
        let source = "冒頭段落\n\n" + header + "\n" + separator + "\n"
            + String(repeating: dataRow + "\n", count: 65) + "\n末尾段落"
        guard case let .rendered(blocks) = try await MarkdownPreview.renderForReader(source) else {
            Issue.record("Expected rendered blocks")
            return
        }
        try #require(blocks.map(\.kind) == [.paragraph, .table, .paragraph])
        let table = try #require(blocks[1].table)
        #expect(table.rows.count == 66)
        #expect(MarkdownReaderPagePane.requiresHorizontalPageScroll(blocks[0]) == false)
        #expect(MarkdownReaderPagePane.requiresHorizontalPageScroll(blocks[1]) == true)
        #expect(MarkdownReaderPagePane.scrollAxes(for: blocks, in: 0..<1) == .vertical)
        #expect(MarkdownReaderPagePane.scrollAxes(for: blocks, in: 1..<2) == [.horizontal, .vertical])

        let preferred = MarkdownTableColumnMeasurement.measureWidths(for: table, points: 13)
        let layout = MarkdownTableColumnLayout.resolve(preferredWidths: preferred, points: 13, viewport: 620)
        #expect(layout.overflowsViewport)
        #expect(layout.totalWidth > 620)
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
