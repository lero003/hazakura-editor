import BackgroundAssets

/// Offline metadata only. A reported download does not establish the asset version,
/// provenance of a file path, byte integrity, or permission to load the model.
enum AssistCoreAIManagedPack {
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
