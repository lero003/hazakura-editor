import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIXPCServiceListenerTests {
    private enum Delivery: Equatable, Sendable {
        case confirmed, completion(UUID, Result<String, AssistGenerationResponse.Failure>)
        case managedStatus(AssistCoreAIXPCMessage.ManagedStatus)
        case managedMutation(AssistCoreAIXPCMessage.ManagedMutationOutcome), unexpected, barrier
    }

    @Test(.timeLimit(.minutes(1)))
    func completionIsSentOnlyToTheConfirmedRequestingSession() async throws {
        let requests = Mutex<[UUID]>([])
        let owner = AssistCoreAIXPCExecutionOwner { job in
            requests.withLock { $0.append(job.requestID) }
            return .success("合成候補")
        }
        // Anonymous in-process transport only. The named entry point always
        // installs a signing requirement and is not exercised by this test.
        let connections = AssistCoreAIXPCServiceListener.Connections()
        let barriers = Mutex<[@Sendable () throws -> Void]>([])
        let listener = XPCListener { incoming in
            connections.accept(incoming, owner: owner) { session in
                barriers.withLock { $0.append { [weak session] in
                    let session = try #require(session)
                    try session.send(message: XPCDictionary(xpc_dictionary_create(nil, nil, 0)))
                } }
            }
        }
        defer { listener.cancel() }
        let firstNonce = UUID()
        let secondNonce = UUID()
        let firstJob = makeJob()
        let secondJob = makeJob()
        let firstResponses = AsyncStream<Delivery>.makeStream()
        let secondResponses = AsyncStream<Delivery>.makeStream()
        defer {
            firstResponses.continuation.finish()
            secondResponses.continuation.finish()
        }
        let first = try connect(listener, job: firstJob, nonce: firstNonce, replies: firstResponses.continuation)
        defer { first.cancel(reason: "Synthetic test ended") }
        let second = try connect(listener, job: secondJob, nonce: secondNonce, replies: secondResponses.continuation)
        defer { second.cancel(reason: "Synthetic test ended") }

        var firstIterator = firstResponses.stream.makeAsyncIterator()
        var secondIterator = secondResponses.stream.makeAsyncIterator()
        try first.send(message: XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(makeJob()))))
        try first.send(message: XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: firstNonce)))
        try second.send(message: XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: secondNonce)))
        try #require(await firstIterator.next() == .confirmed)
        try #require(await secondIterator.next() == .confirmed)
        #expect(requests.withLock { $0 }.isEmpty)
        try first.send(message: XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(firstJob))))
        let firstReply = await firstIterator.next()
        try #require(firstReply == .completion(firstJob.requestID, .success("合成候補")))

        try second.send(message: XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(secondJob))))
        let secondReply = await secondIterator.next()
        try #require(secondReply == .completion(secondJob.requestID, .success("合成候補")))
        // A FIFO marker on each session checks for extra messages queued ahead
        // of that marker on either transport, without a quiet-period sleep.
        for sendBarrier in barriers.withLock({ $0 }) { try sendBarrier() }
        #expect(await firstIterator.next() == .barrier)
        #expect(await secondIterator.next() == .barrier)
        #expect(requests.withLock { $0 } == [firstJob.requestID, secondJob.requestID])
    }

    @Test(.timeLimit(.minutes(1)))
    func managedStatusReturnsOnlyOnTheRequestingConnection() async throws {
        let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in
            Issue.record("Unexpected generation")
            return .failure(.unavailable)
        }, inspectManagedPack: { .expectedVersionReported }, afterRequestingStop: nil)
        let connections = AssistCoreAIXPCServiceListener.Connections()
        let listener = XPCListener { incoming in connections.accept(incoming, owner: owner) { _ in } }
        defer { listener.cancel() }
        let job = makeJob()
        let nonce = UUID()
        let responses = AsyncStream<Delivery>.makeStream()
        defer { responses.continuation.finish() }
        let session = try connect(listener, job: job, nonce: nonce, replies: responses.continuation)
        defer { session.cancel(reason: "Synthetic test ended") }
        let secondNonce = UUID()
        let otherResponses = AsyncStream<Delivery>.makeStream()
        defer { otherResponses.continuation.finish() }
        let other = try connect(listener, job: job, nonce: secondNonce, replies: otherResponses.continuation)
        defer { other.cancel(reason: "Synthetic test ended") }

        var replies = responses.stream.makeAsyncIterator()
        var otherReplies = otherResponses.stream.makeAsyncIterator()
        try session.send(message: XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce)))
        try #require(await replies.next() == .confirmed)
        try session.send(message: XPCDictionary(AssistCoreAIXPCMessage.encodeManagedStatusRequest(
            requestID: job.requestID, sessionNonce: nonce)))
        try #require(await replies.next() == .managedStatus(.expectedVersionReported))
        try other.send(message: XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: secondNonce)))
        #expect(await otherReplies.next() == .confirmed)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [AssistCoreAIXPCMessage.ManagedMutation.acquire, .remove])
    func managedMutationReturnsOnlyOnTheRequestingConnection(action: AssistCoreAIXPCMessage.ManagedMutation) async throws {
        let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in
            Issue.record("Unexpected generation")
            return .failure(.unavailable)
        }, acquireManagedPack: { .observedLocalVersion(19) }, removeManagedPack: { .noLongerReported },
           afterRequestingStop: nil)
        let connections = AssistCoreAIXPCServiceListener.Connections()
        let barriers = Mutex<[@Sendable () throws -> Void]>([])
        let listener = XPCListener { incoming in
            connections.accept(incoming, owner: owner) { session in
                barriers.withLock { $0.append { [weak session] in
                    let session = try #require(session)
                    try session.send(message: XPCDictionary(xpc_dictionary_create(nil, nil, 0)))
                } }
            }
        }
        defer { listener.cancel() }
        let job = makeJob()
        let nonce = UUID()
        let otherNonce = UUID()
        let replies = AsyncStream<Delivery>.makeStream()
        let otherReplies = AsyncStream<Delivery>.makeStream()
        defer { replies.continuation.finish(); otherReplies.continuation.finish() }
        let session = try connect(listener, job: job, nonce: nonce, action: action, replies: replies.continuation)
        defer { session.cancel(reason: "Synthetic test ended") }
        let other = try connect(listener, job: job, nonce: otherNonce, action: action, replies: otherReplies.continuation)
        defer { other.cancel(reason: "Synthetic test ended") }
        try session.send(message: XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce)))
        try other.send(message: XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: otherNonce)))
        var iterator = replies.stream.makeAsyncIterator()
        var otherIterator = otherReplies.stream.makeAsyncIterator()
        try #require(await iterator.next() == .confirmed)
        try #require(await otherIterator.next() == .confirmed)
        try session.send(message: XPCDictionary(AssistCoreAIXPCMessage.encodeManagedMutationRequest(
            action, requestID: job.requestID, sessionNonce: nonce)))
        let expected: AssistCoreAIXPCMessage.ManagedMutationOutcome = action == .acquire
            ? .expectedVersionReported : .noLongerReported
        try #require(await iterator.next() == .managedMutation(expected))
        let sendBarriers = barriers.withLock { $0 }
        try #require(sendBarriers.count == 2)
        for sendBarrier in sendBarriers { try sendBarrier() }
        #expect(await iterator.next() == .barrier)
        #expect(await otherIterator.next() == .barrier)
    }

    private func makeJob() -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: "合成の原文", instruction: "")
    }

    private func connect(_ listener: XPCListener, job: AssistCoreAIJob, nonce: UUID,
                         action: AssistCoreAIXPCMessage.ManagedMutation? = nil,
                         replies: AsyncStream<Delivery>.Continuation) throws -> XPCSession {
        try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: { (input: XPCDictionary) -> XPCDictionary? in
            replies.yield(input.withUnsafeUnderlyingDictionary { message -> Delivery in
                if xpc_dictionary_get_count(message) == 0 { return .barrier }
                if AssistCoreAIXPCMessage.matchesConfirmationReply(message, nonce: nonce) { return .confirmed }
                if let status = AssistCoreAIXPCMessage.decodeManagedStatusReply(
                    message, expectedID: job.requestID, sessionNonce: nonce
                ) { return .managedStatus(status) }
                if let action, let outcome = AssistCoreAIXPCMessage.decodeManagedMutationReply(
                    message, action: action, expectedID: job.requestID, sessionNonce: nonce
                ) { return .managedMutation(outcome) }
                return AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: job.requestID, sessionNonce: nonce)
                    .map { .completion($0.requestID, $0.result) } ?? .unexpected
            })
            return nil
        }, cancellationHandler: { _ in replies.finish() })
    }
}
