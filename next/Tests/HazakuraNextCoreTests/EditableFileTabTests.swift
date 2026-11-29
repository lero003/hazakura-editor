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
