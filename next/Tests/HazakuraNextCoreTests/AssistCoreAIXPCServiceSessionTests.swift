import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIXPCServiceSessionTests {
    @Test(.timeLimit(.minutes(1)))
    func admitsOnlyOneRequestAfterTheBodyFreeConfirmation() async throws {
        let job = makeJob()
        let nonce = UUID()
        let owner = AssistCoreAIXPCExecutionOwner { accepted in
            #expect(accepted.requestID == job.requestID)
            return .success("候補")
        }
        let replies = AsyncStream<AssistGenerationResponse>.makeStream()
        defer { replies.continuation.finish() }
        let activity = Mutex<[String]>([])
        let ended = AsyncStream<Void>.makeStream()
        defer { ended.continuation.finish() }
        let session = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: {
            activity.withLock { $0.append("begin") }
            return {
                activity.withLock { $0.append("end") }
                ended.continuation.yield(())
            }
        }) { response, actualNonce in
            #expect(actualNonce == nonce)
            activity.withLock { $0.append("reply") }
            replies.continuation.yield(response)
        }
        let request = XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(job)))
        #expect(session.handleIncomingRequest(request) == nil)
        #expect(!session.hasAdmittedRequest)
        let reply = try #require(session.handleIncomingRequest(probe(nonce)))
        #expect(reply.withUnsafeUnderlyingDictionary {
            AssistCoreAIXPCMessage.matchesConfirmationReply($0, nonce: nonce)
        })
        #expect(session.handleIncomingRequest(probe(UUID())) == nil)
        #expect(activity.withLock { $0.isEmpty })
        #expect(session.handleIncomingRequest(request) == nil)
        #expect(session.hasAdmittedRequest)
        #expect(activity.withLock { $0.first } == "begin")

        var responses = replies.stream.makeAsyncIterator()
        let response = try #require(await responses.next())
        #expect(response.requestID == job.requestID)
        #expect(response.result == .success("候補"))
        #expect(session.handleIncomingRequest(probe(UUID())) == nil)
        #expect(session.handleIncomingRequest(request) == nil)
        #expect(!session.cancelIfMatching(cancellation(job, nonce)))
        var transactions = ended.stream.makeAsyncIterator()
        try #require(await transactions.next() != nil)
        #expect(activity.withLock { $0 } == ["begin", "reply", "end"])
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellationStaysOnItsSessionAndCompletionWaitsForTheOwner() async throws {
        let job = makeJob()
        let nonce = UUID()
        let entered = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observedCancellation = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = AsyncStream<Void>.makeStream()
        let stopEvidence = Task {
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let executorReturned = Mutex(false)
        let owner = AssistCoreAIXPCExecutionOwner { _ in
            await withTaskCancellationHandler {
                entered.continuation.yield(())
                await stopEvidence.value
                executorReturned.withLock { $0 = true }
                return .success("表示しない候補")
            } onCancel: {
                observedCancellation.continuation.yield(())
            }
        }
        let replies = AsyncStream<AssistGenerationResponse>.makeStream()
        let refused = AsyncStream<AssistGenerationResponse>.makeStream()
        defer {
            release.continuation.finish()
            entered.continuation.finish()
            observedCancellation.continuation.finish()
            replies.continuation.finish()
            refused.continuation.finish()
        }
        let first = AssistCoreAIXPCServiceSession(owner: owner) { response, actualNonce in
            #expect(actualNonce == nonce)
            #expect(executorReturned.withLock { $0 })
            replies.continuation.yield(response)
        }
        let second = AssistCoreAIXPCServiceSession(owner: owner) { response, _ in
            refused.continuation.yield(response)
        }
        let request = XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(job)))
        _ = try #require(first.handleIncomingRequest(probe(nonce)))
        _ = try #require(second.handleIncomingRequest(probe(nonce)))
        _ = first.handleIncomingRequest(request)
        var started = entered.stream.makeAsyncIterator()
        try #require(await started.next() != nil)
        #expect(!second.cancelIfMatching(cancellation(job, nonce)))
        #expect(!first.cancelIfMatching(cancellation(job, UUID())))
        _ = second.handleIncomingRequest(request)
        var refusals = refused.stream.makeAsyncIterator()
        let busy = try #require(await refusals.next())
        #expect(busy.requestID == job.requestID)
        #expect(busy.result == .failure(.unavailable))
        #expect(!second.cancelIfMatching(cancellation(job, nonce)))

        #expect(first.handleIncomingRequest(cancellation(job, nonce)) == nil)
        #expect(!first.cancelIfMatching(cancellation(job, nonce)))
        var cancellations = observedCancellation.stream.makeAsyncIterator()
        try #require(await cancellations.next() != nil)
        #expect(await owner.isBusy)
        release.continuation.finish()
        var responses = replies.stream.makeAsyncIterator()
        let completed = try #require(await responses.next())
        #expect(completed.requestID == job.requestID)
        #expect(completed.result == .failure(.cancelled))
        #expect(await owner.isBusy == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func disconnectCancelsTheRunWithoutSendingItsCompletion() async throws {
        let job = makeJob()
        let nonce = UUID()
        let entered = AsyncStream<Void>.makeStream()
        let observedCancellation = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let stopEvidence = Task {
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        defer {
            release.continuation.finish()
            entered.continuation.finish()
            observedCancellation.continuation.finish()
        }
        let executorReturned = Mutex(false)
        let owner = AssistCoreAIXPCExecutionOwner { _ in
            await withTaskCancellationHandler {
                entered.continuation.yield(())
                await stopEvidence.value
                executorReturned.withLock { $0 = true }
                return .success("表示しない候補")
            } onCancel: {
                observedCancellation.continuation.yield(())
            }
        }

        let activity = Mutex<[String]>([])
        try await confirmation(expectedCount: 0) { sent in
            let session = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: {
                activity.withLock { $0.append("begin") }
                return {
                    #expect(executorReturned.withLock { $0 })
                    activity.withLock { $0.append("end") }
                }
            }) { _, _ in sent() }
            _ = try #require(session.handleIncomingRequest(probe(nonce)))
            let request = XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(job)))
            _ = session.handleIncomingRequest(request)
            var ready = entered.stream.makeAsyncIterator()
            try #require(await ready.next() != nil)
            let draining = try #require(session.disconnect())
            #expect(session.handleIncomingRequest(probe(UUID())) == nil)
            #expect(!session.cancelIfMatching(cancellation(job, nonce)))
            var cancellations = observedCancellation.stream.makeAsyncIterator()
            try #require(await cancellations.next() != nil)
            #expect(await owner.isBusy)
            #expect(activity.withLock { $0 } == ["begin"])
            release.continuation.finish()
            await draining.value
            #expect(executorReturned.withLock { $0 })
            #expect(await owner.isBusy == false)
            #expect(activity.withLock { $0 } == ["begin", "end"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func disconnectKeepsTheDrainHandleWhileSendingCompletion() async throws {
        let job = makeJob()
        let nonce = UUID()
        let sending = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = DispatchSemaphore(value: 0)
        defer {
            release.signal()
            sending.continuation.finish()
        }
        let closedTransaction = Mutex(false)
        let owner = AssistCoreAIXPCExecutionOwner { _ in .success("候補") }
        let session = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: {
            return { closedTransaction.withLock { $0 = true } }
        }) { _, _ in
            sending.continuation.yield(())
            #expect(release.wait(timeout: .now() + .seconds(10)) == .success)
        }
        try #require(session.handleIncomingRequest(probe(nonce)) != nil)
        let request = XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(job)))
        #expect(session.handleIncomingRequest(request) == nil)
        var iterator = sending.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        let draining = try #require(session.disconnect())
        #expect(!closedTransaction.withLock { $0 })
        release.signal()
        await draining.value
        #expect(closedTransaction.withLock { $0 })
    }

    private func makeJob() -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: "原文", instruction: "")
    }

    private func probe(_ nonce: UUID) -> XPCDictionary {
        XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce))
    }

    private func cancellation(_ job: AssistCoreAIJob, _ nonce: UUID) -> XPCDictionary {
        XPCDictionary(AssistCoreAIXPCMessage.encodeCancellation(requestID: job.requestID, sessionNonce: nonce))
    }
}
