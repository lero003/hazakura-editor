import Foundation
@testable import HazakuraNextCore
import Testing
import XPC

struct AssistCoreAIXPCExecutionTests {
    @Test(.timeLimit(.minutes(1)))
    func onlyTheFirstMatchingCompletionProvidesAResult() async throws {
        let id = UUID()
        let nonce = UUID()
        let execution = AssistCoreAIXPCExecution(requestID: id, sessionNonce: nonce)
        let response = AssistGenerationResponse(requestID: id, result: .success("候補"))
        let oldResponse = AssistGenerationResponse(requestID: UUID(), result: .success("古い候補"))
        let wrongID = try completion(oldResponse, nonce: nonce)
        let wrongSession = try completion(response, nonce: UUID())
        let stop = XPCDictionary(AssistCoreAIXPCMessage.encodeCancellation(requestID: id, sessionNonce: nonce))
        let finished = try completion(response, nonce: nonce)

        #expect(await !execution.receiveCompletionFromConfirmedSession(wrongID))
        #expect(await !execution.receiveCompletionFromConfirmedSession(wrongSession))
        #expect(await !execution.receiveCompletionFromConfirmedSession(stop))
        try #require(await execution.receiveCompletionFromConfirmedSession(finished))
        #expect(await !execution.receiveCompletionFromConfirmedSession(finished))
        let result = try await bufferedResult(for: execution)
        #expect(result?.result == response.result)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func transportLossDiscardsTheCandidateWhetherItArrivesBeforeOrAfter(_ receiptFirst: Bool) async throws {
        let id = UUID()
        let nonce = UUID()
        let execution = AssistCoreAIXPCExecution(requestID: id, sessionNonce: nonce)
        let response = AssistGenerationResponse(requestID: id, result: .success("候補"))
        let finished = try completion(response, nonce: nonce)

        if receiptFirst {
            try #require(await execution.receiveCompletionFromConfirmedSession(finished))
            await execution.invalidateCandidate()
        } else {
            await execution.invalidateCandidate()
            try #require(await execution.receiveCompletionFromConfirmedSession(finished))
        }
        let result = try await bufferedResult(for: execution)
        #expect(result == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func completionResumesAnInstalledWaiter(_ cancelled: Bool) async throws {
        let id = UUID()
        let nonce = UUID()
        let execution = AssistCoreAIXPCExecution(requestID: id, sessionNonce: nonce)
        let response = AssistGenerationResponse(requestID: id, result: .success("候補"))
        let finished = try completion(response, nonce: nonce)
        let installed = AsyncStream<Void>.makeStream()
        let replies = AsyncStream<AssistGenerationResponse?>.makeStream()
        let worker = Task {
            let result = await execution.waitForCompletion {
                installed.continuation.yield(())
                installed.continuation.finish()
            }
            replies.continuation.yield(result)
            replies.continuation.finish()
        }
        defer {
            worker.cancel()
            Task {
                if let message = AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce) {
                    await execution.receiveCompletionFromConfirmedSession(XPCDictionary(message))
                }
            }
        }
        var readiness = installed.stream.makeAsyncIterator()
        try #require(await readiness.next() != nil)
        if cancelled { worker.cancel() }
        try #require(await execution.receiveCompletionFromConfirmedSession(finished))
        var iterator = replies.stream.makeAsyncIterator()
        let result = try #require(await iterator.next())
        #expect(result?.result == (cancelled ? nil : response.result))
    }

    enum Stop: Sendable { case cancel, disconnect }

    @MainActor
    @Test(.timeLimit(.minutes(1)), arguments: [Stop.cancel, .disconnect])
    func stoppingTheCallerRetainsTheWorkerUntilTheMatchingReceipt(_ stop: Stop) async throws {
        let request = try makeRequest()
        let nonce = UUID()
        let execution = AssistCoreAIXPCExecution(requestID: request.requestID, sessionNonce: nonce)
        let started = AsyncStream<AssistGenerationCoordinator.TransportLossReporter>.makeStream()
        let coordinator = AssistGenerationCoordinator(reportingBackend: { _, _, reportLoss in
            started.continuation.yield(reportLoss)
            started.continuation.finish()
            return await execution.waitForCompletion()
        })
        let deadline = ContinuousClock().now.advanced(by: .seconds(30))
        let replies = AsyncStream<AssistGenerationResponse>.makeStream()
        let caller = Task {
            defer { replies.continuation.finish() }
            if let reply = try? await coordinator.generate(request, deadline: deadline) {
                replies.continuation.yield(reply)
            }
        }
        let late = AssistGenerationResponse(requestID: request.requestID, result: .success("遅い候補"))
        let finished = try completion(late, nonce: nonce)
        defer {
            caller.cancel()
            Task { await execution.receiveCompletionFromConfirmedSession(finished) }
        }
        var startedIterator = started.stream.makeAsyncIterator()
        let reportLoss = try #require(await startedIterator.next())
        let failure: AssistGenerationResponse.Failure
        switch stop {
        case .cancel:
            caller.cancel()
            failure = .cancelled
        case .disconnect:
            await execution.invalidateCandidate()
            await reportLoss()
            failure = .interrupted
        }
        var replyIterator = replies.stream.makeAsyncIterator()
        let reply = try #require(await replyIterator.next())
        #expect(reply.result == .failure(failure))
        let unrelated = try completion(late, nonce: UUID())
        #expect(await !execution.receiveCompletionFromConfirmedSession(unrelated))
        #expect(coordinator.isBusy)
        let retry = try makeRequest()
        await #expect(throws: AssistGenerationSlot.StartError.busy) {
            try await coordinator.generate(retry, deadline: deadline)
        }
        try #require(await execution.receiveCompletionFromConfirmedSession(finished))
        let ended = AsyncStream<Void>.makeStream()
        let observer = Task {
            await coordinator.waitForCurrentExecutionToEnd()
            ended.continuation.yield(())
            ended.continuation.finish()
        }
        defer { observer.cancel() }
        var endIterator = ended.stream.makeAsyncIterator()
        try #require(await endIterator.next() != nil)
        #expect(!coordinator.isBusy)
        #expect(await replyIterator.next() == nil)
    }

    private func bufferedResult(for execution: AssistCoreAIXPCExecution) async throws -> AssistGenerationResponse? {
        // The production worker does not cooperate with cancellation while it waits
        // for a receipt. Observe it via a cancellable stream in the test instead.
        let replies = AsyncStream<AssistGenerationResponse?>.makeStream()
        let worker = Task {
            let result = await execution.waitForCompletion()
            replies.continuation.yield(result)
            replies.continuation.finish()
        }
        defer { worker.cancel() }
        var iterator = replies.stream.makeAsyncIterator()
        return try #require(await iterator.next())
    }

    private func completion(_ response: AssistGenerationResponse, nonce: UUID) throws -> XPCDictionary {
        XPCDictionary(try #require(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce)))
    }

    @MainActor private func makeRequest() throws -> AssistGenerationRequest {
        let source = "合成原稿"
        return try AssistProposalFlow().begin(tabs: ScratchTabs(source: source), editorSource: source,
                                               selection: NSRange(location: 0, length: source.utf16.count))
            .generationRequest(backend: .coreAI(.gemma4E4BProviderV2))
    }
}
