import Foundation
import Synchronization
import XPC

/// Create one handler for each accepted, peer-authenticated session. The caller
/// must enforce the OS requirement before routing messages and send completion
/// on that same session only. This handler is not registered by the probe or app.
package final class AssistCoreAIXPCServiceSession: XPCPeerHandler {
    package typealias SendManagedStatus = @Sendable (AssistCoreAIXPCMessage.ManagedStatus, UUID, UUID) -> Void
    package typealias SendManagedMutation = @Sendable (
        AssistCoreAIXPCMessage.ManagedMutation, AssistCoreAIXPCMessage.ManagedMutationOutcome, UUID, UUID
    ) -> Void

    enum RequestPolicy: Sendable, Equatable {
        case defaultRequests
        case hostManagedTransferOnly
    }

    private enum Request {
        case generate(AssistCoreAIJob, AssistCoreAIXPCExecutionOwner.Source)
        case inspectPack(UUID, SendManagedStatus)
        case mutatePack(AssistCoreAIXPCMessage.ManagedMutation, UUID, SendManagedMutation)

        var id: UUID {
            switch self {
            case .generate(let job, _): job.requestID
            case .inspectPack(let id, _), .mutatePack(_, let id, _): id
            }
        }
    }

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
    private let externalTransferPins: [AssistCoreAIManagedPayload.FilePin]?
    private let requestPolicy: RequestPolicy
    private let beginExecutionTransaction: @Sendable () -> (@Sendable () -> Void)
    private let sendManagedStatus: SendManagedStatus?
    private let sendManagedMutation: SendManagedMutation?
    private let sendCompletion: @Sendable (AssistGenerationResponse, UUID) -> Void

    package convenience init(owner: AssistCoreAIXPCExecutionOwner,
                             sendManagedStatus: SendManagedStatus? = nil,
                             sendManagedMutation: SendManagedMutation? = nil,
                             sendCompletion: @escaping @Sendable (AssistGenerationResponse, UUID) -> Void) {
        self.init(owner: owner, externalTransferPins: nil, sendManagedStatus: sendManagedStatus,
                  sendManagedMutation: sendManagedMutation, sendCompletion: sendCompletion)
    }

    convenience init(owner: AssistCoreAIXPCExecutionOwner,
                     externalTransferPins: [AssistCoreAIManagedPayload.FilePin]?,
                     requestPolicy: RequestPolicy = .defaultRequests,
                     sendManagedStatus: SendManagedStatus? = nil,
                     sendManagedMutation: SendManagedMutation? = nil,
                     sendCompletion: @escaping @Sendable (AssistGenerationResponse, UUID) -> Void) {
        self.init(owner: owner, externalTransferPins: externalTransferPins, requestPolicy: requestPolicy,
                  beginExecutionTransaction: {
            xpc_transaction_begin()
            return { xpc_transaction_end() }
        }, sendManagedStatus: sendManagedStatus, sendManagedMutation: sendManagedMutation,
           sendCompletion: sendCompletion)
    }

    // Tests can observe the lifetime without relying on launchd idle-exit timing.
    init(owner: AssistCoreAIXPCExecutionOwner,
         externalTransferPins: [AssistCoreAIManagedPayload.FilePin]? = nil,
         requestPolicy: RequestPolicy = .defaultRequests,
         beginExecutionTransaction: @escaping @Sendable () -> (@Sendable () -> Void),
         sendManagedStatus: SendManagedStatus? = nil,
         sendManagedMutation: SendManagedMutation? = nil,
         sendCompletion: @escaping @Sendable (AssistGenerationResponse, UUID) -> Void) {
        self.owner = owner
        self.externalTransferPins = externalTransferPins
        self.requestPolicy = requestPolicy
        self.beginExecutionTransaction = beginExecutionTransaction
        self.sendManagedStatus = sendManagedStatus
        self.sendManagedMutation = sendManagedMutation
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
                    let allowsDefaultRequests = requestPolicy == .defaultRequests
                    let request: Request
                    if allowsDefaultRequests, let job = AssistCoreAIXPCMessage.decodeRequest(message) {
                        request = .generate(job, .managed)
                    } else if let externalTransferPins,
                              let transferred = AssistCoreAIExternalAssetTransfer.decodeGeneration(
                                  message, sessionNonce: nonce, pins: externalTransferPins
                              ) {
                        // Transfer only owned copies, never the received XPC envelope.
                        request = .generate(transferred.job, .transferred(transferred.assets))
                    } else if allowsDefaultRequests, let sendManagedStatus,
                              let id = AssistCoreAIXPCMessage.decodeManagedStatusRequest(message, sessionNonce: nonce) {
                        request = .inspectPack(id, sendManagedStatus)
                    } else if allowsDefaultRequests, let sendManagedMutation,
                              let mutation = AssistCoreAIXPCMessage.decodeManagedMutationRequest(message, sessionNonce: nonce) {
                        request = .mutatePack(mutation.action, mutation.id, sendManagedMutation)
                    } else {
                        return nil
                    }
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
                        await execute(request, nonce: nonce)
                    }
                    state = .running(Run(requestID: request.id, nonce: nonce, task: task))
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

    private func execute(_ request: Request, nonce: UUID) async {
        switch request {
        case .generate(let job, let source):
            let reply = await owner.run(job, sessionNonce: nonce, source: source)
            guard let stopped = beginFinishing() else { return }
            // A refused job did not start in this session. Other sessions keep
            // their own work, even when the wire IDs have the same values.
            let failure: AssistGenerationResponse.Failure = stopped ? .cancelled : .unavailable
            let result = (stopped ? nil : reply) ?? .init(requestID: job.requestID, result: .failure(failure))
            sendCompletion(result, nonce)
        case .inspectPack(let id, let send):
            let status = await owner.inspectManagedPackExplicitly()
            guard let stopped = beginFinishing() else { return }
            send(stopped ? .cancelled : status, id, nonce)
        case .mutatePack(let action, let id, let send):
            let outcome = await managedMutationOutcome(for: action)
            guard let stopped = beginFinishing() else { return }
            // Cancellation cannot roll back an operation already handed to the OS.
            send(action, stopped && outcome != .cancelledBeforeStart ? .outcomeUnconfirmed : outcome, id, nonce)
        }
    }

    private func managedMutationOutcome(
        for action: AssistCoreAIXPCMessage.ManagedMutation
    ) async -> AssistCoreAIXPCMessage.ManagedMutationOutcome {
        switch action {
        case .acquire:
            switch await owner.acquireManagedPackExplicitly() {
            case .unsupported: return .unsupported
            case .unconfigured: return .unconfigured
            case .busy: return .busy
            case .cancelledBeforeAcquisition: return .cancelledBeforeStart
            case .observedLocalVersion: return .expectedVersionReported
            case .outcomeUnconfirmed: return .outcomeUnconfirmed
            }
        case .remove:
            switch await owner.removeManagedPackExplicitly() {
            case .unsupported: return .unsupported
            case .unconfigured: return .unconfigured
            case .busy: return .busy
            case .cancelledBeforeRemoval: return .cancelledBeforeStart
            case .notLocallyConfirmed: return .notLocallyConfirmed
            case .versionMismatch: return .versionMismatch
            case .noLongerReported: return .noLongerReported
            case .outcomeUnconfirmed: return .outcomeUnconfirmed
            }
        }
    }

    // Delivery can race with transport loss; a closed transport never moves
    // the result to another session, and the receiver discards late results.
    private func beginFinishing() -> Bool? {
        state.withLock { state in
            guard case .running(let run) = state else { return nil }
            state = .finishing(run.task)
            return run.stopRequested
        }
    }
}
