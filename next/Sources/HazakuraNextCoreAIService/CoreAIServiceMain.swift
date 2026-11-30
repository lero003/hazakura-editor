import BackgroundAssets
import Dispatch
import Foundation
import HazakuraNextCore

@main
struct CoreAIServiceMain {
    private struct Configuration {
        let manager: AssetPackManager
        let expectedVersion: Int
        let privateStageParent: URL
    }

    static func main() {
        // This assembly lane has no provisioned Background Assets context.
        // Never derive trust from arguments, environment, or an ad-hoc bundle.
        start(configuration: nil)
    }

    private static func start(configuration: Configuration?) -> Never {
        guard let configuration, Bundle.main.bundleIdentifier == AssistCoreAIXPCServiceListener.serviceID else {
            exit(78) // EX_CONFIG; no listener, asset lookup, or worker launch
        }
        do {
            let listener = try AssistCoreAIXPCServiceListener.makeManagedListener(
                using: configuration.manager, expectedVersion: configuration.expectedVersion,
                privateStageParent: configuration.privateStageParent
            )
            withExtendedLifetime(listener) { dispatchMain() }
        } catch {
            exit(1) // Do not print machine-specific transport errors.
        }
    }
}
