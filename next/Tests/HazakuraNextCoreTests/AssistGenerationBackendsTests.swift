import Foundation
@testable import HazakuraNextCore
import Testing

@MainActor
struct AssistGenerationBackendsTests {
    @Test func explicitCoreAIRouteReceivesOnlyThePinnedSelectionAndInstruction() async throws {
        let request = try makeRequest(.coreAI(.gemma4E4BProviderV2))
        let routes = AssistGenerationBackends(system: { _ in
            Issue.record("A Core AI job must never reach System.")
            return nil
        }, coreAI: { job, _, _ in
            #expect(job.requestID == request.requestID)
            #expect(job.model.rawValue == "apple:core-ai:gemma-4-e4b-it-int4-provider-v2")
            #expect(job.operation == .rewrite)
            #expect(job.selectedSource.utf8.elementsEqual("か\u{3099}".utf8))
            #expect(job.instruction == "意味を保つ")
            return .init(requestID: job.requestID, result: .success("候補"))
        })
        let response = try #require(await routes.generate(request, deadline: .now + .seconds(5), reportTransportLoss: {}))
        #expect(response.requestID == request.requestID)
        #expect(try response.result.get() == "候補")
    }

    @Test func absentCoreAIAndSyntheticRequestsDoNotFallBackToSystem() async throws {
        let routes = AssistGenerationBackends(system: { _ in
            Issue.record("Unsupported jobs must not fall back to System.")
            return nil
        })
        for backend in [AssistGenerationRequest.Backend.coreAI(.gemma4E4BProviderV2), .syntheticFixture] {
            let request = try makeRequest(backend)
            let response = try #require(await routes.generate(request, deadline: .now + .seconds(5), reportTransportLoss: {}))
            #expect(response.requestID == request.requestID)
            #expect(throws: AssistGenerationResponse.Failure.unavailable) { try response.result.get() }
        }
    }

    @Test func systemRouteDoesNotTouchCoreAI() async throws {
        let routes = AssistGenerationBackends(system: { request in
            .init(requestID: request.requestID, result: .success("System候補"))
        }, coreAI: { _, _, _ in
            Issue.record("System must not start Core AI.")
            return nil
        })
        let request = try makeRequest(.systemDefault)
        let response = try #require(await routes.generate(request, deadline: .now + .seconds(5), reportTransportLoss: {}))
        #expect(response.requestID == request.requestID)
        #expect(try response.result.get() == "System候補")
    }

    @Test func coreAIReplyLimitCountsUTF8BytesWithoutRewritingTheReply() async throws {
        let exact = String(repeating: "あ", count: 5_461) + "\n"
        #expect(exact.utf8.count == 16_384)
        let routes = AssistGenerationBackends(system: { _ in nil }, coreAI: { job, _, _ in
            .init(requestID: job.requestID, result: .success(exact))
        })
        let request = try makeRequest(.coreAI(.gemma4E4BProviderV2))
        let response = try #require(await routes.generate(request, deadline: .now + .seconds(5), reportTransportLoss: {}))
        #expect(try response.result.get().utf8.elementsEqual(exact.utf8))
    }

    enum RejectedReply: CaseIterable, Sendable { case disconnected, wrongID, oversized, control, blank, failed }

    @Test(arguments: RejectedReply.allCases)
    func coreAIRejectsUnusableRepliesWithoutFallback(_ reply: RejectedReply) async throws {
        let routes = AssistGenerationBackends(system: { _ in
            Issue.record("Core AI failure must not fall back to System.")
            return nil
        }, coreAI: { job, _, _ in
            switch reply {
            case .disconnected: nil
            case .wrongID: .init(requestID: UUID(), result: .success("古い候補"))
            case .oversized: .init(requestID: job.requestID, result: .success(String(repeating: "あ", count: 5_461) + "\n!"))
            case .control: .init(requestID: job.requestID, result: .success("候補\u{0}"))
            case .blank: .init(requestID: job.requestID, result: .success(" \t\n"))
            case .failed: .init(requestID: job.requestID, result: .failure(.timedOut))
            }
        })
        let request = try makeRequest(.coreAI(.gemma4E4BProviderV2))
        let response = try #require(await routes.generate(request, deadline: .now + .seconds(5), reportTransportLoss: {}))
        #expect(response.requestID == request.requestID)
        let failure: AssistGenerationResponse.Failure = reply == .failed ? .timedOut : .interrupted
        #expect(throws: failure) { try response.result.get() }
    }

    @Test func expiredCoreAIConfirmationDoesNotConnectOrFallBackToSystem() async throws {
        let request = try makeRequest(.coreAI(.gemma4E4BProviderV2))
        let routes = AssistGenerationBackends(system: { _ in
            Issue.record("Expired Core AI requests must not fall back to System.")
            return nil
        }, coreAI: { job, deadline, reportLoss in
            try await AssistCoreAIXPCClient.generate(job, deadline: deadline, connect: { _, _ in
                Issue.record("An expired receipt deadline must not open an XPC connection.")
                throw AssistCoreAIXPCProbe.Failure.unavailable
            }, reportTransportLoss: reportLoss)
        })
        let response = await routes.generate(request, deadline: .now - .seconds(1), reportTransportLoss: {
            Issue.record("No work was submitted, so there was no execution to lose.")
        })
        #expect(response?.requestID == request.requestID)
        #expect(response?.result == .failure(.timedOut))
    }

    private func makeRequest(_ backend: AssistGenerationRequest.Backend) throws -> AssistGenerationRequest {
        let prefix = "送らない前\n"
        let selection = "か\u{3099}"
        let source = prefix + selection + "\n送らない後"
        let tabs = ScratchTabs(source: source)
        return try AssistProposalFlow().begin(tabs: tabs, editorSource: source,
                                              selection: NSRange(location: prefix.utf16.count, length: selection.utf16.count))
            .generationRequest(backend: backend, instruction: "意味を保つ")
    }
}
