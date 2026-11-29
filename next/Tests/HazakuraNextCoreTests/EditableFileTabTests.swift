import Darwin
import Foundation
import HazakuraNextCore
import Testing

struct EditableFileTabTests {
    @Test func openingAnExistingFileForEditingIsCleanButTheFirstCommitIsRecoverable() async throws {
        try await withSelectedFile { url, file in
            var tabs = ScratchTabs(source: "サンプル")
            let opened = tabs.openEditable(file)
            let id = try #require(opened)
            let openedTab = try #require(tabs.selectedTab)
            #expect(!openedTab.isReadOnly)
            #expect(openedTab.selectedFile == nil)
            #expect(openedTab.copyOrigin == nil)
            #expect(openedTab.originalSaveBaseline?.version == file.version)
            #expect(openedTab.originalSaveBaseline?.originalBytes == file.originalBytes)
            #expect(openedTab.document.revision == 0)
            #expect(openedTab.document.source.utf8.elementsEqual(file.source.utf8))
            #expect(tabs.recoveryDrafts.isEmpty)
            var gate = WindowExitGate()
            #expect(gate.request(.window, tabs: tabs, busy: false) == .allow)

            let editedSource = "本文 か\u{3099}\r\n次の行\r末尾\n"
            let committed = tabs.applyCommittedSource(editedSource, to: id)
            let draft = try #require(committed)
            #expect(draft.source.utf8.elementsEqual(editedSource.utf8))
            #expect(draft.id != id)
            #expect(draft.revision == 1)
            #expect(tabs.recoveryDrafts == [draft])
            #expect(tabs.selectedID == id)
            #expect(tabs.selectedTab?.originalSaveBaseline?.version == file.version)
            #expect(tabs.selectedTab?.originalSaveBaseline?.originalBytes == file.originalBytes)
            guard case let .confirm(ticket) = tabs.requestCloseSelected() else {
                Issue.record("Closing an edited original must preserve the draft until confirmed.")
                return
            }
            #expect(tabs.draftForDiscard(ticket) == draft)
            guard case let .confirm(exit) = gate.request(.application, tabs: tabs, busy: false) else {
                Issue.record("An unsaved original must also participate in the exit guard.")
                return
            }
            #expect(exit.count == 1)

            var reopened = ScratchTabs(source: "")
            let restored = reopened.restoreDraft(draft)
            let restoredID = try #require(restored)
            #expect(restoredID != id)
            #expect(reopened.selectedTab?.document.source.utf8.elementsEqual(editedSource.utf8) == true)
            #expect(reopened.selectedTab?.originalSaveBaseline == nil)
            #expect(try Data(contentsOf: url) == file.originalBytes)
        }
    }

    @Test func readOnlyComparisonCopiesAndRestorationDoNotInheritASaveBaseline() async throws {
        try await withSelectedFile { _, file in
            var tabs = ScratchTabs(source: "")
            let readOnly = tabs.openReadOnly(file)
            let readOnlyID = try #require(readOnly)
            #expect(tabs.selectedTab?.isReadOnly == true)
            #expect(tabs.selectedTab?.originalSaveBaseline == nil)
            let ignored = tabs.applyCommittedSource("書き込まない", to: readOnlyID)
            #expect(ignored == nil)
            #expect(tabs.selectedTab?.document.source == file.source)

            let copy = tabs.makeEditableCopyOfSelection()
            #expect(copy != nil)
            #expect(tabs.selectedTab?.copyOrigin?.baseline.version == file.version)
            #expect(tabs.selectedTab?.originalSaveBaseline == nil)
            let storedDraft = try #require(tabs.recoveryDrafts.first)
            let restored = tabs.restoreDraft(storedDraft)
            #expect(restored != nil)
            #expect(tabs.selectedTab?.originalSaveBaseline == nil)

            let comparison = tabs.openComparisonSnapshot(file)
            #expect(comparison != nil)
            #expect(tabs.selectedTab?.isReadOnly == true)
            #expect(tabs.selectedTab?.originalSaveBaseline == nil)
        }
    }

    @Test func anAlreadyEditableFileCannotOpenASecondWriterInTheSameWindow() async throws {
        try await withSelectedFile { url, file in
            var tabs = ScratchTabs(source: "")
            let opened = tabs.openEditable(file)
            let id = try #require(opened)
            let committed = tabs.applyCommittedSource("未保存", to: id)
            let draft = try #require(committed)

            // Another observation of the same object can have a different file version.
            try Data("外で更新した本文".utf8).write(to: url)
            let newer = try await SelectedTextFile.read(from: url)
            #expect(newer.version != file.version)
            let duplicate = tabs.openEditable(newer)
            #expect(duplicate == nil)
            #expect(tabs.selectedID == id)
            #expect(tabs.selectedTab?.originalSaveBaseline?.version == file.version)
            #expect(tabs.recoveryDrafts == [draft])
        }
    }

    @Test func confirmedSaveCleansOnlyItsRevisionAndKeepsTheTabAndSource() async throws {
        try await withSelectedFile { url, file in
            var tabs = ScratchTabs(source: "")
            let opened = tabs.openEditable(file)
            let id = try #require(opened)
            let source = "保存する本文\r\n"
            _ = tabs.applyCommittedSource(source, to: id)
            let snapshot = tabs.prepareOriginalSave(for: id)
            let attempt = try #require(snapshot)
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            guard case let .saved(saved) = receipt.outcome else { Issue.record("Expected synthetic save success"); return }

            let accepted = tabs.recordOriginalSave(attempt, receipt: receipt)
            #expect(accepted)
            #expect(tabs.selectedID == id)
            #expect(tabs.selectedTab?.document.revision == 1)
            #expect(tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
            #expect(tabs.selectedTab?.originalSaveBaseline?.version == saved.version)
            #expect(tabs.recoveryDrafts.isEmpty)
            #expect(tabs.prepareOriginalSave(for: id) == nil)
            var gate = WindowExitGate()
            #expect(gate.request(.window, tabs: tabs, busy: false) == .allow)
            var closing = tabs
            #expect(closing.requestCloseSelected() == .closed)

            // If native Undo reports the old bytes after saving, it is a new unsaved version.
            let undone = tabs.applyCommittedSource(file.source, to: id)
            #expect(undone?.revision == 2)
            #expect(tabs.recoveryDraft(for: id)?.source.utf8.elementsEqual(file.source.utf8) == true)
            #expect(tabs.selectedTab?.originalSaveBaseline?.version == saved.version)
            #expect(try Data(contentsOf: url) == saved.originalBytes)
        }
    }

    @Test func aResultForAnEarlierEditAdvancesTheBaselineWithoutLosingANewerDraft() async throws {
        try await withSelectedFile { url, file in
            var tabs = ScratchTabs(source: "")
            let opened = tabs.openEditable(file)
            let id = try #require(opened)
            _ = tabs.applyCommittedSource("保存する版\r\n", to: id)
            let snapshot = tabs.prepareOriginalSave(for: id)
            let attempt = try #require(snapshot)
            let newer = tabs.applyCommittedSource("後から書いた版\r\n", to: id)
            let sibling = tabs.newTab()
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            guard case let .saved(saved) = receipt.outcome else { Issue.record("Expected synthetic save success"); return }

            let accepted = tabs.recordOriginalSave(attempt, receipt: receipt)
            #expect(accepted)
            #expect(tabs.selectedID == sibling)
            #expect(tabs.recoveryDraft(for: id) == newer)
            let nextAttempt = tabs.prepareOriginalSave(for: id)
            #expect(nextAttempt?.baseline.version == saved.version)
            #expect(nextAttempt?.source == "後から書いた版\r\n")
            let replayed = tabs.recordOriginalSave(attempt, receipt: receipt)
            #expect(!replayed)
        }
    }

    @Test func anUnchangedResultStillBelongsToJustOneAttempt() async throws {
        try await withSelectedFile { url, file in
            var tabs = ScratchTabs(source: "")
            let opened = tabs.openEditable(file)
            let id = try #require(opened)
            _ = tabs.applyCommittedSource("が\r\n末尾", to: id) // canonically equal, different bytes
            let draft = tabs.applyCommittedSource(file.source, to: id)
            let first = try #require(tabs.prepareOriginalSave(for: id))
            let second = try #require(tabs.prepareOriginalSave(for: id))
            let receipt = try await OriginalFileWriter.save(first, at: url)
            guard case .unchanged = receipt.outcome else { Issue.record("No disk change expected"); return }
            let wrong = tabs.recordOriginalSave(second, receipt: receipt)
            #expect(!wrong)
            #expect(tabs.recoveryDraft(for: id) == draft)
            let accepted = tabs.recordOriginalSave(first, receipt: receipt)
            let replayed = tabs.recordOriginalSave(first, receipt: receipt)
            #expect(accepted && !replayed)
            #expect(tabs.recoveryDraft(for: id) == nil)
        }
    }

    @Test func differentAttemptsWithTheSameDraftBytesCannotShareAReceipt() async throws {
        try await withSelectedFile { url, file in
            let otherURL = url.deletingLastPathComponent().appending(path: "別原稿.md")
            try file.originalBytes.write(to: otherURL)
            let otherFile = try await SelectedTextFile.read(from: otherURL)
            var tabs = ScratchTabs(source: "")
            let firstOpened = tabs.openEditable(file)
            let firstID = try #require(firstOpened)
            let secondOpened = tabs.openEditable(otherFile)
            let secondID = try #require(secondOpened)
            let firstDraft = tabs.applyCommittedSource("共通本文\r\n", to: firstID)
            _ = tabs.applyCommittedSource("共通本文\r\n", to: secondID)
            let first = try #require(tabs.prepareOriginalSave(for: firstID))
            let second = try #require(tabs.prepareOriginalSave(for: secondID))
            let receipt = try await OriginalFileWriter.save(second, at: otherURL)
            guard case .saved = receipt.outcome else { Issue.record("Expected the second file to be saved"); return }
            let wrong = tabs.recordOriginalSave(first, receipt: receipt)
            #expect(!wrong)
            #expect(tabs.recoveryDraft(for: firstID) == firstDraft)
            #expect(tabs.prepareOriginalSave(for: firstID)?.baseline.version == file.version)
            #expect(try Data(contentsOf: url) == file.originalBytes)
            let accepted = tabs.recordOriginalSave(second, receipt: receipt)
            #expect(accepted)
            #expect(tabs.recoveryDraft(for: secondID) == nil)
        }
    }

    @Test func sameRevisionWithDifferentLiveBytesDoesNotBecomeSaved() async throws {
        try await withSelectedFile { url, file in
            var tabs = ScratchTabs(source: "")
            let opened = tabs.openEditable(file)
            let id = try #require(opened)
            var divergent = tabs
            // Equal as Swift Strings, but not equal as saved source bytes.
            _ = tabs.applyCommittedSource("が\r\n末尾！", to: id)
            let draft = divergent.applyCommittedSource("か\u{3099}\r\n末尾！", to: id)
            let attempt = try #require(tabs.prepareOriginalSave(for: id))
            #expect(attempt.draft.revision == draft?.revision)
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            guard case .saved = receipt.outcome else { Issue.record("Expected a verified save"); return }
            let wrong = divergent.recordOriginalSave(attempt, receipt: receipt)
            #expect(!wrong)
            #expect(divergent.recoveryDraft(for: id) == draft)
        }
    }

    @Test func aConflictReceiptDoesNotAdvanceTheOriginalBaseline() async throws {
        try await withSelectedFile { url, file in
            var tabs = ScratchTabs(source: "")
            let opened = tabs.openEditable(file)
            let id = try #require(opened)
            let draft = tabs.applyCommittedSource("未保存の本文", to: id)
            let attempt = try #require(tabs.prepareOriginalSave(for: id))
            let external = Data("外部の本文".utf8)
            try external.write(to: url)
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            guard case .conflict = receipt.outcome else { Issue.record("Expected a conflict"); return }
            let accepted = tabs.recordOriginalSave(attempt, receipt: receipt)
            #expect(!accepted)
            #expect(tabs.recoveryDraft(for: id) == draft)
            #expect(tabs.selectedTab?.originalSaveBaseline?.version == file.version)
            #expect(try Data(contentsOf: url) == external)
        }
    }

    private func withSelectedFile(_ body: (URL, SelectedTextFile) async throws -> Void) async throws {
        let temporary = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(temporary)
        defer { free(canonical) }
        let parent = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let folder = parent.appending(path: "hazakura-editable-tab-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "原稿.md")
        try Data("\u{FEFF}か\u{3099}\r\n末尾".utf8).write(to: url)
        try await body(url, SelectedTextFile.read(from: url))
    }
}
