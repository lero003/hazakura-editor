import Foundation

/// Share one instance across callers. A backend must not return until its execution
/// has ended (or was never started). Losing the connection alone does not establish this.
@MainActor
package final class AssistGenerationCoordinator {
    package typealias Backend = @Sendable (AssistGenerationRequest) async -> AssistGenerationResponse?
    package typealias TransportLossReporter = @Sendable () async -> Void
    package typealias ReportingBackend = @Sendable (AssistGenerationRequest, ContinuousClock.Instant, @escaping TransportLossReporter) async -> AssistGenerationResponse?
    private typealias Waiter = CheckedContinuation<AssistGenerationResponse, any Error>

    private struct Execution {
        let callerID: UUID
        let ticket: AssistGenerationSlot.Ticket
        let worker: Task<Void, Never>
        let timer: Task<Void, Never>
        var waiter: Waiter?
    }

    private let slot = AssistGenerationSlot()
    private let backend: ReportingBackend
    package let hasCoreAI: Bool
    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleepUntil: @MainActor (ContinuousClock.Instant) async throws -> Void
    private var active: Execution?

    /// The sleeper must return at or after the deadline, or throw on cancellation.
    package convenience init(
        backend: @escaping Backend,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock().now },
        sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void = {
            try await ContinuousClock().sleep(until: $0)
        }
    ) {
        self.init(reportingBackend: { request, _, _ in await backend(request) }, now: now, sleepUntil: sleepUntil)
    }

    /// Await the reporter on transport loss so it is handled before any subsequent return.
    /// The backend must keep observing for actual termination even if cancellation is requested.
    package convenience init(
        reportingBackend: @escaping ReportingBackend,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock().now },
        sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void = {
            try await ContinuousClock().sleep(until: $0)
        }
    ) {
        self.init(reportingBackend: reportingBackend, hasCoreAI: false, now: now, sleepUntil: sleepUntil)
    }

    package convenience init(backends: AssistGenerationBackends) {
        self.init(reportingBackend: { request, deadline, reportLoss in
            await backends.generate(request, deadline: deadline, reportTransportLoss: reportLoss)
        }, hasCoreAI: backends.hasCoreAI, now: { ContinuousClock().now }, sleepUntil: {
            try await ContinuousClock().sleep(until: $0)
        })
    }

    private init(reportingBackend: @escaping ReportingBackend, hasCoreAI: Bool,
                 now: @escaping @MainActor () -> ContinuousClock.Instant,
                 sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void) {
        backend = reportingBackend
        self.hasCoreAI = hasCoreAI
        self.now = now
        self.sleepUntil = sleepUntil
    }

    package func supportsWorkspaceBackend(_ backend: AssistGenerationRequest.Backend) -> Bool {
        switch backend {
        case .syntheticFixture: false
        case .systemDefault: true
        case .coreAI(.gemma4E4BProviderV2): hasCoreAI
        }
    }

    package var isBusy: Bool { slot.isBusy }

    package func generate(
        _ request: AssistGenerationRequest, deadline: ContinuousClock.Instant
    ) async throws -> AssistGenerationResponse {
        let callerID = UUID()
        let cancelled = AssistGenerationResponse(requestID: request.requestID, result: .failure(.cancelled))
        let response: AssistGenerationResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                // onCancel may already have run before we get to install the worker.
                guard !Task.isCancelled else {
                    waiter.resume(returning: cancelled)
                    return
                }
                do {
                    let ticket = try slot.start(request, deadline: deadline, now: now())
                    launch(request, callerID: callerID, ticket: ticket, deadline: deadline, waiter: waiter)
                } catch {
                    waiter.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(callerID: callerID) }
        }
        // A completed worker can resume the waiter before the cancellation handler's
        // actor hop. A cancelled caller must still never receive a candidate.
        if Task.isCancelled, case .success = response.result { return cancelled }
        return response
    }

    /// Observe the current worker, even after the original caller stopped waiting.
    package func waitForCurrentExecutionToEnd() async {
        if let worker = active?.worker { await worker.value }
    }

    private func launch(
        _ request: AssistGenerationRequest, callerID: UUID, ticket: AssistGenerationSlot.Ticket,
        deadline: ContinuousClock.Instant, waiter: Waiter
    ) {
        // Neither task is a child of the waiting caller: it must be possible to
        // resume that caller immediately without treating cancellation as a return.
        let worker = Task.detached { [self, backend] in
            let response: AssistGenerationResponse?
            if Task.isCancelled {
                response = .init(requestID: request.requestID, result: .failure(.cancelled))
            } else {
                response = await backend(request, deadline) { [weak self] in
                    await self?.transportLost(ticket)
                }
            }
            await finish(ticket, response: response)
        }
        let timer = Task { [weak self, sleepUntil] in
            do { try await sleepUntil(deadline) }
            catch { return }
            self?.expire(ticket)
        }
        active = Execution(callerID: callerID, ticket: ticket, worker: worker, timer: timer, waiter: waiter)
    }

    private func cancel(callerID: UUID) {
        guard let active, active.callerID == callerID,
              let response = slot.cancel(active.ticket) else { return }
        stopWaiting(response)
    }

    private func expire(_ ticket: AssistGenerationSlot.Ticket) {
        guard let response = slot.expire(ticket, now: now()) else { return }
        stopWaiting(response)
    }

    private func transportLost(_ ticket: AssistGenerationSlot.Ticket) {
        guard let response = slot.interrupt(ticket, now: now()) else { return }
        stopWaiting(response)
    }

    private func stopWaiting(_ response: AssistGenerationResponse) {
        guard let execution = active, let waiter = execution.waiter else { return }
        active?.waiter = nil
        waiter.resume(returning: response)
        requestCancellation(of: execution.worker)
        requestCancellation(of: execution.timer)
    }

    private func finish(_ ticket: AssistGenerationSlot.Ticket, response: AssistGenerationResponse?) {
        guard let execution = active, execution.ticket == ticket else { return }
        let reply = slot.finish(ticket, response: response, now: now())
        active = nil
        requestCancellation(of: execution.timer)
        if let reply { execution.waiter?.resume(returning: reply) }
    }

    private func requestCancellation(of task: Task<Void, Never>) {
        // Task.cancel() can synchronously run the task's cancellation handlers.
        // Keep those handlers off MainActor and cancel only the captured handle.
        Task.detached { task.cancel() }
    }
}
