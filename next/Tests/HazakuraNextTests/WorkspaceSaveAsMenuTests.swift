import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceSaveAsMenuTests {
    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func shiftCommandSMeansSaveAsAndNeverCopy(_ language: WorkspaceMenuLanguage) throws {
        let domain = "WorkspaceSaveAsMenuTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let delegate = ScratchApplicationDelegate(source: "合成原稿", recovery: makeRecovery(), appearanceStore: store)
        let file = try #require(delegate.makeMainMenu().item(withTitle: language.fileMenu)?.submenu)
        let saveAs = try #require(file.item(withTitle: language.title("別名で保存…", "Save As…", "べつめいでほぞん…")))
        let copy = try #require(file.item(withTitle: language.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…")))
        let action = try #require(saveAs.action)

        #expect(saveAs.target === delegate)
        #expect(action != copy.action)
        let shiftedS = (saveAs.keyEquivalent == "s" && saveAs.keyEquivalentModifierMask == [.command, .shift]) ||
            (saveAs.keyEquivalent == "S" && saveAs.keyEquivalentModifierMask == .command)
        #expect(shiftedS)
        #expect(copy.keyEquivalent.isEmpty)
        #expect(delegate.validateMenuItem(saveAs) == false)

        let readOnlyDelegate = ScratchApplicationDelegate(source: "権限検証用の合成原稿", appearanceStore: store)
        let readOnlyFile = try #require(readOnlyDelegate.makeMainMenu().item(withTitle: language.fileMenu)?.submenu)
        #expect(readOnlyFile.item(withTitle: saveAs.title) == nil)
        let readOnlyCopy = try #require(readOnlyFile.item(withTitle: copy.title))
        #expect(readOnlyCopy.keyEquivalent.isEmpty)
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func encodedCopyMenuNamesItsEffectAndRoutesToCopy(_ language: WorkspaceMenuLanguage) throws {
        let domain = "WorkspaceSaveAsMenuTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let delegate = ScratchApplicationDelegate(source: "合成原稿", recovery: makeRecovery(), appearanceStore: store)
        let window = MenuWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        window.contentViewController = nil
        let file = try #require(delegate.makeMainMenu().item(withTitle: language.fileMenu)?.submenu)
        let submenu = try #require(file.item(withTitle: language.title("文字コードを指定してコピーを保存",
            "Save a Copy with Encoding", "もじこーどをえらんでこぴーをほぞん"))?.submenu)
        let name = language.title("コピーをUTF-8（BOMなし）で保存…", "Save a Copy as UTF-8 (No BOM)…",
                                  "こぴーをUTF-8（BOMなし）でほぞん…")
        let item = try #require(submenu.item(withTitle: name))
        let action = try #require(item.action)
        let session = try #require(delegate.session)
        try #require(delegate.validateMenuItem(item))
        _ = delegate.perform(action, with: item)
        #expect(session.saveCopyRequest != nil)
        #expect(session.firstSaveRequest == nil)
    }

    @Test func saveAsTargetsTheCurrentOriginalAndRequiresTheActiveWorkspace() async throws {
        let resolvedPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let path = try #require(resolvedPath)
        defer { free(path) }
        let directory = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appending(path: "hazakura-save-as-menu-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            let resolved = directory.resolvingSymlinksInPath()
            if resolved.path == directory.path { try? FileManager.default.removeItem(at: resolved) }
        }
        let original = directory.appending(path: "original.md")
        try Data("合成原稿".utf8).write(to: original, options: .withoutOverwriting)
        let delegate = ScratchApplicationDelegate(source: "未命名", recovery: makeRecovery())
        let window = MenuWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        // Exercise native menu routing without presenting an actual document picker.
        window.contentViewController = nil
        let session = try #require(delegate.session)
        let file = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        let saveAs = try #require(file.item(withTitle: "別名で保存…"))
        let action = try #require(saveAs.action)
        let untitledID = try #require(session.tabs.selectedID)
        try #require(delegate.validateMenuItem(saveAs))
        _ = delegate.perform(action, with: saveAs)
        let firstSave = try #require(session.firstSaveRequest)
        #expect(firstSave.attempt.documentID == untitledID && firstSave.attempt.priorOriginal == nil)
        #expect(session.saveCopyRequest == nil)
        session.cancelFirstSave(firstSave.id)

        session.requestOpenForEditing()
        let open = try #require(session.openRequest)
        await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(url: original) }
        let selected = try #require(session.tabs.selectedID)
        try #require(delegate.validateMenuItem(saveAs))

        window.reportsKey = false
        #expect(delegate.validateMenuItem(saveAs) == false)
        _ = delegate.perform(action, with: saveAs)
        #expect(session.firstSaveRequest == nil)

        window.reportsKey = true
        _ = delegate.perform(action, with: saveAs)
        let request = try #require(session.firstSaveRequest)
        #expect(request.attempt.documentID == selected)
        #expect(request.attempt.priorOriginal?.name == "original.md")
        guard case .none = request.followUp else { Issue.record("Save As must keep the tab and window open."); return }
        #expect(session.saveCopyRequest == nil)
        #expect(delegate.validateMenuItem(saveAs) == false)
        session.cancelFirstSave(request.id)
    }

    private func makeRecovery() -> RecoveryCheckpointQueue {
        RecoveryCheckpointQueue(backend: .init(checkpoint: { _ in }, candidates: { [] }, discardConfirmed: { _ in }))
    }

    private final class MenuWindow: NSWindow {
        var reportsKey = true
        override var isKeyWindow: Bool { reportsKey }
        override var isVisible: Bool { true }
    }
}
