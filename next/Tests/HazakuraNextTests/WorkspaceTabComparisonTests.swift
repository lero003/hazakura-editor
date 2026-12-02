import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceTabComparisonTests {
    @Test func comparesCommittedDraftsWithoutChangingTabsOriginalOrRecovery() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appending(path: "original.md")
        try Data("開いたとき\n".utf8).write(to: original)
        let recovery = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { _ in Issue.record("Comparing tabs must not checkpoint a draft.") },
            candidates: { Issue.record("Comparing tabs must not read recovery drafts."); return [] },
            discardConfirmed: { _ in Issue.record("Comparing tabs must not discard recovery drafts.") },
            discardExact: { _ in Issue.record("Comparing tabs must not discard a recovery draft."); return false }
        ))
        let suite = "dev.hazakura.tab-comparison-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = try #require(AppearancePreferenceStore(suiteName: suite))
        preferences.saveMenuLanguage(.english)
        let session = WorkspaceSession(source: "", recovery: recovery, appearanceStore: preferences)
        let untitledID = try #require(session.tabs.selectedID)
        session.requestOpenForEditing()
        let openID = try #require(session.openRequest)
        await session.openSelectedFileForEditing(openID) { _ in SelectedOpenAccess(url: original, needsStop: false) }
        let originalTab = try #require(session.tabs.selectedTab)
        let baseline = try #require(originalTab.originalSaveBaseline)
        let before = "共通\r\n手元の版\r\n"
        let after = "共通\r\n別の下書き\n"
        // Seed committed drafts directly so any recovery callback belongs to the comparison.
        let beforeDraft = session.tabs.applyCommittedSource(before, to: originalTab.id)
        let afterDraft = session.tabs.applyCommittedSource(after, to: untitledID)
        try #require(beforeDraft != nil)
        try #require(afterDraft != nil)
        let tabs = session.tabs.tabs
        let drafts = session.tabs.recoveryDrafts
        let external = Data("ディスクだけの更新\n".utf8)
        try external.write(to: original)

        #expect(session.canCompareTabs)
        session.requestTabComparison(with: untitledID)
        let id = try #require(session.tabComparisonRequestID)
        preferences.saveMenuLanguage(.japanese)
        await session.readTabComparison(id)

        let report = try #require(session.tabComparisonReport)
        #expect(report.id == id)
        #expect(report.beforeTitle.contains("original.md"))
        #expect(report.afterTitle.contains("Manuscript"))
        #expect(report.language == .english)
        guard case let .rows(rows) = report.diff else {
            Issue.record("The two committed drafts should produce diff rows.")
            return
        }
        #expect(rows.map(\.kind) == [.unchanged, .removed, .added])
        #expect(rows.map(\.text) == ["共通", "手元の版", "別の下書き"])
        #expect(rows.map(\.ending) == [.crlf, .crlf, .lf])
        #expect(rows.map(\.beforeLine) == [1, 2, nil])
        #expect(rows.map(\.afterLine) == [1, nil, 2])
        session.dismissTabComparison(id)

        #expect(session.tabComparisonReport == nil)
        #expect(session.tabComparisonRequestID == nil)
        #expect(session.tabs.selectedID == originalTab.id)
        #expect(session.tabs.tabs.map(\.id) == tabs.map(\.id))
        #expect(session.tabs.tabs.map(\.document.revision) == tabs.map(\.document.revision))
        #expect(session.tabs.tabs.map(\.document.source) == tabs.map(\.document.source))
        #expect(session.tabs.tabs.map(\.isDirty) == [true, true])
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
        #expect(try Data(contentsOf: original) == external)
    }

    @Test(arguments: [false, true])
    func comparesAnAlreadyOpenReadOnlyTabEvenIfItsFileDisappears(readOnlyIsBefore: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "reference.txt")
        let reference = "保存版\n"
        try Data(reference.utf8).write(to: file)
        let session = WorkspaceSession(source: "未命名の本文\n")
        let untitledID = try #require(session.tabs.selectedID)
        session.requestOpen()
        let openID = try #require(session.openRequest)
        await session.openSelectedFile(openID) { _ in try await SelectedTextFile.read(from: file) }
        let readOnly = try #require(session.tabs.selectedTab)
        try #require(readOnly.isReadOnly)
        if !readOnlyIsBefore { session.selectTab(untitledID) }
        let beforeID = readOnlyIsBefore ? readOnly.id : untitledID
        let afterID = readOnlyIsBefore ? untitledID : readOnly.id
        try #require(session.tabs.selectedID == beforeID)
        try FileManager.default.removeItem(at: file)

        #expect(session.canCompareTabs)
        session.requestTabComparison(with: afterID)
        let id = try #require(session.tabComparisonRequestID)
        await session.readTabComparison(id)
        let report = try #require(session.tabComparisonReport)
        let untitled = "未命名の本文\n"
        let expected = try await LineDiff.compare(before: readOnlyIsBefore ? reference : untitled,
                                                  after: readOnlyIsBefore ? untitled : reference)
        #expect(report.diff == expected)
        let readOnlyTitle = readOnlyIsBefore ? report.beforeTitle : report.afterTitle
        #expect(readOnlyTitle.contains("reference.txt"))
        #expect(session.tabs.selectedID == beforeID)
        #expect(session.tabs.tabs.map(\.id) == [untitledID, readOnly.id])
        #expect(session.tabs.tabs.last?.isReadOnly == true)
        #expect(FileManager.default.fileExists(atPath: file.path) == false)
    }

    @Test func comparisonRejectsSameMissingAndComposingTabs() throws {
        let session = WorkspaceSession(source: "最初の原稿")
        let first = try #require(session.tabs.selectedID)
        #expect(session.canCompareTabs == false)
        let newTab = session.tabs.newTab()
        let second = try #require(newTab)
        try #require(session.canCompareTabs)
        session.requestTabComparison(with: second)
        #expect(session.tabComparisonRequestID == nil)
        session.requestTabComparison(with: UUID())
        #expect(session.tabComparisonRequestID == nil)

        session.tabs.setComposing(true, in: second)
        #expect(session.canCompareTabs == false)
        session.requestTabComparison(with: first)
        #expect(session.tabComparisonRequestID == nil)
        #expect(session.tabComparisonReport == nil)
        #expect(session.tabs.isComposing)
        #expect(session.tabs.selectedID == second)
    }

    @Test(arguments: [false, true])
    func comparisonRejectsAnUnconfirmedAssistEditOnEitherTab(onSelectedTab: Bool) throws {
        let session = WorkspaceSession(source: "最初の確定本文")
        let first = try #require(session.tabs.selectedID)
        let newTab = session.tabs.newTab()
        let second = try #require(newTab)
        try #require(session.canCompareTabs)
        let protectedID = onSelectedTab ? second : first
        let committed = onSelectedTab ? "" : "最初の確定本文"
        try #require(session.beginAssistCommit(documentID: protectedID, editor: NSTextView(), sourceBeforeEdit: committed))
        session.finishAssistCommit(confirmed: false)
        try #require(session.hasUnconfirmedAssistEdit)

        #expect(session.canCompareTabs == false)
        session.requestTabComparison(with: first)
        #expect(session.tabComparisonRequestID == nil)
        #expect(session.tabComparisonReport == nil)
        #expect(session.hasUnconfirmedAssistEdit)
    }

    enum Change: CaseIterable { case editBefore, editAfter, startComposing, dismiss }

    @Test(arguments: Change.allCases)
    func aSuspendedComparisonCannotPublishAfterItsInputsOrRequestChange(_ change: Change) async throws {
        let session = WorkspaceSession(source: "比較先")
        let afterID = try #require(session.tabs.selectedID)
        let newTab = session.tabs.newTab()
        let beforeID = try #require(newTab)
        session.applyCommittedSource("比較元", to: beforeID)
        session.requestTabComparison(with: afterID)
        let oldID = try #require(session.tabComparisonRequestID)
        var compared = false
        await session.readTabComparison(oldID) { before, after in
            #expect(before == "比較元")
            #expect(after == "比較先")
            let diff = try await LineDiff.compare(before: before, after: after)
            compared = true
            switch change {
            case .editBefore: session.applyCommittedSource("比較中の編集", to: beforeID)
            case .editAfter: session.applyCommittedSource("比較中の編集", to: afterID)
            case .startComposing: session.tabs.setComposing(true, in: beforeID)
            case .dismiss: session.dismissTabComparison(oldID)
            }
            #expect(!session.canCompareTabs, "Do not start a new comparison until the current computation returns.")
            return diff
        }
        #expect(compared)

        #expect(session.tabComparisonRequestID == nil)
        #expect(session.tabComparisonReport == nil)
        #expect(session.tabs.selectedID == beforeID)
        if change == .editBefore || change == .editAfter {
            let editedID = change == .editBefore ? beforeID : afterID
            #expect(session.tabs.tabs.first(where: { $0.id == editedID })?.document.source == "比較中の編集")
        }
        if change == .startComposing {
            #expect(session.tabs.isComposing)
            session.tabs.setComposing(false, in: beforeID)
        }

        session.requestTabComparison(with: afterID)
        let newID = try #require(session.tabComparisonRequestID)
        #expect(newID != oldID)
        session.dismissTabComparison(oldID)
        await session.readTabComparison(oldID) { _, _ in
            Issue.record("An obsolete request must not invoke the comparator.")
            return .identical
        }
        #expect(session.tabComparisonRequestID == newID)
        await session.readTabComparison(newID)
        session.dismissTabComparison(oldID)
        #expect(session.tabComparisonReport?.id == newID)
        session.dismissTabComparison(newID)
        #expect(session.tabComparisonReport == nil)
    }

    @Test func comparisonSurfacesTheCombinedLineBudgetInsteadOfAnUnchangedResult() async throws {
        // Each tab is well within the editor limit; together they exceed the diff's 12,000-line budget.
        let source = String(repeating: "行\n", count: 6_001)
        let session = WorkspaceSession(source: source)
        let afterID = try #require(session.tabs.selectedID)
        let newTab = session.tabs.newTab()
        let beforeID = try #require(newTab)
        session.applyCommittedSource(source, to: beforeID)
        session.requestTabComparison(with: afterID)
        let id = try #require(session.tabComparisonRequestID)

        await session.readTabComparison(id)

        let report = try #require(session.tabComparisonReport)
        #expect(report.diff == .exceedsBudget)
        #expect(session.tabs.selectedID == beforeID)
    }

    private func temporaryDirectory() throws -> URL {
        let resolved = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let path = try #require(resolved)
        defer { free(path) }
        let directory = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appending(path: "hazakura-tab-comparison-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }
}
