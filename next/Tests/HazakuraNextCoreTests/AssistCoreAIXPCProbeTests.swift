import Foundation
@testable import HazakuraNextCore
import Testing
import XPC

struct AssistCoreAIXPCProbeTests {
    @Test func probeHandlerAnswersOnlyTheBodyFreeRequest() throws {
        let handler = AssistCoreAIXPCProbe.Handler()
        let nonce = UUID()
        let probe = XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce))
        let reply = try #require(handler.handleIncomingRequest(probe))
        #expect(reply.withUnsafeUnderlyingDictionary { AssistCoreAIXPCMessage.matchesConfirmationReply($0, nonce: nonce) })
        #expect(handler.handleIncomingRequest(reply) == nil)

        let job = AssistCoreAIJob(requestID: nonce, model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: "合成原稿", instruction: "")
        let request = try #require(AssistCoreAIXPCMessage.encodeRequest(job))
        #expect(handler.handleIncomingRequest(XPCDictionary(request)) == nil)
        #expect(handler.handleIncomingRequest(XPCDictionary()) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func missingReplyTimesOutWithoutWaitingForTransport() async {
        let replies = AsyncStream<Result<Void, AssistCoreAIXPCProbe.Failure>>.makeStream()
        // Keep the reply source open throughout: no completion is delivered by the transport.
        defer { replies.continuation.finish() }
        let deadline = ContinuousClock().now.advanced(by: .milliseconds(25))
        await #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) {
            try await AssistCoreAIXPCProbe.waitForConfirmation(in: replies.stream, deadline: deadline)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellationDoesNotNeedAReply() async {
        let replies = AsyncStream<Result<Void, AssistCoreAIXPCProbe.Failure>>.makeStream()
        defer { replies.continuation.finish() }
        let started = AsyncStream<Void>.makeStream()
        let waiter = Task {
            let deadline = ContinuousClock().now.advanced(by: .seconds(120))
            started.continuation.yield(())
            started.continuation.finish()
            try await AssistCoreAIXPCProbe.waitForConfirmation(in: replies.stream, deadline: deadline)
        }
        for await _ in started.stream { waiter.cancel() }
        await #expect(throws: CancellationError.self) { try await waiter.value }
    }

    @Test func elapsedDeadlineRejectsBeforeOpeningASession() async {
        await #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) {
            try await AssistCoreAIXPCProbe.check(deadline: ContinuousClock().now)
        }
    }
}
