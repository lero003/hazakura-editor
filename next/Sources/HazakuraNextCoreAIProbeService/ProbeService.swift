import Dispatch
import Foundation
import HazakuraNextCore

@main
struct ProbeService {
    static func main() {
        guard Bundle.main.bundleIdentifier == AssistCoreAIXPCProbe.serviceID else { exit(2) }
        do {
            let listener = try AssistCoreAIXPCProbe.makeListener()
            withExtendedLifetime(listener) { dispatchMain() }
        } catch {
            // Diagnostics from the transport may include machine-specific data.
            exit(1)
        }
    }
}
