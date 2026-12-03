import Foundation

/// One owner for the service's execution slot. Only the service's authenticated
/// transport may route jobs and stop events here; UUIDs just correlate those events.
package actor AssistCoreAIXPCExecutionOwner {
    package typealias RunUntilQuiescent = @Sendable (AssistCoreAIJob) async -> Result<String, AssistGenerationResponse.Failure>
    typealias RunExternalUntilQuiescent = @Sendable (AssistCoreAIJob, UUID) async -> Result<String, AssistGenerationResponse.Failure>
    typealias RunTransferredUntilQuiescent = @Sendable (
        AssistCoreAIJob, AssistCoreAIExternalAssetTransfer.Received
    ) async -> Result<String, AssistGenerationResponse.Failure>

    /// Internal selection, not a wire value. Transferred assets carry no source path or grant.
    enum Source: Sendable {
        case managed
        case external(registrationID: UUID)
        case transferred(AssistCoreAIExternalAssetTransfer.Received)
    }

    private struct Execution {
        let id = UUID()
        let requestID: UUID
        let sessionNonce: UUID
        let worker: Task<Result<String, AssistGenerationResponse.Failure>, Never>
        var stopRequest: Task<Void, Never>?
    }

    enum ManagedAcquisitionOutcome: Equatable, Sendable {
        case unsupported, unconfigured, busy, cancelledBeforeAcquisition
        case observedLocalVersion(Int), outcomeUnconfirmed
    }

    private let runUntilQuiescent: RunUntilQuiescent
    private let runExternalUntilQuiescent: RunExternalUntilQuiescent?
    private let runTransferredUntilQuiescent: RunTransferredUntilQuiescent?
    private let inspectManagedPack: (@Sendable () async -> AssistCoreAIXPCMessage.ManagedStatus)?
    private let acquireManagedPack: (@Sendable () async -> ManagedAcquisitionOutcome)?
    private let removeManagedPack: (@Sendable () async -> AssistCoreAIManagedPack.RemovalOutcome)?
    private let afterRequestingStop: (@Sendable () async -> Void)?
    private var active: Execution?
    private var managingPack = false

    /// The injected executor owns its resource scope. It must wait for definitive
    /// termination (or establish work never started) and leave that scope before
    /// returning. SDK output, stop acknowledgements and transport loss do not count.
    package init(runUntilQuiescent: @escaping RunUntilQuiescent) {
        self.init(runUntilQuiescent: runUntilQuiescent, afterRequestingStop: nil)
    }

    // Tests can hold the stop task independently of Swift's cancellation handler.
    init(runUntilQuiescent: @escaping RunUntilQuiescent,
         runExternalUntilQuiescent: RunExternalUntilQuiescent? = nil,
         runTransferredUntilQuiescent: RunTransferredUntilQuiescent? = nil,
         inspectManagedPack: (@Sendable () async -> AssistCoreAIXPCMessage.ManagedStatus)? = nil,
         acquireManagedPack: (@Sendable () async -> ManagedAcquisitionOutcome)? = nil,
         removeManagedPack: (@Sendable () async -> AssistCoreAIManagedPack.RemovalOutcome)? = nil,
         afterRequestingStop: (@Sendable () async -> Void)?) {
        self.runUntilQuiescent = runUntilQuiescent
        self.runExternalUntilQuiescent = runExternalUntilQuiescent
        self.runTransferredUntilQuiescent = runTransferredUntilQuiescent
        self.inspectManagedPack = inspectManagedPack
        self.acquireManagedPack = acquireManagedPack
        self.removeManagedPack = removeManagedPack
        self.afterRequestingStop = afterRequestingStop
    }

    package var isBusy: Bool { active != nil || managingPack }

    /// Observations share the slot, so they cannot overtake a pending local
    /// operation. The OS or another process may still change state afterwards.
    func inspectManagedPackExplicitly() async -> AssistCoreAIXPCMessage.ManagedStatus {
        guard let inspectManagedPack else { return .unconfigured }
        guard !isBusy else { return .busy }
        guard !Task.isCancelled else { return .cancelled }
        managingPack = true
        defer { managingPack = false }
        let result = await inspectManagedPack()
        return Task.isCancelled ? .cancelled : result
    }

    /// Only for an explicit action. A cancelled outcome neither confirms local
    /// availability nor proves that the OS has stopped transferring the pack.
    func acquireManagedPackExplicitly() async -> ManagedAcquisitionOutcome {
        guard let acquireManagedPack else { return .unconfigured }
        guard !isBusy else { return .busy }
        guard !Task.isCancelled else { return .cancelledBeforeAcquisition }
        managingPack = true
        defer { managingPack = false }
        let result = await acquireManagedPack()
        return Task.isCancelled ? .outcomeUnconfirmed : result
    }

    /// Reserved for a distinct, explicitly authorized model-management action.
    /// Keep inference out until the SDK call and the follow-up observation return.
    func removeManagedPackExplicitly() async -> AssistCoreAIManagedPack.RemovalOutcome {
        guard let removeManagedPack else { return .unconfigured }
        guard !isBusy else { return .busy }
        guard !Task.isCancelled else { return .cancelledBeforeRemoval }
        managingPack = true
        defer { managingPack = false }
        return await removeManagedPack()
    }

    /// The response may be encoded as a completion on the originating session.
    /// A nil response means admission was refused, not that a matching job ended.
    package func run(_ job: AssistCoreAIJob, sessionNonce: UUID) async -> AssistGenerationResponse? {
        await run(job, sessionNonce: sessionNonce, onStopWaitInstalled: {})
    }

    // Let tests distinguish the worker returning from the stop handler returning.
    func run(_ job: AssistCoreAIJob, sessionNonce: UUID, source: Source = .managed,
             onStopWaitInstalled: @Sendable () -> Void = {}) async -> AssistGenerationResponse? {
        defer {
            // The stage normally consumes the descriptors. Refusal, cancellation
            // before staging, and unconfigured executors must close them as well.
            if case .transferred(let assets) = source { assets.discard() }
        }
        guard !isBusy else { return nil }
        guard !Task.isCancelled else {
            return .init(requestID: job.requestID, result: .failure(.cancelled))
        }
        let execute: RunUntilQuiescent
        switch source {
        case .managed:
            execute = runUntilQuiescent
        case .external(let registrationID):
            guard let runExternalUntilQuiescent else {
                return .init(requestID: job.requestID, result: .failure(.unavailable))
            }
            execute = { job in await runExternalUntilQuiescent(job, registrationID) }
        case .transferred(let assets):
            guard let runTransferredUntilQuiescent else {
                return .init(requestID: job.requestID, result: .failure(.unavailable))
            }
            execute = { job in await runTransferredUntilQuiescent(job, assets) }
        }
        let worker = Task.detached {
            if Task.isCancelled { return Result<String, AssistGenerationResponse.Failure>.failure(.cancelled) }
            return await execute(job)
        }
        let execution = Execution(requestID: job.requestID, sessionNonce: sessionNonce, worker: worker)
        active = execution

        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            Task { await self.stop(executionID: execution.id) }
        }
        let stopRequest = active?.stopRequest
        // Task.cancel() may synchronously run a stop handler. Do not let one
        // from this run outlive its slot, even if the executor has already returned.
        if let stopRequest {
            onStopWaitInstalled()
            await stopRequest.value
        }
        active = nil

        if stopRequest != nil || Task.isCancelled {
            return .init(requestID: job.requestID, result: .failure(.cancelled))
        }
        if case .success(let candidate) = result, !AssistCoreAIXPCMessage.isCompletionCandidate(candidate) {
            return .init(requestID: job.requestID, result: .failure(.interrupted))
        }
        return .init(requestID: job.requestID, result: result)
    }

    /// Call for a validated cancellation or loss of the originating session.
    /// Acceptance of the request is not an execution acknowledgement.
    @discardableResult
    package func requestStop(requestID: UUID, sessionNonce: UUID) -> Bool {
        guard let active, active.requestID == requestID, active.sessionNonce == sessionNonce else { return false }
        return stop(executionID: active.id)
    }

    @discardableResult
    private func stop(executionID: UUID) -> Bool {
        guard let active, active.id == executionID, active.stopRequest == nil else { return false }
        self.active?.stopRequest = Task.detached { [worker = active.worker, afterRequestingStop] in
            worker.cancel()
            if let afterRequestingStop { await afterRequestingStop() }
        }
        return true
    }
}
