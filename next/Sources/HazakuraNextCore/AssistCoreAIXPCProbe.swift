import Foundation
import XPC

/// A separate check for a future signed development bundle. This lane can exchange a
/// confirmation, never a generation request, and is not wired to the normal app.
package enum AssistCoreAIXPCProbe {
    package static let hostID = "dev.hazakura.editor.next.core-ai-probe.dev"
    package static let serviceID = "dev.hazakura.editor.next.core-ai-probe.service.dev"

    package enum Failure: Error, Equatable {
        case unavailable, invalidReply, deadlineElapsed
    }

    package static func makeListener() throws -> XPCListener {
        let host = XPCPeerRequirement.isFromSameTeam(andMatchesSigningIdentifier: hostID)
        return try XPCListener(service: serviceID, requirement: host) { incoming in
            incoming.accept { inactiveSession in
                // The listener's requirement is not inherited by accepted sessions.
                inactiveSession.setPeerRequirement(host)
                return Handler()
            }
        }
    }

    @concurrent
    package static func check(deadline: ContinuousClock.Instant) async throws {
        let clock = ContinuousClock()
        try Task.checkCancellation()
        guard clock.now < deadline else { throw Failure.deadlineElapsed }
        let session: XPCSession
        do {
            session = try XPCSession(xpcService: serviceID,
                                     requirement: .isFromSameTeam(andMatchesSigningIdentifier: serviceID))
        } catch {
            throw Failure.unavailable
        }

        defer { session.cancel(reason: "Confirmation probe ended") }
        try Task.checkCancellation()
        guard clock.now < deadline else { throw Failure.deadlineElapsed }

        // Enqueue before starting the race. No child can send on a session that the
        // deadline/cancellation path has already cancelled.
        let nonce = UUID()
        let probe = XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce))
        let reply = AsyncStream<Result<Void, Failure>>.makeStream(bufferingPolicy: .bufferingNewest(1))
        session.send(message: probe) { result in
            defer { reply.continuation.finish() }
            switch result {
            case .success(let dictionary):
                let matches = dictionary.withUnsafeUnderlyingDictionary {
                    AssistCoreAIXPCMessage.matchesConfirmationReply($0, nonce: nonce)
                }
                reply.continuation.yield(matches ? .success(()) : .failure(.invalidReply))
            case .failure:
                reply.continuation.yield(.failure(.unavailable))
            }
        }
        try await waitForConfirmation(in: reply.stream, deadline: deadline)
    }

    // Children only wait for values. Cancelling the stream wait does not require an XPC callback.
    static func waitForConfirmation(
        in replies: AsyncStream<Result<Void, Failure>>, deadline: ContinuousClock.Instant
    ) async throws {
        try await waitForReply(in: replies, deadline: deadline)
    }

    static func waitForReply<Value: Sendable>(
        in replies: AsyncStream<Result<Value, Failure>>, deadline: ContinuousClock.Instant
    ) async throws -> Value {
        let clock = ContinuousClock()
        return try await withThrowingTaskGroup(of: Result<Value, Failure>.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                var iterator = replies.makeAsyncIterator()
                let value = await iterator.next()
                try Task.checkCancellation()
                return value ?? .failure(.unavailable)
            }
            group.addTask {
                try await clock.sleep(until: deadline)
                return .failure(.deadlineElapsed)
            }
            let reply = try await group.next()
            try Task.checkCancellation()
            guard clock.now < deadline else { throw Failure.deadlineElapsed }
            return try (reply ?? .failure(.unavailable)).get()
        }
    }

    struct Handler: XPCPeerHandler {
        func handleIncomingRequest(_ input: XPCDictionary) -> XPCDictionary? {
            input.withUnsafeUnderlyingDictionary { message in
                AssistCoreAIXPCMessage.replyToConfirmationProbe(message).map { XPCDictionary($0) }
            }
        }
    }
}
