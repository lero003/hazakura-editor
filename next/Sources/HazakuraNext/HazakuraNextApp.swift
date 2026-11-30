import AppKit
import HazakuraNextCore
import Security

@main
struct HazakuraNextApp {
    private static let sandboxSavePreviewBundleID = "dev.hazakura.editor.next.sandbox-save-preview.dev"

    enum LaunchMode: Equatable {
        case development(longSample: Bool), assistDemo, sandboxPreview, sandboxSavePreview
        case rejectAssistArgument, rejectPreviewArgument

        static func resolve(bundleID: String?, arguments: [String]) -> Self {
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
        case .development(let longSample):
            runDevelopment(longSample: longSample)
        }
    }

    private static func rejectLaunch(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(EXIT_FAILURE)
    }

    @MainActor static func makeSandboxPreviewDelegate() -> ScratchApplicationDelegate {
        // Picker experiments do not need a recovery store. Never resolve the normal store's URL here.
        ScratchApplicationDelegate(source: sample, recoveryUnavailable: true,
                                   windowTitle: "Hazakura Editor Next — 権限検証用")
    }

    private static let sandboxSaveTitle = "Hazakura Editor Next — 保存権限検証用"

    static func sandboxSaveRecoveryHome(home: String, hasSandboxEntitlement: Bool) throws -> URL {
        let suffix = ["Library", "Containers", sandboxSavePreviewBundleID, "Data"]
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

    @MainActor private static func runSandboxSavePreview() {
        let entitlement = SecTaskCreateFromSelf(nil).flatMap {
            SecTaskCopyValueForEntitlement($0, "com.apple.security.app-sandbox" as CFString, nil)
        }
        let hasSandboxEntitlement = entitlement.map { CFGetTypeID($0) == CFBooleanGetTypeID() && ($0 as? Bool) == true } ?? false
        do {
            let home = try sandboxSaveRecoveryHome(home: NSHomeDirectory(), hasSandboxEntitlement: hasSandboxEntitlement)
            let launch = try makeSandboxSavePreview(in: home)
            withExtendedLifetime(launch.lease) { run(delegate: launch.delegate) }
        } catch DraftRecoveryStore.StoreError.lockContended {
            return
        } catch {
            run(delegate: ScratchApplicationDelegate(source: sample, recoveryUnavailable: true,
                                                     windowTitle: sandboxSaveTitle + "（復旧を利用できません）"))
        }
    }

    @MainActor private static func runDevelopment(longSample: Bool) {
        let source = longSample ? String(repeating: sample + "\n\n", count: 1_500) : sample
        do {
            let directory = try DraftRecoveryStore.defaultDirectory()
            let lease = try DraftRecoveryStore.claimApplicationSession(in: directory)
            let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: directory))
            let isNormalBundle = Bundle.main.bundleIdentifier == AssistCoreAIXPCServiceListener.hostID
            let bookStore = isNormalBundle ? BookCompositionStore.development() : nil
            let appearanceStore = isNormalBundle ? AppearancePreferenceStore.development() : nil
            let assistCoordinator = makeDevelopmentAssistCoordinator(bundleID: Bundle.main.bundleIdentifier) {
                CoreAIHostConfiguration.endpointForRunningHost()
            }
            withExtendedLifetime(lease) {
                run(source: source, recovery: recovery, bookCompositionStore: bookStore, appearanceStore: appearanceStore,
                    assistSystemCoordinator: assistCoordinator,
                    coreAIManagementAccess: assistCoordinator?.hasCoreAI == true ? .live : nil)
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
        assistSystemCoordinator: AssistGenerationCoordinator? = nil,
        coreAIManagementAccess: CoreAIModelManagement.Access? = nil
    ) {
        run(delegate: ScratchApplicationDelegate(source: source, recovery: recovery, recoveryUnavailable: recoveryUnavailable,
                                                 bookCompositionStore: bookCompositionStore, appearanceStore: appearanceStore,
                                                 assistSystemCoordinator: assistSystemCoordinator,
                                                 coreAIManagementAccess: coreAIManagementAccess))
    }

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
