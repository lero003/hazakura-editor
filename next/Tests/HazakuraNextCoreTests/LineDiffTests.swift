import Foundation
import HazakuraNextCore
import Testing

struct LineDiffTests {
    @Test(arguments: ["", "原稿\r\n\r末尾👩‍👩‍👦", "e\u{301}\n"])
    func identicalBytes(source: String) async throws {
        #expect(try await LineDiff.compare(before: source, after: source) == .identical)
    }

    @Test(arguments: [("é", "e\u{301}"), ("a\u{0323}\u{0301}", "a\u{0301}\u{0323}")])
    func canonicallyEquivalentTextIsNotByteIdentical(_ original: String, _ modified: String) async throws {
        try #require(original == modified)
        let before = "見出し\n\(original)\n👩‍💻"
        let after = "見出し\n\(modified)\n👩‍💻"
        let result = try await LineDiff.compare(before: before, after: after)
        let rows = try requireRows(result)

        #expect(rows.map(\.kind) == [.unchanged, .removed, .added, .unchanged])
        #expect(rows.map(\.beforeLine) == [1, 2, nil, 3])
        #expect(rows.map(\.afterLine) == [1, nil, 2, 3])
        expectReconstruction(rows, before: before, after: after)
    }

    @Test func literalBOMInSourceIsNotStripped() async throws {
        let before = "\u{FEFF}原稿"
        let after = "原稿"
        let result = try await LineDiff.compare(before: before, after: after)
        let rows = try requireRows(result)

        #expect(rows.map(\.kind) == [.removed, .added])
        expectReconstruction(rows, before: before, after: after)
    }

    @Test func splitsOnlyCRLFCRAndLFAndDoesNotSynthesizeATrailingRow() async throws {
        let source = "甲\r\n\r乙\n丙\u{2028}丁\u{2029}戊\u{0085}己\r\n"
        let result = try await LineDiff.compare(before: "", after: source)
        let rows = try requireRows(result)

        #expect(rows.map(\.kind) == [.added, .added, .added, .added])
        #expect(rows.map(\.text) == ["甲", "", "乙", "丙\u{2028}丁\u{2029}戊\u{0085}己"])
        #expect(rows.map(\.ending) == [.crlf, .cr, .lf, .crlf])
        #expect(rows.map(\.beforeLine) == [nil, nil, nil, nil])
        #expect(rows.map(\.afterLine) == [1, 2, 3, 4])
        expectReconstruction(rows, before: "", after: source)
    }

    @Test func terminatorChangesAreEdits() async throws {
        let before = "同じ\r\n末尾"
        let after = "同じ\n末尾\r"
        let result = try await LineDiff.compare(before: before, after: after)
        let rows = try requireRows(result)

        #expect(rows.filter { $0.kind == .removed }.map(\.ending) == [.crlf, .none])
        #expect(rows.filter { $0.kind == .added }.map(\.ending) == [.lf, .cr])
        #expect(rows.contains { $0.kind == .unchanged } == false)
        expectReconstruction(rows, before: before, after: after)
    }

    @Test func repeatedLinesAlignDeterministicallyWithStableIDsAndLineNumbers() async throws {
        let before = "頭\n甲\n乙\n甲\n尾"
        let after = "頭\n乙\n甲\n乙\n尾"
        let result = try await LineDiff.compare(before: before, after: after)
        let rows = try requireRows(result)

        #expect(rows.map(\.kind) == [.unchanged, .removed, .unchanged, .unchanged, .added, .unchanged])
        #expect(rows.map(\.id) == [0, 1, 2, 3, 4, 5])
        #expect(rows.map(\.beforeLine) == [1, 2, 3, 4, nil, 5])
        #expect(rows.map(\.afterLine) == [1, nil, 2, 3, 4, 5])
        #expect(try await LineDiff.compare(before: before, after: after) == result)
        expectReconstruction(rows, before: before, after: after)
    }

    @Test func changedLinesKeepOriginalNumbersAndIncludeLineEndingOnlyChanges() async throws {
        let before = "頭\n同じ\r\n中間\n古い\n末尾"
        let after = "頭\n同じ\n中間\n新しい\n末尾"
        let rows = try requireRows(await LineDiff.compare(before: before, after: after))
        let changes = LineDiff.changedRows(in: rows)

        #expect(changes.map(\.id) == [1, 2, 4, 5])
        #expect(changes.map(\.kind) == [.removed, .added, .removed, .added])
        #expect(changes.map(\.beforeLine) == [2, nil, 4, nil])
        #expect(changes.map(\.afterLine) == [nil, 2, nil, 4])
        #expect(changes.map(\.text) == ["同じ", "同じ", "古い", "新しい"])
        #expect(changes.map(\.ending) == [.crlf, .lf, .lf, .lf])
        expectReconstruction(rows, before: before, after: after)
    }

    @Test(arguments: [
        ("甲", "甲", LineDiff.Result.identical),
        ("甲", "乙", LineDiff.Result.exceedsBudget),
        ("\u{212B}", "A\u{030A}", LineDiff.Result.exceedsBudget) // Canonically equivalent, both 3 UTF-8 bytes.
    ])
    func onlyByteIdenticalLongDocumentsBypassRowBudgets(
        _ beforeTail: String, _ afterTail: String, _ expected: LineDiff.Result
    ) async throws {
        // 10,239 LF-terminated lines and one unterminated line, each 1 KiB.
        let line = String(repeating: "原", count: 341) + "\n"
        let prefix = String(repeating: line, count: 10_239) + String(repeating: "原", count: 340) + " "
        let before = prefix + beforeTail
        let after = prefix + afterTail
        try #require(before.utf8.count == 10 * 1_024 * 1_024)
        try #require(after.utf8.count == before.utf8.count)

        let result = try await LineDiff.compare(before: before, after: after)
        #expect(result == expected)
    }

    @Test func identicalInputsStillRespectThePerSourceUTF8ByteLimit() async throws {
        let line = String(repeating: "é", count: 511) + "\r\n" // 1 KiB in UTF-8
        let atLimit = String(repeating: line, count: 16 * 1_024)
        #expect(try await LineDiff.compare(before: atLimit, after: atLimit) == .identical)

        let overLimit = atLimit + "x"
        #expect(try await LineDiff.compare(before: overLimit, after: overLimit) == .exceedsBudget)
    }

    @Test func totalUTF8ByteBudgetCountsBothInputs() async throws {
        let prefix = String(repeating: "é", count: 1_048_575)
        let before = prefix + "é" // 2 MiB in UTF-8
        let after = prefix + "ñ"
        let rows = try requireRows(await LineDiff.compare(before: before, after: after))
        #expect(rows.map(\.kind) == [.removed, .added])
        #expect(try await LineDiff.compare(before: before, after: after + "x") == .exceedsBudget)
    }

    @Test func totalLineBudgetCountsBothInputs() async throws {
        let prefix = String(repeating: "\r\n", count: 5_999)
        let before = prefix + "甲\r\n"
        let after = prefix + "乙\r\n"
        let rows = try requireRows(await LineDiff.compare(before: before, after: after))
        #expect(rows.count == 6_001)
        #expect(try await LineDiff.compare(before: before, after: after + "\r") == .exceedsBudget)
    }

    @Test func overBudgetMiddleNeverReturnsPartialRows() async throws {
        let before = "頭\n" + String(repeating: "甲\n", count: 1_001) + "尾"
        let after = "頭\n" + String(repeating: "乙\n", count: 1_001) + "尾"
        #expect(try await LineDiff.compare(before: before, after: after) == .exceedsBudget)
    }

    @Test func sparseEditsBeyondTheQuadraticBudgetKeepExactBytesAndLineNumbers() async throws {
        // Changes at both ends keep all 1,200 common lines inside the comparison middle.
        let shared = (1...600).map { "共通\($0)\r\n\r\n" }.joined()
        let beforeHead = "é"
        let afterHead = "e\u{0301}"
        try #require(beforeHead == afterHead)
        let before = beforeHead + "\r\n" + shared + "削除する行\r\n位置確認\n旧末尾"
        let after = afterHead + "\r\n挿入する行\r" + shared + "位置確認\n新末尾"
        let result = try await LineDiff.compare(before: before, after: after)
        let rows = try requireRows(result)
        let changes = LineDiff.changedRows(in: rows)

        #expect(changes.map(\.kind) == [.removed, .added, .added, .removed, .removed, .added])
        #expect(changes.map(\.beforeLine) == [1, nil, nil, 1_202, 1_204, nil])
        #expect(changes.map(\.afterLine) == [nil, 1, 2, nil, nil, 1_204])
        #expect(changes.map(\.ending) == [.crlf, .crlf, .cr, .crlf, .none, .none])
        let firstShared = try #require(rows.first { $0.text == "共通1" })
        #expect(firstShared.kind == .unchanged && firstShared.beforeLine == 2 && firstShared.afterLine == 3)
        let blank = try #require(rows.first { $0.text.isEmpty })
        #expect(blank.kind == .unchanged && blank.beforeLine == 3 && blank.afterLine == 4)
        let restoredOffset = try #require(rows.first { $0.text == "位置確認" })
        #expect(restoredOffset.kind == .unchanged && restoredOffset.beforeLine == 1_203 && restoredOffset.afterLine == 1_203)
        #expect(rows.map(\.id) == Array(rows.indices))
        #expect(try await LineDiff.compare(before: before, after: after) == result)
        expectReconstruction(rows, before: before, after: after)
    }

    @Test func sparseComparisonRejectsTheFirstEditBeyondItsDistanceBudget() async throws {
        let shared = (1...1_100).map { "共通\($0)\n" }.joined()
        let before = String(repeating: "旧冒頭\n", count: 16) + shared + String(repeating: "旧末尾\n", count: 16)
        let after = String(repeating: "新冒頭\n", count: 16) + shared + String(repeating: "新末尾\n", count: 16)
        let rows = try requireRows(await LineDiff.compare(before: before, after: after))
        #expect(rows.filter { $0.kind == .removed }.count == 32)
        #expect(rows.filter { $0.kind == .added }.count == 32)
        expectReconstruction(rows, before: before, after: after)
        #expect(try await LineDiff.compare(before: before, after: after + "追加") == .exceedsBudget)
    }

    @Test func largeCommonEndsDoNotCountAgainstTheQuadraticBudget() async throws {
        let prefix = String(repeating: "頭\n", count: 1_500)
        let suffix = String(repeating: "尾\r\n", count: 1_500)
        let result = try await LineDiff.compare(before: prefix + "甲\n" + suffix, after: prefix + "乙\n" + suffix)
        let rows = try requireRows(result)

        #expect(rows.count == 3_002)
        #expect(rows.filter { $0.kind == .removed }.map(\.beforeLine) == [1_501])
        #expect(rows.filter { $0.kind == .added }.map(\.afterLine) == [1_501])
    }

    @Test func longLineContentDoesNotMultiplyTheCellBudget() async throws {
        let sharedBytes = String(repeating: "a", count: 1_024)
        let before = String(repeating: sharedBytes + "x\n", count: 1_000)
        let after = String(repeating: sharedBytes + "y\n", count: 1_000)
        let result = try await LineDiff.compare(before: before, after: after)
        let rows = try requireRows(result)

        #expect(rows.count == 2_000)
        #expect(rows.contains { $0.kind == .unchanged } == false)
        expectReconstruction(rows, before: before, after: after)
    }

    @Test func alreadyCancelledTaskThrowsEvenForIdenticalInputs() async {
        let result = await withTaskGroup(of: Bool.self, returning: Bool?.self) { group in
            group.cancelAll()
            group.addTask {
                do {
                    _ = try await LineDiff.compare(before: "同じ", after: "同じ")
                    return false
                } catch is CancellationError {
                    return true
                } catch {
                    Issue.record("Expected CancellationError, got \(error)")
                    return false
                }
            }
            return await group.next()
        }
        #expect(result == true)
    }

    private func requireRows(
        _ result: LineDiff.Result,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [LineDiff.Row] {
        let rows: [LineDiff.Row]? = if case let .rows(rows) = result { rows } else { nil }
        return try #require(rows, "Expected a complete diff", sourceLocation: sourceLocation)
    }

    private func expectReconstruction(
        _ rows: [LineDiff.Row],
        before: String,
        after: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        func source(_ rows: [LineDiff.Row]) -> String {
            rows.map { row in
                let ending = switch row.ending {
                case .none: ""
                case .lf: "\n"
                case .crlf: "\r\n"
                case .cr: "\r"
                }
                return row.text + ending
            }.joined()
        }

        let reconstructedBefore = source(rows.filter { $0.beforeLine != nil })
        let reconstructedAfter = source(rows.filter { $0.afterLine != nil })
        #expect(reconstructedBefore.utf8.elementsEqual(before.utf8), sourceLocation: sourceLocation)
        #expect(reconstructedAfter.utf8.elementsEqual(after.utf8), sourceLocation: sourceLocation)
    }

    @Test func splitRowsPairModifiedLinesWithInlineUTF16Highlights() async throws {
        let before = "共通か\u{3099} 前👩‍💻 終わり"
        let after = "共通か\u{3099} 後👩‍💻 終わり"
        let rows = try requireRows(await LineDiff.compare(before: before, after: after))
        let split = LineDiff.splitRows(from: rows)
        #expect(split.count == 1)
        let row = try #require(split.first)
        #expect(row.kind == .modified)
        #expect(row.beforeLine == 1 && row.afterLine == 1)
        let bSpan = try #require(row.beforeHighlight)
        let aSpan = try #require(row.afterHighlight)
        #expect((before as NSString).substring(with: NSRange(location: bSpan.location, length: bSpan.length)) == "前")
        #expect((after as NSString).substring(with: NSRange(location: aSpan.location, length: aSpan.length)) == "後")
    }

    @Test func displayItemsCollapseContextEmitHeadingBreadcrumbsAndExpandByID() async throws {
        let beforeLines = [
            "# 第一章 桜",
            "行1", "行2", "行3", "行4", "行5", "行6", "行7",
            "修正前の行",
            "後1", "後2"
        ]
        let afterLines = [
            "# 第一章 桜",
            "行1", "行2", "行3", "行4", "行5", "行6", "行7",
            "修正後の行",
            "後1", "後2"
        ]
        let rows = try requireRows(await LineDiff.compare(before: beforeLines.joined(separator: "\n"),
                                                          after: afterLines.joined(separator: "\n")))
        let split = LineDiff.splitRows(from: rows)
        let projected = LineDiff.displayItems(from: split, contextRadius: 2)
        #expect(projected.summary == LineDiff.Summary(addedLines: 0, removedLines: 0, modifiedLines: 1, hunkCount: 1))
        #expect(projected.hunkRowIDs == [8])

        let collapsedID: String? = projected.items.compactMap { item in
            if case let .collapsed(id, _, count) = item {
                #expect(count > 0)
                return id
            }
            return nil
        }.first
        let idToExpand = try #require(collapsedID)

        let hasSection = projected.items.contains { item in
            if case let .section(_, heading) = item { return heading == "第一章 桜" }
            return false
        }
        #expect(hasSection)

        let expanded = LineDiff.displayItems(from: split, contextRadius: 2, expandedCollapseIDs: [idToExpand])
        #expect(expanded.items.contains { if case .collapsed = $0 { return true }; return false } == false)
    }
}
