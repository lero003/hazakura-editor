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

    @Test func cancellationBeforeLoadingIsNotReportedAsATerminationFailure() async {
        let root = URL(filePath: "/", directoryHint: .isDirectory)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await LocalGemmaRewriteProbe.run(inVerifiedPrivateRoot: root)
        }.value
        #expect(cancelled == .cancelled)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] != nil))
    func rewritesTheFixedFixtureUsingLocalWeights() async throws {
        let root = try await verifiedModelRoot()
        let result = await LocalGemmaRewriteProbe.run(inVerifiedPrivateRoot: root)
        #expect(result == .matchedFixture)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] != nil))
    func rejectsTheFixedFixtureCutOffAtOneToken() async throws {
        let root = try await verifiedModelRoot()
        let limited = await LocalGemmaRewriteProbe.run(inVerifiedPrivateRoot: root, tokenLimit: 1)
        #expect(limited == .missingStopToken)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] != nil),
          .timeLimit(.minutes(1)))
    func retriesInAFreshProcessAfterObservingCancellationProbeExit() async throws {
        // The caller holds this verified private extraction unchanged throughout
        // both children. No pathname or generated text is reported by the test.
        _ = try await verifiedModelRoot()
        // The framework, not the SDK, observes the directly launched child's
        // exit. Never retry after an unknown or failed outcome. No model is reused.
        _ = try await #require(processExitsWith: .exitCode(0)) {
            guard let path = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] else {
                exit(2)
            }
            let root = URL(filePath: path, directoryHint: .isDirectory)
            let result = await withTaskGroup(of: LocalGemmaRewriteProbe.CancellationOutcome.self) { group in
                group.addTask { await LocalGemmaRewriteProbe.cancelAfterFirstSnapshot(inVerifiedPrivateRoot: root) }
                return await group.next()
            }
            exit(result == .cancelled || result == .endedWithoutMoreText ? 0 : 3)
        }
        await #expect(processExitsWith: .exitCode(0)) {
            guard let path = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] else {
                exit(2)
            }
            let root = URL(filePath: path, directoryHint: .isDirectory)
            let result = await LocalGemmaRewriteProbe.run(inVerifiedPrivateRoot: root)
            exit(result == .matchedFixture ? 0 : 4)
        }
    }

    private func verifiedModelRoot() async throws -> URL {
        let path = try #require(ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"])
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let verified = (try? await AssistCoreAIManagedPayload.verifyMaterializedFiles(in: root)) == true
        try #require(verified, "The expanded local assets could not be verified against the fixed E4B v2 pins.")
        return root
    }
}
