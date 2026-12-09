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
}
