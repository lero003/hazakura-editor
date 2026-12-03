import BackgroundAssets
import CoreAIKit
import Foundation
import HazakuraNextCore

/// An isolated load-only entry point. There is no model cache, prompt, network
/// fallback, or way to return the staged URL or model to the caller.
package enum ManagedGemmaLoader {
    enum Failure: Error, Equatable {
        case loadFailed
    }

    /// The caller supplies the already-configured managed distribution lane and
    /// its private scratch directory. Returning does not establish readiness for
    /// a later request; any later inference must use its own verified scope.
    @available(macOS 27.2, *)
    @concurrent
    package static func checkLoad(
        using manager: AssetPackManager, expectedVersion: Int?, in privateParent: URL
    ) async throws {
        try await AssistCoreAIManagedPack.withStagedLocalPayload(
            using: manager, expectedVersion: expectedVersion, in: privateParent
        ) { root in
            try await loadStaged(root) { decoder, tables, modelID in
                try await loadLocalModel(decoder: decoder, tables: tables, modelID: modelID)
            }
        }
    }

    // Also used by the isolated smoke test with its verified private extraction.
    static func loadLocalModel(in root: URL) async throws -> KitGemmaModel {
        let (decoder, tables) = modelDirectories(in: root)
        return try await loadLocalModel(decoder: decoder, tables: tables,
                                        modelID: AssistCoreAIJob.Model.gemma4E4BProviderV2.rawValue)
    }

    private static func loadLocalModel(decoder: URL, tables: URL, modelID: String) async throws -> KitGemmaModel {
        try await KitGemmaModel(decoderBundleAt: decoder, tablesAt: tables, modelID: modelID,
                                pleMode: .perTokenProvider)
    }

    private static func modelDirectories(in root: URL) -> (URL, URL) {
        (root.appending(component: "decoder", directoryHint: .isDirectory),
         root.appending(component: "tables", directoryHint: .isDirectory))
    }

    // Internal seam for the fixed input contract; `root` must be borrowed from
    // staging, never a path from a request or the shared pack namespace.
    static func loadStaged<Model: Sendable>(
        _ root: URL, load: (URL, URL, String) async throws -> Model
    ) async throws {
        try Task.checkCancellation()
        let (decoder, tables) = modelDirectories(in: root)
        do {
            let model = try await load(decoder, tables, AssistCoreAIJob.Model.gemma4E4BProviderV2.rawValue)
            // Keep references owned by this call through the cancellation check;
            // nothing from the loader escapes the staging closure.
            try withExtendedLifetime(model) { try Task.checkCancellation() }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw CancellationError() }
            throw Failure.loadFailed
        }
    }
}
