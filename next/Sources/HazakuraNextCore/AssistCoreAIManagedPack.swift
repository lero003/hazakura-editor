import BackgroundAssets
import Foundation
import System

/// Managed-pack operations for one allowlisted model. Download status and version
/// observations do not attest the bytes or grant permission to load them.
package enum AssistCoreAIManagedPack {
    private static let packID = "hazakura-coreai-gemma4-e4b-v2"

    enum LocalStatus: Equatable, Sendable {
        case unsupported
        case notLocallyReported
        case reportedDownloaded
        case staleOrObsolete
        case indeterminate
    }

    /// Only the managed distribution lane may supply its configured manager.
    /// Do not opt into automatic system management from this query.
    @available(macOS 27, *)
    static func inspectLocalStatus(using configuredManager: AssetPackManager) async throws -> LocalStatus {
        #if arch(arm64)
        return try await inspectLocalStatus(isSupported: true) { id in
            await configuredManager.localStatus(ofAssetPackWithID: id)
        }
        #else
        try Task.checkCancellation()
        return .unsupported
        #endif
    }

    /// A bounded status query of the fixed pack only. Do not verify or load the
    /// payload, request transfer, or report a path or the observed integer revision.
    @concurrent
    static func inspectExpectedLocalVersion(
        using configuredManager: AssetPackManager, expectedVersion: Int
    ) async -> AssistCoreAIXPCMessage.ManagedStatus {
        #if arch(arm64) && compiler(>=6.4.2)
        if #available(macOS 27.2, *) {
            return await inspectExpectedLocalVersion(
                expectedVersion: expectedVersion,
                readStatus: { id in await configuredManager.localStatus(ofAssetPackWithID: id) },
                readLocalVersion: { id in try configuredManager.localVersion(ofAssetPackWithID: id) }
            )
        }
        #endif
        return .unsupported
    }

    static func inspectExpectedLocalVersion(
        expectedVersion: Int, readStatus: (String) async -> AssetPack.Status, readLocalVersion: (String) throws -> Int
    ) async -> AssistCoreAIXPCMessage.ManagedStatus {
        guard expectedVersion > 0 else { return .unconfigured }
        do {
            switch try await inspectLocalStatus(isSupported: true, readStatus: readStatus) {
            case .unsupported: return .unsupported
            case .notLocallyReported: return .notLocallyReported
            case .staleOrObsolete: return .staleOrObsolete
            case .indeterminate: return .indeterminate
            case .reportedDownloaded:
                let matches = try readLocalVersion(packID) == expectedVersion
                try Task.checkCancellation()
                return matches ? .expectedVersionReported : .versionMismatch
            }
        } catch {
            return Task.isCancelled ? .cancelled : .indeterminate
        }
    }

    enum AcquisitionOutcome: Equatable, Sendable {
        case unsupported
        case observedLocalVersion(Int)
    }

    enum AcquisitionError: Error, Equatable {
        case unconfiguredVersion, unavailable, unexpectedPack, versionMismatch, notConfirmed
    }

    /// For an explicit request in the configured managed distribution lane only.
    /// The expected Apple pack revision comes from trusted distribution configuration,
    /// never from the downloaded manifest, catalog version, or model's name.
    static func acquireExplicitly(
        using configuredManager: AssetPackManager, expectedVersion: Int?
    ) async throws -> AcquisitionOutcome {
        // This adapter needs the macOS 27.2 SDK (Xcode with Apple Swift 6.4.2 or newer).
        // The macOS 26 CI toolchain still builds the contract and runs its synthetic tests.
        #if arch(arm64) && compiler(>=6.4.2)
        if #available(macOS 27.2, *) {
            return try await acquireExplicitly(
                isSupported: true, expectedVersion: expectedVersion,
                lookup: { id in try await configuredManager.manifest.assetPack(withID: id) },
                identity: { ($0.id, $0.version) },
                ensureAvailable: { pack in
                    try await configuredManager.ensureLocalAvailability(of: pack, requireLatestVersion: false)
                },
                readStatus: { id in await configuredManager.localStatus(ofAssetPackWithID: id) },
                readLocalVersion: { id in try configuredManager.localVersion(ofAssetPackWithID: id) }
            )
        }
        #endif
        try Task.checkCancellation()
        return .unsupported
    }

    static func acquireExplicitly<Pack>(
        isSupported: Bool, expectedVersion: Int?,
        lookup: (String) async throws -> Pack?,
        identity: (Pack) -> (id: String, version: Int),
        ensureAvailable: (Pack) async throws -> Void,
        readStatus: (String) async -> AssetPack.Status,
        readLocalVersion: (String) throws -> Int
    ) async throws -> AcquisitionOutcome {
        try Task.checkCancellation()
        guard isSupported else { return .unsupported }
        guard let expectedVersion, expectedVersion > 0 else { throw AcquisitionError.unconfiguredVersion }
        do {
            let pack = try await lookup(packID)
            try Task.checkCancellation()
            guard let pack else { throw AcquisitionError.unavailable }
            let info = identity(pack)
            guard info.id.utf8.elementsEqual(packID.utf8) else { throw AcquisitionError.unexpectedPack }
            guard info.version == expectedVersion else { throw AcquisitionError.versionMismatch }
            // The caller's earlier status is only an observation. Recheck in the
            // service's execution slot; the observation and SDK request are not atomic.
            let beforeRequest = try await inspectLocalStatus(isSupported: true, readStatus: readStatus)
            guard beforeRequest == .notLocallyReported else { throw AcquisitionError.notConfirmed }
            try Task.checkCancellation()
            try await ensureAvailable(pack)
            // Task cancellation invalidates the result; it does not certify that the OS stopped transferring.
            try Task.checkCancellation()
            let status = try await inspectLocalStatus(isSupported: true, readStatus: readStatus)
            guard status == .reportedDownloaded else { throw AcquisitionError.notConfirmed }
            try Task.checkCancellation()
            let version = try readLocalVersion(packID)
            try Task.checkCancellation()
            guard version == expectedVersion else { throw AcquisitionError.versionMismatch }
            return .observedLocalVersion(version)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw CancellationError() }
            throw (error as? AcquisitionError) ?? AcquisitionError.unavailable
        }
    }

    enum RemovalOutcome: Equatable, Sendable {
        case unsupported, unconfigured, busy, cancelledBeforeRemoval
        case notLocallyConfirmed, versionMismatch, noLongerReported, outcomeUnconfirmed
    }

    /// Only the configured distribution service calls this while holding its execution slot.
    /// The SDK removes by pack ID, not by compare-and-remove at the observed local revision.
    @concurrent
    static func removeExplicitly(
        using configuredManager: AssetPackManager, expectedVersion: Int
    ) async -> RemovalOutcome {
        #if arch(arm64) && compiler(>=6.4.2)
        if #available(macOS 27.2, *) {
            return await removeExplicitly(
                isSupported: true, expectedVersion: expectedVersion,
                readStatus: { id in await configuredManager.localStatus(ofAssetPackWithID: id) },
                readLocalVersion: { id in try configuredManager.localVersion(ofAssetPackWithID: id) },
                remove: { id in try await configuredManager.remove(assetPackWithID: id) }
            )
        }
        #endif
        return .unsupported
    }

    static func removeExplicitly(
        isSupported: Bool, expectedVersion: Int,
        readStatus: (String) async -> AssetPack.Status, readLocalVersion: (String) throws -> Int,
        remove: (String) async throws -> Void
    ) async -> RemovalOutcome {
        guard !Task.isCancelled else { return .cancelledBeforeRemoval }
        guard isSupported else { return .unsupported }
        guard expectedVersion > 0 else { return .unconfigured }
        let status = await readStatus(packID)
        guard !Task.isCancelled else { return .cancelledBeforeRemoval }
        guard status == .downloaded else { return .notLocallyConfirmed }
        let version: Int
        do {
            version = try readLocalVersion(packID)
        } catch {
            return Task.isCancelled ? .cancelledBeforeRemoval : .notLocallyConfirmed
        }
        guard !Task.isCancelled else { return .cancelledBeforeRemoval }
        guard version == expectedVersion else { return .versionMismatch }
        do {
            try await remove(packID)
        } catch {
            // Once handed to the OS, an error (including cancellation) is not proof of no change.
            return .outcomeUnconfirmed
        }
        guard !Task.isCancelled else { return .outcomeUnconfirmed }
        let remaining = await readStatus(packID)
        return !Task.isCancelled && remaining.isEmpty ? .noLongerReported : .outcomeUnconfirmed
    }

    enum VerificationOutcome: Equatable, Sendable {
        case unsupported
        case observedPinnedPayload(version: Int)
    }

    enum VerificationError: Error, Equatable {
        case unsupported, unconfiguredVersion, notDownloaded, versionMismatch, invalidPayload, unavailable
    }

    /// Observes the fixed, already-downloaded pack through the configured
    /// distribution manager. No URL, descriptor or authorization to load escapes.
    @concurrent
    static func verifyLocalPayload(
        using configuredManager: AssetPackManager, expectedVersion: Int?
    ) async throws -> VerificationOutcome {
        #if arch(arm64) && compiler(>=6.4.2)
        if #available(macOS 27.2, *) {
            return try await verifyLocalPayload(
                isSupported: true, expectedVersion: expectedVersion,
                readStatus: { id in await configuredManager.localStatus(ofAssetPackWithID: id) },
                readLocalVersion: { id in try configuredManager.localVersion(ofAssetPackWithID: id) },
                verifyFiles: { id in
                    try AssistCoreAIManagedPayload.verifyManagedFiles { path in
                        try configuredManager.descriptor(for: FilePath(path), searchingInAssetPackWithID: id)
                    }
                }
            )
        }
        #endif
        try Task.checkCancellation()
        return .unsupported
    }

    static func verifyLocalPayload(
        isSupported: Bool, expectedVersion: Int?, readStatus: (String) async -> AssetPack.Status,
        readLocalVersion: (String) throws -> Int, verifyFiles: (String) throws -> Bool
    ) async throws -> VerificationOutcome {
        try Task.checkCancellation()
        guard isSupported else { return .unsupported }
        guard let expectedVersion, expectedVersion > 0 else { throw VerificationError.unconfiguredVersion }

        do {
            try await checkLocalVersion(expectedVersion, readStatus: readStatus, readLocalVersion: readLocalVersion)
            try Task.checkCancellation()
            guard try verifyFiles(packID) else { throw VerificationError.invalidPayload }
            try Task.checkCancellation()
            try await checkLocalVersion(expectedVersion, readStatus: readStatus, readLocalVersion: readLocalVersion)
            try Task.checkCancellation()
            return .observedPinnedPayload(version: expectedVersion)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw CancellationError() }
            throw (error as? VerificationError) ?? VerificationError.unavailable
        }
    }

    /// Borrows an already-downloaded, pinned copy from a configured distribution
    /// manager. `use` must finish all loader work before returning; do not retain
    /// the staged URL. This path does not request acquisition or updates.
    @concurrent
    package static func withStagedLocalPayload<Result: Sendable>(
        using configuredManager: AssetPackManager, expectedVersion: Int?, in parent: URL,
        use: @escaping @Sendable (URL) async throws -> Result
    ) async throws -> Result {
        try await withStagedLocalTransfer(using: configuredManager, expectedVersion: expectedVersion, in: parent) { stage in
            try await use(stage.root)
        }
    }

    /// Lending the verified copy as a stage lets the configured host open fresh
    /// read-only descriptors, without passing a managed asset URL or its original FDs.
    @concurrent
    static func withStagedLocalTransfer<Result: Sendable>(
        using configuredManager: AssetPackManager, expectedVersion: Int?, in parent: URL,
        use: @escaping @Sendable (AssistCoreAIManagedPayload.TransferStage) async throws -> Result
    ) async throws -> Result {
        #if arch(arm64) && compiler(>=6.4.2)
        if #available(macOS 27.2, *) {
            return try await withVerifiedLocalStage(
                isSupported: true, expectedVersion: expectedVersion,
                readStatus: { id in await configuredManager.localStatus(ofAssetPackWithID: id) },
                readLocalVersion: { id in try configuredManager.localVersion(ofAssetPackWithID: id) },
                stageFiles: { id, consume in
                    try await AssistCoreAIManagedPayload.withManagedTransferStage(in: parent, openFile: { path in
                        try configuredManager.descriptor(for: FilePath(path), searchingInAssetPackWithID: id)
                    }, use: consume)
                },
                use: use
            )
        }
        #endif
        try Task.checkCancellation()
        throw VerificationError.unsupported
    }

    static func withStagedLocalPayload<Result>(
        isSupported: Bool, expectedVersion: Int?, readStatus: @escaping (String) async -> AssetPack.Status,
        readLocalVersion: @escaping (String) throws -> Int,
        stageFiles: (String, (URL) async throws -> Result) async throws -> Result,
        use: @escaping (URL) async throws -> Result
    ) async throws -> Result {
        try await withVerifiedLocalStage(isSupported: isSupported, expectedVersion: expectedVersion,
                                         readStatus: readStatus, readLocalVersion: readLocalVersion,
                                         stageFiles: stageFiles, use: use)
    }

    static func withVerifiedLocalStage<Stage, Result>(
        isSupported: Bool, expectedVersion: Int?, readStatus: @escaping (String) async -> AssetPack.Status,
        readLocalVersion: @escaping (String) throws -> Int,
        stageFiles: (String, (Stage) async throws -> Result) async throws -> Result,
        use: @escaping (Stage) async throws -> Result
    ) async throws -> Result {
        try Task.checkCancellation()
        guard isSupported else { throw VerificationError.unsupported }
        guard let expectedVersion, expectedVersion > 0 else { throw VerificationError.unconfiguredVersion }
        try await checkLocalVersion(expectedVersion, readStatus: readStatus, readLocalVersion: readLocalVersion)
        try Task.checkCancellation()
        // The second observation happens inside the staged tree's lifetime.
        // On rejection it throws back through the same cleanup scope as `use`.
        let result = try await stageFiles(packID) { root in
            try await checkLocalVersion(expectedVersion, readStatus: readStatus, readLocalVersion: readLocalVersion)
            try Task.checkCancellation()
            return try await use(root)
        }
        try Task.checkCancellation()
        return result
    }

    private static func checkLocalVersion(
        _ expectedVersion: Int, readStatus: (String) async -> AssetPack.Status,
        readLocalVersion: (String) throws -> Int
    ) async throws {
        let status = try await inspectLocalStatus(isSupported: true, readStatus: readStatus)
        guard status == .reportedDownloaded else { throw VerificationError.notDownloaded }
        try Task.checkCancellation()
        let version: Int
        do {
            version = try readLocalVersion(packID)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw CancellationError() }
            throw (error as? VerificationError) ?? VerificationError.unavailable
        }
        try Task.checkCancellation()
        guard version == expectedVersion else { throw VerificationError.versionMismatch }
    }

    static func inspectLocalStatus(
        isSupported: Bool,
        readStatus: (String) async -> AssetPack.Status
    ) async throws -> LocalStatus {
        try Task.checkCancellation()
        guard isSupported else { return .unsupported }
        let status = await readStatus(packID)
        try Task.checkCancellation()

        // The SDK documents only these flags for this offline query. Don't
        // interpret an unexpected flag as evidence that the pack is present.
        let known: AssetPack.Status = [.downloaded, .outOfDate, .obsolete]
        guard status.subtracting(known).isEmpty else { return .indeterminate }
        if !status.intersection([.outOfDate, .obsolete]).isEmpty { return .staleOrObsolete }
        if status.contains(.downloaded) { return .reportedDownloaded }
        return .notLocallyReported
    }
}
