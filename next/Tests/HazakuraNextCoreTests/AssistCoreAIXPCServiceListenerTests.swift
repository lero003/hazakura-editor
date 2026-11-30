import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIXPCServiceListenerTests {
    private enum Delivery: Equatable, Sendable {
        case completion(UUID, Result<String, AssistGenerationResponse.Failure>), unexpected, barrier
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

        try first.send(message: XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(makeJob()))))
        try await confirm(first, nonce: firstNonce)
        try await confirm(second, nonce: secondNonce)
        #expect(requests.withLock { $0 }.isEmpty)
        try first.send(message: XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(firstJob))))
        var firstIterator = firstResponses.stream.makeAsyncIterator()
        let firstReply = await firstIterator.next()
        try #require(firstReply == .completion(firstJob.requestID, .success("合成候補")))

        try second.send(message: XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeRequest(secondJob))))
        var secondIterator = secondResponses.stream.makeAsyncIterator()
        let secondReply = await secondIterator.next()
        try #require(secondReply == .completion(secondJob.requestID, .success("合成候補")))
        // A FIFO marker on each session checks for extra messages queued ahead
        // of that marker on either transport, without a quiet-period sleep.
        for sendBarrier in barriers.withLock({ $0 }) { try sendBarrier() }
        #expect(await firstIterator.next() == .barrier)
        #expect(await secondIterator.next() == .barrier)
        #expect(requests.withLock { $0 } == [firstJob.requestID, secondJob.requestID])
    }

    private func makeJob() -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: "合成の原文", instruction: "")
    }

    private func connect(_ listener: XPCListener, job: AssistCoreAIJob, nonce: UUID,
                         replies: AsyncStream<Delivery>.Continuation) throws -> XPCSession {
        try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: { (input: XPCDictionary) -> XPCDictionary? in
            replies.yield(input.withUnsafeUnderlyingDictionary { message -> Delivery in
                if xpc_dictionary_get_count(message) == 0 { return .barrier }
                return AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: job.requestID, sessionNonce: nonce)
                    .map { .completion($0.requestID, $0.result) } ?? .unexpected
            })
            return nil
        }, cancellationHandler: { _ in replies.finish() })
    }

    private func confirm(_ session: XPCSession, nonce: UUID) async throws {
        let replies = AsyncStream<Result<Void, AssistCoreAIXPCProbe.Failure>>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let probe = XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce))
        session.send(message: probe) { result in
            defer { replies.continuation.finish() }
            switch result {
            case .success(let dictionary):
                let matches = dictionary.withUnsafeUnderlyingDictionary {
                    AssistCoreAIXPCMessage.matchesConfirmationReply($0, nonce: nonce)
                }
                replies.continuation.yield(matches ? .success(()) : .failure(.invalidReply))
            case .failure:
                replies.continuation.yield(.failure(.unavailable))
            }
        }
        try await AssistCoreAIXPCProbe.waitForConfirmation(in: replies.stream, deadline: .now + .seconds(5))
    }
}
