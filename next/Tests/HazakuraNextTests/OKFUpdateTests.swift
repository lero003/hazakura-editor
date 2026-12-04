import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

struct OKFUpdateTests {
    private var resources: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(component: "Resources")
    }

    @Test(arguments: [OKFAction.minimal, .book])
    func startersUsePinnedAssetsAndReviewInAllLanguages(action: OKFAction) async throws {
        let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory).appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let js = resources.appending(component: "OKF.js")
        let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        let index = try await OKFEngine.create(action, catalogs: [catalog], root: root, parent: root, resource: js)
        let original = try Data(contentsOf: index)
        #expect(String(decoding: original, as: UTF8.self).contains("0.2"))
        let parent = index.deletingLastPathComponent()
        let log = try String(contentsOf: parent.appending(component: "log.md"), encoding: .utf8)
        #expect(!log.contains("{{CREATED_DATE}}"))
        let fresh = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        await #expect(throws: POSIXError(.EEXIST)) {
            _ = try await OKFEngine.create(action, catalogs: [fresh], root: root, parent: root, resource: js)
        }
        #expect(try Data(contentsOf: index) == original)
        try FileManager.default.createSymbolicLink(at: parent.appending(component: "outside.md"), withDestinationURL: index)
        let bad = parent.appending(component: "bad.md")
        try Data("---\ntype: Note\n---\n[broken](missing-target.md)\n".utf8).write(to: bad)
        let before = try Data(contentsOf: bad)
        let review = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
        var reports: Set<String> = []
        for language in WorkspaceMenuLanguage.allCases {
            let report = try await OKFEngine.review([review], root: parent, language: language, resource: js)
            #expect(report.contains("missing-target.md"))
            #expect(report.contains("index.md"))
            #expect(!report.contains("outside.md"))
            reports.insert(report)
        }
        #expect(reports.count == 3)
        #expect(try Data(contentsOf: bad) == before)
    }

    @Test func incompleteScansAndNonUTF8FilesAreReported() async throws {
        let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory).appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0xFF]).write(to: root.appending(component: "bad.md"))
        let js = resources.appending(component: "OKF.js")
        let first = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        let report = try await OKFEngine.review([first], root: root, language: .english, resource: js)
        #expect(report.contains("bad.md"))
        for number in 0..<201 {
            try Data().write(to: root.appending(component: "note-\(number).md"))
        }
        let current = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        let limited = try await OKFEngine.review([current], root: root, language: .english, resource: js)
        #expect(limited.contains("truncated"))
    }

    @Test @MainActor func initialChoiceIsRememberedIncludingJapanese() throws {
        let domain = "dev.hazakura.tests." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        #expect(store.needsInitialLanguageChoice)
        for language in WorkspaceMenuLanguage.allCases {
            store.finishInitialLanguageChoice(language)
            let reopened = try #require(AppearancePreferenceStore(suiteName: domain))
            #expect(!reopened.needsInitialLanguageChoice)
            #expect(reopened.loadMenuLanguage() == language)
        }
    }
}
