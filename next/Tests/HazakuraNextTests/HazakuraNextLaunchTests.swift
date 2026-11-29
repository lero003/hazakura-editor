import AppKit
@testable import HazakuraNext
import HazakuraNextCore
import Testing

struct HazakuraNextLaunchTests {
    @Test func separatesThePreviewBundleFromArgumentSelectedLaunches() {
        typealias Mode = HazakuraNextApp.LaunchMode
        let previewID = "dev.hazakura.editor.next.sandbox-preview.dev"
        let devID = "dev.hazakura.editor.next.dev"
        let demoID = "dev.hazakura.editor.next.assist-demo.dev"
        #expect(Mode.resolve(bundleID: previewID, arguments: []) == .sandboxPreview)
        #expect(Mode.resolve(bundleID: previewID, arguments: ["--long-sample", "--assist-review-demo"]) == .sandboxPreview)
        #expect(Mode.resolve(bundleID: demoID, arguments: []) == .assistDemo)
        #expect(Mode.resolve(bundleID: devID, arguments: []) == .development(longSample: false))
        #expect(Mode.resolve(bundleID: devID, arguments: ["--sandbox-preview"]) == .rejectPreviewArgument)
        #expect(Mode.resolve(bundleID: nil, arguments: ["--build-sandbox-preview"]) == .rejectPreviewArgument)
        #expect(Mode.resolve(bundleID: devID, arguments: ["--long-sample"]) == .development(longSample: true))
        #expect(Mode.resolve(bundleID: nil, arguments: ["--assist-review-demo"]) == .rejectAssistArgument)
    }

    @MainActor
    @Test func systemCommandsRequireRecoveryAndAnInjectedCoordinator() throws {
        let generation = AssistGenerationCoordinator(backend: { _ in
            Issue.record("Creating menus must not start the System backend.")
            return nil
        })
        let recovery = RecoveryCheckpointQueue(backend: .init(checkpoint: { _ in }, candidates: { [] }, discardConfirmed: { _ in }))
        let inputs: [(ScratchApplicationDelegate, Bool)] = [
            (.init(source: "試験", recovery: recovery, assistSystemCoordinator: generation), true),
            (.init(source: "試験", recovery: recovery, recoveryUnavailable: true, assistSystemCoordinator: generation), false),
            (.init(source: "試験", assistSystemCoordinator: generation), false),
            (.init(source: "試験", recovery: recovery), false),
            (HazakuraNextApp.makeSandboxPreviewDelegate(), false)
        ]
        for (delegate, expected) in inputs {
            let edit = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
            let request = edit.item(withTitle: "選択範囲を自然な文に整える（オンデバイス）")
            let stop = edit.item(withTitle: "候補の生成を中止")
            let applied = edit.item(withTitle: "直近の採用差分…")
            #expect((request != nil) == expected)
            #expect((stop != nil) == expected)
            #expect((applied != nil) == expected)
            if let request, let stop, let applied {
                #expect(!delegate.validateMenuItem(request))
                #expect(!delegate.validateMenuItem(stop))
                #expect(!delegate.validateMenuItem(applied))
            }
        }
    }

    @MainActor
    @Test func sandboxPreviewUsesAnUnsavedSessionWithNoRecoveryStore() throws {
        let delegate = HazakuraNextApp.makeSandboxPreviewDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        #expect(window.title == "Hazakura Editor Next — 権限検証用")
        #expect(window.isVisible == false)
        #expect(session.recovery == nil)
        #expect(session.recoveryUnavailable)
        #expect(!session.supportsBookComposition)
        session.requestRecovery()
        #expect(!session.showsRecovery)
        #expect(session.canAddTab)
        #expect(session.canSaveCopy)
    }
}
