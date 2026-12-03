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
        let longPrefix = String(repeating: "あ", count: 341) // 1,023 UTF-8 bytes.
        let beforeTail = "か\u{3099} 手元の版👩🏽‍💻"
        let afterTail = "か\u{3099} 別の下書き👩🏽‍💻"
        let before = "共通\r\n" + longPrefix + beforeTail + "\r\n"
        let after = "共通\r\n" + longPrefix + afterTail + "\n"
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
        #expect(rows.map { Data($0.text.utf8) } == ["共通", longPrefix + beforeTail, longPrefix + afterTail].map { Data($0.utf8) })
        #expect(rows.map(\.ending) == [.crlf, .crlf, .lf])
        #expect(rows.map(\.beforeLine) == [1, 2, nil])
        #expect(rows.map(\.afterLine) == [1, nil, 2])
        for (row, tail) in zip(rows.dropFirst(), [beforeTail, afterTail]) {
            let line = row.text
            let limit = 1_024
            let first = BoundedTextPreview(source: line, byteLimit: limit)
            #expect(first.text.utf8.count <= limit)
            #expect(first.text.utf8.elementsEqual(longPrefix.utf8))
            let next = try #require(first.nextPageStart)
            #expect(line.utf8.distance(from: line.utf8.startIndex, to: next) == longPrefix.utf8.count)
            let continuation = BoundedTextPreview(source: line, byteLimit: limit, startingAt: next)
            #expect(continuation.text.utf8.count <= limit)
            #expect(continuation.text.utf8.elementsEqual(tail.utf8))
            #expect(continuation.nextPageStart == nil && continuation.isTruncated == false)
            #expect((first.text + continuation.text).utf8.elementsEqual(line.utf8))
        }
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

    @Test func comparesTwoByteIdenticalTenMiBManuscriptTabsWithoutChangingThem() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appending(path: "first.md")
        let second = directory.appending(path: "second.md")
        let paragraph = String(repeating: "桜", count: 100) + "。\r\n\r\n"
        let (count, padding) = (10 * 1_024 * 1_024).quotientAndRemainder(dividingBy: paragraph.utf8.count)
        let source = String(repeating: paragraph, count: count) + String(repeating: "x", count: padding)
        let bytes = Data(source.utf8)
        try bytes.write(to: first, options: .withoutOverwriting)
        try bytes.write(to: second, options: .withoutOverwriting)

        let session = WorkspaceSession(source: "")
        for file in [first, second] {
            session.requestOpen()
            let openID = try #require(session.openRequest)
            await session.openSelectedFile(openID) { _ in try await SelectedTextFile.read(from: file) }
        }
        let tabs = session.tabs.tabs.filter(\.isReadOnly)
        try #require(tabs.count == 2)
        let selectedID = try #require(session.tabs.selectedID)
        let drafts = session.tabs.recoveryDrafts
        let other = try #require(tabs.first(where: { $0.id != selectedID }))
        session.requestTabComparison(with: other.id)
        let id = try #require(session.tabComparisonRequestID)
        await session.readTabComparison(id)
        #expect(try #require(session.tabComparisonReport).diff == .identical)
        #expect(session.tabs.selectedID == selectedID)
        #expect(session.tabs.tabs.filter(\.isReadOnly).map(\.id) == tabs.map(\.id))
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(try Data(contentsOf: first) == bytes)
        #expect(try Data(contentsOf: second) == bytes)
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

    @Test func fileMenuRebuildsTabComparisonChoicesAfterSelectionChanges() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let child = directory.appending(path: "別の章", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let beforeFile = directory.appending(path: "原稿.md")
        let afterFile = child.appending(path: "原稿.md")
        let before = "共通\n比較元の本文\n"
        let after = "共通\n比較先の本文\n"
        try Data(before.utf8).write(to: beforeFile)
        try Data(after.utf8).write(to: afterFile)
        let beforeSnapshot = try await SelectedTextFile.read(from: beforeFile)
        let afterSnapshot = try await SelectedTextFile.read(from: afterFile)

        let domain = "WorkspaceTabComparisonTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = try #require(AppearancePreferenceStore(suiteName: domain))
        preferences.saveMenuLanguage(.japanese)
        let delegate = ScratchApplicationDelegate(source: "未命名の本文\n", appearanceStore: preferences)
        let window = MenuWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        window.contentViewController = nil
        let session = try #require(delegate.session)
        let untitled = try #require(session.tabs.selectedTab)
        let beforeID = session.tabs.openReadOnly(beforeSnapshot)
        let beforeTab = try #require(session.tabs.selectedTab)
        try #require(beforeTab.id == beforeID)
        let afterID = session.tabs.openReadOnly(afterSnapshot)
        let afterTab = try #require(session.tabs.selectedTab)
        try #require(afterTab.id == afterID)

        let untitledTitle = session.tabDisplayTitle(for: untitled, in: .japanese)
        let beforeTitle = session.tabDisplayTitle(for: beforeTab, in: .japanese)
        let afterTitle = session.tabDisplayTitle(for: afterTab, in: .japanese)
        try #require(beforeTitle != afterTitle, "Same-name manuscripts must be distinguishable.")
        session.selectTab(untitled.id)
        try #require(session.tabs.selectedID == untitled.id)

        let file = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        #expect(file.delegate === delegate)
        let compare = try #require(file.item(withTitle: "別のタブと比較"))
        let submenu = try #require(compare.submenu)
        delegate.menuNeedsUpdate(file)
        #expect(compare.isEnabled)
        #expect(submenu.items.map(\.title) == [beforeTitle, afterTitle])
        let stale = try #require(submenu.item(withTitle: afterTitle))
        let staleAction = try #require(stale.action)
        try #require(delegate.validateMenuItem(stale))

        // The old target is still open and non-selected, so only its comparison source is stale.
        session.selectTab(beforeTab.id)
        try #require(session.tabs.selectedID == beforeTab.id)
        #expect(delegate.validateMenuItem(stale) == false)
        _ = delegate.perform(staleAction, with: stale)
        try #require(session.tabComparisonRequestID == nil, "Invoking a stale item must not request a comparison.")

        delegate.menuNeedsUpdate(file)
        #expect(compare.isEnabled)
        #expect(submenu.items.map(\.title) == [untitledTitle, afterTitle])
        let fresh = try #require(submenu.item(withTitle: afterTitle))
        let freshAction = try #require(fresh.action)
        #expect(fresh.target === delegate)
        try #require(delegate.validateMenuItem(fresh))
        _ = delegate.perform(freshAction, with: fresh)
        let request = try #require(session.tabComparisonRequestID)
        await session.readTabComparison(request)

        let report = try #require(session.tabComparisonReport)
        #expect(report.id == request)
        #expect(report.beforeTitle == beforeTitle)
        #expect(report.afterTitle == afterTitle)
        let expectedDiff = try await LineDiff.compare(before: before, after: after)
        #expect(report.diff == expectedDiff)
        #expect(session.tabs.selectedID == beforeTab.id)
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

    @Test func comparisonSurfacesTheCombinedLineBudgetForDifferentSources() async throws {
        // Each tab is within the editor limit; their differing sources exceed the combined row budget.
        let prefix = String(repeating: "行\n", count: 6_000)
        let session = WorkspaceSession(source: prefix + "甲\n")
        let afterID = try #require(session.tabs.selectedID)
        let newTab = session.tabs.newTab()
        let beforeID = try #require(newTab)
        session.applyCommittedSource(prefix + "乙\n", to: beforeID)
        session.requestTabComparison(with: afterID)
        let id = try #require(session.tabComparisonRequestID)

        await session.readTabComparison(id)

        let report = try #require(session.tabComparisonReport)
        #expect(report.diff == .exceedsBudget)
        #expect(session.tabs.selectedID == beforeID)
    }

    private final class MenuWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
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
