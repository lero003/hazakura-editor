import CoreAIKit
import Foundation
import Testing
@testable import HazakuraNextCoreAIRuntime

@Suite struct ManagedGemmaLoaderTests {
    @Test func loadsOnlyTheFixedDirectoriesOfTheBorrowedStage() async throws {
        let root = URL(filePath: "/synthetic/stage", directoryHint: .isDirectory)
        try await ManagedGemmaLoader.loadStaged(root) { decoder, tables, modelID in
            #expect(decoder == URL(filePath: "/synthetic/stage/decoder", directoryHint: .isDirectory))
            #expect(tables == URL(filePath: "/synthetic/stage/tables", directoryHint: .isDirectory))
            #expect(decoder.hasDirectoryPath && tables.hasDirectoryPath)
            #expect(modelID == "apple:core-ai:gemma-4-e4b-it-int4-provider-v2")
            return true
        }
    }

    @Test func cancelledBeforeLoadDoesNotCallLoader() async {
        let root = URL(filePath: "/synthetic/stage", directoryHint: .isDirectory)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await ManagedGemmaLoader.loadStaged(root) { _, _, _ in
                Issue.record("A cancelled request entered the loader")
                return true
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func successfulReturnFromCancelledLoadIsNotReadiness() async {
        let root = URL(filePath: "/synthetic/stage", directoryHint: .isDirectory)
        let task = Task {
            try await ManagedGemmaLoader.loadStaged(root) { _, _, _ in
                // Simulate a cancellation that the loader did not act on.
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test(arguments: [true, false])
    func patchedGemmaRejectsAnUnavailableEmbeddedTokenizer(embedded: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let metadata = """
        {"metadata_version":"0.2","kind":"llm","name":"synthetic","assets":{"main":"absent.aimodel"},
         "language":{"tokenizer":"synthetic/unused","vocab_size":1,"max_context_length":1,"embedded_tokenizer":\(embedded)}}
        """
        try Data(metadata.utf8).write(to: root.appending(component: "metadata.json"))
        // Neither fixture has a graph or tables. For the explicit opt-out case
        // add the name the upstream embedded-tokenizer check would otherwise accept.
        if !embedded {
            let tokenizer = root.appending(component: "tokenizer", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tokenizer, withIntermediateDirectories: false)
            try Data().write(to: tokenizer.appending(component: "tokenizer.json"))
        }
        do {
            _ = try await KitGemmaModel(decoderBundleAt: root, tablesAt: root, pleMode: .perTokenProvider)
            Issue.record("Gemma accepted a fixture without an embedded tokenizer")
        } catch KitGemmaError.missingEmbeddedTokenizer {
            // Reject before loading tables, constructing the engine, or using Hub fallback.
        } catch {
            Issue.record("Gemma did not fail at the embedded tokenizer boundary")
        }
    }

    @Test func loaderFailureDoesNotPublishTheUnderlyingDiagnostic() async {
        struct LoaderFailure: Error {}
        let root = URL(filePath: "/synthetic/stage", directoryHint: .isDirectory)
        await #expect(throws: ManagedGemmaLoader.Failure.loadFailed) {
            try await ManagedGemmaLoader.loadStaged(root) { _, _, _ -> Bool in
                throw LoaderFailure()
            }
        }
    }
}
