import BackgroundAssets
import Foundation

/// The service's slot covers staging, direct-child supervision, and cleanup.
/// None of these dependencies are selected by a generation request.
enum AssistCoreAIServiceExecution {
    typealias Outcome = Result<String, AssistGenerationResponse.Failure>
    typealias UseStage = @Sendable (URL) async -> Outcome
    typealias WithStage = @Sendable (@escaping UseStage) async throws -> Outcome
    typealias RunWorker = @Sendable (AssistCoreAIJob, URL) async -> Outcome

    static func makeManagedOwner(
        using configuredManager: AssetPackManager, expectedVersion: Int, privateStageParent: URL
    ) -> AssistCoreAIXPCExecutionOwner {
        makeOwner(withStagedPayload: { use in
            try await AssistCoreAIManagedPack.withStagedLocalPayload(
                using: configuredManager, expectedVersion: expectedVersion, in: privateStageParent
            ) { root in
                await use(root)
            }
        }, runWorker: { job, root in
            await AssistCoreAIWorkerSupervisor.run(job, inVerifiedPrivateRoot: root)
        }, inspectManagedPack: {
            await AssistCoreAIManagedPack.inspectExpectedLocalVersion(
                using: configuredManager, expectedVersion: expectedVersion
            )
        }, acquireManagedPack: {
            do {
                switch try await AssistCoreAIManagedPack.acquireExplicitly(
                    using: configuredManager, expectedVersion: expectedVersion
                ) {
                case .unsupported: return .unsupported
                case .observedLocalVersion(let version): return .observedLocalVersion(version)
                }
            } catch {
                return .outcomeUnconfirmed
            }
        }, removeManagedPack: {
            await AssistCoreAIManagedPack.removeExplicitly(using: configuredManager, expectedVersion: expectedVersion)
        })
    }

    static func makeOwner(
        withStagedPayload: @escaping WithStage, runWorker: @escaping RunWorker,
        inspectManagedPack: (@Sendable () async -> AssistCoreAIXPCMessage.ManagedStatus)? = nil,
        acquireManagedPack: (@Sendable () async -> AssistCoreAIXPCExecutionOwner.ManagedAcquisitionOutcome)? = nil,
        removeManagedPack: (@Sendable () async -> AssistCoreAIManagedPack.RemovalOutcome)? = nil
    ) -> AssistCoreAIXPCExecutionOwner {
        AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { job in
            do {
                try Task.checkCancellation()
                let result = try await withStagedPayload { root in
                    guard !Task.isCancelled else { return .failure(.cancelled) }
                    // Await the supervisor inside the borrowed stage, not just its response bytes.
                    return await runWorker(job, root)
                }
                try Task.checkCancellation()
                return result
            } catch {
                if Task.isCancelled || error is CancellationError { return .failure(.cancelled) }
                if error is AssistCoreAIManagedPack.VerificationError { return .failure(.unavailable) }
                // Do not publish a candidate if the staging scope failed to finish normally.
                return .failure(.interrupted)
            }
        }, inspectManagedPack: inspectManagedPack, acquireManagedPack: acquireManagedPack,
           removeManagedPack: removeManagedPack, afterRequestingStop: nil)
    }
}
