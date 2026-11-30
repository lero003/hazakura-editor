import Foundation
import XPC

/// One execution after delivery on a confirmed session. The transport must supply only
/// messages received on that peer-authenticated session; matching IDs are not authentication.
package actor AssistCoreAIXPCExecution {
    private enum State {
        case running, finished(AssistGenerationResponse?)
    }

    private let requestID: UUID
    private let sessionNonce: UUID
    private var state: State = .running
    private var candidateInvalidated = false
    private var hasWaited = false
    private var waiter: CheckedContinuation<AssistGenerationResponse?, Never>?

    package init(requestID: UUID, sessionNonce: UUID) {
        self.requestID = requestID
        self.sessionNonce = sessionNonce
    }

    /// Use once, by the worker that owns the slot. Cancellation must not resume this wait:
    /// the coordinator ends the caller's wait separately and still owns the worker.
    package func waitForCompletion() async -> AssistGenerationResponse? {
        await waitForCompletion(onWaitInstalled: {})
    }

    // Notify the harness only after the continuation is stored, so it can exercise
    // the suspended-waiter path rather than accidentally testing a buffered reply.
    func waitForCompletion(onWaitInstalled: @Sendable () -> Void) async -> AssistGenerationResponse? {
        precondition(!hasWaited, "Each execution has exactly one completion consumer")
        hasWaited = true
        let response = await withCheckedContinuation { waiter in
            if case .finished(let response) = state {
                state = .finished(nil)
                waiter.resume(returning: response)
            } else {
                self.waiter = waiter
                onWaitInstalled()
            }
        }
        guard !Task.isCancelled, !candidateInvalidated else { return nil }
        return response
    }

    /// Suppress any candidate after transport loss. Loss is not completion.
    package func invalidateCandidate() {
        candidateInvalidated = true
        if case .finished = state { state = .finished(nil) }
    }

    /// The peer must attest that work ended or was never started, not just that it produced text.
    @discardableResult
    package nonisolated(nonsending) func receiveCompletionFromConfirmedSession(_ message: XPCDictionary) async -> Bool {
        // Decode on the transport callback's isolation; only the value crosses into the actor.
        guard let response = message.withUnsafeUnderlyingDictionary({
            AssistCoreAIXPCMessage.decodeCompletion($0, expectedID: requestID, sessionNonce: sessionNonce)
        }) else { return false }
        return await acceptCompletion(response)
    }

    @discardableResult
    func acceptCompletion(_ response: AssistGenerationResponse) -> Bool {
        if case .finished = state { return false }
        let result = candidateInvalidated ? nil : response
        if let waiter {
            self.waiter = nil
            state = .finished(nil)
            waiter.resume(returning: result)
        } else {
            state = .finished(result)
        }
        return true
    }
}
