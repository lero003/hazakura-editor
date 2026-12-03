import Foundation
import Synchronization
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIHostOperationsTests {
    @Test(.timeLimit(.minutes(1)))
    func generationHoldsTheHostSlotUntilItsProviderReturns() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let calls = Mutex<[String]>([])
        let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: "合成原稿", instruction: "短くする")
        let host = AssistCoreAIHostOperations(inspect: {
            calls.withLock { $0.append("inspect") }
            return .expectedVersionReported
        }, mutate: { action in
            calls.withLock { $0.append("mutate") }
            #expect(action == .remove)
            return .noLongerReported
        }, generate: { accepted, _, _ in
            calls.withLock { $0.append("generate") }
            started.continuation.yield(())
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
            return .init(requestID: accepted.requestID, result: .success("合成候補"))
        })

        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        async let generation = host.generate(job, deadline: deadline, reportTransportLoss: {
            Issue.record("The synthetic provider must not report a transport loss")
        })
        defer {
            release.continuation.finish()
            started.continuation.finish()
        }
        var ready = started.stream.makeAsyncIterator()
        try #require(await ready.next() != nil)
        #expect(try await host.inspect(deadline: deadline) == .busy)
        #expect(try await host.mutate(.remove, deadline: deadline) == .busy)
        #expect(calls.withLock { $0 } == ["generate"])

        release.continuation.finish()
        let reply = try await generation
        #expect(reply?.requestID == job.requestID)
        #expect(reply?.result == .success("合成候補"))
        #expect(try await host.inspect(deadline: deadline) == .expectedVersionReported)
        #expect(try await host.mutate(.remove, deadline: deadline) == .noLongerReported)
        #expect(calls.withLock { $0 } == ["generate", "inspect", "mutate"])
    }
}
