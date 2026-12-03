import Darwin
import Foundation
import Testing
@testable import HazakuraNext
@testable import HazakuraNextCore

@MainActor
struct WorkspaceStatusFormatTests {
    @Test(arguments: [SelectedTextFile.LineEndings?.some(.mixed), nil])
    func editedOriginalUsesCurrentDetectionEvenWhenPending(_ detected: SelectedTextFile.LineEndings?) throws {
        let file = crlfSnapshot()
        var tabs = ScratchTabs(source: "")
        let opened = tabs.openEditable(file)
        let id = try #require(opened)
        let editedSource = file.source + "追記\n"
        tabs.applyCommittedSource(editedSource, to: id)

        let tab = try #require(tabs.selectedTab)
        try #require(tab.isDirty)
        try #require(tab.document.source == editedSource)
        try #require(tab.originalSaveBaseline?.format.lineEndings == .crlf)

        let displayed = ScratchWorkspaceView.statusLineEndings(for: tab, detectedEndings: detected)
        #expect(displayed == detected)
    }

    @Test(arguments: [false, true])
    func cleanAndReadOnlyTabsUseStoredEndingsWithoutDetection(readOnly: Bool) throws {
        let file = crlfSnapshot()
        var tabs = ScratchTabs(source: "")
        let opened = readOnly ? tabs.openReadOnly(file) : tabs.openEditable(file)
        try #require(opened != nil)
        let tab = try #require(tabs.selectedTab)
        try #require(tab.isReadOnly == readOnly)
        try #require(tab.isDirty == false)

        func unexpectedDetection() -> SelectedTextFile.LineEndings? {
            Issue.record("A clean or read-only tab should reuse stored line endings.")
            return .lf
        }

        let displayed = ScratchWorkspaceView.statusLineEndings(for: tab, detectedEndings: unexpectedDetection())
        #expect(displayed == .crlf)
    }

    private func crlfSnapshot() -> SelectedTextFile {
        let source = "原本\r\n次の行\r\n"
        let bytes = Data(source.utf8)
        var info = stat()
        info.st_size = off_t(bytes.count)
        return SelectedTextFile(name: "原本.md", source: source, format: .init(encoding: .utf8, lineEndings: .crlf),
                                originalBytes: bytes, version: .init(info), selectedParentVersion: nil)
    }
}
