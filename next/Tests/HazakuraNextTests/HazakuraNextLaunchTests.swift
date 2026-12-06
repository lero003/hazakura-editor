import AppKit
import Darwin
@testable import HazakuraNext
import HazakuraNextCore
import Testing

struct HazakuraNextLaunchTests {
    @Test func ordinaryLaunchStartsWithABlankManuscript() {
        #expect(HazakuraNextApp.developmentSource(longSample: false).isEmpty)
        #expect(!HazakuraNextApp.developmentSource(longSample: true).isEmpty)
    }

    @MainActor
    @Test(arguments: [false, true])
    func normalLaunchOffersCoreAIOnlyWhenAnEndpointIsSupplied(provided: Bool) throws {
        let endpoint: AssistGenerationBackends.CoreAI = { _, _, _ in
            Issue.record("Launch must not run inference.")
            return nil
        }
        let coordinator = try #require(HazakuraNextApp.makeDevelopmentAssistCoordinator(
            bundleID: AssistCoreAIXPCServiceListener.hostID,
            configuredCoreAI: { provided ? endpoint : nil }
        ))
        #expect(coordinator.hasCoreAI == provided)
    }

    @MainActor
    @Test(arguments: [nil, "dev.hazakura.editor.next.sandbox-preview.dev", "dev.hazakura.editor.next.sandbox-save-preview.dev", "dev.hazakura.editor.next.assist-demo.dev"] as [String?])
    func nonstandardLaunchesDoNotLookUpCoreAIConfiguration(bundleID: String?) {
        let coordinator = HazakuraNextApp.makeDevelopmentAssistCoordinator(bundleID: bundleID, configuredCoreAI: {
            Issue.record("An isolated launch must not inspect the inference service.")
            return nil
        })
        #expect(coordinator == nil)
    }

    @Test func separatesThePreviewBundleFromArgumentSelectedLaunches() {
        typealias Mode = HazakuraNextApp.LaunchMode
        let previewID = "dev.hazakura.editor.next.sandbox-preview.dev"
        let devID = "dev.hazakura.editor.next.dev"
        let demoID = "dev.hazakura.editor.next.assist-demo.dev"
        #expect(Mode.resolve(bundleID: previewID, arguments: []) == .sandboxPreview)
        #expect(Mode.resolve(bundleID: previewID, arguments: ["--long-sample", "--assist-review-demo"]) == .sandboxPreview)
        let savePreviewID = "dev.hazakura.editor.next.sandbox-save-preview.dev"
        #expect(Mode.resolve(bundleID: savePreviewID, arguments: ["--long-sample"]) == .sandboxSavePreview)
        #expect(Mode.resolve(bundleID: devID, arguments: ["--build-sandbox-save-preview"]) == .rejectPreviewArgument)
        #expect(Mode.resolve(bundleID: demoID, arguments: []) == .assistDemo)
        #expect(Mode.resolve(bundleID: devID, arguments: []) == .development(longSample: false))
        #expect(Mode.resolve(bundleID: devID, arguments: ["--sandbox-preview"]) == .rejectPreviewArgument)
        #expect(Mode.resolve(bundleID: nil, arguments: ["--build-sandbox-preview"]) == .rejectPreviewArgument)
        #expect(Mode.resolve(bundleID: devID, arguments: ["--long-sample"]) == .development(longSample: true))
        #expect(Mode.resolve(bundleID: nil, arguments: ["--assist-review-demo"]) == .rejectAssistArgument)
    }

    @Test func testFlightAndDeviceQAHaveExplicitLaunchModes() {
        typealias Mode = HazakuraNextApp.LaunchMode
        let store = "dev.hazakura.editor"
        let qa = "dev.hazakura.editor.next.device-qa.dev"
        #expect(Mode.resolve(bundleID: store, arguments: []) == .storeCandidate)
        #expect(Mode.resolve(bundleID: qa, arguments: []) == .deviceQA)
        for id in [store, qa] {
            #expect(Mode.resolve(bundleID: id, arguments: ["--long-sample"]) == .rejectCandidateArgument)
            #expect(Mode.resolve(bundleID: id, arguments: ["--assist-review-demo"]) == .rejectCandidateArgument)
        }
    }

    @Test func directDistributionRequiresItsOwnBundleAndSandboxHome() throws {
        let id = "dev.hazakura.editor.direct"
        let root = "/isolated-home/Library/Containers/"
        let home = root + id + "/Data"
        #expect(HazakuraNextApp.LaunchMode.resolve(bundleID: id, arguments: []) == .directRelease)
        #expect(HazakuraNextApp.LaunchMode.resolve(bundleID: id, arguments: ["--long-sample"]) == .rejectCandidateArgument)
        #expect(try HazakuraNextApp.candidateSandboxHome(home, true, .direct).path == home)
        #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) {
            _ = try HazakuraNextApp.candidateSandboxHome(root + "dev.hazakura.editor/Data", true, .direct)
        }
        #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) {
            _ = try HazakuraNextApp.candidateSandboxHome(home, false, .direct)
        }
    }

    @MainActor
    @Test func directDistributionKeepsLocalEditingWithStoredNetworkAndAssistPreferencesDisabled() throws {
        let suite = "direct-release-test-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let preferences = try #require(AppearancePreferenceStore(suiteName: suite))
        var previous = WritingOptions()
        previous.allowHTTPSImages = true
        previous.localAssistEnabled = true
        previous.coreAIEnabled = true
        previous.automaticBackups = true
        preferences.saveWritingOptions(previous)
        let session = WorkspaceSession(source: "合成原稿", appearanceStore: preferences, isDirectRelease: true)
        #expect(session.canEditSource)
        #expect(session.writingOptions.allowHTTPSImages == false)
        #expect(session.writingOptions.localAssistEnabled == false)
        #expect(session.writingOptions.coreAIEnabled == false)
        #expect(session.writingOptions.automaticBackups)
        #expect(preferences.writingOptions().allowHTTPSImages)
    }

    @Test(arguments: [false, true])
    func candidateRequiresItsOwnSandboxHome(isStore: Bool) throws {
        let id = isStore ? "dev.hazakura.editor" : "dev.hazakura.editor.next.device-qa.dev"
        let other = isStore ? "dev.hazakura.editor.next.device-qa.dev" : "dev.hazakura.editor"
        let root = "/isolated-home/Library/Containers/"
        let expected = root + id + "/Data"
        let resolve = HazakuraNextApp.candidateSandboxHome
        let lane: HazakuraNextApp.CandidateLane = isStore ? .store : .deviceQA
        #expect(try resolve(expected, true, lane).path == expected)
        for path in ["/isolated-home", root + other + "/Data", root + id + "/Data/subfolder", "/../" + String(expected.dropFirst())] {
            #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) { _ = try resolve(path, true, lane) }
        }
        #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) { _ = try resolve(expected, false, lane) }
    }

    @MainActor
    @Test func systemCommandsRequireRecoveryAndAnInjectedCoordinator() throws {
        let generation = AssistGenerationCoordinator(backend: { _ in
            Issue.record("Creating menus must not start the System backend.")
            return nil
        })
        let recovery = RecoveryCheckpointQueue(backend: .init(checkpoint: { _ in }, candidates: { [] }, discardConfirmed: { _ in }))
        let configured = AssistGenerationCoordinator(backends: .init(system: { _ in
            Issue.record("Creating menus must not start the System backend.")
            return nil
        }, coreAI: { _, _, _ in
            Issue.record("Creating menus must not start the Core AI backend.")
            return nil
        }))
        let inputs: [(ScratchApplicationDelegate, system: Bool, coreAI: Bool)] = [
            (.init(source: "試験", recovery: recovery, assistSystemCoordinator: generation), true, false),
            (.init(source: "試験", recovery: recovery, assistSystemCoordinator: configured), true, true),
            (.init(source: "試験", recovery: recovery, recoveryUnavailable: true, assistSystemCoordinator: configured), false, false),
            (.init(source: "試験", assistSystemCoordinator: configured), false, false),
            (.init(source: "試験", recovery: recovery), false, false),
            (HazakuraNextApp.makeSandboxPreviewDelegate(), false, false)
        ]
        for (delegate, expected, expectsCoreAI) in inputs {
            let edit = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
            let systemTitle = expectsCoreAI ? "選択範囲を System で整える" : "選択範囲を自然な文に整える（オンデバイス）"
            let request = edit.item(withTitle: systemTitle)
            let coreAI = edit.item(withTitle: "選択範囲を Core AI で整える（Gemma 4 E4B v2）")
            #expect((coreAI != nil) == expectsCoreAI)
            if let coreAI { #expect(!delegate.validateMenuItem(coreAI)) }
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
    @Test func modelManagementIsOfferedOnlyWithConfiguredCoreAIAndRecovery() throws {
        let recovery = RecoveryCheckpointQueue(backend: .init(checkpoint: { _ in }, candidates: { [] }, discardConfirmed: { _ in }))
        let configured = AssistGenerationCoordinator(backends: .init(system: { _ in nil }, coreAI: { _, _, _ in nil }))
        let systemOnly = AssistGenerationCoordinator(backend: { _ in nil })
        let access = CoreAIModelManagement.Access(inspect: { _ in
            Issue.record("Opening a management sheet must not inspect assets.")
            return .unconfigured
        }, mutate: { _, _ in
            Issue.record("Opening a management sheet must not mutate assets.")
            return .unconfigured
        })
        let inputs: [(ScratchApplicationDelegate, Bool)] = [
            (.init(source: "試験", recovery: recovery, assistSystemCoordinator: configured, coreAIManagementAccess: access), true),
            (.init(source: "試験", recovery: recovery, assistSystemCoordinator: configured), false),
            (.init(source: "試験", recovery: recovery, assistSystemCoordinator: systemOnly, coreAIManagementAccess: access), false),
            (.init(source: "試験", assistSystemCoordinator: configured, coreAIManagementAccess: access), false)
        ]
        for (delegate, expected) in inputs {
            let edit = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
            #expect((edit.item(withTitle: "Core AIモデルを管理…") != nil) == expected)
            let window = delegate.prepareWindow()
            defer { window.close() }
            let session = try #require(delegate.session)
            #expect(session.canRequestCoreAIManagement == expected)
            session.requestCoreAIManagement()
            #expect((session.coreAIManagementRequest != nil) == expected)
            if expected {
                let request = try #require(session.coreAIManagementRequest)
                #expect(session.isBusy)
                session.window = nil
                #expect(!session.isBusy)
                #expect(session.coreAIManagementRequest == nil)
                #expect(!request.management.canInspect)
            }
        }
    }

    @Test func sandboxSaveRecoveryHomeRejectsTheNormalHomeAndOtherAppContainers() throws {
        let prefix = "/synthetic/account/Library/Containers/"
        let expected = prefix + "dev.hazakura.editor.next.sandbox-save-preview.dev/Data"
        let home = try HazakuraNextApp.sandboxSaveRecoveryHome(home: expected, hasSandboxEntitlement: true)
        #expect(home.path == expected)
        for path in ["/synthetic/account", prefix + "dev.hazakura.editor.next.dev/Data",
                     expected + "/../Data"] {
            #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) {
                _ = try HazakuraNextApp.sandboxSaveRecoveryHome(home: path, hasSandboxEntitlement: true)
            }
        }
        #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) {
            _ = try HazakuraNextApp.sandboxSaveRecoveryHome(home: expected, hasSandboxEntitlement: false)
        }
    }

    @MainActor
    @Test func sandboxSavePreviewUsesAnExclusiveSeparateStoreForTheOriginalSaveFlow() async throws {
        let resolved = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let path = try #require(resolved)
        defer { free(path) }
        let directory = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appending(path: "hazakura-sandbox-save-launch-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if directory.resolvingSymlinksInPath().path == directory.path {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let normalStore = directory.appending(path: "dev.hazakura.editor.next.dev.draft-recovery",
                                              directoryHint: .isDirectory)
        let normalLease = try DraftRecoveryStore.claimApplicationSession(in: normalStore)
        defer { withExtendedLifetime(normalLease) {} }
        let normalDraft = RecoveryDraft(id: UUID(), revision: 1, source: "別の保存領域の原稿\n")
        let store = DraftRecoveryStore(directory: normalStore)
        try await store.checkpoint(normalDraft)

        let launch = try HazakuraNextApp.makeSandboxSavePreview(in: directory)
        defer { withExtendedLifetime(launch.lease) {} }
        #expect(throws: DraftRecoveryStore.StoreError.lockContended) {
            _ = try HazakuraNextApp.makeSandboxSavePreview(in: directory)
        }
        let window = launch.delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(launch.delegate.session)
        #expect(window.title == "Hazakura Editor Next — 保存権限検証用")
        #expect(window.isVisible == false)
        #expect(!session.recoveryUnavailable)
        #expect(!session.supportsBookComposition)
        #expect(session.canOpenForEditing)
        let editMenu = try #require(launch.delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
        #expect(editMenu.item(withTitle: "選択範囲を自然な文に整える（オンデバイス）") == nil)

        let file = directory.appending(path: "fixture.txt")
        try Data("合成原本\r\n".utf8).write(to: file, options: .withoutOverwriting)
        session.requestOpenForEditing()
        let open = try #require(session.openRequest)
        await session.openSelectedFileForEditing(open, choose: { _ in SelectedOpenAccess(url: file) })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil)
        let edited = "合成原本\r\n追記\n"
        session.applyCommittedSource(edited, to: tab.id)
        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: file) == Data(edited.utf8))
        #expect(!session.canSaveOriginal)
        #expect(try await store.drafts() == [normalDraft])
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
