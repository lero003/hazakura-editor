import Foundation
import HazakuraNextCore

@main
struct ProbeHost {
    static func main() async {
        guard CommandLine.arguments.count == 1,
              Bundle.main.bundleIdentifier == AssistCoreAIXPCProbe.hostID else {
            reportFailure("XPC probe must be run from its own app bundle, without arguments.", status: 2)
        }
        do {
            try await AssistCoreAIXPCProbe.check(deadline: ContinuousClock().now.advanced(by: .seconds(5)))
            print("XPC confirmation received.")
        } catch {
            // Do not print peer-provided errors or reply contents.
            reportFailure("XPC confirmation did not succeed.", status: 1)
        }
    }

    private static func reportFailure(_ message: String, status: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(status)
    }
}
