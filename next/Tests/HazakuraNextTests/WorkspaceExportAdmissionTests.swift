@testable import HazakuraNext
import Testing

@MainActor
struct WorkspaceExportAdmissionTests {
    @Test(arguments: [
        (WorkspaceSession.ExportFormat.html, 1_024 * 1_024),
        (.pdf, 1_024 * 1_024),
        (.epub, 1_024 * 1_024),
    ])
    func checksUTF8InputBeforeOpeningAnyPanel(format: WorkspaceSession.ExportFormat, byteLimit: Int) throws {
        let atLimit = String(repeating: "é", count: byteLimit / 2)
        let source = atLimit + "!"
        let session = WorkspaceSession(source: source)
        let tab = try #require(session.tabs.selectedTab)

        try #require(session.canExport)
        session.requestExport(format)
        #expect(session.exportRequest == nil)
        #expect(session.epubMetadataRequestID == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.completedExport == nil)
        #expect(session.fileNotice?.contains("\(format.name)を書き出せませんでした") == true)
        #expect(session.fileNotice?.contains("\(byteLimit / 1_024) KiB") == true)
        #expect(session.tabs.selectedID == tab.id && session.tabs.selectedTab?.document.revision == tab.document.revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)

        // Retrying after removing exactly one byte still uses the existing handoff.
        session.applyCommittedSource(atLimit, to: tab.id)
        session.requestExport(format)
        let accepted = try #require(session.exportRequest)
        #expect(accepted.format == format)
        #expect(session.fileNotice == nil)
        if format == .epub {
            #expect(session.epubMetadataRequestID == accepted.id)
            #expect(session.exportPickerID == nil)
        } else {
            #expect(session.epubMetadataRequestID == nil)
            #expect(session.exportPickerID == accepted.id)
        }
    }
}
