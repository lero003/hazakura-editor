import CoreAIKit
import Foundation
import FoundationModels

/// Development-only smoke. There is no caller text, candidate output, or editor connection.
/// The caller must keep the verified, private extraction intact until the test process exits.
enum LocalGemmaRewriteProbe {
    enum Outcome: Equatable {
        case matchedFixture, unexpectedResponse, missingStopToken, loadFailed, generationFailed, cancelled
    }

    private static let normalTokenLimit = 128
    // Fixed E4B v2 decoder metadata, covered by the asset pins.
    private static let contextLimit = 4096

    @concurrent
    static func run(inVerifiedPrivateRoot root: URL, tokenLimit: Int = normalTokenLimit) async -> Outcome {
        let model: KitGemmaModel
        do {
            try Task.checkCancellation()
            model = try await ManagedGemmaLoader.loadLocalModel(in: root)
            try Task.checkCancellation()
        } catch {
            return (Task.isCancelled || error is CancellationError) ? .cancelled : .loadFailed
        }
        do {
            let session = LanguageModelSession(
                model: model, instructions: Instructions("指定された修正を行い、修正後の本文だけを返してください。")
            )
            let response = try await session.respond(
                to: Prompt("「照合番号は七です。」の漢数字「七」を半角数字に変えてください。かぎ括弧は返さないでください。"),
                options: GenerationOptions(maximumResponseTokens: tokenLimit)
            )
            try Task.checkCancellation()
            return matchesFixture(
                response.content, inputTokens: response.usage.input.totalTokenCount,
                outputTokens: response.usage.output.totalTokenCount
            ) ? .matchedFixture : .unexpectedResponse
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            if error is KitGemmaTerminationError { return .missingStopToken }
            return .generationFailed
        }
    }

    static func matchesFixture(_ output: String, inputTokens: Int, outputTokens: Int) -> Bool {
        guard (1...(contextLimit - normalTokenLimit)).contains(inputTokens),
              (1..<normalTokenLimit).contains(outputTokens) else { return false }
        // Exact expected text is evidence for this fixed specimen only. Usage
        // headroom here is not an explicit natural-stop signal for arbitrary text.
        return output.utf8.elementsEqual("照合番号は7です。".utf8)
    }
}
