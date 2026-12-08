import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspaceBookSessionTests {
    @Test func viewMenuSeparatesFolderReadingFromOpenManuscripts() throws {
        _ = NSApplication.shared
        let delegate = ScratchApplicationDelegate(source: "合成原稿")
        let menu = try #require(delegate.makeMainMenu().item(withTitle: "表示")?.submenu)
        let openTabs = try #require(menu.item(withTitle: "開いている原稿を続けて読む…"))
        let folder = try #require(menu.item(withTitle: "表示中のフォルダの原稿を続けて読む…"))
        #expect(folder.target === delegate)
        #expect(folder.action != nil && folder.action != openTabs.action)
        #expect(folder.keyEquivalent.isEmpty)
        #expect(delegate.validateMenuItem(folder) == false)
    }

    @Test func readsNineSavedChaptersWithoutChangingEightEditorTabs() async throws {
        try await withVisibleChapterFolder(chapterCount: 9) { fixture in
            let session = fixture.session
            let scratchID = try #require(session.tabs.selectedID)
            let firstChapter = try #require(fixture.chapters.first)
            session.requestOpenForEditing()
            let openID = try #require(session.openRequest)
            await session.openSelectedFileForEditing(openID) { _ in SelectedOpenAccess(droppedURL: firstChapter.url) }
            let chapterTab = try #require(session.tabs.selectedTab)
            try #require(chapterTab.id != scratchID)
            let baseline = try #require(chapterTab.originalSaveBaseline)

            session.applyCommittedSource("名前のない下書き か\u{3099}\r\n", to: scratchID)
            session.applyCommittedSource("# 保存していない章\r\n\r\n下書きだけの本文", to: chapterTab.id)
            await fixture.recovery.waitForCurrentWorker()
            for _ in 2..<ScratchTabs.limit { session.newTab() }
            session.selectTab(chapterTab.id)
            let tabs = session.tabs.tabs
            try #require(tabs.count == ScratchTabs.limit)
            try #require(session.tabs.canCreateTab == false)
            try #require(session.tabs.selectedID == chapterTab.id)
            let drafts = session.tabs.recoveryDrafts
            let storedDrafts = try await fixture.store.drafts()
            try #require(drafts.count == 2 && storedDrafts.count == 2)
            try #require(drafts.allSatisfy { storedDrafts.contains($0) })

            #expect(session.canPreviewWorkspaceBook)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            #expect(request.folderName == "章")
            #expect(Set(request.entries.map(\.id)) == Set(fixture.chapters.map(\.entryID)))
            // Follow the reader's explicit order, not the order in the folder listing.
            let last = try #require(fixture.chapters.last)
            let orderedChapters = Array(fixture.chapters.dropLast().reversed()) + [last]
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: orderedChapters.map(\.folderID)))
            for chapter in orderedChapters {
                let result = try await session.loadWorkspaceBookChapter(request.id, chapterID: chapter.folderID)
                expectSavedChapter(result, matches: chapter)
                #expect(session.tabs.selectedID == chapterTab.id)
            }
            session.dismissWorkspaceBook(request.id)
            #expect(session.workspaceBookRequest == nil)
            #expect(session.isBusy == false)

            #expect(session.tabs.selectedID == chapterTab.id)
            #expect(session.tabs.tabs.map(\.id) == tabs.map(\.id))
            #expect(session.tabs.tabs.map(\.isDirty) == tabs.map(\.isDirty))
            #expect(session.tabs.tabs.map(\.document.revision) == tabs.map(\.document.revision))
            #expect(session.tabs.tabs.map { Data($0.document.source.utf8) } == tabs.map { Data($0.document.source.utf8) })
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
            #expect(session.tabs.recoveryDrafts == drafts)
            await fixture.recovery.waitForCurrentWorker()
            #expect(try await fixture.store.drafts() == storedDrafts)
            for chapter in fixture.chapters {
                #expect(try Data(contentsOf: chapter.url) == chapter.bytes, "Chapter \(chapter.number) on disk changed.")
            }
        }
    }

    @Test(arguments: [200 * 1_024, 10 * 1_024 * 1_024])
    func readsALongSavedChapterAndReturnsToTheNeighborWithoutOpeningTabs(_ byteCount: Int) async throws {
        let prefix = "# 長い保存版\r\n\r\n"
        let block = String(repeating: "庭の桜が風に揺れています。", count: 10) + "\r\n\r\n"
        let end = "\r\n\r\n## 長い章の末尾\r\n"
        let (count, remainder) = (byteCount - prefix.utf8.count - end.utf8.count).quotientAndRemainder(dividingBy: block.utf8.count)
        let source = prefix + String(repeating: block, count: count) + String(repeating: "x", count: remainder) + end
        let bytes = Data(source.utf8)
        try await withVisibleChapterFolder(chapterCount: 2, firstChapterBytes: bytes) { fixture in
            let session = fixture.session
            let first = fixture.chapters[0]
            let last = fixture.chapters[1]
            let selected = try #require(session.tabs.selectedID)
            session.applyCommittedSource("保持する下書き", to: selected)
            await fixture.recovery.waitForCurrentWorker()
            let drafts = session.tabs.recoveryDrafts
            let stored = try await fixture.store.drafts()
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            defer { session.dismissWorkspaceBook(request.id) }
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: [first.folderID, last.folderID]))
            let result = try await session.loadWorkspaceBookChapter(request.id, chapterID: first.folderID)
            if byteCount <= 256 * 1_024 {
                guard case let .rendered(blocks) = result else { Issue.record("Expected a formatted chapter"); return }
                #expect(blocks.last?.runs.map(\.text).joined() == "長い章の末尾")
            } else {
                guard case let .plainSource(plain) = result else { Issue.record("Expected the complete plain chapter"); return }
                #expect(plain.utf8.elementsEqual(source.utf8))
                #expect(plain.hasSuffix(end))
            }
            expectSavedChapter(try await session.loadWorkspaceBookChapter(request.id, chapterID: last.folderID), matches: last)
            #expect(session.tabs.tabs.map(\.id) == [selected])
            #expect(session.tabs.selectedID == selected)
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(try await fixture.store.drafts() == stored)
            #expect(try Data(contentsOf: first.url) == bytes)
            #expect(try Data(contentsOf: last.url) == last.bytes)
        }
    }

    @Test func acceptsOneHundredChaptersWithoutOpeningTheUnvisitedOnes() async throws {
        try await withVisibleChapterFolder(chapterCount: 101) { fixture in
            let session = fixture.session
            let selectedTab = try #require(session.tabs.selectedID)
            let ordered = Array(fixture.chapters.prefix(100))
            let unvisited = ordered[49]
            let last = try #require(ordered.last)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            defer { session.dismissWorkspaceBook(request.id) }
            #expect(request.entries.count == 101)
            #expect(!session.confirmWorkspaceBook(request.id, chapterIDs: fixture.chapters.map(\.folderID)))

            // Change the version of an unvisited chapter without invalidating the directory listing.
            do {
                let writer = try FileHandle(forWritingTo: unvisited.url)
                defer { try? writer.close() }
                _ = try writer.seekToEnd()
                try writer.write(contentsOf: Data("外部の追記".utf8))
            }
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: ordered.map(\.folderID)))
            let result = try await session.loadWorkspaceBookChapter(request.id, chapterID: last.folderID)
            expectSavedChapter(result, matches: last)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: unvisited.folderID)
            }
            let first = try #require(ordered.first)
            expectSavedChapter(try await session.loadWorkspaceBookChapter(request.id, chapterID: first.folderID), matches: first)
            #expect(session.tabs.tabs.map(\.id) == [selectedTab])
            #expect(session.tabs.selectedID == selectedTab)
        }
    }

    @Test func bulkSelectionPreservesTheChosenOrderAndNeverTruncatesAnOverfullList() async throws {
        try await withVisibleChapterFolder(chapterCount: 101) { fixture in
            let session = fixture.session
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            defer { session.dismissWorkspaceBook(request.id) }
            let candidates = Array(request.entries.prefix(100))
            try #require(candidates.count == 100 && request.entries.count == 101)
            let chosen = [candidates[99], candidates[2]]
            #expect(WorkspaceBookReaderView.selectionIncludingAll(chosen, candidates: request.entries) == nil)
            let all = try #require(WorkspaceBookReaderView.selectionIncludingAll([], candidates: candidates))
            #expect(all.map(\.id) == candidates.map(\.id))
            let extended = try #require(WorkspaceBookReaderView.selectionIncludingAll(chosen, candidates: candidates))
            let expected = chosen.map(\.id) + candidates.enumerated().compactMap { index, entry in
                index == 99 || index == 2 ? nil : entry.id
            }
            #expect(extended.map(\.id) == expected)
        }
    }

    @Test func filteredBulkSelectionAppendsOnlyUnselectedNameAndParentMatchesInCandidateOrder() {
        let firstPrior = workspaceBookChoice("Later.md", in: "Notes")
        let secondPrior = workspaceBookChoice("Earlier.md", in: "Notes")
        let chosenMatch = workspaceBookChoice("Zulu.md", in: "Draft/Reviewed")
        let parentMatch = workspaceBookChoice("Zulu.md", in: "Draft")
        let nameMatch = workspaceBookChoice("Draft.md", in: "Notes")
        let rootNonmatch = workspaceBookChoice("Unrelated.md")
        let candidates = [secondPrior, chosenMatch, parentMatch, rootNonmatch, nameMatch, firstPrior]
        let chosen = [firstPrior, secondPrior, chosenMatch]
        let selectedIDs = Set(chosen.map(\.id))
        let topLevelLabel = "Top level"

        let remaining = WorkspaceBookReaderView.remainingChoices(
            in: candidates, excluding: selectedIDs, filter: "Draft", topLevelLabel: topLevelLabel
        )
        #expect(remaining.map(\.id) == [parentMatch.id, nameMatch.id])
        let extended = WorkspaceBookReaderView.selectionIncludingRemaining(chosen, remaining: remaining)
        #expect(extended?.map(\.id) == [firstPrior.id, secondPrior.id, chosenMatch.id, parentMatch.id, nameMatch.id])

        let rootMatches = WorkspaceBookReaderView.remainingChoices(
            in: candidates, excluding: selectedIDs, filter: topLevelLabel, topLevelLabel: topLevelLabel
        )
        #expect(rootMatches.map(\.id) == [rootNonmatch.id])
    }

    @Test func bulkSelectionAcceptsExactlyOneHundredChaptersAndDoesNotTruncateOverflow() {
        let chosen = [workspaceBookChoice("Later.md"), workspaceBookChoice("Earlier.md")]
        let matches = (1...99).map { workspaceBookChoice("Draft \($0).md") }
        let fittingMatches = Array(matches.dropLast())
        let atLimit = WorkspaceBookReaderView.selectionIncludingRemaining(chosen, remaining: fittingMatches)
        #expect(atLimit?.map(\.id) == (chosen + fittingMatches).map(\.id))
        #expect(WorkspaceBookReaderView.selectionIncludingRemaining(chosen, remaining: matches) == nil)
    }

    private func workspaceBookChoice(_ name: String, in parentPath: String = "") -> WorkspaceSession.WorkspaceBookChoice {
        .init(id: .workspace(UUID()), name: name, parentPath: parentPath)
    }

    @Test func onlyConfirmedChaptersOfTheCurrentRequestCanLoad() async throws {
        try await withVisibleChapterFolder(chapterCount: 3) { fixture in
            let session = fixture.session
            let chosen = Array(fixture.chapters.prefix(2))
            let first = try #require(chosen.first)
            let excluded = try #require(fixture.chapters.last)
            let selectedIDs = chosen.map(\.folderID)

            session.requestWorkspaceBook()
            let old = try #require(session.workspaceBookRequest)
            try #require(old.entries.contains { $0.id == excluded.entryID })
            await #expect(throws: (any Error).self, "Reading before confirmation must fail.") {
                _ = try await session.loadWorkspaceBookChapter(old.id, chapterID: first.folderID)
            }
            try #require(session.confirmWorkspaceBook(old.id, chapterIDs: selectedIDs))
            await #expect(throws: (any Error).self, "A listed but unselected chapter must not load.") {
                _ = try await session.loadWorkspaceBookChapter(old.id, chapterID: excluded.folderID)
            }
            session.dismissWorkspaceBook(old.id)

            session.requestWorkspaceBook()
            let current = try #require(session.workspaceBookRequest)
            try #require(current.id != old.id)
            #expect(session.confirmWorkspaceBook(old.id, chapterIDs: selectedIDs) == false)
            try #require(session.confirmWorkspaceBook(current.id, chapterIDs: selectedIDs))
            session.dismissWorkspaceBook(old.id)
            #expect(session.workspaceBookRequest?.id == current.id)
            await #expect(throws: (any Error).self, "A stale request cannot borrow the current chapter selection.") {
                _ = try await session.loadWorkspaceBookChapter(old.id, chapterID: first.folderID)
            }
            let result = try await session.loadWorkspaceBookChapter(current.id, chapterID: first.folderID)
            expectSavedChapter(result, matches: first)
            session.dismissWorkspaceBook(current.id)
            await #expect(throws: (any Error).self, "A dismissed request must not read again.") {
                _ = try await session.loadWorkspaceBookChapter(current.id, chapterID: first.folderID)
            }
        }
    }

    @Test func returningToFolderChapterSelectionRequiresReconfirmationWithoutChangingEditorState() async throws {
        try await withVisibleChapterFolder(chapterCount: 3) { fixture in
            let session = fixture.session
            let removed = fixture.chapters[0]
            let retained = fixture.chapters[1]
            let added = fixture.chapters[2]
            let scratchID = try #require(session.tabs.selectedID)
            session.requestOpenForEditing()
            let openID = try #require(session.openRequest)
            await session.openSelectedFileForEditing(openID) { _ in SelectedOpenAccess(droppedURL: removed.url) }
            let original = try #require(session.tabs.selectedTab)
            let baseline = try #require(original.originalSaveBaseline)
            session.applyCommittedSource("名前のない下書き か\u{3099}\r\n", to: scratchID)
            session.applyCommittedSource("# 未保存の章\r\n\r\n下書きだけの本文", to: original.id)
            await fixture.recovery.waitForCurrentWorker()
            let tabs = session.tabs.tabs
            let drafts = session.tabs.recoveryDrafts
            let storedDrafts = try await fixture.store.drafts()
            try #require(drafts.count == 2 && storedDrafts.count == 2)

            session.requestWorkspaceBook()
            let stale = try #require(session.workspaceBookRequest)
            session.dismissWorkspaceBook(stale.id)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            try #require(request.id != stale.id)
            defer { session.dismissWorkspaceBook(request.id) }

            #expect(session.returnToWorkspaceBookSelection(request.id) == false, "There is no confirmation to drop yet.")
            let initial = [removed.folderID, retained.folderID]
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: initial))
            #expect(session.returnToWorkspaceBookSelection(stale.id) == false)
            expectSavedChapter(try await session.loadWorkspaceBookChapter(request.id, chapterID: removed.folderID), matches: removed)

            try #require(session.returnToWorkspaceBookSelection(request.id))
            #expect(session.workspaceBookRequest?.id == request.id)
            #expect(session.workspaceBookRequest?.entries.map(\.id) == request.entries.map(\.id))
            #expect(session.returnToWorkspaceBookSelection(request.id) == false)
            for chapterID in initial {
                await #expect(throws: CancellationError.self, "No previously confirmed chapter may load until reconfirmation.") {
                    _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: chapterID)
                }
            }

            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: [added.folderID, retained.folderID]))
            await #expect(throws: CancellationError.self, "The removed chapter is still listed but is no longer selected.") {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: removed.folderID)
            }
            for chapter in [added, retained] {
                expectSavedChapter(try await session.loadWorkspaceBookChapter(request.id, chapterID: chapter.folderID), matches: chapter)
            }

            #expect(session.tabs.selectedID == original.id)
            #expect(session.tabs.tabs.map(\.id) == tabs.map(\.id))
            #expect(session.tabs.tabs.map(\.isDirty) == tabs.map(\.isDirty))
            #expect(session.tabs.tabs.map(\.document.revision) == tabs.map(\.document.revision))
            #expect(session.tabs.tabs.map { Data($0.document.source.utf8) } == tabs.map { Data($0.document.source.utf8) })
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
            #expect(session.tabs.recoveryDrafts == drafts)
            await fixture.recovery.waitForCurrentWorker()
            #expect(try await fixture.store.drafts() == storedDrafts)
            for chapter in fixture.chapters {
                #expect(try Data(contentsOf: chapter.url) == chapter.bytes, "Chapter \(chapter.number) on disk changed.")
            }
        }
    }

    @Test func losingTheDocumentsPaneRetiresTheBookRequest() async throws {
        try await withVisibleChapterFolder(chapterCount: 2) { fixture in
            let session = fixture.session
            let chapter = try #require(fixture.chapters.first)
            let selectedIDs = fixture.chapters.map(\.folderID)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: selectedIDs))
            let result = try await session.loadWorkspaceBookChapter(request.id, chapterID: chapter.folderID)
            expectSavedChapter(result, matches: chapter)

            session.workspaceDocumentsLayoutChanged(width: nil)
            #expect(session.workspaceBookRequest == nil)
            #expect(session.canPreviewWorkspaceBook == false)
            #expect(session.returnToWorkspaceBookSelection(request.id) == false)
            session.requestWorkspaceBook()
            #expect(session.workspaceBookRequest == nil)
            await #expect(throws: (any Error).self) {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: chapter.folderID)
            }

            session.workspaceDocumentsLayoutChanged(width: 950)
            session.requestWorkspaceBook()
            let fresh = try #require(session.workspaceBookRequest)
            try #require(fresh.id != request.id)
            defer { session.dismissWorkspaceBook(fresh.id) }
            try #require(session.confirmWorkspaceBook(fresh.id, chapterIDs: selectedIDs))
            let reopened = try await session.loadWorkspaceBookChapter(fresh.id, chapterID: chapter.folderID)
            expectSavedChapter(reopened, matches: chapter)
        }
    }

    @Test func aChangedChapterDoesNotStopAnotherConfirmedChapter() async throws {
        try await withVisibleChapterFolder(chapterCount: 2) { fixture in
            let session = fixture.session
            let changed = try #require(fixture.chapters.first)
            let unchanged = try #require(fixture.chapters.last)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            defer { session.dismissWorkspaceBook(request.id) }
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: fixture.chapters.map(\.folderID)))

            // Modify only this file's version; replacing its directory entry would also change the parent.
            let appended = Data("\r\n外部編集で追記".utf8)
            do {
                let writer = try FileHandle(forWritingTo: changed.url)
                defer { try? writer.close() }
                _ = try writer.seekToEnd()
                try writer.write(contentsOf: appended)
            }
            await #expect(throws: (any Error).self, "A chapter changed after confirmation must fail to load.") {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: changed.folderID)
            }
            #expect(session.workspaceBookRequest?.id == request.id)
            let result = try await session.loadWorkspaceBookChapter(request.id, chapterID: unchanged.folderID)
            expectSavedChapter(result, matches: unchanged)
            #expect(try Data(contentsOf: changed.url) == changed.bytes + appended)
            #expect(try Data(contentsOf: unchanged.url) == unchanged.bytes)
        }
    }

    @Test func workspaceScanIsExplicitAndDistinguishesSameNamedSavedChapters() async throws {
        try await withVisibleChapterFolder(chapterCount: 2) { fixture in
            let session = fixture.session
            let selectedTab = try #require(session.tabs.selectedID)
            let child = try #require(fixture.chapters.first)
            session.applyCommittedSource("保存しない本文", to: selectedTab)
            await fixture.recovery.waitForCurrentWorker()
            let savedDrafts = try await fixture.store.drafts()
            try #require(savedDrafts.count == 1)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            #expect(session.workspaceBookWideChoices == nil)
            try await session.scanWorkspaceBookCandidates(request.id)
            let choices = try #require(session.workspaceBookWideChoices)
            let rootChoice = try #require(choices.first { $0.name == "1.md" && $0.parentPath.isEmpty })
            let childChoice = try #require(choices.first { $0.name == "1.md" && $0.parentPath == "章" })
            let excluded = try #require(choices.first { $0.name == "2.md" })
            #expect(rootChoice.id != childChoice.id)
            #expect(!session.workspaceBookWideIsPartial)
            #expect(!session.confirmWorkspaceBook(request.id, chapterIDs: [rootChoice.id, .workspace(UUID())]))
            #expect(!session.confirmWorkspaceBook(request.id, chapterIDs: [rootChoice.id, .folder(child.entryID)]))
            #expect(!session.confirmWorkspaceBook(request.id, chapterIDs: [rootChoice.id, rootChoice.id]))
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: [rootChoice.id, childChoice.id]))
            await #expect(throws: CancellationError.self) {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: excluded.id)
            }
            let rootContent = try await session.loadWorkspaceBookChapter(request.id, chapterID: rootChoice.id)
            guard case let .rendered(rootBlocks) = rootContent else { Issue.record("Expected a formatted root chapter"); return }
            #expect(rootBlocks.map { $0.runs.map(\.text).joined() } == ["章フォルダの外"])
            expectSavedChapter(try await session.loadWorkspaceBookChapter(request.id, chapterID: childChoice.id), matches: child)
            session.dismissWorkspaceBook(request.id)
            #expect(session.workspaceBookWideChoices == nil)
            #expect(session.tabs.tabs.map(\.id) == [selectedTab])
            #expect(session.tabs.selectedTab?.document.source == "保存しない本文")
            #expect(try await fixture.store.drafts() == savedDrafts)
            for chapter in fixture.chapters { #expect(try Data(contentsOf: chapter.url) == chapter.bytes) }
        }
    }

    @Test func cancelKeepsTheCurrentWorkspaceBookWhileItsSheetHasMarkedText() async throws {
        try await withVisibleChapterFolder(chapterCount: 2) { fixture in
            let session = fixture.session
            session.requestWorkspaceBook()
            let stale = try #require(session.workspaceBookRequest)
            session.dismissWorkspaceBook(stale.id)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            try #require(request.id != stale.id)
            defer { session.dismissWorkspaceBook(request.id) }
            try await session.scanWorkspaceBookCandidates(request.id)
            let candidateIDs = try #require(session.workspaceBookWideChoices).map(\.id)
            try #require(candidateIDs.count == 3)

            try withMarkedWorkspaceBookFilter(in: fixture.window) { sheet, input in
                let markedRange = input.markedRange()
                session.cancelWorkspaceBook(request.id)
                #expect(session.workspaceBookRequest?.id == request.id)
                #expect(session.workspaceBookWideChoices?.map(\.id) == candidateIDs)
                #expect(sheet.firstResponder === input && input.hasMarkedText() && input.markedRange() == markedRange)

                input.unmarkText()
                try #require(input.hasMarkedText() == false)
                session.cancelWorkspaceBook(stale.id)
                #expect(session.workspaceBookRequest?.id == request.id)
                #expect(session.workspaceBookWideChoices?.map(\.id) == candidateIDs)

                session.cancelWorkspaceBook(request.id)
                #expect(session.workspaceBookRequest == nil)
                #expect(session.workspaceBookWideChoices == nil)
                #expect(session.isBusy == false)
            }
        }
    }

    @Test func confirmKeepsWorkspaceBookSelectionUnconfirmedWhileItsSheetHasMarkedText() async throws {
        try await withVisibleChapterFolder(chapterCount: 2) { fixture in
            let session = fixture.session
            let selectedTab = try #require(session.tabs.selectedID)
            let source = try #require(session.tabs.selectedTab?.document.source)
            let childChapter = try #require(fixture.chapters.first)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            defer { session.dismissWorkspaceBook(request.id) }
            try await session.scanWorkspaceBookCandidates(request.id)
            let choices = try #require(session.workspaceBookWideChoices)
            let root = try #require(choices.first { $0.name == "1.md" && $0.parentPath.isEmpty })
            let child = try #require(choices.first { $0.name == "1.md" && $0.parentPath == "章" })
            let chapterIDs = [child.id, root.id]

            try withMarkedWorkspaceBookFilter(in: fixture.window) { sheet, input in
                let markedRange = input.markedRange()
                let selectedRange = input.selectedRange()
                let filterText = input.string
                try #require(session.confirmWorkspaceBook(request.id, chapterIDs: chapterIDs) == false,
                             "A valid chapter selection must not be confirmed while the filter has marked text.")
                #expect(session.workspaceBookRequest?.id == request.id)
                #expect(session.workspaceBookRequest?.entries.map(\.id) == request.entries.map(\.id))
                #expect(session.workspaceBookWideChoices?.map(\.id) == choices.map(\.id))
                #expect(sheet.firstResponder === input && input.hasMarkedText())
                #expect(input.markedRange() == markedRange)
                #expect(input.selectedRange() == selectedRange)
                #expect(input.string == filterText)
                #expect(session.tabs.selectedID == selectedTab)
                #expect(session.tabs.selectedTab?.document.source == source)

                input.unmarkText()
                try #require(input.hasMarkedText() == false)
                try #require(session.confirmWorkspaceBook(request.id, chapterIDs: chapterIDs))
            }

            expectSavedChapter(try await session.loadWorkspaceBookChapter(request.id, chapterID: child.id), matches: childChapter)
            let rootContent = try await session.loadWorkspaceBookChapter(request.id, chapterID: root.id)
            guard case let .rendered(blocks) = rootContent else { Issue.record("Expected a formatted root chapter"); return }
            #expect(blocks.map { $0.runs.map(\.text).joined() } == ["章フォルダの外"])
        }
    }

    @Test func returningToWorkspaceChapterSelectionKeepsTheScannedCandidates() async throws {
        try await withVisibleChapterFolder(chapterCount: 2) { fixture in
            let session = fixture.session
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            defer { session.dismissWorkspaceBook(request.id) }
            try await session.scanWorkspaceBookCandidates(request.id)
            let choices = try #require(session.workspaceBookWideChoices)
            let root = try #require(choices.first { $0.name == "1.md" && $0.parentPath.isEmpty })
            let removed = try #require(choices.first { $0.name == "1.md" && $0.parentPath == "章" })
            let added = try #require(choices.first { $0.name == "2.md" && $0.parentPath == "章" })
            let addedChapter = try #require(fixture.chapters.last)
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: [root.id, removed.id]))

            try #require(session.returnToWorkspaceBookSelection(request.id))
            #expect(session.workspaceBookWideChoices?.map(\.id) == choices.map(\.id))
            await #expect(throws: CancellationError.self) {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: root.id)
            }

            // Reconfirm using the same scanned IDs, without another workspace scan.
            try #require(session.confirmWorkspaceBook(request.id, chapterIDs: [added.id, root.id]))
            await #expect(throws: CancellationError.self) {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: removed.id)
            }
            expectSavedChapter(try await session.loadWorkspaceBookChapter(request.id, chapterID: added.id), matches: addedChapter)
            let content = try await session.loadWorkspaceBookChapter(request.id, chapterID: root.id)
            guard case let .rendered(blocks) = content else { Issue.record("Expected a formatted root chapter"); return }
            #expect(blocks.map { $0.runs.map(\.text).joined() } == ["章フォルダの外"])
        }
    }

    @Test func aNarrowedPaneDiscardsCrossFolderIDsEvenAfterReopening() async throws {
        try await withVisibleChapterFolder(chapterCount: 1) { fixture in
            let session = fixture.session
            // A current folder with only one file can still pick chapters across the workspace.
            try #require(session.canPreviewWorkspaceBook)
            session.requestWorkspaceBook()
            let request = try #require(session.workspaceBookRequest)
            try await session.scanWorkspaceBookCandidates(request.id)
            let ids = try #require(session.workspaceBookWideChoices).map(\.id)
            try #require(ids.count == 2)
            session.workspaceDocumentsLayoutChanged(width: nil)
            #expect(session.workspaceBookRequest == nil)
            #expect(session.workspaceBookWideChoices == nil)
            await #expect(throws: CancellationError.self) { try await session.scanWorkspaceBookCandidates(request.id) }
            session.workspaceDocumentsLayoutChanged(width: 950)
            session.requestWorkspaceBook()
            let fresh = try #require(session.workspaceBookRequest)
            try await session.scanWorkspaceBookCandidates(fresh.id)
            #expect(!session.confirmWorkspaceBook(fresh.id, chapterIDs: ids))
            let freshIDs = try #require(session.workspaceBookWideChoices).map(\.id)
            try #require(session.confirmWorkspaceBook(fresh.id, chapterIDs: freshIDs))
            await #expect(throws: CancellationError.self) {
                _ = try await session.loadWorkspaceBookChapter(request.id, chapterID: freshIDs[0])
            }
        }
    }

    private struct Chapter {
        let number: Int
        let url: URL
        var entryID: Data { Data(url.lastPathComponent.utf8) }
        var folderID: WorkspaceSession.WorkspaceBookChoice.ID { .folder(entryID) }
        var heading: String { "第\(number)章" }
        var body: String { "保存版の本文 \(number)" }
        var bytes: Data { Data("# \(heading)\r\n\r\n\(body)\r\n".utf8) }
    }

    private final class SheetStateWindow: NSWindow {
        var simulatedSheet: NSWindow?
        override var attachedSheet: NSWindow? { simulatedSheet ?? super.attachedSheet }
    }

    private func withMarkedWorkspaceBookFilter(
        in window: SheetStateWindow, _ run: (NSWindow, NSTextView) throws -> Void
    ) throws {
        // Exercise the session boundary, not OS IME or key delivery.
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        let input = NSTextView(frame: frame)
        input.isFieldEditor = true
        sheet.contentView = input
        defer {
            window.simulatedSheet = nil
            sheet.close()
        }
        try #require(sheet.makeFirstResponder(input))
        window.simulatedSheet = sheet
        input.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(sheet.firstResponder === input && input.hasMarkedText())
        try run(sheet, input)
    }

    private struct Fixture {
        let session: WorkspaceSession
        let window: SheetStateWindow
        let chapters: [Chapter]
        let recovery: RecoveryCheckpointQueue
        let store: DraftRecoveryStore
    }

    private func withVisibleChapterFolder(
        chapterCount: Int, firstChapterBytes: Data? = nil, _ run: (Fixture) async throws -> Void
    ) async throws {
        _ = NSApplication.shared
        let canonical = try #require(FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        })
        defer { free(canonical) }
        let temporary = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-workspace-book-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let root = temporary.appending(path: "workspace", directoryHint: .isDirectory)
        let folder = root.appending(path: "章", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let chapters = (1...chapterCount).map { Chapter(number: $0, url: folder.appending(path: "\($0).md")) }
        for chapter in chapters {
            let bytes = chapter.number == 1 ? firstChapterBytes ?? chapter.bytes : chapter.bytes
            try bytes.write(to: chapter.url)
        }
        // A same-named entry in the selected root is not the current folder's chapter.
        try Data("# 章フォルダの外".utf8).write(to: root.appending(path: "1.md"))

        let store = DraftRecoveryStore(directory: temporary.appending(path: "recovery", directoryHint: .isDirectory))
        let recovery = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "新しい原稿", recovery: recovery)
        let window = SheetStateWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 560), styleMask: [.titled],
                                      backing: .buffered, defer: true)
        defer { withExtendedLifetime(window) {} }
        session.window = window
        session.workspaceDocumentsLayoutChanged(width: 950)
        #expect(session.canPreviewWorkspaceBook == false)
        session.requestFolderCatalog(in: .sidebar)
        let folderRequest = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(folderRequest, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }
        let rootReport = try #require(session.sidebarFolderCatalog)
        let child = try #require(rootReport.catalog.subfolders.first { $0.name == "章" })
        try #require(session.requestSidebarSubfolder(reportID: rootReport.id, childID: child.id))
        let childRequest = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(childRequest) {
            Issue.record("Listing the child folder must reuse the granted workspace root.")
            return nil
        }
        try #require(session.sidebarFolderCatalog?.catalog.folderName == "章")
        try await run(Fixture(session: session, window: window, chapters: chapters, recovery: recovery, store: store))
    }

    private func expectSavedChapter(
        _ result: WorkspaceBookChapter, matches chapter: Chapter, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard case let .rendered(blocks) = result else {
            Issue.record("Chapter \(chapter.number) did not render: \(result)", sourceLocation: sourceLocation)
            return
        }
        #expect(blocks.map { $0.runs.map(\.text).joined() } == [chapter.heading, chapter.body],
                "Chapter \(chapter.number) must show the complete saved text, not the editor buffer or another file.",
                sourceLocation: sourceLocation)
    }
}
