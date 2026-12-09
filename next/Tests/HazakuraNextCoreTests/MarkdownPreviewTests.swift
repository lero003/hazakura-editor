import Foundation
import HazakuraNextCore
import Testing

struct MarkdownPreviewTests {
    @Test func rendersHeadingsParagraphsAndInlineStyles() async throws {
        let blocks = try await render("# 見出し\n\n本文の *強調*、**太字**、`コード`、~~削除~~。\n\n### 小見出し")

        #expect(blocks.map(\.kind) == [.heading(level: 1), .paragraph, .heading(level: 3)])
        #expect(blocks.map(text) == ["見出し", "本文の 強調、太字、コード、削除。", "小見出し"])
        #expect(blocks.first?.headingLocation?.line == 1)
        #expect(blocks.first?.headingLocation?.utf16Offset == 0)
        let runs = try #require(blocks.first { $0.kind == .paragraph }).runs
        #expect(runs.filter(\.emphasis).map(\.text).joined() == "強調")
        #expect(runs.filter(\.strong).map(\.text).joined() == "太字")
        #expect(runs.filter(\.code).map(\.text).joined() == "コード")
        #expect(runs.filter(\.strikethrough).map(\.text).joined() == "削除")
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func locatesRepeatedHeadingsWithoutMatchingFencedOrIndentedCode(newline: String) async throws {
        let lines = ["前書き👩‍💻", "", "```md", "## 同じ🎉", "同じ🎉", "----", "```", "",
                     "    ## 同じ🎉", "", "  ## **同じ🎉** ##", "", "同じ🎉", "----", "", "## 同じ🎉"]
        let blocks = try await render(lines.joined(separator: newline))

        #expect(blocks.map(\.kind) == [.paragraph, .codeBlock, .codeBlock,
                                       .heading(level: 2), .heading(level: 2), .heading(level: 2)])
        #expect(blocks.prefix(3).allSatisfy { $0.headingLocation == nil })
        let headings = Array(blocks.suffix(3))
        #expect(headings.map(text) == ["同じ🎉", "同じ🎉", "同じ🎉"])
        #expect(headings.map { $0.headingLocation?.line } == [11, 13, 16])
        #expect(headings.map { $0.headingLocation?.utf16Offset } == [11, 13, 16].map { line in
            (lines.prefix(line - 1).joined(separator: newline) + newline).utf16.count
        })
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func verifiedHeadingMarkersUseExactSourceOffsets(_ newline: String) async throws {
        let lines = ["前書き👩‍💻", "", "```md", "## 同じ🎉", "```", "", "    ## 同じ🎉", "",
                     "  ## **同じ🎉** ## \t", "", "同じ🎉", "  ---- \t", "", "> - ### 引用\t#", "", "---"]
        let source = lines.joined(separator: newline)
        let blocks = try await render(source)
        func offset(lineIndex: Int, prefix: String) -> Int {
            (lines.prefix(lineIndex).joined(separator: newline) + newline + prefix).utf16.count
        }
        let ranges = blocks.map { $0.headingLocation?.markerRanges ?? [] }
        #expect(ranges == [[], [], [],
                           [NSRange(location: offset(lineIndex: 8, prefix: "  "), length: 2),
                            NSRange(location: offset(lineIndex: 8, prefix: "  ## **同じ🎉** "), length: 2)],
                           [NSRange(location: offset(lineIndex: 11, prefix: "  "), length: 4)],
                           [NSRange(location: offset(lineIndex: 13, prefix: "> - "), length: 3),
                            NSRange(location: offset(lineIndex: 13, prefix: "> - ### 引用\t"), length: 1)],
                           []])
        let flatRanges = ranges.flatMap { $0 }
        let markers: [String] = try flatRanges.map { range in
            let sourceRange = try #require(Range(range, in: source))
            return String(source[sourceRange])
        }
        #expect(markers == ["##", "##", "----", "###", "#"])
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func quoteMarkerProjectionRequiresBothTheParserAndTheExactSourceLine(_ newline: String) async throws {
        let quoted = "引用は👩‍💻とe\u{0301} > そのまま"
        // Join the real quote to unrelated examples by blank lines, never by a lazy continuation.
        let groups = ["前書き🌸", "  > \(quoted) \t", "```md\n> \(quoted)\n```", "    > \(quoted)",
                      "<!--\n> \(quoted)\n-->", "\\> \(quoted)", "> > \(quoted)", "> - 項目",
                      "> **強調**", "> こだま\n続き", "> 前半\n> 後半", ">\u{0301}単独", "> &gt;"]
        let source = groups.joined(separator: "\n\n").replacingOccurrences(of: "\n", with: newline)
        let projection = try await MarkdownPreview.render(source, includesQuoteMarkers: true)
        guard case let .rendered(blocks) = projection else {
            Issue.record("Quote samples should still render.")
            return
        }
        let ranges = blocks.compactMap(\.quoteMarkerRange)
        let prefix = groups[0] + newline + newline + "  "
        #expect(ranges == [NSRange(location: prefix.utf16.count, length: 1)])
        let quote = try #require(blocks.first { $0.quoteMarkerRange != nil })
        #expect(text(quote).utf8.elementsEqual(quoted.utf8))
        let regular = try await render(source)
        #expect(regular.allSatisfy { $0.quoteMarkerRange == nil })
        #expect(regular.map(text) == blocks.map(text))
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func headingBodyOffsetsExcludeIndentAndMarkers(_ newline: String) async throws {
        let title = "か\u{3099}と👩‍💻"
        let lines = ["前書き🎉", "", "  ## \(title) ## \t", "", "\(title) \t", "---"]
        let source = lines.joined(separator: newline)
        let headings = try await render(source).filter { $0.headingLocation != nil }
        try #require(headings.count == 2)

        for (index, prefix) in [(2, "  ## "), (4, "")] {
            let offset = (lines.prefix(index).joined(separator: newline) + newline + prefix).utf16.count
            let heading = headings[index == 2 ? 0 : 1]
            let range = try #require(heading.headingLocation?.plainBodyRange)
            #expect(range == NSRange(location: offset, length: title.utf16.count))
            let sourceRange = try #require(Range(range, in: source))
            #expect(source[sourceRange].utf8.elementsEqual(title.utf8))
        }
    }

    @Test(arguments: ["# **題**", "# [題](./章.md)", "# 1 &amp; 2", "# \u{0301}題", "> # 題", "一行目\n二行目\n===", "`題`\n===", "[題](\n    ===\n)\n==="])
    func ambiguousOrNonPlainHeadingBodiesKeepExistingNavigation(_ source: String) async throws {
        let block = try #require(try await render(source).first)
        let location = try #require(block.headingLocation)
        #expect(location.line == 1)
        #expect(location.plainBodyRange == nil)
    }

    @Test(arguments: ["## a##", "## a \\##", "## a\u{00A0}##", "## a ##\u{00A0}", "## a ## b", "## `a ##`"])
    func doesNotStyleLiteralHashesInATXBody(_ source: String) async throws {
        let block = try #require(try await render(source).first)
        let location = try #require(block.headingLocation)
        #expect(location.markerRanges == [NSRange(location: 0, length: 2)])
    }

    @Test func onlyTheLastHashRunClosesAnATXHeading() async throws {
        let body = "## [題](./章.md) ###"
        let block = try #require(try await render(body + " #").first)
        let location = try #require(block.headingLocation)
        #expect(text(block) == "題 ###")
        #expect(location.markerRanges == [NSRange(location: 0, length: 2),
                                          NSRange(location: body.utf16.count + 1, length: 1)])
    }

    @Test(arguments: ["===", "---"])
    func doesNotStyleASetextMarkerInsideAMultilineLinkDestination(_ marker: String) async throws {
        // Foundation locates the link label, not the rest of the inline syntax.
        let source = "[title](\n    \(marker)\n)\n\(marker)"
        let blocks = try await render(source)
        let location = try #require(blocks.first?.headingLocation)
        #expect(text(blocks[0]) == "title")
        #expect(location.markerRanges.isEmpty)
    }

    @Test func locatesFirstSourceLineOfMultilineAndNestedHeadings() async throws {
        let prefix = "👩‍💻 と日本語\r\n\n"
        let first = "> - # *引用の見出し*\r\r"
        let secondBeforeUnderline = "> **一行目**\n> 二行目\r\n> "
        let blocks = try await render(prefix + first + secondBeforeUnderline + "======\n\n末尾")

        #expect(blocks.map(\.kind) == [.paragraph, .heading(level: 1), .heading(level: 1), .paragraph])
        #expect(blocks.map(containerMarkers) == [[], [">", "•"], [">"], []])
        #expect(blocks.map { $0.headingLocation?.line } == [nil, 3, 5, nil])
        #expect(blocks.map { $0.headingLocation?.utf16Offset } == [nil, prefix.utf16.count,
                                                                (prefix + first).utf16.count, nil])
        #expect(blocks.map { $0.headingLocation?.markerRanges } == [
            nil, [NSRange(location: prefix.utf16.count + "> - ".utf16.count, length: 1)],
            [NSRange(location: (prefix + first + secondBeforeUnderline).utf16.count, length: 6)], nil,
        ])
    }

    @Test func leavesMissingOrUnreliableSourcePositionsUnmapped() async throws {
        // Empty image labels carry no source position. Foundation can also report a
        // preceding reference definition as the source of a Setext heading.
        let prefix = "# ![](https://example.invalid/image)\n\n[r]: target\n見出し\n====\n\n# a\u{0}b\n\n"
        let blocks = try await render(prefix + "# [最後](https://example.invalid/target)")

        #expect(blocks.map(text) == ["［画像］", "見出し", "a�b", "最後"])
        #expect(blocks.map { $0.headingLocation?.line } == [nil, nil, nil, 9])
        #expect(blocks.map { $0.headingLocation?.utf16Offset } == [nil, nil, nil, prefix.utf16.count])
        #expect(blocks.map { $0.headingLocation?.markerRanges } == [
            nil, nil, nil, [NSRange(location: prefix.utf16.count, length: 1)],
        ])
    }

    @Test func preservesQuoteAndListNestingAndMarksEachItemOnce() async throws {
        let blocks = try await render("""
            > 引用
            >
            > 4. 項目
            >
            >    続き
            >
            >    - 内側
            > 5. 次の項目

            - > 項目内の引用
            """)

        #expect(blocks.map(text) == ["引用", "項目", "続き", "内側", "次の項目", "項目内の引用"])
        #expect(blocks.map(containerMarkers) == [
            [">"], [">", "4."], [">", nil], [">", nil, "•"], [">", "5."], ["•", ">"],
        ])
    }

    @Test func codeKeepsItsLiteralTextAndRulesRemainSeparate() async throws {
        let blocks = try await render("""
            前

            ```text
            <b>literal</b>
                [literal](example.md)
            ```

            ---

            > ***

            後
            """)

        #expect(blocks.map(\.kind) == [.paragraph, .codeBlock, .thematicBreak, .thematicBreak, .paragraph])
        #expect(blocks.map(text) == ["前", "<b>literal</b>\n    [literal](example.md)\n", "", "", "後"])
        #expect(blocks.map(containerMarkers) == [[], [], [], [">"], []])
    }

    @Test func linksAndImagesExposeLabelsNotDestinations() async throws {
        let blocks = try await render("""
            [**リンク**](https://example.invalid/target) [原稿][draft] <https://example.invalid/visible>

            ![眺め](../private/example.png) ![](https://example.invalid/empty.png) ![絵](file:///example.png)

            [draft]: ./draft.md
            """)

        #expect(blocks.map(text) == [
            "リンク 原稿 https://example.invalid/visible",
            "［画像：眺め］ ［画像］ ［画像：絵］",
        ])
    }

    @Test func insertedLocalImageReferenceStaysInertInTheCurrentPreview() async throws {
        let manuscript = URL(filePath: "/synthetic/原稿.md")
        let image = URL(filePath: "/synthetic/挿絵 (%)#].png")
        let reference = try LocalMarkdownImageReference.make(image: image, manuscript: manuscript)
        let blocks = try await render("前 \(reference) 後")
        #expect(blocks.map(text) == ["前 ［画像］ 後"])
    }

    @Test func unicodeScalarsSurviveStyleBoundariesInsideACharacter() async throws {
        let blocks = try await render("**e**\u{301} と 👩‍💻")
        let block = try #require(blocks.first)
        #expect(text(block).utf8.elementsEqual("e\u{301} と 👩‍💻".utf8))
        #expect(block.runs.filter(\.strong).map(\.text).joined() == "e")
    }

    @Test func htmlRemainsInertBeforeAndAlongsideATable() async throws {
        let blocks = try await render("""
            前 <span title="補足">中</span> 後

            <section>外部のHTML</section>

            | *項目* | 値 | コード |
            | --- | --- | --- |
            | [原稿](./private.md) **太字** | ![眺め](https://example.invalid/image) | `x` <b>中</b> |

            最後
            """)

        #expect(blocks.map(\.kind) == [.paragraph, .unsupported(.html), .table, .paragraph])
        #expect(blocks.map(text) == ["前 ［HTML非表示］中［HTML非表示］ 後", "", "", "最後"])
        let rows = try #require(blocks.first { $0.kind == .table }?.table?.rows)
        #expect(cellText(rows) == [["項目", "値", "コード"], ["原稿 太字", "［画像：眺め］", "x ［HTML非表示］中［HTML非表示］"]])
        let runs = rows.flatMap { $0.flatMap { $0 } }
        #expect(runs.filter(\.emphasis).map(\.text) == ["項目"])
        #expect(runs.filter(\.strong).map(\.text) == ["太字"])
        #expect(runs.filter(\.code).map(\.text) == ["x"])
    }

    @Test func tableReconstructsEmptyCellsAndRowsFromParserOrdinals() async throws {
        let blocks = try await render("""
            | | | |
            | :--- | :---: | ---: |
            | 一 | | 三 |
            | | | |
            | a\\|b | 二 |
            """)

        #expect(blocks.map(\.kind) == [.table])
        let rows = try #require(blocks.first?.table?.rows)
        #expect(cellText(rows) == [["", "", ""], ["一", "", "三"], ["", "", ""], ["a|b", "二", ""]])
        #expect(rows.flatMap { $0 }.filter(\.isEmpty).count == 8)
    }

    @Test func tablesRetainWrappersAndKeepHeadingLocations() async throws {
        let blocks = try await render("""
            # 前

            > 4. | 項目 | 値 |
            >    | --- | --- |
            >    | 一 | 二 |
            >
            >    続き

            ## 次

            | 最後 |
            | --- |
            """)

        #expect(blocks.map(\.kind) == [.heading(level: 1), .table, .paragraph, .heading(level: 2), .table])
        #expect(blocks.map(containerMarkers) == [[], [">", "4."], [">", nil], [], []])
        #expect(blocks.map { $0.headingLocation?.line } == [1, nil, nil, 9, nil])
        #expect(blocks.compactMap(\.table).map { cellText($0.rows) } == [[["項目", "値"], ["一", "二"]], [["最後"]]])
    }

    @Test(arguments: [33, 300, 1_000, 1_001])
    func workspacePreviewKeepsLongTablesTogether(bodyRows: Int) async throws {
        let middle = String(repeating: "| 値 | 値 | 値 | 値 | 値 | 値 | 値 | 値 |\n", count: bodyRows - 1)
        let source = "前\n\n" + tableSource(columns: 8, rows: 1) + "\n" + middle
            + "| 末尾 | **太字** | | | | | | 最終列 |\n\n後"
        guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
            Issue.record("Expected the table and surrounding paragraphs"); return
        }
        let kind: MarkdownPreview.Block.Kind = bodyRows <= 1_000 ? .table : .unsupported(.table)
        #expect(blocks.map(\.kind) == [.paragraph, kind, .paragraph])
        if kind == .table {
            let rows = try #require(blocks[1].table?.rows)
            #expect(rows.count == bodyRows + 1)
            #expect(rows.last?.last?.first?.text == "最終列")
            #expect(rows.last?[1].first?.strong == true)
        }
    }

    @Test func largeWorkspaceTableWithInlineHTMLCanFallBackToItsNativeCells() async throws {
        let source = tableSource(columns: 8, rows: 500) + "\n| <mark>終点</mark> | A<br>B | | | | | | 末尾 |"
        guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
            Issue.record("Expected a readable table after reaching the HTML node limit"); return
        }
        let last = try #require(blocks.first?.table?.rows.last)
        #expect(blocks.first?.paneHTML == nil)
        #expect(last.first?.map(\.text).joined().contains("終点") == true)
        #expect(last[1].map(\.text).joined() == "A\nB")
        #expect(last.last?.first?.text == "末尾")
    }

    @Test func workspaceTableDisplaysLineBreaksAndKeepsInlineMarkupWhenNeeded() async throws {
        for tag in ["<br>", "<BR/>", "<br />"] {
            let source = "| 項目 | 説明 |\n| --- | --- |\n| 短文 | 一\(tag)二 |"
            guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
                Issue.record("Expected a table"); return
            }
            let block = try #require(blocks.first)
            #expect(block.paneHTML == nil)
            #expect(block.table?.rows.last?.last?.map(\.text).joined() == "一\n二")
            let mixed = source.replacingOccurrences(of: "短文", with: "<mark>短文</mark>")
            guard case let .rendered(styled) = try await MarkdownPreview.renderForWorkspacePreview(mixed),
                  let html = styled.first?.paneHTML else { Issue.record("Expected sanitized HTML"); return }
            #expect(html.parts.contains { if case let .markup(text) = $0 { text.contains("<br>") } else { false } })
        }
    }

    @Test(arguments: ["<br>", "<BR/>", "<br />"])
    func editingAnotherParagraphKeepsInlineBreaksInNativePreview(tag: String) async throws {
        for inserted in ["", "追記\n\n"] {
            let source = "見出し\n\n" + inserted + "- 項目\n  前半" + tag + "**後半**"
            guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source),
                  let item = blocks.last else { Issue.record("Expected a list item"); return }
            #expect(blocks.allSatisfy { $0.paneHTML == nil })
            #expect(item.runs.map(\.text).joined().hasSuffix("前半\n後半"))
            #expect(item.runs.last?.strong == true)
        }
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(
            "前<mark>中" + tag + "後</mark>") else { Issue.record("Expected inline HTML"); return }
        let fragment = try #require(blocks.first?.paneHTML)
        #expect(fragment.parts.contains { if case let .markup(text) = $0 { text.contains("<mark>中<br>後</mark>") } else { false } })
    }

    @Test(arguments: [(32, 32), (33, 32), (8, 33), (8, 1_002)])
    func tableDimensionLimitsAreInclusive(columns: Int, rows: Int) async throws {
        let blocks = try await render("前\n\n" + tableSource(columns: columns, rows: rows) + "\n\n後")

        if columns <= MarkdownPreview.tableColumnLimit, rows <= 1_001 {
            #expect(blocks.map(\.kind) == [.paragraph, .table, .paragraph])
            let table = try #require(blocks.first { $0.kind == .table }?.table)
            #expect(cellText(table.rows) == Array(repeating: Array(repeating: "値", count: columns), count: rows))
        } else {
            #expect(blocks.map(\.kind) == [.paragraph, .unsupported(.table), .paragraph])
            #expect(blocks.allSatisfy { $0.table == nil })
            #expect(blocks.map(text) == ["前", "", "後"])
        }
    }

    @Test func wideComparisonTableRendersUpTo32ColumnsAndPreservesColumnAlignments() async throws {
        let headers = (1...12).map { "列\($0)" }
        let separators = (1...12).map { index in
            switch index % 3 {
            case 0: "---:"
            case 2: ":---:"
            default: ":---"
            }
        }
        let values = (1...12).map { "値\($0)" }
        let markdown = """
        | \(headers.joined(separator: " | ")) |
        | \(separators.joined(separator: " | ")) |
        | \(values.joined(separator: " | ")) |
        """
        let blocks = try await render(markdown)
        #expect(blocks.map(\.kind) == [.table])
        let table = try #require(blocks.first?.table)
        #expect(cellText(table.rows) == [headers, values])
        #expect(table.alignments == [
            .leading, .center, .trailing,
            .leading, .center, .trailing,
            .leading, .center, .trailing,
            .leading, .center, .trailing,
        ])
    }

    @Test func tableCanUseMoreInlineStylesThanASingleParagraph() async throws {
        let richCell = String(repeating: "`甲` 乙 ", count: 320)
        let blocks = try await render("| 列 |\n| --- |\n| " + richCell + "|")
        let cell = try #require(blocks.first?.table?.rows.last?.first)
        #expect(cell.filter(\.code).count == 320)
        #expect(cell.map(\.text).joined().hasPrefix("甲 乙 甲 乙"))
    }

    @Test func tableFallbacksStillCountTowardCumulativeProjectionWork() async throws {
        let table = tableSource(columns: MarkdownPreview.tableColumnLimit + 1, rows: 80)
        let source = Array(repeating: table, count: 8).joined(separator: "\n\n")
        #expect(try await MarkdownPreview.render(source) == .unavailable(.tooComplex))
    }

    @Test func sparseTablesCountEmptySlotsTowardDocumentWork() async throws {
        let emptyRow = "|||||||||"
        let separator = String(repeating: "|---", count: 8) + "|"
        let lastRow = "|終点||||||||"
        let table = ([emptyRow, separator] + Array(repeating: emptyRow, count: 998) + [lastRow]).joined(separator: "\n")
        let bounded = Array(repeating: table, count: 8).joined(separator: "\n\n")
        let blocks = try await render(bounded)
        #expect(blocks.count == 8)
        #expect(blocks.allSatisfy { $0.table?.rows.count == 1_000 })
        #expect(try await MarkdownPreview.render(bounded + "\n\n" + table) == .unavailable(.tooComplex))
    }

    @Test func emptyAndWhitespaceOnlyInputProduceNoBlocks() async throws {
        #expect(try await MarkdownPreview.render("") == .rendered([]))
        #expect(try await MarkdownPreview.render("  \n\n") == .rendered([]))
    }

    @Test func utf8LimitCountsBytesAndRejectsAllOutputAboveIt() async throws {
        let atLimit = String(repeating: "é", count: 65_536)
        let blocks = try await render(atLimit)
        #expect(blocks.map(text) == [atLimit])
        #expect(try await MarkdownPreview.render(atLimit + "!") == .unavailable(.inputTooLarge))
    }

    @Test func explicitReaderRendersToTheEndOfItsOwnByteBudget() async throws {
        let line = String(repeating: "春の川辺を歩きました。", count: 12) + "\r\n\r\n"
        let heading = "# 末尾の見出し 🌸\r\n"
        let byteLimit = 256 * 1024
        let count = (byteLimit - heading.utf8.count - 4) / line.utf8.count
        let padding = byteLimit - heading.utf8.count - count * line.utf8.count - 4
        let prefix = String(repeating: line, count: count) + String(repeating: "x", count: padding) + "\r\n\r\n"
        let source = prefix + heading
        try #require(source.utf8.count == byteLimit)
        let result = try await MarkdownPreview.renderForReader(source)
        guard case .rendered(let blocks) = result else {
            Issue.record("Expected the Reader to render the whole manuscript, got \(result).")
            return
        }
        let last = try #require(blocks.last)
        #expect(text(last) == "末尾の見出し 🌸")
        #expect(last.headingLocation?.utf16Offset == prefix.utf16.count)
        #expect(MarkdownReadingAnchor.capture(blockIndex: blocks.count - 1, in: blocks) != nil)
        #expect(try await MarkdownPreview.render(source) == .unavailable(.inputTooLarge))
        #expect(try await MarkdownPreview.renderForReader(source + "!") == .unavailable(.inputTooLarge))
    }

    @Test func readerKeepsTheSharedStructuralAndCancellationBoundaries() async throws {
        let tooMany = String(repeating: "項目\n\n", count: 2_001)
        let tooDense = String(repeating: "`甲` `乙` `丙`\n\n", count: 1_000)
        #expect(try await MarkdownPreview.renderForReader(tooMany) == .unavailable(.tooManyBlocks))
        #expect(try await MarkdownPreview.renderForReader(tooDense) == .unavailable(.tooComplex))
        await withThrowingTaskGroup(of: MarkdownPreview.Result.self) { group in
            group.cancelAll()
            group.addTask { try await MarkdownPreview.renderForReader("# 未表示") }
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
    }

    @Test func blockLimitRejectsAllOutputAboveIt() async throws {
        let atLimit = String(repeating: "項目\n\n", count: 2_000)
        let blocks = try await render(atLimit)
        #expect(blocks.count == 2_000)
        #expect(try await MarkdownPreview.render(atLimit + "末尾") == .unavailable(.tooManyBlocks))
    }

    @Test func denseInlineStylesRejectTheWholePreview() async throws {
        let source = "最初\n\n" + String(repeating: "`甲` 乙 ", count: 300)
        #expect(try await MarkdownPreview.render(source) == .unavailable(.tooComplex))
    }

    @Test func cumulativeProjectionWorkRejectsTheWholePreview() async throws {
        let source = String(repeating: "`甲` `乙` `丙`\n\n", count: 1_000)
        #expect(try await MarkdownPreview.render(source) == .unavailable(.tooComplex))
    }

    @Test func deeplyNestedQuotesRejectTheWholePreview() async throws {
        let nested = String(repeating: "> ", count: 31) + "引用"
        let blocks = try await render(nested)
        #expect(blocks.first?.containers.count == 31)
        #expect(try await MarkdownPreview.render("> " + nested) == .unavailable(.tooComplex))
    }

    @Test func alreadyCancelledTaskThrowsEvenForEmptyInput() async {
        await withThrowingTaskGroup(of: MarkdownPreview.Result.self) { group in
            group.cancelAll()
            group.addTask { try await MarkdownPreview.render("") }
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
    }

    @Test func workspaceAndReaderCanPreserveSoftBreaksWithoutChangingCodeBlocks() async throws {
        let source = "一行目\n二行目\r\n三行目\n\n```\ncode1\ncode2\n```"
        guard case .rendered(let defaultBlocks) = try await MarkdownPreview.render(source),
              case .rendered(let preservedBlocks) = try await MarkdownPreview.renderForWorkspacePreview(
                source, preservesSoftBreaks: true
              ),
              case .rendered(let readerBlocks) = try await MarkdownPreview.renderForReader(
                source, preservesSoftBreaks: true
              ) else {
            Issue.record("Expected rendered blocks.")
            return
        }
        #expect(text(defaultBlocks[0]) == "一行目 二行目 三行目")
        #expect(text(preservedBlocks[0]) == "一行目\n二行目\n三行目")
        #expect(text(readerBlocks[0]) == "一行目\n二行目\n三行目")
        #expect(text(preservedBlocks[1]) == "code1\ncode2\n")
    }

    @Test func optInLinkDestinationsStaySeparateFromDefaultRender() async throws {
        let source = "[公式](https://hazakura.dev) と [次章](./chapter2.md)"
        let defaultBlocks = try await render(source)
        #expect(defaultBlocks[0].runs.allSatisfy { $0.linkDestination == nil })

        guard case .rendered(let previewBlocks) = try await MarkdownPreview.renderForWorkspacePreview(
            source, includesLinkDestinations: true
        ) else {
            Issue.record("Expected rendered blocks.")
            return
        }
        let destinations = previewBlocks[0].runs.compactMap(\.linkDestination)
        #expect(destinations.map(\.absoluteString) == ["https://hazakura.dev", "./chapter2.md"])
    }

    private func render(
        _ source: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> [MarkdownPreview.Block] {
        switch try await MarkdownPreview.render(source) {
        case .rendered(let blocks):
            return blocks
        case .unavailable(let reason):
            Issue.record("Expected blocks, got \(reason)", sourceLocation: sourceLocation)
            throw RenderUnavailable()
        }
    }

    private func text(_ block: MarkdownPreview.Block) -> String {
        block.runs.map(\.text).joined()
    }

    private func containerMarkers(_ block: MarkdownPreview.Block) -> [String?] {
        block.containers.map { container in
            switch container {
            case .quote: ">"
            case .listItem(let item): item.marker
            }
        }
    }

    private func cellText(_ rows: [[[MarkdownPreview.Run]]]) -> [[String]] {
        rows.map { $0.map { $0.map(\.text).joined() } }
    }

    private func tableSource(columns: Int, rows: Int) -> String {
        let row = "|" + String(repeating: " 値 |", count: columns)
        let separator = "|" + String(repeating: " --- |", count: columns)
        return ([row, separator] + Array(repeating: row, count: rows - 1)).joined(separator: "\n")
    }

    private struct RenderUnavailable: Error {}
}
