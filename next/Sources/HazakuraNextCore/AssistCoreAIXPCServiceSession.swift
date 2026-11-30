import Foundation
import Synchronization
import XPC

/// Create one handler for each accepted, peer-authenticated session. The caller
/// must enforce the OS requirement before routing messages and send completion
/// on that same session only. This handler is not registered by the probe or app.
package final class AssistCoreAIXPCServiceSession: XPCPeerHandler {
    private struct Run {
        let requestID: UUID
        let nonce: UUID
        let task: Task<Void, Never>
        var stopRequested = false
    }

    private enum State {
        case awaitingConfirmation, confirmed(UUID), running(Run), finishing(Task<Void, Never>), finished, disconnected
    }

    private let state = Mutex<State>(.awaitingConfirmation)
    private let owner: AssistCoreAIXPCExecutionOwner
    private let beginExecutionTransaction: @Sendable () -> (@Sendable () -> Void)
    private let sendCompletion: @Sendable (AssistGenerationResponse, UUID) -> Void

    package convenience init(owner: AssistCoreAIXPCExecutionOwner,
                             sendCompletion: @escaping @Sendable (AssistGenerationResponse, UUID) -> Void) {
        self.init(owner: owner, beginExecutionTransaction: {
            xpc_transaction_begin()
            return { xpc_transaction_end() }
        }, sendCompletion: sendCompletion)
    }

    // Tests can observe the lifetime without relying on launchd idle-exit timing.
    init(owner: AssistCoreAIXPCExecutionOwner,
         beginExecutionTransaction: @escaping @Sendable () -> (@Sendable () -> Void),
         sendCompletion: @escaping @Sendable (AssistGenerationResponse, UUID) -> Void) {
        self.owner = owner
        self.beginExecutionTransaction = beginExecutionTransaction
        self.sendCompletion = sendCompletion
    }

    package func handleIncomingRequest(_ input: XPCDictionary) -> XPCDictionary? {
        if cancelIfMatching(input) { return nil }
        return receive(input)
    }

    package func handleCancellation(error: XPCRichError) {
        disconnect()
    }

    // XPC delivers the handshake synchronously. Reserve the only request before
    // returning so a subsequent cancellation can always target its own task.
    private func receive(_ input: XPCDictionary) -> XPCDictionary? {
        state.withLock { state in
            input.withUnsafeUnderlyingDictionary { message in
                switch state {
                case .awaitingConfirmation:
                    guard let nonce = AssistCoreAIXPCMessage.confirmationProbeNonce(message),
                          let reply = AssistCoreAIXPCMessage.replyToConfirmationProbe(message) else { return nil }
                    state = .confirmed(nonce)
                    return XPCDictionary(reply)
                case .confirmed(let nonce):
                    guard let job = AssistCoreAIXPCMessage.decodeRequest(message) else { return nil }
                    // One-way XPC delivery's implicit transaction can end when this
                    // message is released. Keep the service active across the task.
                    let endTransaction = beginExecutionTransaction()
                    let task = Task { [self] in
                        defer {
                            endTransaction()
                            self.state.withLock { state in
                                if case .finishing = state { state = .finished }
                            }
                        }
                        let reply = await owner.run(job, sessionNonce: nonce)
                        finish(job.requestID, nonce: nonce, reply: reply)
                    }
                    state = .running(Run(requestID: job.requestID, nonce: nonce, task: task))
                    return nil
                case .running, .finishing, .finished, .disconnected:
                    return nil
                }
            }
        }
    }

    var hasAdmittedRequest: Bool {
        state.withLock { state in
            switch state {
            case .running, .finishing, .finished: true
            default: false
            }
        }
    }

    @discardableResult
    func cancelIfMatching(_ input: XPCDictionary) -> Bool {
        let task = state.withLock { state -> Task<Void, Never>? in
            guard case .running(var run) = state, !run.stopRequested,
                  input.withUnsafeUnderlyingDictionary({ message in
                      AssistCoreAIXPCMessage.matchesCancellation(message, expectedID: run.requestID,
                                                                  sessionNonce: run.nonce)
                  }) else { return nil }
            run.stopRequested = true
            state = .running(run)
            return run.task
        }
        // Don't run cancellation handlers while holding the session lock.
        task?.cancel()
        return task != nil
    }

    // The returned task lets tests observe that the disconnected run has drained.
    // The transport callback requests cancellation without waiting for it.
    @discardableResult
    func disconnect() -> Task<Void, Never>? {
        let pending = state.withLock { state -> (Task<Void, Never>, shouldStop: Bool)? in
            defer { state = .disconnected }
            switch state {
            case .running(let run): return (run.task, !run.stopRequested)
            case .finishing(let task): return (task, false)
            default: return nil
            }
        }
        if let pending, pending.shouldStop { pending.0.cancel() }
        return pending?.0
    }

    private func finish(_ requestID: UUID, nonce: UUID, reply: AssistGenerationResponse?) {
        let result = state.withLock { state -> AssistGenerationResponse? in
            guard case .running(let run) = state else { return nil }
            state = .finishing(run.task)
            if run.stopRequested { return .init(requestID: requestID, result: .failure(.cancelled)) }
            // A refused job did not start in this session. Other sessions keep
            // their own work, even when the wire IDs have the same values.
            return reply ?? .init(requestID: requestID, result: .failure(.unavailable))
        }
        // Delivery can race with transport loss; a closed transport never moves
        // this result to another session, and the receiver discards late results.
        if let result { sendCompletion(result, nonce) }
    }
}
