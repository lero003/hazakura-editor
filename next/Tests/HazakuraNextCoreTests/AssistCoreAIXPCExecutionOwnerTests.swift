import Foundation
@testable import HazakuraNextCore
import Testing

struct AssistCoreAIXPCExecutionOwnerTests {
    enum Stop: Sendable {
        case mismatchedOnly, matchingPeer, callerTask
    }

    @Test(.timeLimit(.minutes(1)), arguments: [Stop.mismatchedOnly, .matchingPeer, .callerTask])
    func onlyMatchingStopOrCallerCancellationDiscardsTheCandidate(_ stop: Stop) async throws {
        let job = makeJob()
        let nextJob = makeJob()
        let nonce = UUID()
        let nextNonce = UUID()
        let ready = AsyncStream<UUID>.makeStream()
        let cancelled = AsyncStream<Void>.makeStream()
        let terminal = AsyncStream<Void>.makeStream()
        let replies = AsyncStream<AssistGenerationResponse>.makeStream()

        // Give the terminal signal its own task so cancelling the worker cannot end the wait.
        // Only the test can signal that the synthetic work has stopped using its lease.
        let terminalEvidence = Task {
            var iterator = terminal.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let owner = AssistCoreAIXPCExecutionOwner { incoming in
            guard incoming.requestID == job.requestID else { return .success("新しい候補") }
            return await withTaskCancellationHandler {
                ready.continuation.yield(incoming.requestID)
                ready.continuation.finish()
                await terminalEvidence.value
                return .success("遅い候補")
            } onCancel: {
                cancelled.continuation.yield(())
                cancelled.continuation.finish()
            }
        }

        #expect(await owner.isBusy == false)
        let caller = Task {
            defer {
                ready.continuation.finish()
                replies.continuation.finish()
            }
            if let reply = await owner.run(job, sessionNonce: nonce) {
                replies.continuation.yield(reply)
            }
        }
        defer {
            terminal.continuation.finish()
            caller.cancel()
        }

        var readiness = ready.stream.makeAsyncIterator()
        try #require(await readiness.next() == job.requestID)
        #expect(await owner.requestStop(requestID: nextJob.requestID, sessionNonce: nonce) == false)
        #expect(await owner.requestStop(requestID: job.requestID, sessionNonce: nextNonce) == false)

        let expected: Result<String, AssistGenerationResponse.Failure>
        switch stop {
        case .mismatchedOnly:
            expected = .success("遅い候補")
        case .matchingPeer:
            #expect(await owner.requestStop(requestID: job.requestID, sessionNonce: nonce))
            #expect(await owner.requestStop(requestID: job.requestID, sessionNonce: nonce) == false)
            expected = .failure(.cancelled)
        case .callerTask:
            caller.cancel()
            expected = .failure(.cancelled)
        }
        if expected == .failure(.cancelled) {
            var cancellation = cancelled.stream.makeAsyncIterator()
            try #require(await cancellation.next() != nil)
        }

        // A stop request is not terminal evidence. nil means only that the next run was not admitted.
        #expect(await owner.isBusy)
        let competingReply = await withTaskCancellationHandler {
            await owner.run(nextJob, sessionNonce: nextNonce)
        } onCancel: {
            // Let the fixture drain on timeout even if a regression queues the competing run.
            terminal.continuation.finish()
        }
        #expect(competingReply == nil)
        terminal.continuation.finish()

        var responses = replies.stream.makeAsyncIterator()
        let reply = try #require(await responses.next())
        #expect(reply.requestID == job.requestID)
        #expect(reply.result == expected)
        if case .mismatchedOnly = stop {
            cancelled.continuation.finish()
            var cancellation = cancelled.stream.makeAsyncIterator()
            #expect(await cancellation.next() == nil)
        }
        #expect(await owner.isBusy == false)
        #expect(await owner.requestStop(requestID: job.requestID, sessionNonce: nonce) == false)

        let fresh = try #require(await owner.run(nextJob, sessionNonce: nextNonce))
        #expect(fresh.requestID == nextJob.requestID)
        #expect(fresh.result == .success("新しい候補"))
        #expect(await owner.isBusy == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func workerReturnDoesNotReleaseSlotWhileDispatchedStopIsStillRunning() async throws {
        let job = makeJob()
        let nextJob = makeJob()
        let nonce = UUID()
        let nextNonce = UUID()
        let ready = AsyncStream<Void>.makeStream()
        let terminal = AsyncStream<Void>.makeStream()
        let stopDispatched = AsyncStream<Void>.makeStream()
        let releaseStop = AsyncStream<Void>.makeStream()
        let stopWaitInstalled = AsyncStream<Void>.makeStream()
        let replies = AsyncStream<AssistGenerationResponse>.makeStream()
        let terminalEvidence = Task {
            var iterator = terminal.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let owner = AssistCoreAIXPCExecutionOwner(
            runUntilQuiescent: { incoming in
                guard incoming.requestID == job.requestID else { return .success("新しい候補") }
                ready.continuation.yield(())
                ready.continuation.finish()
                await terminalEvidence.value
                return .success("遅い候補")
            },
            afterRequestingStop: {
                // Stall the dispatched stop task after worker.cancel() returns, without
                // holding a Swift cancellation handler open on the worker itself.
                stopDispatched.continuation.yield(())
                stopDispatched.continuation.finish()
                var release = releaseStop.stream.makeAsyncIterator()
                _ = await release.next()
            }
        )
        let caller = Task {
            defer {
                ready.continuation.finish()
                stopWaitInstalled.continuation.finish()
                replies.continuation.finish()
            }
            let reply = await owner.run(job, sessionNonce: nonce, onStopWaitInstalled: {
                stopWaitInstalled.continuation.yield(())
                stopWaitInstalled.continuation.finish()
            })
            if let reply { replies.continuation.yield(reply) }
        }
        defer {
            releaseStop.continuation.finish()
            terminal.continuation.finish()
            caller.cancel()
        }

        var readiness = ready.stream.makeAsyncIterator()
        try #require(await readiness.next() != nil)
        try #require(await owner.requestStop(requestID: job.requestID, sessionNonce: nonce))
        var dispatched = stopDispatched.stream.makeAsyncIterator()
        try #require(await dispatched.next() != nil)
        terminal.continuation.finish()
        var stopWait = stopWaitInstalled.stream.makeAsyncIterator()
        try #require(await stopWait.next() != nil, "The owner must wait for the dispatched stop after the worker returns.")

        #expect(await owner.isBusy)
        let competingReply = await withTaskCancellationHandler {
            await owner.run(nextJob, sessionNonce: nextNonce)
        } onCancel: {
            releaseStop.continuation.finish()
        }
        #expect(competingReply == nil)
        releaseStop.continuation.finish()

        var responses = replies.stream.makeAsyncIterator()
        let reply = try #require(await responses.next())
        #expect(reply.requestID == job.requestID)
        #expect(reply.result == .failure(.cancelled))
        #expect(await owner.isBusy == false)
        let fresh = try #require(await owner.run(nextJob, sessionNonce: nextNonce))
        #expect(fresh.requestID == nextJob.requestID)
        #expect(fresh.result == .success("新しい候補"))
    }

    enum InvalidCandidate: CaseIterable, Sendable {
        case empty, whitespace, control, oversized

        var text: String {
            switch self {
            case .empty: ""
            case .whitespace: " \t\n"
            case .control: "候補\u{0000}"
            case .oversized: String(repeating: "文", count: 16 * 1024 / 3 + 1)
            }
        }
    }

    @Test(arguments: InvalidCandidate.allCases)
    func malformedSuccessBecomesATerminalFailure(_ candidate: InvalidCandidate) async throws {
        let owner = AssistCoreAIXPCExecutionOwner { _ in .success(candidate.text) }
        let job = makeJob()

        let reply = try #require(await owner.run(job, sessionNonce: UUID()))
        #expect(reply.requestID == job.requestID)
        #expect(reply.result == .failure(.interrupted))
        #expect(await owner.isBusy == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func modelRemovalAndInferenceShareTheSameSlot() async throws {
        let generationStarted = AsyncStream<Void>.makeStream()
        let generationEnded = AsyncStream<Void>.makeStream()
        let removalStarted = AsyncStream<Void>.makeStream()
        let removalEnded = AsyncStream<Void>.makeStream()
        // A synthetic SDK operation can continue after the caller's cancellation.
        let removalEvidence = Task {
            for await _ in removalEnded.stream {}
        }
        let first = makeJob()
        let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { job in
            if job.requestID == first.requestID {
                generationStarted.continuation.yield(())
                generationStarted.continuation.finish()
                for await _ in generationEnded.stream {}
            }
            return .success("候補")
        }, removeManagedPack: {
            removalStarted.continuation.yield(())
            removalStarted.continuation.finish()
            await removalEvidence.value
            return Task.isCancelled ? .outcomeUnconfirmed : .noLongerReported
        }, afterRequestingStop: nil)
        let nonce = UUID()
        let generation = Task { await owner.run(first, sessionNonce: nonce) }
        defer {
            generationEnded.continuation.finish()
            removalEnded.continuation.finish()
            generation.cancel()
        }
        var ready = generationStarted.stream.makeAsyncIterator()
        try #require(await ready.next() != nil)
        let rejected = await withTaskCancellationHandler {
            await owner.removeManagedPackExplicitly()
        } onCancel: {
            removalEnded.continuation.finish()
        }
        try #require(rejected == .busy)
        generationEnded.continuation.finish()
        #expect(await generation.value?.result == .success("候補"))

        let removal = Task { await owner.removeManagedPackExplicitly() }
        defer { removal.cancel() }
        var removing = removalStarted.stream.makeAsyncIterator()
        try #require(await removing.next() != nil)
        removal.cancel()
        #expect(await owner.isBusy)
        #expect(await owner.requestStop(requestID: first.requestID, sessionNonce: nonce) == false)
        await withTaskCancellationHandler {
            #expect(await owner.run(makeJob(), sessionNonce: UUID()) == nil)
            #expect(await owner.removeManagedPackExplicitly() == .busy)
        } onCancel: {
            removalEnded.continuation.finish()
        }
        removalEnded.continuation.finish()
        #expect(await removal.value == .outcomeUnconfirmed)
        #expect(await owner.run(makeJob(), sessionNonce: UUID())?.result == .success("候補"))
    }

    @Test(.timeLimit(.minutes(1)))
    func managedAcquisitionExcludesInferenceAndRemovalUntilCallReturns() async throws {
        let started = AsyncStream<Void>.makeStream()
        let end = AsyncStream<Void>.makeStream()
        let evidence = Task { for await _ in end.stream {} }
        let syntheticStage = URL(fileURLWithPath: "/")
        let owner = AssistCoreAIServiceExecution.makeOwner(
            withStagedPayload: { use in await use(syntheticStage) },
            runWorker: { _, _ in .success("候補") },
            acquireManagedPack: {
                started.continuation.yield(())
                started.continuation.finish()
                // Simulate a manager that does not immediately return on cancellation.
                await evidence.value
                return .observedLocalVersion(7)
            }, removeManagedPack: { .noLongerReported }
        )
        let acquisition = Task {
            defer { started.continuation.finish() }
            return await owner.acquireManagedPackExplicitly()
        }
        defer {
            end.continuation.finish()
            acquisition.cancel()
        }
        var readiness = started.stream.makeAsyncIterator()
        try #require(await readiness.next() != nil)
        acquisition.cancel()
        #expect(await owner.isBusy)
        await withTaskCancellationHandler {
            #expect(await owner.run(makeJob(), sessionNonce: UUID()) == nil)
            #expect(await owner.removeManagedPackExplicitly() == .busy)
            #expect(await owner.acquireManagedPackExplicitly() == .busy)
        } onCancel: {
            end.continuation.finish()
        }
        end.continuation.finish()
        #expect(await acquisition.value == .outcomeUnconfirmed)
        #expect(await owner.isBusy == false)
        #expect(await owner.acquireManagedPackExplicitly() == .observedLocalVersion(7))
        #expect(await owner.removeManagedPackExplicitly() == .noLongerReported)
        #expect(await owner.run(makeJob(), sessionNonce: UUID())?.result == .success("候補"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func acquisitionDoesNotStartDuringInferenceOrRemoval(removing: Bool) async throws {
        let started = AsyncStream<Void>.makeStream()
        let end = AsyncStream<Void>.makeStream()
        let waitForEnd: @Sendable () async -> Void = {
            started.continuation.yield(())
            started.continuation.finish()
            for await _ in end.stream {}
        }
        await confirmation(expectedCount: 0) { acquireCalled in
            let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in
                await waitForEnd()
                return .success("候補")
            }, acquireManagedPack: {
                acquireCalled()
                return .observedLocalVersion(7)
            }, removeManagedPack: {
                await waitForEnd()
                return .noLongerReported
            }, afterRequestingStop: nil)
            let incumbent = Task {
                defer { started.continuation.finish() }
                if removing {
                    #expect(await owner.removeManagedPackExplicitly() == .noLongerReported)
                } else {
                    #expect(await owner.run(makeJob(), sessionNonce: UUID())?.result == .success("候補"))
                }
            }
            var readiness = started.stream.makeAsyncIterator()
            #expect(await readiness.next() != nil)
            await withTaskCancellationHandler {
                #expect(await owner.acquireManagedPackExplicitly() == .busy)
            } onCancel: {
                end.continuation.finish()
            }
            end.continuation.finish()
            await incumbent.value
        }
    }

    @Test func unconfiguredAndAlreadyCancelledAcquisitionDoNotStart() async {
        let unconfigured = AssistCoreAIXPCExecutionOwner { _ in .success("候補") }
        #expect(await unconfigured.acquireManagedPackExplicitly() == .unconfigured)
        await confirmation(expectedCount: 0) { acquireCalled in
            let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in .success("候補") },
                acquireManagedPack: {
                    acquireCalled()
                    return .observedLocalVersion(7)
                }, afterRequestingStop: nil)
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await owner.acquireManagedPackExplicitly()
            }
            #expect(await cancelled.value == .cancelledBeforeAcquisition)
            #expect(await owner.isBusy == false)
        }
    }

    private func makeJob() -> AssistCoreAIJob {
        AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                        selectedSource: "合成原稿", instruction: "")
    }
}
