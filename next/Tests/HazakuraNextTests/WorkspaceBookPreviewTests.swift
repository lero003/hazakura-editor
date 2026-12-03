import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspaceBookPreviewTests {
    @Test(arguments: [WorkspaceMenuLanguage.english, .kana])
    func chapterSelectionKeepsItsOpeningLanguageWithoutChangingBookInput(_ language: WorkspaceMenuLanguage) throws {
        let domain = "dev.hazakura.chapter-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let firstText = "# 最初\r\nか\u{3099}"
        let secondText = "# 二番目"
        let session = WorkspaceSession(source: firstText, appearanceStore: store)
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.applyCommittedSource(secondText, to: second)
        let drafts = session.tabs.recoveryDrafts

        session.requestBookPreview()
        let request = try #require(session.bookPreviewRequest)
        let exportLanguage: WorkspaceMenuLanguage = language == .english ? .kana : .english
        store.saveMenuLanguage(exportLanguage)
        let expectedLabels = language == .english ? ["Manuscript 1", "Manuscript 2"] : ["げんこう 1", "げんこう 2"]
        #expect(session.bookPreviewRequest?.language == language)
        #expect(session.bookPreviewRequest?.choices.map(\.title) == expectedLabels)
        let sources = try #require(session.confirmBookPreview(request.id, orderedTabIDs: [second, first]))
        #expect(sources.map(\.id) == [second, first])
        #expect(sources.map(\.title) == ["原稿 2", "原稿 1"])
        #expect(sources.map { Data($0.text.utf8) } == [Data(secondText.utf8), Data(firstText.utf8)])
        #expect(session.tabs.recoveryDrafts == drafts)
        try #require(session.prepareBookEPUB(request.id))
        #expect(session.exportRequest?.language == exportLanguage)
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func bookRenderFailureNamesTheTabWithoutExposingTheManuscript(_ language: WorkspaceMenuLanguage) async throws {
        let hidden = "非公開原稿"
        let id = UUID()
        let sources: [MarkdownBookPreview.Source] = [
            .init(id: id, title: hidden, text: String(repeating: "x", count: 128 * 1_024 + 1)),
            .init(id: UUID(), title: "別の原稿", text: "# Another chapter")
        ]
        let failure = try #require(await #expect(throws: MarkdownBookPreview.Failure.self) {
            _ = try await MarkdownBookPreview.render(sources)
        })
        #expect(failure == .unavailable(sectionID: id, .inputTooLarge))
        let notice = language.bookRenderFailure(failure, tabNumber: 7)
        let expected: String = switch language {
        case .japanese: "タブ 7を表示できません。本文が1件あたりの上限（128 KiB）を超えています。 元の原稿は変わりません。"
        case .english: "Could not display tab 7. This manuscript exceeds the 128 KiB limit. The original manuscripts were not changed."
        case .kana: "たぶ 7をひょうじできません。ほんぶんが1けんあたりのじょうげん（128 KiB）をこえています。 もとのげんこうはかわりません。"
        }
        #expect(notice == expected)
        #expect(!notice.contains(hidden))
    }

    @Test func aFailedBookRenderCanReturnToTheSameSelectionAndChooseAnotherPair() async throws {
        let firstSource = "## 最初の原稿\r\n"
        let lastSource = "## 別の章 か\u{3099}\n"
        let paragraph = "合成した長い原稿の段落。\n\n"
        let oversized = String(repeating: paragraph, count: (128 * 1_024) / paragraph.utf8.count + 1)
        let session = WorkspaceSession(source: firstSource)
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let tooLarge = try #require(session.tabs.selectedID)
        session.applyCommittedSource(oversized, to: tooLarge)
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.applyCommittedSource(lastSource, to: last)
        let drafts = session.tabs.recoveryDrafts
        let tabIDs = session.tabs.tabs.map(\.id)

        session.requestBookPreview()
        let request = try #require(session.bookPreviewRequest)
        let id = request.id
        #expect(session.canReturnToBookPreviewSelection(id) == false)
        let failing = try #require(session.confirmBookPreview(id, orderedTabIDs: [first, tooLarge]))
        let failure = try #require(await #expect(throws: MarkdownBookPreview.Failure.self) {
            _ = try await MarkdownBookPreview.render(failing)
        })
        #expect(failure == .unavailable(sectionID: tooLarge, .inputTooLarge))

        let wrongID = UUID()
        #expect(session.canReturnToBookPreviewSelection(wrongID) == false)
        #expect(session.returnToBookPreviewSelection(wrongID) == false)
        session.tabs.setComposing(true, in: last)
        #expect(session.canReturnToBookPreviewSelection(id) == false)
        #expect(session.returnToBookPreviewSelection(id) == false)
        session.tabs.setComposing(false, in: last)
        try #require(session.canReturnToBookPreviewSelection(id))
        try #require(session.returnToBookPreviewSelection(id))

        let returned = try #require(session.bookPreviewRequest)
        #expect(returned.id == id)
        #expect(returned.choices.map(\.id) == request.choices.map(\.id))
        #expect(returned.choices.map(\.title) == request.choices.map(\.title))
        #expect(session.canReturnToBookPreviewSelection(id) == false)
        #expect(session.prepareBookEPUB(id) == false && session.exportRequest == nil)
        #expect(session.requestBookReveal(id, chapterID: first, offset: 0) == false)
        #expect(session.readySourceRevealID == nil)

        let chosen = try #require(session.confirmBookPreview(id, orderedTabIDs: [last, first]))
        #expect(chosen.map { Data($0.text.utf8) } == [Data(lastSource.utf8), Data(firstSource.utf8)])
        let sections = try await MarkdownBookPreview.render(chosen)
        #expect(sections.map(\.id) == [last, first])
        #expect(session.tabs.selectedID == last && session.tabs.tabs.map(\.id) == tabIDs)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test func revealsAHeadingInItsOwnChapterWithoutChangingTheDrafts() async throws {
        let source = "はじめに\r\n\r\n## 春のしおり\r\n"
        let session = WorkspaceSession(source: source)
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.applyCommittedSource("## 別の原稿", to: second)
        let drafts = session.tabs.recoveryDrafts
        session.requestBookPreview()
        let id = try #require(session.bookPreviewRequest?.id)
        let sources = try #require(session.confirmBookPreview(id, orderedTabIDs: [second, first]))
        let sections = try await MarkdownBookPreview.render(sources)
        let section = try #require(sections.last)
        let heading = try #require(section.blocks.compactMap(\.headingLocation).first)

        try #require(session.requestBookReveal(id, chapterID: section.id, offset: heading.utf16Offset))
        #expect(session.bookPreviewRequest == nil)
        #expect(session.tabs.selectedID == first)
        let revealID = try #require(session.readySourceRevealID)
        #expect(session.takeSourceReveal(revealID, documentID: second, editorSource: "## 別の原稿") == nil)
        #expect(session.takeSourceReveal(revealID, documentID: first, editorSource: source) ==
                NSRange(location: "はじめに\r\n\r\n".utf16.count, length: 0))
        #expect(session.takeSourceReveal(revealID, documentID: first, editorSource: source) == nil)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.tabs.tabs.map(\.id) == [first, second])
    }

    @Test func refusesUnconfirmedStaleOrComposingBookRevealsWithoutDismissing() throws {
        let session = WorkspaceSession(source: "## 見出し")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let excluded = try #require(session.tabs.selectedID)
        session.newTab()
        let selected = try #require(session.tabs.selectedID)
        session.requestBookPreview()
        let id = try #require(session.bookPreviewRequest?.id)
        #expect(!session.requestBookReveal(id, chapterID: first, offset: 0))
        try #require(session.confirmBookPreview(id, orderedTabIDs: [selected, first]) != nil)
        #expect(!session.requestBookReveal(UUID(), chapterID: first, offset: 0))
        #expect(!session.requestBookReveal(id, chapterID: excluded, offset: 0))
        #expect(!session.requestBookReveal(id, chapterID: first, offset: Int.max))
        session.tabs.setComposing(true, in: selected)
        #expect(!session.requestBookReveal(id, chapterID: first, offset: 0))
        session.tabs.setComposing(false, in: selected)
        session.applyCommittedSource("## 見出しの変更", to: first)
        session.applyCommittedSource("## 見出し", to: first)
        #expect(!session.requestBookReveal(id, chapterID: first, offset: 0))
        #expect(session.tabs.selectedID == selected)
        #expect(session.bookPreviewRequest?.id == id)
        #expect(session.readySourceRevealID == nil)
    }

    @Test func confirmationFreezesOnlyChosenTabsInExplicitOrderWithoutReorderingTheWorkspace() throws {
        let session = WorkspaceSession(source: "# 最初")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let excluded = try #require(session.tabs.selectedID)
        session.applyCommittedSource("含めない原稿", to: excluded)
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.requestBookPreview()
        let request = try #require(session.bookPreviewRequest)
        #expect(request.choices.map(\.id) == [first, excluded, last])
        #expect(session.isBusy)
        #expect(session.canEditSource == false)
        session.requestMarkdownPreview()
        session.requestSaveCopy()
        #expect(session.markdownPreview == nil && session.saveCopyRequest == nil)

        // A native commit delivered before confirmation must not be mistaken for marked text.
        let committed = "# 確定 か\u{3099}\r\n"
        session.applyCommittedSource(committed, to: last)
        let drafts = session.tabs.recoveryDrafts
        let sources = try #require(session.confirmBookPreview(request.id, orderedTabIDs: [last, first]))
        #expect(sources.map(\.id) == [last, first])
        #expect(sources.map(\.title) == ["原稿 3", "原稿 1"])
        #expect(sources.map { Data($0.text.utf8) } == [Data(committed.utf8), Data("# 最初".utf8)])
        #expect(session.confirmBookPreview(request.id, orderedTabIDs: [first, last]) == nil)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.tabs.tabs.map(\.id) == [first, excluded, last])
        #expect(session.tabs.selectedID == last)
        session.applyCommittedSource("確定後の変更", to: last)
        #expect(sources.first?.text.utf8.elementsEqual(committed.utf8) == true)
        session.dismissBookPreview(request.id)
        #expect(session.canEditSource)
    }

    @Test func searchUsesOnlyTheConfirmedBookEvenAfterTheWorkspaceChanges() async throws {
        let session = WorkspaceSession(source: "# 風見鶏")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let excluded = try #require(session.tabs.selectedID)
        session.applyCommittedSource("風見鶏を含む未選択の原稿", to: excluded)
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.applyCommittedSource("初めに\n\n風見鶏", to: last)
        session.requestBookPreview()
        let requestID = try #require(session.bookPreviewRequest?.id)
        let sources = try #require(session.confirmBookPreview(requestID, orderedTabIDs: [last, first]))
        session.applyCommittedSource("確定後に別の本文へ変更", to: last)
        let drafts = session.tabs.recoveryDrafts

        let sections = try await MarkdownBookPreview.render(sources)
        #expect(sections.map(\.id) == [last, first])
        let result = try await MarkdownReaderSearch.searchBook("風見鶏", in: sections)
        #expect(result == .matches([.init(sectionID: last, blockIndex: 1), .init(sectionID: first, blockIndex: 0)]))
        #expect(try await MarkdownReaderSearch.searchBook("確定後", in: sections) == .matches([]))
        #expect(session.tabs.selectedID == last)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test func needsMultipleTabsAndRejectsStaleRequestsInvalidSelectionAndComposition() throws {
        let session = WorkspaceSession(source: "最初")
        let first = try #require(session.tabs.selectedID)
        session.requestBookPreview()
        #expect(session.bookPreviewRequest == nil)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.tabs.setComposing(true, in: second)
        session.requestBookPreview()
        #expect(session.bookPreviewRequest == nil)
        session.tabs.setComposing(false, in: second)
        session.requestBookPreview()
        let stale = try #require(session.bookPreviewRequest?.id)
        session.dismissBookPreview(stale)
        session.requestBookPreview()
        let current = try #require(session.bookPreviewRequest?.id)
        session.dismissBookPreview(stale)
        #expect(session.bookPreviewRequest?.id == current)
        #expect(session.confirmBookPreview(stale, orderedTabIDs: [second, first]) == nil)
        #expect(session.confirmBookPreview(current, orderedTabIDs: [first]) == nil)
        #expect(session.confirmBookPreview(current, orderedTabIDs: [first, UUID()]) == nil)
        session.tabs.setComposing(true, in: second)
        #expect(session.confirmBookPreview(current, orderedTabIDs: [second, first]) == nil)
        session.tabs.setComposing(false, in: second)
        let sources = try #require(session.confirmBookPreview(current, orderedTabIDs: [second, first]))
        #expect(sources.map(\.id) == [second, first])
    }

    @Test func duplicateChoicesAreRejectedWithoutConsumingTheRequest() throws {
        let session = WorkspaceSession(source: "最初")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.requestBookPreview()
        let request = try #require(session.bookPreviewRequest)

        #expect(session.confirmBookPreview(request.id, orderedTabIDs: [second, first, second]) == nil)
        let sources = try #require(session.confirmBookPreview(request.id, orderedTabIDs: [second, first]))
        #expect(sources.map(\.id) == [second, first])
    }

    @Test func acceptsEightLiveChoicesInExplicitOrderButRejectsAnOverLimitList() throws {
        let session = WorkspaceSession(source: "最初")
        for _ in 1..<8 { session.newTab() }
        session.requestBookPreview()
        let request = try #require(session.bookPreviewRequest)
        let orderedTabIDs = Array(request.choices.map(\.id).reversed())
        try #require(orderedTabIDs.count == 8)

        // The workspace itself offers at most eight tabs, so a ninth ID cannot be a live choice.
        #expect(session.confirmBookPreview(request.id, orderedTabIDs: orderedTabIDs + [UUID()]) == nil)
        let sources = try #require(session.confirmBookPreview(request.id, orderedTabIDs: orderedTabIDs))
        #expect(sources.map(\.id) == orderedTabIDs)
    }

    @Test func aLateDiscardConfirmationCannotRunDuringBookSelection() throws {
        let session = WorkspaceSession(source: "最初")
        session.newTab()
        let active = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の原稿", to: active)
        let drafts = session.tabs.recoveryDrafts
        session.prepareTabClose()
        let request = try #require(session.pendingDiscard?.id)
        session.resolveTabDiscard(request, discard: false)
        session.requestBookPreview()
        try #require(session.bookPreviewRequest != nil)
        session.prepareTabClose()
        #expect(session.pendingDiscard == nil)
        #expect(session.resolveTabDiscard(request, discard: true) == nil)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.tabs.selectedID == active)
    }

    @Test func aClosedCandidateCannotBeSilentlyDroppedFromTheBook() throws {
        let session = WorkspaceSession(source: "最初")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.newTab()
        let third = try #require(session.tabs.selectedID)
        session.requestBookPreview()
        let id = try #require(session.bookPreviewRequest?.id)
        let closed = session.tabs.requestCloseSelected()
        try #require(closed == .closed)
        #expect(session.confirmBookPreview(id, orderedTabIDs: [second, third, first]) == nil)
        let sources = try #require(session.confirmBookPreview(id, orderedTabIDs: [second, first]))
        #expect(sources.map(\.id) == [second, first])
    }
}
