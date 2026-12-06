import AppKit
import HazakuraNextCore
import Security

@main
struct HazakuraNextApp {
    private static let sandboxSavePreviewBundleID = "dev.hazakura.editor.next.sandbox-save-preview.dev"
    enum CandidateLane: String {
        case store = "dev.hazakura.editor"
        case deviceQA = "dev.hazakura.editor.next.device-qa.dev"
        case direct = "dev.hazakura.editor.direct"
    }

    enum LaunchMode: Equatable {
        case development(longSample: Bool), assistDemo, sandboxPreview, sandboxSavePreview
        case storeCandidate, deviceQA, directRelease
        case rejectAssistArgument, rejectPreviewArgument, rejectCandidateArgument

        static func resolve(bundleID: String?, arguments: [String]) -> Self {
            // Do not allow a distribution identity to take any of the dev/probe routes.
            if let bundleID, let lane = CandidateLane(rawValue: bundleID) {
                if arguments.contains(where: { $0.hasPrefix("--") }) { return .rejectCandidateArgument }
                switch lane {
                case .store: return .storeCandidate
                case .deviceQA: return .deviceQA
                case .direct: return .directRelease
                }
            }
            switch bundleID {
            case "dev.hazakura.editor.next.assist-demo.dev": return .assistDemo
            case "dev.hazakura.editor.next.sandbox-preview.dev": return .sandboxPreview
            case sandboxSavePreviewBundleID: return .sandboxSavePreview
            default: break
            }
            if arguments.contains("--assist-review-demo") { return .rejectAssistArgument }
            let previewArguments = ["--sandbox-preview", "--build-sandbox-preview",
                                    "--sandbox-save-preview", "--build-sandbox-save-preview"]
            if arguments.contains(where: previewArguments.contains) { return .rejectPreviewArgument }
            return .development(longSample: arguments.contains("--long-sample"))
        }
    }

    @MainActor static func main() {
        let mode = LaunchMode.resolve(bundleID: Bundle.main.bundleIdentifier,
                                      arguments: Array(ProcessInfo.processInfo.arguments.dropFirst()))
        #if HAZAKURA_DIRECT_RELEASE
        guard mode == .directRelease, isExpectedDeveloperIDSigned() else {
            rejectLaunch("GitHub版の配布署名または起動方法を確認できません。公式のDMGからアプリを入れ直し、Finderから開いてください。")
        }
        runCandidate(.direct)
        #else
        switch mode {
        case .assistDemo:
            run(delegate: AssistReviewDemoDelegate())
        case .sandboxPreview:
            run(delegate: makeSandboxPreviewDelegate())
        case .sandboxSavePreview:
            runSandboxSavePreview()
        case .rejectAssistArgument:
            rejectLaunch("採用デモは専用バンドルか開発用起動スクリプトで開いてください。")
        case .rejectPreviewArgument:
            rejectLaunch("権限検証は専用バンドルで行ってください。")
        case .storeCandidate:
            guard isAppleSignedStoreCandidate() else {
                rejectCandidateLaunch("アプリの配布署名を確認できません。入手元からHazakura Editorを再インストールしてください。")
            }
            runCandidate(.store)
        case .deviceQA:
            runCandidate(.deviceQA)
        case .directRelease:
            rejectLaunch("GitHub版には直接配布用のビルドが必要です。")
        case .rejectCandidateArgument:
            rejectCandidateLaunch("この版は開発用の起動オプションを受け付けません。Finderからアプリを開いてください。")
        case .development(let longSample):
            runDevelopment(longSample: longSample)
        }
        #endif
    }

    private static func rejectLaunch(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(EXIT_FAILURE)
    }

    @MainActor private static func rejectCandidateLaunch(_ message: String) -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.finishLaunching()
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Hazakura Editorを起動できません"
        alert.informativeText = message
        alert.addButton(withTitle: "終了")
        application.activate()
        alert.runModal()
        rejectLaunch(message)
    }

    @MainActor static func makeSandboxPreviewDelegate() -> ScratchApplicationDelegate {
        // Picker experiments do not need a recovery store. Never resolve the normal store's URL here.
        ScratchApplicationDelegate(source: sample, recoveryUnavailable: true,
                                   windowTitle: "Hazakura Editor Next — 権限検証用")
    }

    private static let sandboxSaveTitle = "Hazakura Editor Next — 保存権限検証用"

    static func sandboxSaveRecoveryHome(home: String, hasSandboxEntitlement: Bool) throws -> URL {
        try sandboxHome(home, hasSandboxEntitlement, bundleID: sandboxSavePreviewBundleID)
    }

    static func candidateSandboxHome(_ home: String, _ hasSandboxEntitlement: Bool, _ lane: CandidateLane) throws -> URL {
        try sandboxHome(home, hasSandboxEntitlement, bundleID: lane.rawValue)
    }

    private static func sandboxHome(_ home: String, _ hasSandboxEntitlement: Bool, bundleID: String) throws -> URL {
        let suffix = ["Library", "Containers", bundleID, "Data"]
        let bytes = home.utf8
        let parts = bytes.split(separator: 0x2f)
        guard hasSandboxEntitlement, bytes.first == 0x2f, !bytes.contains(0),
              parts.count > suffix.count,
              !parts.contains(where: { $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) }),
              parts.suffix(suffix.count).elementsEqual(suffix, by: { $0.elementsEqual($1.utf8) }) else {
            throw DraftRecoveryStore.StoreError.unsafeLocation
        }
        return URL(filePath: home, directoryHint: .isDirectory)
    }

    @MainActor static func makeSandboxSavePreview(in home: URL) throws
        -> (delegate: ScratchApplicationDelegate, lease: DraftRecoveryStore.ApplicationSession) {
        // A separate leaf; the recovery store refuses symlinked ancestors and unsafe ownership.
        let directory = home.appending(path: "HazakuraNextSandboxSaveRecovery", directoryHint: .isDirectory)
        let lease = try DraftRecoveryStore.claimApplicationSession(in: directory)
        let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: directory))
        return (ScratchApplicationDelegate(source: sample, recovery: recovery, windowTitle: sandboxSaveTitle), lease)
    }

    private static func hasSandboxEntitlement() -> Bool { hasEntitlement("com.apple.security.app-sandbox") }

    private static func hasEntitlement(_ name: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, name as CFString, nil) else {
            return false
        }
        return CFGetTypeID(value) == CFBooleanGetTypeID() && (value as? Bool) == true
    }

    private static func isAppleSignedStoreCandidate() -> Bool {
        hasRunningSignature(matching: "anchor apple generic and identifier \"\(CandidateLane.store.rawValue)\"")
    }

    private static func isExpectedDeveloperIDSigned() -> Bool {
        guard let team = Bundle.main.object(forInfoDictionaryKey: "HazakuraDirectTeamIdentifier") as? String,
              team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil,
              hasSandboxEntitlement(), hasEntitlement("com.apple.security.files.user-selected.read-write"),
              hasEntitlement("com.apple.security.files.bookmarks.app-scope") else { return false }
        return hasRunningSignature(matching: """
            anchor apple generic and identifier "\(CandidateLane.direct.rawValue)" and \
            certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
            certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "\(team)"
            """)
    }

    private static func hasRunningSignature(matching expression: String) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    @MainActor private static func runSandboxSavePreview() {
        do {
            let home = try sandboxSaveRecoveryHome(home: NSHomeDirectory(), hasSandboxEntitlement: hasSandboxEntitlement())
            let launch = try makeSandboxSavePreview(in: home)
            withExtendedLifetime(launch.lease) { run(delegate: launch.delegate) }
        } catch DraftRecoveryStore.StoreError.lockContended {
            return
        } catch {
            run(delegate: ScratchApplicationDelegate(source: sample, recoveryUnavailable: true,
                                                     windowTitle: sandboxSaveTitle + "（復旧を利用できません）"))
        }
    }

    @MainActor private static func runCandidate(_ lane: CandidateLane) {
        let title = lane == .deviceQA ? "Hazakura Editor — 実機確認用" : "Hazakura Editor"
        do {
            let launch = try makeCandidate(home: NSHomeDirectory(), hasSandboxEntitlement: hasSandboxEntitlement(),
                                           lane: lane, title: title)
            withExtendedLifetime(launch.lease) { run(delegate: launch.delegate) }
        } catch DraftRecoveryStore.StoreError.lockContended {
            rejectCandidateLaunch("復旧領域を使用中です。すでに開いているHazakura Editorを確認してから、もう一度起動してください。")
        } catch {
            rejectCandidateLaunch("第二世代の復旧領域を利用できません。アプリを開き直してください。解決しない場合は、このメッセージを添えてサポートへご連絡ください。")
        }
    }

    @MainActor static func makeCandidate(home runtimeHome: String, hasSandboxEntitlement: Bool, lane: CandidateLane, title: String)
        throws -> (delegate: ScratchApplicationDelegate, lease: DraftRecoveryStore.ApplicationSession) {
        // The Store identity is shared with v4. Keep editor preferences and recovery separate.
        // Only Background Assets uses the registered model-delivery group.
        let home = try candidateSandboxHome(runtimeHome, hasSandboxEntitlement, lane)
        let directory = home.appending(path: "HazakuraSecondGenerationV5Recovery", directoryHint: .isDirectory)
        let lease = try DraftRecoveryStore.claimApplicationSession(in: directory)
        let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: directory))
        // A separate sibling in this lane's validated home. Initialization does not touch the archive.
        let history = SavedVersionHistoryStore(directory: home.appending(
            path: "HazakuraSecondGenerationV5SavedVersionHistory", directoryHint: .isDirectory))
        let domain = lane.rawValue + ".second-generation.v5"
        #if HAZAKURA_DIRECT_RELEASE
        let assist: AssistGenerationCoordinator? = nil
        let management: CoreAIModelManagement.Access? = nil
        #else
        let coreAI = lane == .store ? CoreAIHostConfiguration.storeIntegration() : nil
        let assist = lane == .direct ? nil : AssistGenerationCoordinator(
            backends: .init(system: { await AssistSystemBackend.generate($0) }, coreAI: coreAI?.generate))
        let management = coreAI?.management
        #endif
        let delegate = ScratchApplicationDelegate(
            source: lane == .deviceQA ? sample : "", recovery: recovery,
            bookCompositionStore: BookCompositionStore(suiteName: domain + ".book-composition"),
            appearanceStore: AppearancePreferenceStore(suiteName: domain + ".presentation"),
            recentWorkspaceStore: hasEntitlement("com.apple.security.files.bookmarks.app-scope")
                ? RecentWorkspaceStore(suiteName: domain + ".recent-workspace", scope: .appScoped) : nil,
            savedVersionHistoryStore: history,
            assistSystemCoordinator: assist, coreAIManagementAccess: management,
            windowTitle: title, applicationName: "Hazakura Editor", showsDevelopmentMenu: false,
            isDirectRelease: lane == .direct
        )
        return (delegate, lease)
    }

    static func developmentSource(longSample: Bool) -> String {
        longSample ? String(repeating: sample + "\n\n", count: 1_500) : ""
    }

    #if !HAZAKURA_DIRECT_RELEASE
    @MainActor private static func runDevelopment(longSample: Bool) {
        let source = developmentSource(longSample: longSample)
        do {
            let directory = try DraftRecoveryStore.defaultDirectory()
            let lease = try DraftRecoveryStore.claimApplicationSession(in: directory)
            let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: directory))
            let isNormalBundle = Bundle.main.bundleIdentifier == AssistCoreAIXPCServiceListener.hostID
            let bookStore = isNormalBundle ? BookCompositionStore.development() : nil
            let appearanceStore = isNormalBundle ? AppearancePreferenceStore.development() : nil
            let recentWorkspaceStore = isNormalBundle && !hasSandboxEntitlement()
                ? RecentWorkspaceStore(suiteName: "dev.hazakura.editor.next.dev.recent-workspace", scope: .local) : nil
            let coreAI = CoreAIHostConfiguration.integrationForRunningHost()
            let assistCoordinator = makeDevelopmentAssistCoordinator(bundleID: Bundle.main.bundleIdentifier) { coreAI?.generate }
            withExtendedLifetime(lease) {
                run(source: source, recovery: recovery, bookCompositionStore: bookStore, appearanceStore: appearanceStore,
                    recentWorkspaceStore: recentWorkspaceStore, assistSystemCoordinator: assistCoordinator,
                    coreAIManagementAccess: coreAI?.management)
            }
        } catch DraftRecoveryStore.StoreError.lockContended {
            // Launch Services brings the running app forward. If invoked directly, a second
            // process must not start editing or delete the running app's recovery records.
            return
        } catch {
            run(source: source, recovery: nil, recoveryUnavailable: true)
        }
    }

    @MainActor static func makeDevelopmentAssistCoordinator(
        bundleID: String?, configuredCoreAI: () -> AssistGenerationBackends.CoreAI?
    ) -> AssistGenerationCoordinator? {
        guard bundleID == AssistCoreAIXPCServiceListener.hostID else { return nil }
        return AssistGenerationCoordinator(backends: .init(system: { await AssistSystemBackend.generate($0) },
                                                           coreAI: configuredCoreAI()))
    }

    @MainActor private static func run(
        source: String, recovery: RecoveryCheckpointQueue?, recoveryUnavailable: Bool = false,
        bookCompositionStore: BookCompositionStore? = nil, appearanceStore: AppearancePreferenceStore? = nil,
        recentWorkspaceStore: RecentWorkspaceStore? = nil, assistSystemCoordinator: AssistGenerationCoordinator? = nil,
        coreAIManagementAccess: CoreAIModelManagement.Access? = nil
    ) {
        run(delegate: ScratchApplicationDelegate(source: source, recovery: recovery, recoveryUnavailable: recoveryUnavailable,
                                                 bookCompositionStore: bookCompositionStore, appearanceStore: appearanceStore,
                                                 recentWorkspaceStore: recentWorkspaceStore, assistSystemCoordinator: assistSystemCoordinator,
                                                 coreAIManagementAccess: coreAIManagementAccess))
    }
    #endif

    @MainActor private static func run(delegate: any NSApplicationDelegate) {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    private static let sample = """
        # 日本語の原稿

        ここは保存しない検証用の原稿です。入力・変換・取り消しを試せます。

        - Markdownの記号は原文のまま
        - 絵文字 🌸 と結合文字 が
        - 長い行もここで編集できます。
        """
}
