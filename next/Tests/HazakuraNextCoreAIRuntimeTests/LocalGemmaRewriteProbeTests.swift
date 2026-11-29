import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNextCoreAIRuntime

@Suite struct LocalGemmaRewriteProbeTests {
    @Test func acceptsOnlyTheCompleteFixtureWithHeadroom() {
        let expected = "照合番号は7です。"
        #expect(LocalGemmaRewriteProbe.matchesFixture(expected, inputTokens: 200, outputTokens: 10))
        #expect(!LocalGemmaRewriteProbe.matchesFixture("照合番号は7", inputTokens: 200, outputTokens: 10))
        #expect(!LocalGemmaRewriteProbe.matchesFixture(expected, inputTokens: 0, outputTokens: 10))
        #expect(!LocalGemmaRewriteProbe.matchesFixture(expected, inputTokens: 200, outputTokens: 0))
        #expect(!LocalGemmaRewriteProbe.matchesFixture(expected, inputTokens: 200, outputTokens: 128))
        #expect(!LocalGemmaRewriteProbe.matchesFixture(expected, inputTokens: 3969, outputTokens: 10))
        #expect(!LocalGemmaRewriteProbe.matchesFixture(expected, inputTokens: Int.max, outputTokens: 10))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] != nil))
    func rewritesTheFixedFixtureUsingLocalWeights() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"])
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let verified: Bool
        do {
            verified = try await AssistCoreAIManagedPayload.verifyMaterializedFiles(in: root)
        } catch {
            Issue.record("Local probe asset verification failed.")
            return
        }
        try #require(verified, "The expanded local assets did not match the fixed E4B v2 pins.")
        let result = await LocalGemmaRewriteProbe.run(inVerifiedPrivateRoot: root)
        #expect(result == .matchedFixture)
    }
}
