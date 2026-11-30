import Foundation
import Synchronization
import XPC

/// Connection setup only. The regular editor does not yet inject this endpoint.
package enum AssistCoreAIXPCClient {
    typealias Receiver = @Sendable (XPCDictionary) -> XPCDictionary?
    typealias Disconnected = @Sendable (XPCRichError) -> Void

    /// The caller must not retain the borrowed session. Once it submits work it
    /// must await execution evidence before returning, even on cancellation.
    @concurrent
    package static func withConfirmedSession<Value: Sendable>(
        deadline: ContinuousClock.Instant,
        use: @Sendable (XPCSession, UUID) async throws -> Value
    ) async throws -> Value {
        try await withConfirmation(deadline: deadline, connect: { receive, disconnected in
            let serviceID = AssistCoreAIXPCServiceListener.serviceID
            return try XPCSession(xpcService: serviceID,
                                  requirement: .isFromSameTeam(andMatchesSigningIdentifier: serviceID),
                                  incomingMessageHandler: receive, cancellationHandler: disconnected)
        }, use: use)
    }

    // Anonymous test connections exercise correlation, not peer authentication.
    static func withConfirmation<Value: Sendable>(
        deadline: ContinuousClock.Instant,
        connect: (_ receive: @escaping Receiver, _ disconnected: @escaping Disconnected) throws -> XPCSession,
        use: @Sendable (XPCSession, UUID) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
        let nonce = UUID()
        let replies = AsyncStream<Result<Void, AssistCoreAIXPCProbe.Failure>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        defer { replies.continuation.finish() }
        let disconnected = Mutex(false)
        let session: XPCSession
        do {
            session = try connect({ input in
                let matches = input.withUnsafeUnderlyingDictionary {
                    AssistCoreAIXPCMessage.matchesConfirmationReply($0, nonce: nonce)
                }
                replies.continuation.yield(matches ? .success(()) : .failure(.invalidReply))
                return nil
            }, { _ in
                disconnected.withLock { $0 = true }
                replies.continuation.yield(.failure(.unavailable))
            })
        } catch {
            throw AssistCoreAIXPCProbe.Failure.unavailable
        }
        defer { session.cancel(reason: "Core AI session ended") }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
        // A peer can disconnect just after connect. Use the throwing one-way
        // send, not the reply-handler API (which diagnoses an already cancelled session).
        do {
            try session.send(message: XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce)))
        } catch {
            throw AssistCoreAIXPCProbe.Failure.unavailable
        }
        try await AssistCoreAIXPCProbe.waitForConfirmation(in: replies.stream, deadline: deadline)
        replies.continuation.finish()
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
        guard !disconnected.withLock({ $0 }) else { throw AssistCoreAIXPCProbe.Failure.unavailable }
        return try await use(session, nonce)
    }
}
