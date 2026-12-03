import Darwin
import Dispatch
import HazakuraNextCore

@main
struct CoreAIServiceMain {
    static func main() {
        #if arch(arm64)
        guard #available(macOS 27.2, *),
              AssistCoreAISignedConfiguration.verifiedPackVersionForRunningProcess(.service) != nil,
              let parent = try? AssistCoreAIManagedPayload.prepareServiceStageParent() else {
            exit(EX_CONFIG) // No listener, asset lookup, or worker launch.
        }
        do {
            let listener = try AssistCoreAIXPCServiceListener.makeHostManagedTransferListener(privateStageParent: parent)
            withExtendedLifetime(listener) { dispatchMain() }
        } catch {
            exit(EXIT_FAILURE) // Do not print machine-specific transport errors.
        }
        #else
        exit(EX_CONFIG)
        #endif
    }
}
