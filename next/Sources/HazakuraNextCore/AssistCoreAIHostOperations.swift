import BackgroundAssets
import Foundation

/// One host-owned slot for the fixed managed pack. Waiting may end elsewhere,
/// but this slot remains reserved until the operation and its cleanup return.
package actor AssistCoreAIHostOperations {
    package typealias Message = AssistCoreAIXPCMessage

    private let inspectPack: @Sendable () async -> Message.ManagedStatus
    private let mutatePack: @Sendable (Message.ManagedMutation) async -> Message.ManagedMutationOutcome
    private let runGeneration: AssistGenerationBackends.CoreAI
    private var busy = false

    /// The distribution entry point supplies an already configured manager.
    /// Constructing this owner does not query assets or prepare a stage.
    package init(using manager: AssetPackManager, expectedVersion: Int) {
        self.init(inspect: {
            await AssistCoreAIManagedPack.inspectExpectedLocalVersion(using: manager, expectedVersion: expectedVersion)
        }, mutate: { action in
            await Self.mutationOutcome(action, using: manager, expectedVersion: expectedVersion)
        }, generate: { job, deadline, reportTransportLoss in
            try Self.checkAdmission(deadline: deadline)
            guard expectedVersion > 0 else {
                return .init(requestID: job.requestID, result: .failure(.unavailable))
            }
            guard Message.acceptsRequestText(job) else {
                return .init(requestID: job.requestID, result: .failure(.interrupted))
            }
            let parent = try AssistCoreAIManagedPayload.prepareHostStageParent()
            return try await AssistCoreAIXPCClient.generateManagedFromHost(
                job, using: manager, expectedVersion: expectedVersion, in: parent, deadline: deadline,
                reportTransportLoss: reportTransportLoss
            )
        })
    }

    init(inspect: @escaping @Sendable () async -> Message.ManagedStatus,
         mutate: @escaping @Sendable (Message.ManagedMutation) async -> Message.ManagedMutationOutcome,
         generate: @escaping AssistGenerationBackends.CoreAI) {
        inspectPack = inspect
        mutatePack = mutate
        runGeneration = generate
    }

    package func inspect(deadline: ContinuousClock.Instant) async throws -> Message.ManagedStatus {
        try Self.checkAdmission(deadline: deadline)
        guard !busy else { return .busy }
        busy = true
        defer { busy = false }
        let status = await inspectPack()
        try Self.checkAdmission(deadline: deadline)
        return status
    }

    package func mutate(
        _ action: Message.ManagedMutation, deadline: ContinuousClock.Instant
    ) async throws -> Message.ManagedMutationOutcome {
        try Self.checkAdmission(deadline: deadline)
        guard !busy else { return .busy }
        busy = true
        defer { busy = false }
        let outcome = await mutatePack(action)
        // A throw is reserved for refusal before dispatch. Once the mutation
        // adapter is called, cancellation or expiry is not evidence of no change.
        if outcome != .cancelledBeforeStart && (Task.isCancelled || ContinuousClock.now >= deadline) {
            return .outcomeUnconfirmed
        }
        return outcome
    }

    package func generate(
        _ job: AssistCoreAIJob, deadline: ContinuousClock.Instant,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try Self.checkAdmission(deadline: deadline)
        guard !busy else { return .init(requestID: job.requestID, result: .failure(.unavailable)) }
        busy = true
        defer { busy = false }
        return try await runGeneration(job, deadline, reportTransportLoss)
    }

    private static func checkAdmission(deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
    }

    private static func mutationOutcome(
        _ action: Message.ManagedMutation, using manager: AssetPackManager, expectedVersion: Int
    ) async -> Message.ManagedMutationOutcome {
        guard expectedVersion > 0 else { return .unconfigured }
        switch action {
        case .acquire:
            do {
                switch try await AssistCoreAIManagedPack.acquireExplicitly(using: manager, expectedVersion: expectedVersion) {
                case .unsupported: return .unsupported
                case .observedLocalVersion: return .expectedVersionReported
                }
            } catch {
                return .outcomeUnconfirmed
            }
        case .remove:
            switch await AssistCoreAIManagedPack.removeExplicitly(using: manager, expectedVersion: expectedVersion) {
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
}
