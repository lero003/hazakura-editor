import Foundation
import HazakuraNextCore
import Testing

struct MarkdownWritingAssistTests {
    @Test func continuesAndTerminatesListsAndTasksOnNewline() throws {
        let bullet = "- 項目一"
        let edit = try #require(MarkdownWritingAssist.planNewline(in: bullet, at: bullet.endIndex))
        #expect(edit.replacement == "\n- ")
        #expect(edit.range == NSRange(location: bullet.utf16.count, length: 0))

        let task = "  1. [x] 完了タスク"
        let taskEdit = try #require(MarkdownWritingAssist.planNewline(in: task, at: task.endIndex))
        #expect(taskEdit.replacement == "\n  2. [ ] ")

        let emptyBullet = "- "
        let clearEdit = try #require(MarkdownWritingAssist.planNewline(in: emptyBullet, at: emptyBullet.endIndex))
        #expect(clearEdit.range == NSRange(location: 0, length: emptyBullet.utf16.count))
        #expect(clearEdit.replacement == "")

        let emptyTask = "  * [ ] "
        let clearTaskEdit = try #require(MarkdownWritingAssist.planNewline(in: emptyTask, at: emptyTask.endIndex))
        #expect(clearTaskEdit.range == NSRange(location: 0, length: emptyTask.utf16.count))
        #expect(clearTaskEdit.replacement == "")
    }

    @Test func continuesAndTerminatesSimpleBlockquotesPreservingLineEndings() throws {
        let quote = "前置き\r\n> 引用の本文"
        let edit = try #require(MarkdownWritingAssist.planNewline(in: quote, at: quote.endIndex))
        #expect(edit.replacement == "\r\n> ")

        let emptyQuote = "前置き\n> "
        let clearEdit = try #require(MarkdownWritingAssist.planNewline(in: emptyQuote, at: emptyQuote.endIndex))
        let lineStart = ("前置き\n" as NSString).length
        #expect(clearEdit.range == NSRange(location: lineStart, length: 2))
        #expect(clearEdit.replacement == "")
    }

    @Test func indentsAndOutdentsOnlyValidListLines() throws {
        let list = "- 項目"
        let indent = try #require(MarkdownWritingAssist.planTab(in: list, at: list.endIndex, shift: false))
        #expect(indent.replacement == "  - 項目")

        let indented = "  - 項目"
        let outdent = try #require(MarkdownWritingAssist.planTab(in: indented, at: indented.endIndex, shift: true))
        #expect(outdent.replacement == "- 項目")

        let plain = "通常の文章"
        #expect(MarkdownWritingAssist.planTab(in: plain, at: plain.endIndex, shift: false) == nil)
    }

    @Test(arguments: [
        ("`", "`重要`", NSRange(location: 1, length: 2)),
        ("*", "*重要*", NSRange(location: 1, length: 2)),
        ("「", "「重要」", NSRange(location: 1, length: 2)),
        ("『", "『重要』", NSRange(location: 1, length: 2)),
        ("（", "（重要）", NSRange(location: 1, length: 2)),
        ("[", "[重要]", NSRange(location: 1, length: 2)),
    ])
    func wrapsSingleLineSelectionAndPreservesInnerSelection(_ typed: String, _ expected: String, _ inner: NSRange) throws {
        let source = "ここは 重要 です"
        let range = (source as NSString).range(of: "重要")
        let edit = try #require(MarkdownWritingAssist.planSelectionWrap(in: source, range: range, typed: typed))
        #expect(edit.range == range)
        #expect(edit.replacement == expected)
        #expect(edit.selectionInReplacement == inner)
    }

    @Test func ignoresMultilineSelectionOrUnsupportedCharacters() {
        let source = "一行目\n二行目"
        let multiline = NSRange(location: 0, length: source.utf16.count)
        #expect(MarkdownWritingAssist.planSelectionWrap(in: source, range: multiline, typed: "「") == nil)
        #expect(MarkdownWritingAssist.planSelectionWrap(in: source, range: NSRange(location: 0, length: 2), typed: "a") == nil)
        #expect(MarkdownWritingAssist.planSelectionWrap(in: source, range: NSRange(location: 0, length: 0), typed: "*") == nil)
    }

    @Test func skipsNewlineTabAndWrapInsideFencedCodeBlocksButResumesAfterClosingFence() throws {
        let shellQuote = "```sh\n> output.txt\n```"
        let quoteEnd = try #require(shellQuote.range(of: "> output.txt")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: shellQuote, at: quoteEnd) == nil)

        let emptyDashInFence = "```sh\n- \n```"
        let dashEnd = try #require(emptyDashInFence.range(of: "- ")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: emptyDashInFence, at: dashEnd) == nil)

        let listInTildeFence = "~~~\n- item\n~~~"
        let itemEnd = try #require(listInTildeFence.range(of: "- item")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: listInTildeFence, at: itemEnd) == nil)
        #expect(MarkdownWritingAssist.planTab(in: listInTildeFence, at: itemEnd, shift: false) == nil)
        #expect(MarkdownWritingAssist.planTab(in: listInTildeFence, at: itemEnd, shift: true) == nil)
        let itemNS = (listInTildeFence as NSString).range(of: "item")
        #expect(MarkdownWritingAssist.planSelectionWrap(in: listInTildeFence, range: itemNS, typed: "`") == nil)

        // Four-backtick fence is not closed by three backticks.
        let nestedFence = "````md\n```\n> still inside\n````"
        let nestedEnd = try #require(nestedFence.range(of: "> still inside")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: nestedFence, at: nestedEnd) == nil)

        // After closing fence, Markdown list/quote assistance resumes normally.
        let afterFence = "```sh\n> output.txt\n```\n- 外側"
        let outerEnd = afterFence.endIndex
        let outerEdit = try #require(MarkdownWritingAssist.planNewline(in: afterFence, at: outerEnd))
        #expect(outerEdit.replacement == "\n- ")
        let outerTab = try #require(MarkdownWritingAssist.planTab(in: afterFence, at: outerEnd, shift: false))
        #expect(outerTab.replacement == "  - 外側")

        // Inline triple backticks do not open a fenced block.
        let inlineTicks = "```code```\n- 通常のリスト"
        let inlineListEdit = try #require(MarkdownWritingAssist.planNewline(in: inlineTicks, at: inlineTicks.endIndex))
        #expect(inlineListEdit.replacement == "\n- ")
    }

    @Test func handlesFencedCodeBlocksInsideBulletOrderedNestedListsAndBlockquotes() throws {
        // Bullet list item opening a fence on the same line, then closing it before the next item.
        let bulletFence = """
        - ```sh
          echo test
          > out.txt
          ```
        - outside
        """
        let bulletFenceOpeningEnd = try #require(bulletFence.range(of: "- ```sh")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: bulletFence, at: bulletFenceOpeningEnd) == nil)
        let bulletInnerQuoteEnd = try #require(bulletFence.range(of: "  > out.txt")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: bulletFence, at: bulletInnerQuoteEnd) == nil)
        let bulletOutsideEnd = bulletFence.endIndex
        let bulletNewline = try #require(MarkdownWritingAssist.planNewline(in: bulletFence, at: bulletOutsideEnd))
        #expect(bulletNewline.replacement == "\n- ")
        let bulletTab = try #require(MarkdownWritingAssist.planTab(in: bulletFence, at: bulletOutsideEnd, shift: false))
        #expect(bulletTab.replacement == "  - outside")
        let bulletWrapRange = (bulletFence as NSString).range(of: "outside")
        let bulletWrap = try #require(MarkdownWritingAssist.planSelectionWrap(in: bulletFence, range: bulletWrapRange, typed: "*"))
        #expect(bulletWrap.replacement == "*outside*")

        // Ordered list item opening a fence on the same line.
        let orderedFence = """
        1. ```sh
           echo test
           ```
        2. outside
        """
        let orderedInnerEnd = try #require(orderedFence.range(of: "   echo test")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: orderedFence, at: orderedInnerEnd) == nil)
        let orderedNewline = try #require(MarkdownWritingAssist.planNewline(in: orderedFence, at: orderedFence.endIndex))
        #expect(orderedNewline.replacement == "\n3. ")
        let orderedTab = try #require(MarkdownWritingAssist.planTab(in: orderedFence, at: orderedFence.endIndex, shift: false))
        #expect(orderedTab.replacement == "  2. outside")
        let orderedWrapRange = (orderedFence as NSString).range(of: "outside")
        let orderedWrap = try #require(MarkdownWritingAssist.planSelectionWrap(in: orderedFence, range: orderedWrapRange, typed: "*"))
        #expect(orderedWrap.replacement == "*outside*")

        // Unclosed fence inside a list implicitly closes when exiting the list item.
        let unclosedListFence = """
        - ```sh
          echo test
        - outside
        """
        let unclosedInnerEnd = try #require(unclosedListFence.range(of: "  echo test")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: unclosedListFence, at: unclosedInnerEnd) == nil)
        let unclosedNewline = try #require(MarkdownWritingAssist.planNewline(in: unclosedListFence, at: unclosedListFence.endIndex))
        #expect(unclosedNewline.replacement == "\n- ")
        let unclosedTab = try #require(MarkdownWritingAssist.planTab(in: unclosedListFence, at: unclosedListFence.endIndex, shift: false))
        #expect(unclosedTab.replacement == "  - outside")
        let unclosedWrapRange = (unclosedListFence as NSString).range(of: "outside")
        let unclosedWrap = try #require(MarkdownWritingAssist.planSelectionWrap(in: unclosedListFence, range: unclosedWrapRange, typed: "*"))
        #expect(unclosedWrap.replacement == "*outside*")

        // Nested list item with an unclosed fence implicitly closes when returning to parent list level.
        let nestedListFence = """
        - parent
          - ```sh
            - inside
          - sibling
        """
        let nestedInnerEnd = try #require(nestedListFence.range(of: "    - inside")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: nestedListFence, at: nestedInnerEnd) == nil)
        #expect(MarkdownWritingAssist.planTab(in: nestedListFence, at: nestedInnerEnd, shift: false) == nil)
        let siblingNewline = try #require(MarkdownWritingAssist.planNewline(in: nestedListFence, at: nestedListFence.endIndex))
        #expect(siblingNewline.replacement == "\n  - ")
        let siblingTab = try #require(MarkdownWritingAssist.planTab(in: nestedListFence, at: nestedListFence.endIndex, shift: false))
        #expect(siblingTab.replacement == "    - sibling")

        // Indented fenced code block as a second block inside a list item.
        let indentedChildFence = """
        - intro

          ```sh
          > out.txt
          ```

        - outside
        """
        let childQuoteEnd = try #require(indentedChildFence.range(of: "  > out.txt")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: indentedChildFence, at: childQuoteEnd) == nil)
        let afterChildNewline = try #require(MarkdownWritingAssist.planNewline(in: indentedChildFence, at: indentedChildFence.endIndex))
        #expect(afterChildNewline.replacement == "\n- ")

        // Blockquote fence closed explicitly or implicitly when exiting the quote.
        let quoteFence = """
        > ```sh
        > - inside
        > ```
        - outside
        """
        let quoteInnerEnd = try #require(quoteFence.range(of: "> - inside")).upperBound
        #expect(MarkdownWritingAssist.planNewline(in: quoteFence, at: quoteInnerEnd) == nil)
        let afterQuoteNewline = try #require(MarkdownWritingAssist.planNewline(in: quoteFence, at: quoteFence.endIndex))
        #expect(afterQuoteNewline.replacement == "\n- ")

        let unclosedQuoteFence = """
        > ```sh
        > - inside

        - outside
        """
        let afterUnclosedQuote = try #require(MarkdownWritingAssist.planNewline(in: unclosedQuoteFence, at: unclosedQuoteFence.endIndex))
        #expect(afterUnclosedQuote.replacement == "\n- ")

        // Top-level 4-space indented backticks are indented code, not a fence opening.
        let indentedTopLevel = "    ```sh\n- outside"
        let afterIndented = try #require(MarkdownWritingAssist.planNewline(in: indentedTopLevel, at: indentedTopLevel.endIndex))
        #expect(afterIndented.replacement == "\n- ")
    }
}
