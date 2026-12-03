import CoreAIKit
import Foundation
import FoundationModels

/// Development-only smoke. There is no caller text, candidate output, or editor connection.
/// The caller must keep the verified, private extraction intact until the test process exits.
enum LocalGemmaRewriteProbe {
    enum Outcome: Equatable {
        case matchedFixture, unexpectedResponse, missingStopToken, loadFailed, generationFailed, cancelled
    }

    enum CancellationOutcome: Equatable {
        case cancelled, endedWithoutMoreText, noPartialSnapshot, textAfterCancellation, failed
    }

    private static let normalTokenLimit = 128
    private static let expectedFixture = "照合番号は7です。"
    private static let instruction = "指定された修正を行い、修正後の本文だけを返してください。"
    private static let prompt = "「照合番号は七です。」の漢数字「七」を半角数字に変えてください。かぎ括弧は返さないでください。"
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
            let session = LanguageModelSession(model: model, instructions: Instructions(instruction))
            let response = try await session.respond(
                to: Prompt(prompt),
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

    /// Cancel only after the SDK has delivered part of the known fixture. This
    /// observes the consumer stream, not the engine, GPU, or resource release.
    @concurrent
    static func cancelAfterFirstSnapshot(inVerifiedPrivateRoot root: URL) async -> CancellationOutcome {
        var cancellationRequested = false
        do {
            try Task.checkCancellation()
            let model = try await ManagedGemmaLoader.loadLocalModel(in: root)
            try Task.checkCancellation()
            let session = LanguageModelSession(model: model, instructions: Instructions(instruction))
            let stream = session.streamResponse(to: Prompt(prompt),
                                                options: GenerationOptions(maximumResponseTokens: normalTokenLimit))
            for try await snapshot in stream {
                let partial = snapshot.content.utf8
                guard !partial.isEmpty else { continue }
                guard !cancellationRequested else { return .textAfterCancellation }
                try Task.checkCancellation()
                let expected = expectedFixture.utf8
                guard partial.count < expected.count, expected.starts(with: partial) else {
                    return .noPartialSnapshot
                }
                cancellationRequested = true
                withUnsafeCurrentTask { $0?.cancel() }
                // Ask the SDK for its next element instead of breaking locally.
            }
            return cancellationRequested ? .endedWithoutMoreText : .noPartialSnapshot
        } catch is CancellationError where cancellationRequested {
            return .cancelled
        } catch {
            return .failed
        }
    }

    static func matchesFixture(_ output: String, inputTokens: Int, outputTokens: Int) -> Bool {
        guard (1...(contextLimit - normalTokenLimit)).contains(inputTokens),
              (1..<normalTokenLimit).contains(outputTokens) else { return false }
        // Exact expected text is evidence for this fixed specimen only. Usage
        // headroom here is not an explicit natural-stop signal for arbitrary text.
        return output.utf8.elementsEqual(expectedFixture.utf8)
    }
}
