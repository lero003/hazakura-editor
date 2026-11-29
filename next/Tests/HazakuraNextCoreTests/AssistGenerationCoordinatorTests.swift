import Foundation
@testable import HazakuraNextCore
import Testing

@MainActor
struct AssistGenerationCoordinatorTests {
    enum StopReason: Sendable { case cancellation, deadline }

    @Test(.timeLimit(.minutes(1)), arguments: [StopReason.cancellation, .deadline])
    func stoppingTheCallerDoesNotFreeTheWorkerSlot(_ reason: StopReason) async throws {
        let request = try makeRequest(source: "最初の原稿")
        let retry = try makeRequest(source: "次の原稿")
        try #require(request.requestID != retry.requestID)
        let backend = GatedBackend(heldRequestID: request.requestID)
        let clock = ManualDeadline()
        let coordinator = AssistGenerationCoordinator(
            backend: { await backend.generate($0) },
            now: { clock.now },
            sleepUntil: { try await clock.sleep(until: $0) }
        )
        let deadline = clock.now.advanced(by: .seconds(1))
        let retryDeadline = deadline.advanced(by: .seconds(1))
        #expect(!coordinator.isBusy)
        let first = launch(coordinator, request: request, deadline: deadline)
        defer {
            first.task.cancel()
            backend.release()
            clock.close()
        }

        let started = try await next(from: backend.started.stream)
        #expect(started == request.requestID)
        #expect(coordinator.isBusy)
        let expectedFailure: AssistGenerationResponse.Failure
        switch reason {
        case .cancellation:
            first.task.cancel()
            expectedFailure = .cancelled
        case .deadline:
            let armedDeadline = try await next(from: clock.armed.stream)
            #expect(armedDeadline == deadline)
            clock.advance(to: deadline)
            expectedFailure = .timedOut
        }

        // The caller must get a typed response before the backend cooperates.
        let stopped = try await next(from: first.response).get()
        #expect(stopped.requestID == request.requestID)
        #expect(stopped.result == .failure(expectedFailure))
        let cancelled = try await next(from: backend.cancelled.stream)
        #expect(cancelled.id == request.requestID)
        #expect(!cancelled.onMainThread)
        #expect(coordinator.isBusy)

        let competing = launch(coordinator, request: retry, deadline: retryDeadline)
        defer { competing.task.cancel() }
        let rejected = try await next(from: competing.response)
        #expect(throws: AssistGenerationSlot.StartError.busy) { try rejected.get() }
        #expect(backend.received == [request.requestID])
        #expect(coordinator.isBusy)

        // The cancelled worker deliberately returns a matching but stale success.
        let drained = AsyncStream<Void>.makeStream()
        let observer = Task {
            await coordinator.waitForCurrentExecutionToEnd()
            drained.continuation.yield(())
            drained.continuation.finish()
        }
        defer { observer.cancel() }
        backend.release()
        _ = try await next(from: drained.stream)
        #expect(!coordinator.isBusy)

        let restarted = launch(coordinator, request: retry, deadline: retryDeadline)
        defer { restarted.task.cancel() }
        let success = try await next(from: restarted.response).get()
        #expect(success.requestID == retry.requestID)
        #expect(success.result == .success("候補：次の原稿"))
        #expect(backend.received == [request.requestID, retry.requestID])
    }

    @Test func alreadyCancelledCallerNeverStartsBackend() async throws {
        let request = try makeRequest(source: "呼出し前に取消")
        let coordinator = AssistGenerationCoordinator(backend: { request in
            Issue.record("An already cancelled request must not reach the backend.")
            return AssistGenerationResponse(requestID: request.requestID, result: .success("候補"))
        })
        let deadline = ContinuousClock().now.advanced(by: .seconds(5))
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await coordinator.generate(request, deadline: deadline)
        }
        let response = try await caller.value
        #expect(response.requestID == request.requestID)
        #expect(response.result == .failure(.cancelled))
        #expect(!coordinator.isBusy)
    }

    private func makeRequest(source: String) throws -> AssistGenerationRequest {
        let tabs = ScratchTabs(source: source)
        let selection = NSRange(location: 0, length: source.utf16.count)
        return try AssistProposalFlow().begin(tabs: tabs, editorSource: source, selection: selection).generationRequest()
    }

    // Event-stream waits respect the watchdog, unlike waiting on a stuck task's value.
    private func next<Value: Sendable>(from stream: AsyncStream<Value>) async throws -> Value {
        var iterator = stream.makeAsyncIterator()
        let value = await iterator.next()
        return try #require(value)
    }

    private func launch(
        _ coordinator: AssistGenerationCoordinator, request: AssistGenerationRequest,
        deadline: ContinuousClock.Instant
    ) -> (task: Task<Void, Never>, response: AsyncStream<Result<AssistGenerationResponse, any Error>>) {
        let response = AsyncStream<Result<AssistGenerationResponse, any Error>>.makeStream()
        let task = Task {
            defer { response.continuation.finish() }
            do {
                let result = try await coordinator.generate(request, deadline: deadline)
                response.continuation.yield(.success(result))
            } catch {
                response.continuation.yield(.failure(error))
            }
        }
        return (task, response.stream)
    }
}

@MainActor
private final class GatedBackend {
    let started = AsyncStream<UUID>.makeStream()
    let cancelled = AsyncStream<(id: UUID, onMainThread: Bool)>.makeStream()
    private(set) var received: [UUID] = []
    private let heldRequestID: UUID
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    init(heldRequestID: UUID) {
        self.heldRequestID = heldRequestID
    }

    func generate(_ request: AssistGenerationRequest) async -> AssistGenerationResponse? {
        received.append(request.requestID)
        if request.requestID == heldRequestID {
            let cancellation = cancelled.continuation
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    // A sticky release also covers cleanup before the worker entered the gate.
                    if released {
                        continuation.resume()
                    } else {
                        waiters.append(continuation)
                        started.continuation.yield(request.requestID)
                    }
                }
            } onCancel: {
                cancellation.yield((request.requestID, Thread.isMainThread))
            }
        }
        return AssistGenerationResponse(requestID: request.requestID, result: .success("候補：\(request.selectedSource)"))
    }

    func release() {
        released = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

@MainActor
private final class ManualDeadline {
    // The sampled origin stays frozen; only explicit advances change perceived time.
    private(set) var now = ContinuousClock().now
    let armed = AsyncStream<ContinuousClock.Instant>.makeStream()
    private var pending: [UUID: (deadline: ContinuousClock.Instant, wake: AsyncStream<Void>.Continuation)] = [:]
    private var closed = false

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        guard now < deadline else { return }
        let id = UUID()
        let wake = AsyncStream<Void>.makeStream()
        pending[id] = (deadline, wake.continuation)
        defer { pending.removeValue(forKey: id) }
        armed.continuation.yield(deadline)
        var iterator = wake.stream.makeAsyncIterator()
        guard await iterator.next() != nil else { throw CancellationError() }
        try Task.checkCancellation()
    }

    func advance(to instant: ContinuousClock.Instant) {
        now = instant
        for waiter in pending.values where waiter.deadline <= instant {
            waiter.wake.yield(())
            waiter.wake.finish()
        }
    }

    func close() {
        closed = true
        for waiter in pending.values { waiter.wake.finish() }
        armed.continuation.finish()
    }
}
