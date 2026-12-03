import BackgroundAssets
import Foundation

/// The service's slot covers staging, direct-child supervision, and cleanup.
/// None of these dependencies are selected by a generation request.
enum AssistCoreAIServiceExecution {
    typealias Outcome = Result<String, AssistGenerationResponse.Failure>
    typealias UseStage = @Sendable (URL) async -> Outcome
    typealias WithStage = @Sendable (@escaping UseStage) async throws -> Outcome
    typealias WithExternalStage = @Sendable (UUID, @escaping UseStage) async throws -> Outcome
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

    /// For an authenticated, configured service without a Background Assets
    /// context. It stages and verifies only the received descriptors before
    /// starting its fixed worker. There is no URL, registration or manager input.
    static func makeHostManagedTransferOwner(privateStageParent: URL) -> AssistCoreAIXPCExecutionOwner {
        makeOwner(withStagedPayload: { _ in
            throw AssistCoreAIManagedPack.VerificationError.unconfiguredVersion
        }, receivedAssetStageParent: privateStageParent, runWorker: { job, root in
            await AssistCoreAIWorkerSupervisor.run(job, inVerifiedPrivateRoot: root)
        })
    }

    /// Use only in a process that already owns the registration's read scope.
    /// This does not transfer a bookmark, source URL, or file grant to XPC.
    static func externalStaging(
        using store: AssistCoreAIExternalRegistrationStore, in privateStageParent: URL
    ) -> WithExternalStage {
        { id, use in
            try await store.withStagedPayload(for: id, in: privateStageParent) { root in
                await use(root)
            }
        }
    }

    static func makeOwner(
        withStagedPayload: @escaping WithStage, withExternalStagedPayload: WithExternalStage? = nil,
        receivedAssetStageParent: URL? = nil, runWorker: @escaping RunWorker,
        inspectManagedPack: (@Sendable () async -> AssistCoreAIXPCMessage.ManagedStatus)? = nil,
        acquireManagedPack: (@Sendable () async -> AssistCoreAIXPCExecutionOwner.ManagedAcquisitionOutcome)? = nil,
        removeManagedPack: (@Sendable () async -> AssistCoreAIManagedPack.RemovalOutcome)? = nil
    ) -> AssistCoreAIXPCExecutionOwner {
        let external: AssistCoreAIXPCExecutionOwner.RunExternalUntilQuiescent?
        if let stage = withExternalStagedPayload {
            external = { @Sendable job, id in
                let selectedStage: WithStage = { use in try await stage(id, use) }
                return await execute(job, withStage: selectedStage, runWorker: runWorker)
            }
        } else {
            external = nil
        }
        let transferred: AssistCoreAIXPCExecutionOwner.RunTransferredUntilQuiescent?
        if let parent = receivedAssetStageParent {
            transferred = { @Sendable job, assets in
                let receivedStage: WithStage = { use in
                    try await assets.withStagedPayload(in: parent) { root in await use(root) }
                }
                return await execute(job, withStage: receivedStage, runWorker: runWorker)
            }
        } else {
            transferred = nil
        }
        return AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { job in
            await execute(job, withStage: withStagedPayload, runWorker: runWorker)
        }, runExternalUntilQuiescent: external, runTransferredUntilQuiescent: transferred,
           inspectManagedPack: inspectManagedPack,
           acquireManagedPack: acquireManagedPack, removeManagedPack: removeManagedPack, afterRequestingStop: nil)
    }

    private static func execute(_ job: AssistCoreAIJob, withStage: WithStage, runWorker: @escaping RunWorker) async -> Outcome {
        do {
            try Task.checkCancellation()
            let result = try await withStage { root in
                guard !Task.isCancelled else { return .failure(.cancelled) }
                // Await the supervisor inside the borrowed stage, not just its response bytes.
                return await runWorker(job, root)
            }
            try Task.checkCancellation()
            return result
        } catch {
            if Task.isCancelled || error is CancellationError { return .failure(.cancelled) }
            if error is AssistCoreAIManagedPack.VerificationError ||
                error is AssistCoreAIExternalRegistration.Failure ||
                error as? AssistCoreAIExternalRegistrationStore.Failure == .changed { return .failure(.unavailable) }
            // Do not publish a candidate if the staging scope failed to finish normally.
            return .failure(.interrupted)
        }
    }
}
