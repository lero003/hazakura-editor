import AppKit
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
@testable import HazakuraNextEditor
import Testing

@MainActor
struct WorkspaceSourceSearchTests {
    @Test func selectsALiteralMatchOnlyInTheSameCommittedBuffer() async throws {
        let session = WorkspaceSession(source: "")
        let id = try #require(session.tabs.selectedID)
        let source = "# 🌸\r\n[桜](桜.md)\n"
        session.applyCommittedSource(source, to: id)
        let revision = session.tabs.selectedTab?.document.revision
        let recovery = session.tabs.recoveryDrafts
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        #expect(session.isBusy)
        #expect(!session.canEditSource)
        let report = try #require(await session.searchSource(request.id, query: "桜"))
        #expect(report.results.matches.map(\.line) == [2, 2])
        let match = try #require(report.results.matches.last)
        #expect(session.readySourceRevealID == nil)
        #expect(!session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: -1))
        #expect(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: match.id))
        #expect(session.sourceSearchRequest == nil)
        #expect(!session.isBusy)
        #expect(session.takeSourceReveal(request.id, documentID: UUID(), editorSource: source) == nil)
        #expect(session.takeSourceReveal(request.id, documentID: id, editorSource: source) == match.range)
        #expect(session.takeSourceReveal(request.id, documentID: id, editorSource: source) == nil)
        #expect(session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.recoveryDrafts == recovery)
    }

    @Test func returnsToTheOnlyMatchWithoutReopeningTheSearchSheet() async throws {
        let source = "🌸序章\r\n\r\n桜のしおり"
        let session = WorkspaceSession(source: "")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let drafts = session.tabs.recoveryDrafts
        let range = NSRange(location: "🌸序章\r\n\r\n".utf16.count, length: 5)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "桜のしおり"))
        let match = try #require(report.results.matches.first)
        #expect(report.results.matches.count == 1 && !report.results.hasMore)
        try #require(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: match.id))
        #expect(session.sourceRevealNeedsFocus(request.id, documentID: documentID))
        #expect(session.takeSourceReveal(request.id, documentID: documentID, editorSource: source) == range)

        for direction: SourceSearch.Direction in [.next, .previous] {
            try #require(session.canRepeatSourceSearch(direction))
            let lookup = session.repeatSourceSearch(direction) { _, _, _, _ in
                Issue.record("The current result already contains the only match.")
                return nil
            }
            #expect(lookup == nil)
            let next = try #require(session.readySourceRevealID)
            #expect(next != request.id && session.sourceSearchRequest == nil)
            #expect(!session.sourceRevealNeedsFocus(next, documentID: documentID))
            #expect(session.takeSourceReveal(next, documentID: documentID, editorSource: source) == range)
        }
        #expect(session.tabs.selectedTab?.document.source == source && session.tabs.recoveryDrafts == drafts)
        session.applyCommittedSource(source + "\n追記", to: documentID)
        #expect(!session.canRepeatSourceSearch(.next) && !session.canRepeatSourceSearch(.previous))
    }

    @Test(arguments: [false, true])
    func repeatsSearchFromTheSelectedMatchWithoutOpeningAnotherSheet(truncated: Bool) async throws {
        let source = String(repeating: "窓\r\n", count: truncated ? 65 : 3)
        let session = WorkspaceSession(source: "")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: id)
        let drafts = session.tabs.recoveryDrafts
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let result = try #require(await session.searchSource(request.id, query: "窓"))
        let end = try #require(result.results.matches.last)
        let first = try #require(result.results.matches.first)
        try #require(session.selectSourceSearchMatch(request.id, reportID: result.id, matchID: end.id))
        #expect(session.takeSourceReveal(request.id, documentID: id, editorSource: source) == end.range)
        let lastInDocument = NSRange(location: 64 * 3, length: 1)
        let steps: [(SourceSearch.Direction, NSRange)] = truncated
            ? [(.next, lastInDocument), (.next, first.range), (.previous, lastInDocument), (.previous, end.range)]
            : [(.next, first.range), (.previous, end.range)]
        try #require(result.results.allMatches?.count == (truncated ? 65 : 3))
        #expect(result.results.matches.count == (truncated ? 64 : 3))
        #expect(result.results.hasMore == truncated)
        for (direction, expectedRange) in steps {
            try #require(session.canRepeatSourceSearch(direction))
            let lookup = session.repeatSourceSearch(direction) { _, _, _, _ in
                Issue.record("Repeat Find must not rescan a complete search report.")
                return nil
            }
            await lookup?.value
            try #require(lookup == nil)
            let reveal = try #require(session.readySourceRevealID)
            #expect(reveal != request.id && session.sourceSearchRequest == nil)
            #expect(session.takeSourceReveal(reveal, documentID: id, editorSource: source) == expectedRange)
        }
        #expect(session.tabs.recoveryDrafts == drafts)

        session.requestLineJump()
        let line = try #require(session.lineJumpRequest)
        #expect(!session.canRepeatSourceSearch(.previous))
        session.dismissLineJump(line.id)
        session.applyCommittedSource(source + "編集", to: id)
        #expect(!session.canRepeatSourceSearch(.previous))
        session.repeatSourceSearch(.previous)
        #expect(session.readySourceRevealID == nil)
    }

    @Test(arguments: [false, true])
    func resumesCachedSearchAtTheNextMatchAfterATabRoundTrip(selectMatchInOtherTab: Bool) async throws {
        let source = "🌸 窓、窓、窓"
        let session = WorkspaceSession(source: "")
        let original = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: original)
        let revision = try #require(session.tabs.selectedTab?.document.revision)
        // Identical text and revision must not make another document eligible.
        session.newTab()
        let other = try #require(session.tabs.selectedID)
        try #require(other != original)
        session.applyCommittedSource(source, to: other)
        try #require(session.tabs.selectedTab?.document.revision == revision)
        session.selectTab(original)
        try #require(session.tabs.selectedID == original)

        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "窓"))
        try #require(report.results.allMatches?.count == 3)
        try #require(report.results.matches.count == 3)
        let middle = report.results.matches[1]
        try #require(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: middle.id))
        try #require(session.takeSourceReveal(request.id, documentID: original, editorSource: source) == middle.range)
        try #require(session.canRepeatSourceSearch(.next))

        session.selectTab(other)
        try #require(session.tabs.selectedID == other)
        #expect(session.canRepeatSourceSearch(.next) == false)
        #expect(session.canRepeatSourceSearch(.previous) == false)
        let otherLookup = session.repeatSourceSearch(.next) { _, _, _, _ in
            Issue.record("Another tab cannot reuse these search matches.")
            return nil
        }
        await otherLookup?.value
        #expect(otherLookup == nil)
        #expect(session.readySourceRevealID == nil)

        session.requestSourceSearch()
        let otherRequest = try #require(session.sourceSearchRequest)
        let otherReport = try #require(await session.searchSource(otherRequest.id, query: "🌸"))
        if selectMatchInOtherTab {
            let match = try #require(otherReport.results.matches.first)
            try #require(session.selectSourceSearchMatch(otherRequest.id, reportID: otherReport.id, matchID: match.id))
            #expect(session.takeSourceReveal(otherRequest.id, documentID: other, editorSource: source) == match.range)
        } else {
            session.dismissSourceSearch(otherRequest.id)
        }

        session.selectTab(original)
        try #require(session.tabs.selectedID == original)
        try #require(session.tabs.selectedTab?.document.revision == revision)
        #expect(session.readySourceRevealID == nil, "Returning to the tab alone must not move the selection.")
        if selectMatchInOtherTab {
            #expect(!session.canRepeatSourceSearch(.next))
            return
        }
        try #require(session.canRepeatSourceSearch(.next))
        let lookup = session.repeatSourceSearch(.next) { _, _, _, _ in
            Issue.record("A complete cached result must not be scanned again after switching tabs.")
            return nil
        }
        await lookup?.value
        #expect(lookup == nil)
        let reveal = try #require(session.readySourceRevealID)
        #expect(session.sourceSearchRequest == nil)
        #expect(session.takeSourceReveal(reveal, documentID: original, editorSource: source) == report.results.matches[2].range)
    }

    @Test func repeatsFromBothEndsOfAFullyCollectedTenMiBManuscript() async throws {
        // Keep the original admissible while placing the final match far past the listed prefix.
        let byteCount = 10 * 1_024 * 1_024
        let matchingLine = "窓\r\n"
        let fillerLine = String(repeating: "桜", count: 64) + "\r\n"
        let firstMatches = String(repeating: matchingLine, count: 1_023)
        let remainingBytes = byteCount - firstMatches.utf8.count - "窓".utf8.count
        let prefix = firstMatches + String(repeating: fillerLine, count: remainingBytes / fillerLine.utf8.count)
            + String(repeating: "x", count: remainingBytes % fillerLine.utf8.count)
        let source = prefix + "窓"
        try #require(source.utf8.count == byteCount)
        try #require(EditorSourceAdmission.rejection(for: source) == nil)

        let first = NSRange(location: 0, length: 1)
        let penultimate = NSRange(location: 1_022 * matchingLine.utf16.count, length: 1)
        let last = NSRange(location: prefix.utf16.count, length: 1)
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        let revision = try #require(session.tabs.selectedTab?.document.revision)
        let drafts = session.tabs.recoveryDrafts
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "窓"))
        #expect(report.results.matches.count == 64)
        #expect(report.results.hasMore)
        try #require(report.results.allMatches?.count == 1_024)
        #expect(report.results.matches.contains(where: { $0.range == last }) == false)
        #expect(report.results.allMatches?.last?.range == last)
        let firstListed = try #require(report.results.matches.first)
        try #require(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: firstListed.id))
        let initialRange = session.takeSourceReveal(request.id, documentID: id, editorSource: source)
        #expect(initialRange == first)

        let steps: [(SourceSearch.Direction, NSRange)] = [(.previous, last), (.previous, penultimate), (.next, last), (.next, first)]
        for (direction, expectedRange) in steps {
            try #require(session.canRepeatSourceSearch(direction))
            let lookup = session.repeatSourceSearch(direction) { _, _, _, _ in
                Issue.record("Repeat Find must not rescan a complete search report.")
                return nil
            }
            await lookup?.value
            try #require(lookup == nil)
            let reveal = try #require(session.readySourceRevealID)
            #expect(reveal != request.id && session.sourceSearchRequest == nil)
            #expect(session.sourceRevealNeedsFocus(reveal, documentID: id) == false)
            let range = session.takeSourceReveal(reveal, documentID: id, editorSource: source)
            #expect(range == expectedRange)
        }
        #expect(session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    enum OverflowInterruption: CaseIterable, Sendable { case edit, lineJump, reopenFind, roundTrip }

    @Test(.timeLimit(.minutes(1)), arguments: OverflowInterruption.allCases)
    func pendingOverflowLookupCannotOverrideAnotherAction(_ interruption: OverflowInterruption) async throws {
        let source = String(repeating: "窓\n", count: 1_025)
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "窓"))
        try #require(report.results.allMatches == nil)
        #expect(report.results.matches.count == 64)
        #expect(report.results.hasMore)
        let lastListed = try #require(report.results.matches.last)
        try #require(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: lastListed.id))
        #expect(session.takeSourceReveal(request.id, documentID: id, editorSource: source) == lastListed.range)

        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            resume.continuation.finish()
        }
        let lookup = try #require(session.repeatSourceSearch(.next) { source, query, location, direction in
            let result = SourceSearch.adjacentMatch(query, in: source, from: location, direction: direction)
            #expect(result?.range == NSRange(location: 64 * 2, length: 1))
            started.continuation.yield(())
            started.continuation.finish()
            for await _ in resume.stream { break }
            return result
        })
        for await _ in started.stream { break }
        #expect(!session.canRepeatSourceSearch(.next))
        switch interruption {
        case .edit:
            session.applyCommittedSource(source + "追記", to: id)
        case .lineJump:
            session.requestLineJump()
            let line = try #require(session.lineJumpRequest)
            #expect(session.confirmLineJump(line.id, line: 2))
            #expect(session.takeSourceReveal(line.id, documentID: id, editorSource: source) == NSRange(location: 2, length: 0))
        case .reopenFind:
            session.requestSourceSearch()
            let reopened = try #require(session.sourceSearchRequest)
            session.cancelSourceSearch(reopened.id)
        case .roundTrip:
            let revision = try #require(session.tabs.selectedTab?.document.revision)
            session.newTab()
            let other = try #require(session.tabs.selectedID)
            try #require(other != id)
            #expect(session.canRepeatSourceSearch(.next) == false)
            // Stay on the main actor without suspending until the original tab is selected again.
            session.selectTab(id)
            try #require(session.tabs.selectedID == id)
            try #require(session.tabs.selectedTab?.document.revision == revision)
        }
        resume.continuation.finish()
        await lookup.value
        #expect(session.readySourceRevealID == nil)
        let canRepeat = session.canRepeatSourceSearch(.next)
        #expect(canRepeat == (interruption != .edit))
        if interruption == .roundTrip && canRepeat {
            let previous = try #require(report.results.matches.dropLast().last)
            let backLookup = session.repeatSourceSearch(.previous) { _, _, _, _ in
                Issue.record("The pending lookup must not advance beyond the last listed match.")
                return nil
            }
            await backLookup?.value
            #expect(backLookup == nil)
            let reveal = try #require(session.readySourceRevealID)
            #expect(session.takeSourceReveal(reveal, documentID: id, editorSource: source) == previous.range)
        }
    }

    @Test func rejectsSupersededReportsAndDropsPendingResultsOnComposition() async throws {
        let session = WorkspaceSession(source: "あ い あ")
        let id = try #require(session.tabs.selectedID)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let first = try #require(await session.searchSource(request.id, query: "あ"))
        let second = try #require(await session.searchSource(request.id, query: "い"))
        let firstMatch = try #require(first.results.matches.first)
        let secondMatch = try #require(second.results.matches.first)
        #expect(!session.selectSourceSearchMatch(request.id, reportID: first.id, matchID: firstMatch.id))
        session.tabs.setComposing(true, in: id)
        #expect(session.sourceSearchRequest == nil)
        #expect(!session.selectSourceSearchMatch(request.id, reportID: second.id, matchID: secondMatch.id))
        session.requestSourceSearch()
        #expect(session.sourceSearchRequest == nil)
        #expect(session.readySourceRevealID == nil)
    }

    @Test func dismissingReopenedFindKeepsNavigationUntilADifferentQueryCompletes() async throws {
        let query = "が"
        let differentBytes = "か\u{3099}"
        let source = "初稿：\(query) \(differentBytes) \(query) \(differentBytes) \(query)"
        let session = WorkspaceSession(source: source)
        let documentID = try #require(session.tabs.selectedID)
        let drafts = session.tabs.recoveryDrafts
        session.requestSourceSearch()
        let initial = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(initial.id, query: query))
        try #require(report.results.matches.count == 3)
        let selected = report.results.matches[1]
        try #require(session.selectSourceSearchMatch(initial.id, reportID: report.id, matchID: selected.id))
        #expect(session.takeSourceReveal(initial.id, documentID: documentID, editorSource: source) == selected.range)

        session.requestSourceSearch()
        let reopened = try #require(session.sourceSearchRequest)
        #expect(!session.canRepeatSourceSearch(.next))
        // The view resets its local result when the user edits the field without submitting.
        session.resetSourceSearch(reopened.id)
        session.cancelSourceSearch(reopened.id)
        #expect(session.readySourceRevealID == nil)
        try #require(session.canRepeatSourceSearch(.next))
        session.repeatSourceSearch(.next)
        let next = try #require(session.readySourceRevealID)
        #expect(session.takeSourceReveal(next, documentID: documentID, editorSource: source) == report.results.matches[2].range)

        session.requestSourceSearch()
        let same = try #require(session.sourceSearchRequest)
        _ = try #require(await session.searchSource(same.id, query: query))
        session.cancelSourceSearch(same.id)
        try #require(session.canRepeatSourceSearch(.previous))
        session.repeatSourceSearch(.previous)
        let previous = try #require(session.readySourceRevealID)
        #expect(session.takeSourceReveal(previous, documentID: documentID, editorSource: source) == selected.range)

        session.requestSourceSearch()
        let different = try #require(session.sourceSearchRequest)
        let differentReport = try #require(await session.searchSource(different.id, query: differentBytes))
        #expect(differentReport.results.matches.count == 2)
        session.cancelSourceSearch(different.id)
        #expect(!session.canRepeatSourceSearch(.next))
        #expect(session.readySourceRevealID == nil)
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test func reopensFindWithTheLastSubmittedQueryButNotTheOldResults() async throws {
        let source = "初稿の窓"
        let session = WorkspaceSession(source: source)
        let original = try #require(session.tabs.selectedID)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        #expect(request.initialQuery.isEmpty)
        let result = try #require(await session.searchSource(request.id, query: "窓"))
        let match = try #require(result.results.matches.first)
        try #require(session.selectSourceSearchMatch(request.id, reportID: result.id, matchID: match.id))
        _ = session.takeSourceReveal(request.id, documentID: original, editorSource: source)

        let edited = "追記：" + source
        session.applyCommittedSource(edited, to: original)
        let drafts = session.tabs.recoveryDrafts
        #expect(!session.canRepeatSourceSearch(.next))
        session.requestSourceSearch()
        let reopened = try #require(session.sourceSearchRequest)
        #expect(reopened.initialQuery == "窓")
        #expect(session.readySourceRevealID == nil)
        #expect(!session.selectSourceSearchMatch(reopened.id, reportID: result.id, matchID: match.id))
        let updated = try #require(await session.searchSource(reopened.id, query: reopened.initialQuery))
        let updatedMatch = try #require(updated.results.matches.first)
        #expect(updatedMatch.range == NSRange(location: 6, length: 1))
        #expect(await session.searchSource(reopened.id, query: "窓\n") == nil)
        #expect(!session.selectSourceSearchMatch(reopened.id, reportID: updated.id, matchID: updatedMatch.id))
        session.dismissSourceSearch(reopened.id)

        session.newTab()
        session.requestSourceSearch()
        let other = try #require(session.sourceSearchRequest)
        #expect(other.initialQuery.isEmpty)
        let noMatches = try #require(await session.searchSource(other.id, query: "戸"))
        #expect(noMatches.results.matches.isEmpty)
        session.dismissSourceSearch(other.id)
        session.requestSourceSearch()
        let otherAgain = try #require(session.sourceSearchRequest)
        #expect(otherAgain.initialQuery == "戸")
        session.dismissSourceSearch(otherAgain.id)
        session.selectTab(original)
        session.requestSourceSearch()
        #expect(session.sourceSearchRequest?.initialQuery == "窓")
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test func resettingAnInFlightSearchPreventsItsLateReport() async throws {
        let session = WorkspaceSession(source: "窓と戸")
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let started = AsyncStream<Void>.makeStream()
        let resumeScan = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            resumeScan.continuation.finish()
        }
        let obsolete = Task {
            await session.searchSource(request.id, query: "窓") { source, query in
                started.continuation.yield(())
                started.continuation.finish()
                var iterator = resumeScan.stream.makeAsyncIterator()
                _ = await iterator.next()
                return SourceSearch.search(query, in: source)
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        session.resetSourceSearch(request.id)
        let current = try #require(await session.searchSource(request.id, query: "戸"))
        resumeScan.continuation.finish()
        #expect(await obsolete.value == nil)
        let match = try #require(current.results.matches.first)
        #expect(session.selectSourceSearchMatch(request.id, reportID: current.id, matchID: match.id))
        let documentID = try #require(session.tabs.selectedID)
        _ = session.takeSourceReveal(request.id, documentID: documentID, editorSource: "窓と戸")
        session.requestSourceSearch()
        #expect(session.sourceSearchRequest?.initialQuery == "戸")
    }

    @Test(arguments: [false, true])
    func nativeMarkedTextPreventsScanningOrPublishingResults(_ startsDuringScan: Bool) async throws {
        let source = "確定済みの原稿"
        let session = WorkspaceSession(source: "")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: id)
        let drafts = session.tabs.recoveryDrafts
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = NSTextView(frame: frame)
        editor.string = source
        window.contentView = editor
        try #require(window.makeFirstResponder(editor))
        session.window = window
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        func beginComposition() {
            editor.setMarkedText("候補", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        if !startsDuringScan { beginComposition() }
        var scans = 0
        let report = await session.searchSource(request.id, query: "原稿") { source, query in
            scans += 1
            if startsDuringScan {
                await Task.yield()
                beginComposition()
            }
            return SourceSearch.search(query, in: source)
        }
        #expect(scans == (startsDuringScan ? 1 : 0))
        #expect(report == nil)
        try #require(editor.hasMarkedText() && !session.tabs.isComposing)
        #expect(editor.markedRange().length == 2)
        #expect(window.firstResponder === editor)
        #expect(session.sourceSearchRequest?.id == request.id)
        #expect(session.readySourceRevealID == nil)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)

        editor.unmarkText()
        let retry = try #require(await session.searchSource(request.id, query: "原稿"))
        #expect(retry.results.matches.map(\.line) == [1])
        session.dismissSourceSearch(request.id)
    }

    @Test func markedTextInTheSearchSheetBlocksSearchAndNavigation() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let host = ReplacementHost(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { host.simulatedSheet = nil; sheet.close(); host.close() }
        let source = "窓辺\r\nもう一つの窓辺"
        let session = WorkspaceSession(source: source)
        session.window = host
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let input = NSTextView(frame: frame)
        sheet.contentView = input
        try #require(sheet.makeFirstResponder(input))
        host.simulatedSheet = sheet
        let report = try #require(await session.searchSource(request.id, query: "窓辺"))
        let first = try #require(report.results.matches.first)

        input.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(input.hasMarkedText())
        #expect(!session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: first.id))
        #expect(session.readySourceRevealID == nil)
        try #require(session.sourceSearchRequest?.id == request.id)
        let rejected = await session.searchSource(request.id, query: "候補") { _, _ in
            Issue.record("Do not scan while the sheet field has marked text.")
            return nil
        }
        #expect(rejected == nil)
        #expect(input.hasMarkedText())
        #expect(session.tabs.selectedTab?.document.source == source)

        input.unmarkText()
        #expect(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: first.id))
        #expect(session.readySourceRevealID == request.id)
        host.simulatedSheet = nil
        let tabID = try #require(session.tabs.selectedID)
        #expect(session.takeSourceReveal(request.id, documentID: tabID, editorSource: source) == first.range)
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func byteDifferentNativeBufferCannotApplyASelection(_ language: WorkspaceMenuLanguage) async throws {
        let source = "か\u{3099} 原稿"
        let domain = "WorkspaceSourceSearchTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let appearance = try #require(AppearancePreferenceStore(suiteName: domain))
        appearance.saveMenuLanguage(language)
        let session = WorkspaceSession(source: source, appearanceStore: appearance)
        let tab = try #require(session.tabs.selectedTab)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        #expect(request.language == language)
        #expect(request.title == language.title("原稿 \(tab.number)", "Manuscript \(tab.number)", "げんこう \(tab.number)"))
        // A continuation of this sheet should use the same language even if the stored preference changes.
        appearance.saveMenuLanguage(language == .english ? .japanese : .english)
        let report = try #require(await session.searchSource(request.id, query: "原稿"))
        let match = try #require(report.results.matches.first)
        #expect(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: match.id))
        #expect(session.takeSourceReveal(request.id, documentID: tab.id, editorSource: "が 原稿") == nil)
        #expect(session.readySourceRevealID == nil)
        #expect(session.fileNotice == language.title("原稿が変わったため、検索結果に移動していません。",
            "The manuscript changed. The cursor was not moved to the match.",
            "げんこうがかわったため、けんさくけっかにいどうしていません。"))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
    }

    @Test func aDeferredReplacementReportsRejectionInTheSearchLanguage() async throws {
        _ = NSApplication.shared
        let domain = "WorkspaceSourceSearchTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let appearance = try #require(AppearancePreferenceStore(suiteName: domain))
        appearance.saveMenuLanguage(.english)
        let source = "元の原稿"
        let session = WorkspaceSession(source: source, appearanceStore: appearance)
        let tab = try #require(session.tabs.selectedTab)
        let host = ReplacementHost(contentRect: .init(x: 0, y: 0, width: 300, height: 200),
                                   styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let editor = NSTextView(frame: host.contentLayoutRect)
        editor.string = "別の本文"
        host.contentView = editor
        session.window = host
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "原稿"))
        let match = try #require(report.results.matches.first)
        try #require(session.requestSourceReplacement(request.id, reportID: report.id, matchID: match.id, text: "変更"))
        let pending = try #require(session.readySourceReplacementID)

        appearance.saveMenuLanguage(.kana)
        session.performSourceReplacement(pending, documentID: tab.id, in: editor)

        #expect(session.readySourceReplacementID == nil)
        #expect(session.fileNotice == "The manuscript or its input state could not be verified. Nothing was replaced.")
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect(editor.string == "別の本文")
    }

    @Test(arguments: ["Moon", "", String(repeating: "長めの置換文", count: 40)], [false, true])
    func replacementUsesOneNativeEditAndUndo(_ replacement: String, all: Bool) async throws {
        _ = NSApplication.shared
        let prefix = all ? String(repeating: "花。\r\n", count: 63) : ""
        let source = prefix + "桜\r\n花と🌸か\u{3099}\r花\n"
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        var commits = 0
        let coordinator = TextKitEditor.Coordinator(canEdit: { session.canEditSource }) { source in
            commits += 1
            session.applyCommittedSource(source, to: id)
        }
        let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
        let editor = try #require(scroll.documentView as? NSTextView)
        let window = ReplacementHost(contentRect: .init(x: 0, y: 0, width: 300, height: 200),
                                     styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = scroll
        try #require(window.makeFirstResponder(editor))
        session.window = window
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "花"))
        let match = try #require(report.results.matches.last)
        func approve() -> Bool {
            if all { return session.requestAllSourceReplacements(request.id, reportID: report.id, text: replacement) }
            return session.requestSourceReplacement(request.id, reportID: report.id, matchID: match.id, text: replacement)
        }
        window.simulatedSheet = NSWindow()
        try #require(approve())
        let pending = try #require(session.readySourceReplacementID)
        session.performSourceReplacement(pending, documentID: id, in: editor)
        #expect(session.readySourceReplacementID == pending)
        #expect(editor.string.utf8.elementsEqual(source.utf8))
        window.simulatedSheet = nil
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect(!approve())
        session.performSourceReplacement(pending, documentID: id, in: editor)
        let first = all ? replacement : "花"
        let expectedPrefix = all ? String(repeating: "\(replacement)。\r\n", count: 63) : ""
        let expected = expectedPrefix + "桜\r\n\(first)と🌸か\u{3099}\r\(replacement)\n"
        #expect(commits == 1)
        #expect(editor.string.utf8.elementsEqual(expected.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(session.tabs.recoveryDraft(for: id)?.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(session.readySourceReplacementID == nil)
        let undo = try #require(editor.undoManager)
        try #require(undo.canUndo)
        undo.undo()
        #expect(editor.string.utf8.elementsEqual(source.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(!undo.canUndo)
        if all {
            try #require(undo.canRedo)
            undo.redo()
            #expect(editor.string.utf8.elementsEqual(expected.utf8))
        }
    }

    @Test(arguments: [64, 65, 1_024, 1_025])
    func replaceAllRequiresACompleteCurrentReport(_ count: Int) async throws {
        let source = String(repeating: "花 ", count: count)
        let session = WorkspaceSession(source: source)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let obsolete = try #require(await session.searchSource(request.id, query: "花"))
        let report = try #require(await session.searchSource(request.id, query: "花"))
        #expect(report.results.matches.count == 64)
        #expect(report.results.hasMore == (count > 64))
        #expect(report.results.allMatches?.count == (count <= 1_024 ? count : nil))
        #expect(!session.requestAllSourceReplacements(request.id, reportID: obsolete.id, text: "桜"))
        #expect(!session.requestAllSourceReplacements(request.id, reportID: report.id, text: "花"))
        #expect(!session.requestAllSourceReplacements(request.id, reportID: report.id, text: "\u{2028}"))
        let accepted = session.requestAllSourceReplacements(request.id, reportID: report.id, text: "桜")
        #expect(accepted == (count <= 1_024))
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect((session.readySourceReplacementID != nil) == accepted)
        if count == 1_025 {
            #expect(session.sourceSearchRequest?.id == request.id)
            let first = try #require(report.results.matches.first)
            #expect(session.requestSourceReplacement(request.id, reportID: report.id, matchID: first.id, text: "桜"))
        }
    }

    @Test func replaceAllRejectsAnOversizedResultWithoutConsumingTheSearch() async throws {
        let source = "!!" + String(repeating: "a", count: SelectedTextFile.byteLimit - 2)
        let session = WorkspaceSession(source: source)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "!"))
        #expect(!session.requestAllSourceReplacements(request.id, reportID: report.id, text: "桜"))
        #expect(session.sourceSearchRequest?.id == request.id)
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect(session.readySourceReplacementID == nil)
    }

    @Test func replaceAllRejectsAPartialParagraphOverflowButKeepsTheSingleReplacementAvailable() async throws {
        let source = "!!" + String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - 3)
        let session = WorkspaceSession(source: source)
        let before = try #require(session.tabs.selectedTab?.document)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "!"))
        let first = try #require(report.results.matches.first)
        var rejection: EditorSourceAdmission.Rejection?

        let accepted = session.requestAllSourceReplacements(request.id, reportID: report.id, text: "xx") { rejection = $0 }
        #expect(!accepted)
        #expect(rejection == .paragraphTooLong)
        #expect(session.sourceSearchRequest?.id == request.id)
        #expect(session.readySourceReplacementID == nil)
        #expect(session.tabs.selectedTab?.document.revision == before.revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.requestSourceReplacement(request.id, reportID: report.id, matchID: first.id, text: "xx"))
        #expect(session.readySourceReplacementID == request.id)
    }

    @Test func replacementRejectsStaleReportsAndIsRetiredWhenTheSourceChanges() async throws {
        let session = WorkspaceSession(source: "原稿と原稿")
        let id = try #require(session.tabs.selectedID)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let obsolete = try #require(await session.searchSource(request.id, query: "原稿"))
        let report = try #require(await session.searchSource(request.id, query: "と"))
        let staleMatch = try #require(obsolete.results.matches.first)
        let match = try #require(report.results.matches.first)
        #expect(!session.requestSourceReplacement(request.id, reportID: obsolete.id, matchID: staleMatch.id, text: "置換"))
        #expect(!session.requestSourceReplacement(request.id, reportID: report.id, matchID: match.id, text: "と"))
        for rejected in ["\u{0}", "\r", "\u{85}", "\u{2028}", "\u{2029}", String(repeating: "x", count: SourceSearch.inputByteLimit + 1)] {
            #expect(!session.requestSourceReplacement(request.id, reportID: report.id, matchID: match.id, text: rejected))
        }
        try #require(session.requestSourceReplacement(request.id, reportID: report.id, matchID: match.id, text: "の"))
        try #require(session.readySourceReplacementID != nil)
        session.applyCommittedSource("新しい原稿", to: id)
        session.applyCommittedSource("原稿と原稿", to: id)
        #expect(session.readySourceReplacementID == nil)
    }

    @Test(arguments: [false, true])
    func replacementCannotCrossWorkspaceWindows(approvedBeforeSwitch: Bool) async throws {
        _ = NSApplication.shared
        let host = ReplacementHost(contentRect: .init(x: 0, y: 0, width: 300, height: 200),
                                   styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let session = WorkspaceSession(source: "原稿")
        session.window = host
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "原稿"))
        let match = try #require(report.results.matches.first)
        if approvedBeforeSwitch {
            try #require(session.requestSourceReplacement(request.id, reportID: report.id, matchID: match.id, text: "変更"))
            try #require(session.readySourceReplacementID != nil)
        }
        session.window = nil
        session.window = host
        #expect(session.readySourceReplacementID == nil)
        #expect(session.sourceSearchRequest == nil)
        #expect(!session.requestSourceReplacement(request.id, reportID: report.id, matchID: match.id, text: "変更"))
        #expect(session.tabs.selectedTab?.document.source == "原稿")
    }

    private final class ReplacementHost: NSWindow {
        var simulatedSheet: NSWindow?
        override var attachedSheet: NSWindow? { simulatedSheet }
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    @Test func cancellationAndRevisionChangesRejectSearchResults() async throws {
        let source = "元の原稿"
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "原稿"))
        let match = try #require(report.results.matches.first)
        session.dismissSourceSearch(request.id)
        #expect(!session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: match.id))
        session.requestSourceSearch()
        let active = try #require(session.sourceSearchRequest)
        let current = try #require(await session.searchSource(active.id, query: "原稿"))
        session.applyCommittedSource(source + "。", to: id)
        session.applyCommittedSource(source, to: id)
        #expect(!session.selectSourceSearchMatch(active.id, reportID: current.id, matchID: match.id))
        #expect(session.readySourceRevealID == nil)
    }
}
