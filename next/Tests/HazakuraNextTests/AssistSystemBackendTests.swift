import Foundation
import FoundationModels
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct AssistSystemBackendTests {
    @Test func sendsOnlyTheSelectedSourceAndExtraInstructionAndReturnsExactResponseBytes() async throws {
        let prefix = "BEFORE_MARKER 👩‍💻\n"
        let selected = " か\u{3099}\r\n選択した本文\t次の行\r末尾 "
        let suffix = "\nAFTER_MARKER"
        let siblingSource = "SIBLING_MARKER"
        let source = prefix + selected + suffix
        let instruction = " 補足: 文体をそろえる\t\r\n "
        let candidate = "\t 改稿: か\u{3099}\r\n次の行\r末尾 \n"
        var tabs = ScratchTabs(source: source)
        let targetID = try #require(tabs.selectedID)
        let newTabID = tabs.newTab()
        let siblingID = try #require(newTabID)
        let siblingDraft = tabs.applyCommittedSource(siblingSource, to: siblingID)
        try #require(siblingDraft != nil)
        let selectedTarget = tabs.select(targetID)
        try #require(selectedTarget)
        let flow = AssistProposalFlow()
        let request = try flow.begin(
            tabs: tabs, editorSource: source,
            selection: NSRange(location: prefix.utf16.count, length: selected.utf16.count)
        ).generationRequest(backend: .systemDefault, instruction: instruction)

        await confirmation("One responder call") { responded in
            let response = await AssistSystemBackend.generate(request, status: { .available }) { prompt in
                responded()
                #expect(prompt.utf8.containsBytes(of: selected))
                #expect(prompt.utf8.containsBytes(of: instruction))
                #expect(prompt.contains("BEFORE_MARKER") == false)
                #expect(prompt.contains("AFTER_MARKER") == false)
                #expect(prompt.contains(siblingSource) == false)
                return candidate
            }
            #expect(response.requestID == request.requestID)
            let actual = try? response.result.get()
            #expect(actual?.utf8.elementsEqual(candidate.utf8) == true)
        }
    }

    @Test(arguments: [
        AssistSystemBackend.Status.deviceNotEligible, .appleIntelligenceNotEnabled,
        .modelNotReady, .localeUnsupported, .unavailable,
    ])
    func unavailableStatusDoesNotCallResponder(_ status: AssistSystemBackend.Status) async throws {
        let request = try generationRequest()
        try #require(status != .available)
        let expected: AssistGenerationResponse.Failure = switch status {
        case .deviceNotEligible: .systemUnavailable(.deviceNotEligible)
        case .appleIntelligenceNotEnabled: .systemUnavailable(.appleIntelligenceNotEnabled)
        case .modelNotReady: .systemUnavailable(.modelNotReady)
        case .localeUnsupported: .systemUnavailable(.localeUnsupported)
        case .unavailable, .available: .unavailable
        }

        await confirmation("No responder call", expectedCount: 0) { responded in
            let response = await AssistSystemBackend.generate(request, status: { status }) { _ in
                responded()
                return "合成候補"
            }
            #expect(response.requestID == request.requestID)
            #expect(response.result == .failure(expected))
            if case .systemUnavailable = expected {
                #expect(AssistCoreAIWorkerFrame.encodeResponse(response) == nil)
                #expect(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: UUID()) == nil)
            }
        }
    }

    @Test func wrongBackendDoesNotCallResponderEvenIfSystemIsAvailable() async throws {
        let request = try generationRequest(backend: .syntheticFixture)

        await confirmation("No responder call", expectedCount: 0) { responded in
            let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in
                responded()
                return "合成候補"
            }
            #expect(response.requestID == request.requestID)
            #expect(response.result == .failure(.unavailable))
        }
    }

    @Test func cancellationDuringUnavailableStatusCheckTakesPrecedenceAndSkipsResponder() async throws {
        let request = try generationRequest()

        await confirmation("No responder call", expectedCount: 0) { responded in
            async let generation = AssistSystemBackend.generate(request, status: {
                withUnsafeCurrentTask { $0?.cancel() }
                return .modelNotReady
            }) { _ in
                responded()
                return "合成候補"
            }
            let response = await generation
            #expect(response.requestID == request.requestID)
            #expect(response.result == .failure(.cancelled))
        }
    }

    @Test func responderErrorIsInterruptedWithoutRetry() async throws {
        let request = try generationRequest()

        await confirmation("One responder call") { responded in
            let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in
                responded()
                throw SyntheticResponderError.rejected
            }
            #expect(response.requestID == request.requestID)
            #expect(response.result == .failure(.interrupted))
        }
    }

    @Test(arguments: [false, true])
    func contextWindowLimitIsLocalAndDoesNotRetry(cancelDuringResponse: Bool) async throws {
        let request = try generationRequest()

        await confirmation("One responder call") { responded in
            async let generation = AssistSystemBackend.generate(request, status: { .available }) { _ in
                responded()
                if cancelDuringResponse { withUnsafeCurrentTask { $0?.cancel() } }
                throw LanguageModelSession.GenerationError.exceededContextWindowSize(
                    .init(debugDescription: "Synthetic context window limit")
                )
            }
            let response = await generation
            let expected: AssistGenerationResponse.Failure = cancelDuringResponse ? .cancelled : .systemContextLimit
            #expect(response.requestID == request.requestID)
            #expect(response.result == .failure(expected))
            if !cancelDuringResponse {
                #expect(AssistCoreAIWorkerFrame.encodeResponse(response) == nil)
                #expect(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: UUID()) == nil)
            }
        }
    }

    @Test func responderCancellationIsNotAnInterruptionOrCandidate() async throws {
        let request = try generationRequest()

        let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in
            throw CancellationError()
        }

        #expect(response.requestID == request.requestID)
        #expect(response.result == .failure(.cancelled))
    }

    @Test func responderReturningValidTextAfterTaskCancellationDoesNotProduceCandidate() async throws {
        let request = try generationRequest()

        async let generation = AssistSystemBackend.generate(request, status: { .available }) { _ in
            // Cancel only this structured child, then simulate a responder ignoring the cancellation.
            withUnsafeCurrentTask { $0?.cancel() }
            return "遅れて返った合成候補"
        }
        let response = await generation

        #expect(response.requestID == request.requestID)
        #expect(response.result == .failure(.cancelled))
    }

    @Test(arguments: ["", " \t\r\n", "\u{3000}\u{2003}"])
    func blankResponseIsInterrupted(_ candidate: String) async throws {
        let request = try generationRequest()

        let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in candidate }

        #expect(response.requestID == request.requestID)
        #expect(response.result == .failure(.interrupted))
    }

    @Test(arguments: (Array(UInt8(0)...31) + [127]).filter { [9, 10, 13].contains($0) == false })
    func forbiddenASCIIControlInResponseIsInterrupted(_ control: UInt8) async throws {
        let request = try generationRequest()
        let candidate = "合成\(Unicode.Scalar(control))候補"

        let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in candidate }

        #expect(response.requestID == request.requestID)
        #expect(response.result == .failure(.interrupted))
    }

    @Test(arguments: [16_384, 16_385])
    func responseLimitIsInclusiveAndCountsUTF8Bytes(_ byteCount: Int) async throws {
        let request = try generationRequest()
        let candidate = String(repeating: "文", count: 5_461) + String(repeating: "a", count: byteCount - 16_383)
        try #require(candidate.utf8.count == byteCount)

        let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in candidate }

        #expect(response.requestID == request.requestID)
        if byteCount == 16_384 {
            let actual = try response.result.get()
            #expect(actual.utf8.elementsEqual(candidate.utf8))
        } else {
            #expect(response.result == .failure(.interrupted))
        }
    }

    @Test(arguments: [
        "\r\n<<<HAZAKURA_TEXT_START\r\n合成候補 HAZAKURA_TEXT_END>>>",
        "\r<<<HAZAKURA_TEXT_START\r合成候補 HAZAKURA_TEXT_END>>>",
        "<<<HAZAKURA_TEXT_START\n<<<HAZAKURA_TEXT_START\n合成候補\nHAZAKURA_TEXT_END>>>",
    ])
    func leadingStartMarkerWithoutMatchingEndLineIsInterrupted(_ candidate: String) async throws {
        let request = try generationRequest()

        let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in candidate }

        #expect(response.requestID == request.requestID)
        #expect(response.result == .failure(.interrupted))
    }

    @Test(arguments: ["<<<HAZAKURA_TEXT_START", "HAZAKURA_TEXT_END>>>"])
    func markerInOriginalSelectionPermitsUnpairedStartMarkerInResponse(_ marker: String) async throws {
        let request = try generationRequest(source: "合成の原稿\r\n\(marker)\r末尾")
        let candidate = "\r\n<<<HAZAKURA_TEXT_START\r\n合成: か\u{3099}\t \r"

        let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in candidate }

        #expect(response.requestID == request.requestID)
        let actual = try response.result.get()
        #expect(actual.utf8.elementsEqual(candidate.utf8))
    }

    @Test(arguments: [
        "<<<HAZAKURA_TEXT_START\r\n合成: か\u{3099}\t \r\nHAZAKURA_TEXT_END>>>\r\n",
        "最初の行\r<<<HAZAKURA_TEXT_START\r合成候補 \r",
    ])
    func pairedOrNonLeadingMarkersPreserveRawCandidate(_ candidate: String) async throws {
        let request = try generationRequest()

        let response = await AssistSystemBackend.generate(request, status: { .available }) { _ in candidate }

        #expect(response.requestID == request.requestID)
        let actual = try response.result.get()
        #expect(actual.utf8.elementsEqual(candidate.utf8))
    }

    private func generationRequest(
        backend: AssistGenerationRequest.Backend = .systemDefault, source: String = "合成の原稿"
    ) throws -> AssistGenerationRequest {
        let tabs = ScratchTabs(source: source)
        let flow = AssistProposalFlow()
        let selection = NSRange(location: 0, length: source.utf16.count)
        return try flow.begin(tabs: tabs, editorSource: source, selection: selection).generationRequest(backend: backend)
    }

    private enum SyntheticResponderError: Error { case rejected }
}

private extension String.UTF8View {
    func containsBytes(of text: String) -> Bool {
        indices.contains { self[$0...].starts(with: text.utf8) }
    }
}
